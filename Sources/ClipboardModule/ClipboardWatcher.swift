@preconcurrency import AppKit
import HomyakCore
import BrathProtocol
import os

public struct ClipboardReadCandidate {
    public let types: [[String]]
    public let boardTypes: Set<String>
    public let read: (Int, String) -> Data?
    public init(types: [[String]], boardTypes: Set<String>, read: @escaping (Int, String) -> Data?) {
        self.types = types; self.boardTypes = boardTypes; self.read = read
    }
}

public protocol ClipboardWatchPasteboard: AnyObject {
    var count: Int { get }
    func candidate() -> ClipboardReadCandidate
}

private final class SystemClipboardWatchPasteboard: ClipboardWatchPasteboard {
    private let board = NSPasteboard.general
    var count: Int { board.changeCount }
    func candidate() -> ClipboardReadCandidate {
        let items = board.pasteboardItems ?? []
        return ClipboardReadCandidate(types: items.map { $0.types.map(\.rawValue) }, boardTypes: Set((board.types ?? []).map(\.rawValue))) { index, type in
            items[index].data(forType: NSPasteboard.PasteboardType(type))
        }
    }
}

@MainActor public final class ClipboardWatcher {
    private let settings: HomyakSettings
    private let brathEvents: BrathEventSender
    private let model: HistoryModel
    private var timer: Timer?
    private var readState: PasteboardReadState
    private var lastPrune = -Double.infinity
    private let board: ClipboardWatchPasteboard
    private let quiet: QuietPasteboard
    private let now: () -> TimeInterval
    private let source: () -> String?
    private let wallNow: () -> Double
    private let enqueue: (@escaping () -> Void) -> Void
    private let deliver: (@escaping () -> Void) -> Void
    private var pending = false
    private var pollID = 0
    private let workActive = OSAllocatedUnfairLock(initialState: true)
    private let historyHook: ClipboardHistoryHook
    private let shutdown: HistoryShutdown
    private var historyRegistration: UUID?
    private var screenshotRegistration: UUID?
    private var fileRegistration: UUID?
    private var activationObserver: NSObjectProtocol?
    private var currentSource: String?
    private var previousSource: String?
    private var switchedAt: Double?
    public private(set) var stopped = false
    public var onFailure: (() -> Void)?

    public init(settings: HomyakSettings, model: HistoryModel, board: ClipboardWatchPasteboard? = nil, quiet: QuietPasteboard = .shared, historyHook: ClipboardHistoryHook = .shared, shutdown: HistoryShutdown? = nil, now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }, wallNow: @escaping () -> Double = { Date().timeIntervalSince1970 }, source: @escaping () -> String? = { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }, enqueue: ((@escaping () -> Void) -> Void)? = nil, deliver: @escaping (@escaping () -> Void) -> Void = { body in DispatchQueue.main.async { body() } }, brathEvents: BrathEventSender = .shared) {
        self.settings = settings; self.model = model
        self.brathEvents = brathEvents
        let board = board ?? SystemClipboardWatchPasteboard()
        self.board = board; self.quiet = quiet; self.now = now; self.source = source
        self.enqueue = enqueue ?? { body in model.workQueue.async { body() } }
        self.deliver = deliver
        self.wallNow = wallNow
        currentSource = source()
        readState = PasteboardReadState(count: board.count)
        self.historyHook = historyHook
        self.shutdown = shutdown ?? .shared
        historyRegistration = historyHook.registerCapture { [weak self] done in
            MainActor.assumeIsolated {
                guard let self else { done(); return }
                _ = self.poll(forced: true, completion: done)
            }
        }
        screenshotRegistration = historyHook.registerOwnedScreenshot { [weak self] source, count, png, owned, operation in
            MainActor.assumeIsolated {
                guard let self, !self.stopped else { return false }
                if let source, self.settings.excludedBundleIDs.contains(source) {
                    self.quiet.record(count)
                }
                return self.poll(forced: true, captureSource: source, captureCount: count, screenshotPNG: png, ownedScreenshot: owned, operation: operation)
            }
        }
        fileRegistration = historyHook.registerOwnedFile { [weak self] source, count, url, operation in
            MainActor.assumeIsolated {
                guard let self, !self.stopped, url.isFileURL else { return false }
                if let source, self.settings.excludedBundleIDs.contains(source) {
                    self.quiet.record(count)
                }
                return self.poll(forced: true, captureSource: source, captureCount: count, ownedFileURL: url, operation: operation)
            }
        }
    }

    public func start() {
        guard timer == nil, !stopped else { return }
        readState = PasteboardReadState(count: board.count)
        currentSource = source()
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] notification in
            let source = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            MainActor.assumeIsolated {
                guard let self else { return }
                self.previousSource = self.currentSource
                self.currentSource = source
                self.switchedAt = self.now()
            }
        }
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    public func stop() {
        stopped = true
        workActive.withLock { $0 = false }
        if let historyRegistration { historyHook.unregister(historyRegistration) }
        if let screenshotRegistration { historyHook.unregister(screenshotRegistration) }
        if let fileRegistration { historyHook.unregister(fileRegistration) }
        historyRegistration = nil
        timer?.invalidate()
        timer = nil
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
        activationObserver = nil
    }

    deinit {
        if let historyRegistration { historyHook.unregister(historyRegistration) }
        if let screenshotRegistration { historyHook.unregister(screenshotRegistration) }
        if let fileRegistration { historyHook.unregister(fileRegistration) }
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
    }

    public func poll() { poll(forced: false) }

    @discardableResult private func poll(forced: Bool, captureSource: String? = nil, captureCount: Int? = nil, screenshotPNG: Data? = nil, ownedScreenshot: Bool = false, ownedFileURL: URL? = nil, operation: UUID? = nil, completion: @escaping () -> Void = {}) -> Bool {
        guard (!pending || forced), !stopped, shutdown.accepts(continuing: operation) else { completion(); return false }
        let count = board.count
        guard captureCount == nil || captureCount == count else { completion(); return false }
        let isCapture = screenshotPNG != nil || ownedFileURL != nil
        let ownedCapture = ownedScreenshot || ownedFileURL != nil
        let changed = readState.observe(count, quiet: quiet) || isCapture
        let due = now() - lastPrune >= 1
        guard changed || due else { completion(); return false }
        let source = isCapture ? captureSource : source()
        let candidate: ClipboardReadCandidate?
        if changed && !settings.recordingPaused && !quiet.shouldSkip(count) {
            if ownedScreenshot, let screenshotPNG {
                candidate = ClipboardReadCandidate(types: [["public.png"]], boardTypes: ["public.png"]) { _, _ in screenshotPNG }
            } else if let ownedFileURL {
                let data = Data(ownedFileURL.absoluteString.utf8)
                candidate = ClipboardReadCandidate(types: [["public.file-url"]], boardTypes: ["public.file-url"]) { _, _ in data }
            } else { candidate = board.candidate() }
        } else { candidate = nil }
        let types = candidate?.types ?? []
        let skip = skipReason(types: Set(types.flatMap { $0 }).union(candidate?.boardTypes ?? []), sourceBundleID: source, excluded: Set(settings.excludedBundleIDs))
        let sourceSkip = isCapture ? nil : copySourceSkipReason(current: source, previous: previousSource, switchedAt: switchedAt, now: now(), excluded: Set(settings.excludedBundleIDs))
        let canRead = !types.isEmpty && skip == nil && sourceSkip == nil
        let deferredAtPoll = changed && candidate == nil && !settings.recordingPaused
        let maxBytes = settings.maxClipMegabytes * 1024 * 1024
        let maxHistoryBytes = settings.maxHistoryMegabytes * 1024 * 1024
        let retention = settings.retentionDays
        let maxItems = settings.maxItems
        let store = model.store
        let timestamp = wallNow()
        guard shutdown.begin(continuing: operation) else { completion(); return false }
        pending = true
        lastPrune = now()
        pollID += 1
        let id = pollID
        let work: () throws -> (Bool, [ClipRecord]?, Bool) = { [board, quiet, workActive] in
            let isActive = { workActive.withLock { $0 } }
            guard isActive() else { return (false, nil, false) }
            var storedID: Int64?
            var deferred = deferredAtPoll || (!ownedCapture && quiet.shouldSkip(count))
            if canRead, ownedCapture || board.count == count {
                deferred = deferred || (!ownedCapture && quiet.shouldSkip(count))
                if !deferred {
                    do {
                        let snapshot = try readSnapshot(types: types, sourceBundleID: source, maxBytes: maxBytes) { index, type in
                            guard isActive() else { return nil }
                            return candidate?.read(index, type)
                        }
                        deferred = !ownedCapture && quiet.shouldSkip(count)
                        let expected = screenshotPNG.map { Snapshot(items: [SnapshotItem(reps: [Representation(type: "public.png", data: $0)])], sourceBundleID: source) }
                        if isActive(), (ownedCapture || board.count == count), !deferred, expected == nil || expected == snapshot, let clip = classify(snapshot) {
                            storedID = try store.upsert(clip, source: source, now: timestamp)
                        }
                    } catch let reason as SkipReason {
                        Logger(subsystem: "local.pult", category: "clipboard").debug("Clipboard skipped reason=\(String(describing: reason), privacy: .public)")
                    }
                }
            }
            deferred = deferred || (!ownedCapture && quiet.shouldSkip(count))
            let wasDeferred = deferred
            guard isActive() else { return (false, nil, false) }
            let removed = try store.prune(now: timestamp, retentionDays: retention, maxItems: maxItems, maxBytes: maxHistoryBytes)
            guard isActive() else { return (false, nil, false) }
            let records = changed || removed ? try store.list() : nil
            return (wasDeferred, records, storedID.map { id in records?.contains(where: { $0.id == id }) == true } ?? false)
        }
        var recorded = false
        let finish: (Result<(Bool, [ClipRecord]?, Bool), Error>) -> Void = { [weak self, weak model] result in
            defer { completion() }
            guard let self, !self.stopped else { return }
            if self.pollID == id { self.pending = false }
            switch result {
            case .success(let (deferred, records, stored)):
                recorded = stored
                if stored && !isCapture { self.brathEvents.send(.copied) }
                if changed { self.readState.complete(count, deferred: deferred) }
                if let records, self.pollID == id { model?.records = records }
            case .failure:
                Logger(subsystem: "local.pult", category: "clipboard").error("Clipboard recording stopped: store failure")
                self.stop()
                self.onFailure?()
            }
        }
        if changed { MainStallWatchdog.shared.record(.copy) }
        enqueue { [deliver, shutdown] in
            let result = Result(catching: work)
            deliver { finish(result); shutdown.end() }
        }
        return recorded
    }
}
