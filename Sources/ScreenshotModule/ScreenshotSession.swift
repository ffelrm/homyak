import Foundation
import HomyakCore
import BrathProtocol

public struct ShotExportAttempt {
    public let data: Data?
    public let copied: Bool
    public let clipboardChanged: Bool
    public init(data: Data?, copied: Bool, clipboardChanged: Bool = false) {
        self.data = data; self.copied = copied; self.clipboardChanged = clipboardChanged
    }
    public static let copyError = "Не удалось скопировать в буфер"
    public func message(file: Result<URL, Error>? = nil) -> String? {
        guard let file else { return copied ? nil : Self.copyError }
        switch file {
        case .success(let url):
            return copied ? "Сохранено: \(url.lastPathComponent)\nСкопировано в буфер" : "Файл записан: \(url.lastPathComponent)\n\(Self.copyError)"
        case .failure(let error):
            return "Не удалось сохранить: \(error.localizedDescription)\n" + (copied ? "Скопировано в буфер" : Self.copyError)
        }
    }
}

public enum ShotFinishReason: String, Sendable {
    case escape, done, returnKey = "return", outside, save, settings
    case activationFailed = "activation failed"
    case regularApplication = "regular application"
    case displayDisconnected = "display disconnected"
    case displaySleep = "display sleep"
    case sessionInactive = "session inactive"
}

public enum ShotActivationKind: String, Sendable {
    case regular, background
}

@MainActor public final class ShotSession {
    public private(set) var isOpen = false
    public private(set) var isSuspended = false
    public private(set) var captureID: UUID?
    public private(set) var activationAttemptID: UUID?
    public private(set) var stabilityID: UUID?
    private var activationAttempts = 0
    private var stableSince: TimeInterval?
    private var hasSelection = false
    private let notifications: NotificationCenter
    private let brathEvents: BrathEventSender
    private var activityBegan = false
    private let prepare: () throws -> Data
    private let prepareWork: (() throws -> () throws -> Data)?
    private let revision: () -> UUID?
    private let enqueue: (@escaping () -> Void) -> Void
    private let shutdown: HistoryShutdown
    private var exportOperation: UUID?
    private var discardAfterExport = false
    private var exportID = UUID()
    private var exportPending = false
    private var exportRevision: UUID?
    private var exportExpectedCount = 0
    private var exportTransient = true
    private var exportCompletion: ((ShotExportAttempt) -> Void)?
    private var finishing = false
    private var restoreAfterExport = true
    private let copy: (Data, Bool) -> Bool
    private let changeCount: () -> Int
    private let contains: (Data) -> Bool
    private let captureHistory: (Data, Int, UUID?) -> Bool
    public var isFinishingExport: Bool {
        finishing && exportOperation.map { shutdown.isPending($0) } == true
    }
    public var onReactivate: ((UUID) -> Void)?
    public var onReactivated: (() -> Void)?
    public var onCheckStability: ((UUID, TimeInterval) -> Void)?
    public var onCaptureCancelled: ((ShotFinishReason) -> Void)?
    public var onFinish: ((ShotFinishReason) -> Void)?
    public var onHide: (() -> Void)?
    public var onClose: ((Bool) -> Void)?
    public var onFailure: ((String) -> Void)?
    public var onFinishing: ((Bool) -> Void)?
    public init(prepare: @escaping () throws -> Data = { throw ShotError.image }, prepareWork: (() throws -> () throws -> Data)? = nil, revision: @escaping () -> UUID? = { nil }, enqueue: ((@escaping () -> Void) -> Void)? = nil, shutdown: HistoryShutdown? = nil, copy: @escaping (Data, Bool) -> Bool, changeCount: @escaping () -> Int, contains: @escaping (Data) -> Bool, captureHistory: @escaping (Data, Int) -> Bool = { _, _ in true }, captureAcceptedHistory: ((Data, Int, UUID?) -> Bool)? = nil, notifications: NotificationCenter = .default, brathEvents: BrathEventSender = .shared) {
        self.prepare = prepare; self.prepareWork = prepareWork; self.copy = copy
        self.revision = revision
        self.shutdown = shutdown ?? .shared
        let queue = DispatchQueue(label: "local.pult.screenshot.export", qos: .userInitiated)
        self.enqueue = enqueue ?? { body in queue.async { body() } }
        self.changeCount = changeCount; self.contains = contains
        self.captureHistory = captureAcceptedHistory ?? { data, count, _ in captureHistory(data, count) }
        self.notifications = notifications
        self.brathEvents = brathEvents
    }
    public func startCapture() -> UUID {
        if let captureID { return captureID }
        let id = UUID(); captureID = id; beginActivity(); return id
    }
    public func cancelCapture(reason: ShotFinishReason = .escape) {
        guard captureID != nil else { return }
        captureID = nil; onCaptureCancelled?(reason)
        endActivity()
    }
    public func completeCapture(_ id: UUID) -> Bool {
        guard captureID == id else { return false }
        captureID = nil; return true
    }
    public func failCapture(_ id: UUID) {
        guard completeCapture(id) else { return }
        endActivity()
    }
    public func begin() {
        isOpen = true; isSuspended = false; hasSelection = false
        resetActivation()
        beginActivity()
    }
    public func selected() { hasSelection = true }
    @discardableResult public func copySelection() -> ShotExportAttempt? {
        guard !finishing else { return nil }
        return export(transient: true) { [weak self] attempt in
            if attempt.clipboardChanged { self?.close(false, reason: .regularApplication) }
        }
    }
    private func export(transient: Bool, completion: @escaping (ShotExportAttempt) -> Void = { _ in }) -> ShotExportAttempt? {
        guard isOpen, hasSelection else { return nil }
        let expectedCount = exportPending ? exportExpectedCount : changeCount()
        if let prepareWork {
            do {
                let work = try prepareWork()
                let revision = self.revision()
                if exportPending, let revision, revision == exportRevision {
                    exportTransient = transient; exportCompletion = completion
                    return nil
                }
                let id = UUID(); exportID = id
                exportPending = true; exportRevision = revision
                exportExpectedCount = expectedCount
                exportTransient = transient; exportCompletion = completion
                enqueue { [self] in
                    let result = Result { try autoreleasepool(invoking: work) }
                    DispatchQueue.main.async {
                        guard self.isOpen, self.exportID == id else { return }
                        let completion = self.exportCompletion, transient = self.exportTransient
                        self.exportPending = false; self.exportCompletion = nil
                        completion?(self.publish(result, transient: transient, expectedCount: expectedCount))
                    }
                }
            } catch {
                exportID = UUID(); exportPending = false; exportCompletion = nil
                completion(publish(.failure(error), transient: transient, expectedCount: expectedCount))
            }
            return nil
        }
        let attempt = publish(Result(catching: prepare), transient: transient, expectedCount: expectedCount)
        completion(attempt)
        return attempt
    }
    private func publish(_ result: Result<Data, Error>, transient: Bool, expectedCount: Int) -> ShotExportAttempt {
        guard changeCount() == expectedCount else { return ShotExportAttempt(data: try? result.get(), copied: false, clipboardChanged: true) }
        let attempt: ShotExportAttempt
        switch result {
        case .success(let data):
            let written = copy(data, transient)
            let count = changeCount()
            let copied = written && contains(data) && changeCount() == count
            if copied { brathEvents.send(.snapped) }
            if copied && !transient { _ = captureHistory(data, count, exportOperation) }
            attempt = ShotExportAttempt(data: data, copied: copied)
        case .failure: attempt = ShotExportAttempt(data: nil, copied: false)
        }
        if !attempt.copied { onFailure?(ShotExportAttempt.copyError) }
        return attempt
    }
    public func resume() -> Bool {
        guard isOpen, isSuspended else { return false }
        isSuspended = false; resetActivation(); return true
    }
    public func discard() {
        if isFinishingExport {
            discardAfterExport = true; restoreAfterExport = false
            isSuspended = true; onHide?()
            return
        }
        resetSession()
        endActivity()
    }
    private func resetSession() {
        exportID = UUID()
        exportPending = false; exportCompletion = nil
        discardAfterExport = false
        if let exportOperation { shutdown.end(operation: exportOperation) }
        exportOperation = nil
        if finishing { onFinishing?(false) }
        finishing = false
        isOpen = false; isSuspended = false; hasSelection = false
        captureID = nil; resetActivation()
    }
    public func activate() {
        guard isOpen, !isSuspended else { return }
        stabilityID = nil; stableSince = nil
        let id = UUID(); activationAttemptID = id
        onReactivate?(id)
    }
    public func deactivate(for application: ShotActivationKind = .background) {
        guard isOpen, !isSuspended else { return }
        if application == .regular { suspend(reason: .regularApplication); return }
        guard activationAttempts < 3 else { suspend(reason: .activationFailed); return }
        activationAttempts += 1
        activate()
    }
    public func checkActivation(_ id: UUID, isActive: Bool, at time: TimeInterval, application: ShotActivationKind = .background) {
        guard isOpen, !isSuspended, activationAttemptID == id else { return }
        activationAttemptID = nil
        if isActive {
            let stability = UUID(); stabilityID = stability; stableSince = time
            onReactivated?(); onCheckStability?(stability, 2)
        } else {
            deactivate(for: application)
        }
    }
    public func checkStableActivation(_ id: UUID, isActive: Bool, at time: TimeInterval, application: ShotActivationKind = .background) {
        guard isOpen, !isSuspended, stabilityID == id, let stableSince else { return }
        guard isActive else { deactivate(for: application); return }
        let remaining = 2 - (time - stableSince)
        if remaining > 0 { onCheckStability?(id, remaining); return }
        activationAttempts = 0; stabilityID = nil; self.stableSince = nil
    }
    public func suspend(reason: ShotFinishReason) {
        cancelCapture(reason: reason)
        guard isOpen, !isSuspended else { return }
        resetActivation()
        isSuspended = true; onHide?()
        if finishing { restoreAfterExport = false; return }
        _ = finish(reason: reason, restoreApplication: false)
    }
    public func finish(reason: ShotFinishReason = .done, restoreApplication: Bool = true, completion: @escaping (ShotExportAttempt) -> Void = { _ in }) -> ShotExportAttempt? {
        guard isOpen, !finishing else { return nil }
        onFinish?(reason)
        guard hasSelection else { close(restoreApplication, reason: reason); return nil }
        guard let operation = shutdown.reserve() else { close(false, reason: reason); return nil }
        exportOperation = operation
        finishing = true
        onFinishing?(true)
        restoreAfterExport = restoreApplication
        return export(transient: false) { [weak self, shutdown] attempt in
            defer { shutdown.end(operation: operation) }
            guard let self else { return }
            self.finishing = false
            self.onFinishing?(false)
            if attempt.copied || attempt.clipboardChanged || self.discardAfterExport { self.close(attempt.clipboardChanged ? false : self.restoreAfterExport, reason: reason) }
            self.exportOperation = nil
            completion(attempt)
        }
    }
    private func close(_ restoreApplication: Bool, reason: ShotFinishReason) {
        resetSession(); onClose?(restoreApplication); endActivity()
        if reason == .settings { notifications.post(name: Notification.Name("local.pult.openSettings"), object: nil) }
    }
    private func beginActivity() {
        guard !activityBegan else { return }
        activityBegan = true
        notifications.post(name: Notification.Name("local.pult.screenshotWillBegin"), object: nil)
    }
    private func endActivity() {
        guard activityBegan else { return }
        activityBegan = false
        notifications.post(name: Notification.Name("local.pult.screenshotDidEnd"), object: nil)
    }
    private func resetActivation() {
        activationAttemptID = nil; stabilityID = nil; stableSince = nil; activationAttempts = 0
    }
}
