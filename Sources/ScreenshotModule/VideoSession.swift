import AppKit
import AVFoundation
import CoreMedia
import HomyakCore
import BrathProtocol

public enum VideoIndicator: Equatable, Sendable {
    case idle, recording(elapsed: TimeInterval, microphone: Bool), saving
}

package protocol VideoSessionRecording: AnyObject {
    var onLevel: ((Float) -> Void)? { get set }
    var onFailure: ((Error) -> Void)? { get set }
    var onAudioDisabled: (() -> Void)? { get set }
    var audioDisabledReason: String? { get }
    func start(_ request: VideoCaptureRequest, temporaryURL: URL) async throws
    func setMicrophone(_ live: Bool) async throws
    func limitCapture(at time: CMTime)
    func stop(at time: CMTime) async throws -> TimeInterval
}

extension VideoRecorder: VideoSessionRecording {}

package extension VideoSessionRecording {
    var audioDisabledReason: String? { nil }
}

@MainActor package protocol VideoSessionSelecting: AnyObject {
    func begin(completion: @escaping (VideoSelectionResult?) -> Void)
    func cancel()
}

extension VideoSelectionController: VideoSessionSelecting {}

@MainActor package protocol VideoSessionFiles: AnyObject {
    func releaseDirectory()
    func directory() throws -> URL
    func prepare(_ directory: URL) throws
    func freeBytes(at directory: URL) -> Int64?
    func exists(_ path: String) -> Bool
    func move(_ source: URL, to destination: URL) throws
    func remove(_ url: URL)
    func size(_ url: URL) throws -> Int64
}

@MainActor package protocol VideoSessionClipboard: AnyObject {
    var changeCount: Int { get }
    func clearContents()
    func writeObjects(_ objects: [NSURL]) -> Bool
}

@MainActor package protocol VideoSessionHistory: AnyObject {
    func reserve() -> UUID?
    func captureFile(changeCount: Int, url: URL, operation: UUID?)
    func end(operation: UUID)
}

@MainActor package protocol VideoSessionCancellation: AnyObject { func cancel() }

@MainActor package protocol VideoSessionClock: AnyObject {
    var date: Date { get }
    var now: TimeInterval { get }
    var hostTime: CMTime { get }
    func every(_ interval: TimeInterval, _ body: @escaping () -> Void) -> VideoSessionCancellation
}

package enum VideoSessionEvent: Equatable { case sleep, screenLocked, screensChanged }

@MainActor package protocol VideoSessionEvents: AnyObject {
    func observe(_ action: @escaping (VideoSessionEvent) -> Void) -> VideoSessionCancellation
}

@MainActor package protocol VideoSessionMicrophone: AnyObject {
    var status: AVAuthorizationStatus { get }
    func request(_ completion: @escaping (Bool) -> Void)
}

package protocol VideoSessionSpaceHold: AnyObject {
    var isAvailable: Bool { get }
    func arm(onMicrophone: @escaping (Bool) -> Void)
    func disarm()
}

extension SpaceHoldCenter: VideoSessionSpaceHold {}

@MainActor package protocol VideoSessionAura: AnyObject {
    func show(microphoneFrame: CGRect)
    func update(live: Bool, level: Float)
    func close()
}

extension VoiceAuraWindow: VideoSessionAura {}

package struct VideoSessionToast {
    package var text: String
    package var reason: String?
    package var actionTitle: String?
    package var action: (() -> Void)?
    package init(text: String, reason: String? = nil, actionTitle: String? = nil, action: (() -> Void)? = nil) {
        self.text = text; self.reason = reason; self.actionTitle = actionTitle; self.action = action
    }
}

@MainActor package protocol VideoSessionChrome: AnyObject {
    var microphoneFrame: CGRect? { get }
    func showControls(_ selection: VideoSelectionResult, state: VideoControlsState, onMicrophone: @escaping () -> Void, onStop: @escaping () -> Void)
    func updateControls(_ state: VideoControlsState)
    func closeControls()
    func showFrame(_ rect: CGRect)
    func closeFrame()
    func showToast(_ toast: VideoSessionToast)
    func reveal(_ url: URL)
    func openMicrophoneSettings()
}

@MainActor package final class VideoSession {
    private enum State { case idle, selecting, starting, recording, saving }
    private var state: State = .idle
    private let makeRecorder: () -> VideoSessionRecording
    private let selection: VideoSessionSelecting
    private let files: VideoSessionFiles
    private let clipboard: VideoSessionClipboard
    private let history: VideoSessionHistory
    private let clock: VideoSessionClock
    private let events: VideoSessionEvents
    private let displays: () -> [UInt32]
    private let microphoneAccess: VideoSessionMicrophone
    private let spaceHold: VideoSessionSpaceHold
    private let makeAura: () -> VideoSessionAura?
    private let chrome: VideoSessionChrome
    private let screenPermission: () -> Bool
    private let snapped: () -> Void
    private let beginCapture: () -> Void
    private let endCapture: () -> Void
    private let escapeHotkey: VideoSessionHotkey?
    private var audioFailure: String?
    private var buttonMicrophone = false
    private var captureActive = false
    private var recorder: VideoSessionRecording?
    private var aura: VideoSessionAura?
    private var auraAttempted = false
    private var chosen: VideoSelectionResult?
    private var directory: URL?
    private var temporaryURL: URL?
    private var date = Date(timeIntervalSince1970: 0)
    private var startedAt: TimeInterval = 0
    private var generation = UUID()
    private var microphoneRevision = 0
    private var microphoneLive = false
    private var microphoneDenied = false
    private var timer: VideoSessionCancellation?
    private var diskTimer: VideoSessionCancellation?
    private var observation: VideoSessionCancellation?
    private var work: Task<Void, Never>?
    private var startTask: Task<Bool, Never>?
    private var microphoneTask: Task<Void, Never>?
    private var completions: [() -> Void] = []
    package var onChange: (() -> Void)?
    package private(set) var indicator: VideoIndicator = .idle
    package var isActive: Bool { state != .idle }
    package var isRecording: Bool { state == .recording }

    package init(makeRecorder: @escaping () -> VideoSessionRecording, selection: VideoSessionSelecting,
         files: VideoSessionFiles, clipboard: VideoSessionClipboard, history: VideoSessionHistory,
         clock: VideoSessionClock, events: VideoSessionEvents, displays: @escaping () -> [UInt32],
         microphoneAccess: VideoSessionMicrophone, spaceHold: VideoSessionSpaceHold,
         makeAura: @escaping () -> VideoSessionAura?, chrome: VideoSessionChrome,
         screenPermission: @escaping () -> Bool, snapped: @escaping () -> Void,
         beginCapture: @escaping () -> Void, endCapture: @escaping () -> Void, hotkeys: HotkeyCenter? = nil, notifications: NotificationCenter = .default) {
        self.escapeHotkey = hotkeys.map { VideoSessionHotkey(id: "video.escape", combo: KeyCombo(keyCode: 53, carbonModifiers: 0), hotkeys: $0, notifications: notifications) }
        self.makeRecorder = makeRecorder; self.selection = selection; self.files = files
        self.clipboard = clipboard; self.history = history; self.clock = clock; self.events = events
        self.displays = displays; self.microphoneAccess = microphoneAccess; self.spaceHold = spaceHold
        self.beginCapture = beginCapture; self.endCapture = endCapture
        self.makeAura = makeAura; self.chrome = chrome; self.screenPermission = screenPermission; self.snapped = snapped
    }

    package func toggle() {
        switch state {
        case .idle:
            do {
                let directory = try files.directory()
                self.directory = directory
                guard VideoFiles.hasRoom(freeBytes: files.freeBytes(at: directory)) else {
                    chrome.showToast(VideoSessionToast(text: VideoText.diskFull)); reset(); return
                }
                guard screenPermission() else { reset(); return }
                self.directory = directory
                generation = UUID()
                let id = generation
                state = .selecting
                escapeHotkey?.activate { [weak self] in
                    self?.stop(reason: .user)
                }
                onChange?()
                selection.begin { [weak self] result in
                    guard let self, self.generation == id, self.state == .selecting else { return }
                    guard let result else { self.reset(); return }
                    self.begin(result)
                }
            } catch {
                let reason: String?
                switch error as? VideoDirectoryError {
                case .home: reason = "Не удалось найти домашнюю папку"
                case .downloads: reason = "Нет доступа к папке «Загрузки»"
                default: reason = nil
                }
                chrome.showToast(VideoSessionToast(text: VideoText.saveFailed, reason: reason)); reset()
            }
        case .selecting:
            generation = UUID()
            selection.cancel()
            reset()
        case .starting, .recording: stop(reason: .user)
        case .saving: break
        }
    }

    package func requestMicrophone(_ completion: @escaping (Bool) -> Void) {
        let id = generation
        let denied: () -> Void = { [weak self] in
            guard let self, self.generation == id else { completion(false); return }
            if self.state == .idle || self.state == .selecting {
                self.chrome.showToast(VideoSessionToast(text: VideoText.microphoneDenied, actionTitle: VideoText.openSettings, action: { [weak chrome = self.chrome] in chrome?.openMicrophoneSettings() }))
            }
            completion(false)
        }
        switch microphoneAccess.status {
        case .authorized: completion(true)
        case .notDetermined:
            microphoneAccess.request { allowed in if allowed { completion(true) } else { denied() } }
        default: denied()
        }
    }

    private func begin(_ result: VideoSelectionResult) {
        guard let directory else { reset(); return }
        do {
            try files.prepare(directory)
            guard displays().contains(result.displayID) else { throw ShotError.display }
            guard VideoFiles.hasRoom(freeBytes: files.freeBytes(at: directory)) else {
                chrome.showToast(VideoSessionToast(text: VideoText.diskFull)); reset(); return
            }
            date = clock.date
            let destination = VideoFiles.destination(directory: directory, date: date, exists: { path in
                self.files.exists(path) || self.files.exists(VideoFiles.temporaryURL(for: URL(fileURLWithPath: path)).path)
            })
            let temporaryURL = VideoFiles.temporaryURL(for: destination)
            self.temporaryURL = temporaryURL
            chosen = result
            let recorder = makeRecorder()
            self.recorder = recorder
            state = .starting
            microphoneDenied = false
            audioFailure = nil
            buttonMicrophone = result.microphone
            chrome.showFrame(result.rect)
            chrome.showControls(result, state: .starting, onMicrophone: { [weak self] in self?.toggleMicrophone() }, onStop: { [weak self] in self?.stop(reason: .user) })
            microphoneLive = false
            let id = generation
            recorder.onFailure = { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.generation == id else { return }
                    self.stop(reason: .captureFailed)
                }
            }
            recorder.onAudioDisabled = { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.generation == id else { return }
                    self.audioDisabled()
                }
            }
            recorder.onLevel = { [weak self] level in
                MainActor.assumeIsolated {
                    guard let self, self.generation == id, self.state == .recording, self.microphoneLive else { return }
                    self.aura?.update(live: true, level: level)
                }
            }
            observation = events.observe { [weak self] event in
                guard let self, self.generation == id else { return }
                switch event {
                case .sleep: self.stop(reason: .sleep)
                case .screenLocked: self.stop(reason: .screenLocked)
                case .screensChanged:
                    if !self.displays().contains(result.displayID) { self.stop(reason: .displayRemoved) }
                }
            }
            let output = VideoGeometry.outputSize(points: result.rect.size)
            let request = VideoCaptureRequest(displayID: result.displayID,
                sourceRect: VideoGeometry.sourceRect(selection: result.rect, displayFrame: result.screenFrame),
                width: output.width, height: output.height, excludedBundleIDs: ["local.pult", "local.pult.brath"])
            captureActive = true
            beginCapture()
            let start = Task.detached { () -> Bool in
                do { try await recorder.start(request, temporaryURL: temporaryURL); return true }
                catch { return false }
            }
            startTask = start
            work = Task {
                let started = await start.value
                guard self.generation == id, self.state == .starting else { return }
                guard started else {
                    self.files.remove(temporaryURL)
                    self.chrome.showToast(VideoSessionToast(text: VideoText.saveFailed))
                    self.reset(); return
                }
                self.state = .recording
                self.startedAt = self.clock.now
                self.publishRecording()
                self.timer = self.clock.every(1) { [weak self = self] in self?.publishRecording() }
                self.diskTimer = self.clock.every(5) { [weak self = self] in
                    guard let self, self.state == .recording else { return }
                    if !VideoFiles.hasRoom(freeBytes: self.files.freeBytes(at: directory)) { self.stop(reason: .diskFull) }
                }
                if result.microphone { self.setMicrophone(true) }
                self.armSpaceHold()
            }
        } catch { chrome.showToast(VideoSessionToast(text: VideoText.saveFailed)); reset() }
    }

    package func toggleMicrophone() {
        guard state == .recording, !microphoneDenied else { return }
        buttonMicrophone.toggle()
        if buttonMicrophone { spaceHold.disarm() } else { armSpaceHold() }
        setMicrophone(buttonMicrophone)
    }

    private func armSpaceHold() {
        guard state == .recording, !buttonMicrophone, !microphoneDenied, spaceHold.isAvailable else { return }
        let id = generation
        spaceHold.arm { [weak self] live in
            MainActor.assumeIsolated {
                guard let self, self.generation == id, !self.buttonMicrophone else { return }
                self.setMicrophone(live)
            }
        }
    }

    private func audioDisabled() {
        guard state == .starting || state == .recording, !microphoneDenied else { return }
        microphoneDenied = true
        microphoneRevision += 1
        microphoneLive = false
        spaceHold.disarm()
        aura?.update(live: false, level: 0)
        audioFailure = recorder?.audioDisabledReason ?? "микрофон недоступен"
        publishRecording()
    }

    private func setMicrophone(_ live: Bool) {
        guard state == .recording, !microphoneDenied, let recorder else { return }
        microphoneRevision += 1
        let revision = microphoneRevision, id = generation
        let previous = microphoneTask
        if !live {
            microphoneLive = false
            aura?.update(live: false, level: 0)
            publishRecording()
        }
        let current = Task {
            guard self.state == .recording, self.generation == id, self.microphoneRevision == revision else { return }
            if live {
                let allowed = await withCheckedContinuation { continuation in self.requestMicrophone { continuation.resume(returning: $0) } }
                guard self.state == .recording, self.generation == id else { return }
                if !allowed {
                    self.microphoneDenied = true
                    self.audioFailure = "нет доступа к микрофону"
                    self.spaceHold.disarm()
                    self.microphoneLive = false
                    self.aura?.update(live: false, level: 0)
                    self.publishRecording(); return
                }
                guard self.microphoneRevision == revision else { return }
            }
            do {
                try await recorder.setMicrophone(live)
                guard self.state == .recording, self.generation == id, self.microphoneRevision == revision else { return }
                self.microphoneLive = live
                if live, !self.auraAttempted {
                    self.auraAttempted = true
                    self.aura = self.makeAura()
                    if let frame = self.chrome.microphoneFrame { self.aura?.show(microphoneFrame: frame) }
                }
                self.aura?.update(live: live, level: 0)
                self.publishRecording()
            } catch VideoRecorderError.audioDisabled {
                guard self.generation == id else { return }
                self.audioDisabled()
            } catch {
                guard self.state == .recording, self.generation == id else { return }
                self.audioDisabled()
            }
        }
        microphoneTask = Task { await current.value; await previous?.value }
    }

    private func publishRecording() {
        guard state == .recording else { return }
        indicator = .recording(elapsed: max(0, clock.now - startedAt), microphone: microphoneLive)
        chrome.updateControls(.recording(elapsed: max(0, clock.now - startedAt), microphone: microphoneLive, audioFailure: audioFailure))
        onChange?()
    }

    package func stop(reason: VideoStopReason) {
        if state == .selecting { toggle(); return }
        guard state == .starting || state == .recording, let recorder, let temporaryURL, let directory else { return }
        let stoppedAt = clock.hostTime
        recorder.limitCapture(at: stoppedAt)
        state = .saving
        microphoneRevision += 1
        spaceHold.disarm()
        microphoneLive = false
        aura?.update(live: false, level: 0)
        aura?.close()
        chrome.updateControls(.saving)
        cancelObservers()
        recorder.onLevel = nil
        recorder.onFailure = nil
        recorder.onAudioDisabled = nil
        indicator = .saving
        onChange?()
        let operation = history.reserve()
        let start = startTask
        let completionModes: [RunLoop.Mode] = [.common, ShutdownRunLoop.modalMode]
        work = Task.detached {
            let result: Result<TimeInterval, Error>
            do {
                guard await start?.value == true else { throw VideoRecorderError.writerFailed }
                result = .success(try await recorder.stop(at: stoppedAt))
            } catch { result = .failure(error) }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                RunLoop.main.perform(inModes: completionModes) {
                    MainActor.assumeIsolated {
                        self.completeStop(result, temporaryURL: temporaryURL, directory: directory, operation: operation, reason: reason)
                        continuation.resume()
                    }
                }
                CFRunLoopWakeUp(CFRunLoopGetMain())
            }
        }
    }

    private func completeStop(_ result: Result<TimeInterval, Error>, temporaryURL: URL, directory: URL, operation: UUID?, reason: VideoStopReason) {
        defer {
            if let operation { history.end(operation: operation) }
            reset()
        }
        do {
            let duration = try result.get()
            var rejected: Set<String> = []
            var destination = VideoFiles.destination(directory: directory, date: date, exists: files.exists)
            while true {
                do { try files.move(temporaryURL, to: destination); break }
                catch CocoaError.fileWriteFileExists {
                    rejected.insert(destination.path)
                    guard rejected.count < 100 else { throw VideoRecorderError.writerFailed }
                    destination = VideoFiles.destination(directory: directory, date: date, exists: { self.files.exists($0) || rejected.contains($0) })
                }
            }
            let bytes = try files.size(destination)
            clipboard.clearContents()
            guard clipboard.writeObjects([destination as NSURL]) else { throw VideoRecorderError.writerFailed }
            history.captureFile(changeCount: clipboard.changeCount, url: destination, operation: operation)
            snapped()
            chrome.showToast(VideoSessionToast(text: VideoText.saved(duration: duration, bytes: bytes), reason: VideoText.reason(reason), actionTitle: VideoText.revealInFinder, action: { [weak chrome] in chrome?.reveal(destination) }))
        } catch VideoRecorderError.empty { files.remove(temporaryURL) }
        catch {
            files.remove(temporaryURL)
            chrome.showToast(VideoSessionToast(text: VideoText.saveFailed))
        }
    }

    package func finishForTermination(_ completion: @escaping () -> Void) {
        guard isActive else { completion(); return }
        completions.append(completion)
        stop(reason: .appQuit)
    }

    package func idle() async {
        let pendingWork = work, pendingMicrophone = microphoneTask
        await pendingWork?.value
        let currentMicrophone = microphoneTask
        await pendingMicrophone?.value
        await currentMicrophone?.value
        await work?.value
    }

    private func cancelObservers() {
        timer?.cancel(); timer = nil
        diskTimer?.cancel(); diskTimer = nil
        observation?.cancel(); observation = nil
    }

    private func reset() {
        cancelObservers()
        escapeHotkey?.deactivate()
        chrome.closeFrame()
        chrome.closeControls()
        if directory != nil { files.releaseDirectory() }
        state = .idle
        generation = UUID()
        recorder?.onLevel = nil; recorder?.onFailure = nil; recorder?.onAudioDisabled = nil
        recorder = nil; startTask = nil; microphoneTask = nil; work = nil
        chosen = nil; temporaryURL = nil; directory = nil
        aura?.close(); aura = nil; auraAttempted = false
        indicator = .idle
        if captureActive {
            captureActive = false
            endCapture()
        }
        onChange?()
        let callbacks = completions
        completions.removeAll()
        callbacks.forEach { $0() }
    }
}

@MainActor package final class VideoSystemSelection: VideoSessionSelecting {
    private let make: () -> VideoSessionSelecting
    private var controller: VideoSessionSelecting?
    package init(make: @escaping () -> VideoSessionSelecting) { self.make = make }
    package func begin(completion: @escaping (VideoSelectionResult?) -> Void) {
        let controller = make()
        self.controller = controller
        controller.begin { [weak self] result in self?.controller = nil; completion(result) }
    }
    package func cancel() { controller?.cancel(); controller = nil }
}

@MainActor package final class VideoSystemFiles: VideoSessionFiles {
    private let settings: HomyakSettings
    private let access: VideoDirectoryAccess
    private let prepareDirectory: (URL) throws -> Void
    package init(settings: HomyakSettings, dependencies: VideoDirectoryDependencies = .system,
                 prepare: @escaping (URL) throws -> Void = { url in
                     try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                     guard FileManager.default.isWritableFile(atPath: url.path) else { throw CocoaError(.fileWriteNoPermission) }
                 }) {
        self.settings = settings; self.access = VideoDirectoryAccess(settings: settings, dependencies: dependencies)
        self.prepareDirectory = prepare
    }
    package func directory() throws -> URL {
        let selected = try access.directory()
        do { try prepare(selected); return selected }
        catch {
            access.release()
            let downloads = try access.downloads()
            guard selected != downloads else { throw VideoDirectoryError.downloads }
            settings.resetVideoDirectory()
            do { try prepare(downloads); return downloads }
            catch { throw VideoDirectoryError.downloads }
        }
    }
    package func releaseDirectory() { access.release() }
    package func prepare(_ directory: URL) throws { try prepareDirectory(directory) }
    package func freeBytes(at directory: URL) -> Int64? { VideoFiles.freeBytes(at: directory) }
    package func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }
    package func move(_ source: URL, to destination: URL) throws { try FileManager.default.moveItem(at: source, to: destination) }
    package func remove(_ url: URL) { try? FileManager.default.removeItem(at: url) }
    package func size(_ url: URL) throws -> Int64 { (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0 }
}

@MainActor final class VideoSystemClipboard: VideoSessionClipboard {
    var changeCount: Int { NSPasteboard.general.changeCount }
    func clearContents() { NSPasteboard.general.clearContents() }
    func writeObjects(_ objects: [NSURL]) -> Bool { NSPasteboard.general.writeObjects(objects) }
}

@MainActor final class VideoSystemHistory: VideoSessionHistory {
    func reserve() -> UUID? { HistoryShutdown.shared.reserve() }
    func captureFile(changeCount: Int, url: URL, operation: UUID?) {
        _ = ClipboardHistoryHook.shared.captureFile(sourceBundleID: nil, changeCount: changeCount, url: url, operation: operation)
    }
    func end(operation: UUID) { HistoryShutdown.shared.end(operation: operation) }
}

@MainActor final class VideoCancellation: VideoSessionCancellation {
    private var action: (() -> Void)?
    init(_ action: @escaping () -> Void) { self.action = action }
    func cancel() { action?(); action = nil }
}

@MainActor final class VideoSystemClock: VideoSessionClock {
    var date: Date { Date() }
    var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    var hostTime: CMTime { CMClockGetTime(CMClockGetHostTimeClock()) }
    func every(_ interval: TimeInterval, _ body: @escaping () -> Void) -> VideoSessionCancellation {
        let timer = Timer(timeInterval: interval, repeats: true) { _ in MainActor.assumeIsolated { body() } }
        RunLoop.main.add(timer, forMode: .common)
        return VideoCancellation { timer.invalidate() }
    }
}

@MainActor package final class VideoSystemEvents: VideoSessionEvents {
    private let workspace: NotificationCenter
    private let application: NotificationCenter
    private let distributed: NotificationCenter
    package init(workspace: NotificationCenter = NSWorkspace.shared.notificationCenter, application: NotificationCenter = .default,
         distributed: NotificationCenter = DistributedNotificationCenter.default()) {
        self.workspace = workspace; self.application = application; self.distributed = distributed
    }
    package func observe(_ action: @escaping (VideoSessionEvent) -> Void) -> VideoSessionCancellation {
        let names: [(NotificationCenter, Notification.Name, VideoSessionEvent)] = [
            (workspace, NSWorkspace.willSleepNotification, .sleep),
            (workspace, NSWorkspace.screensDidSleepNotification, .sleep),
            (workspace, NSWorkspace.sessionDidResignActiveNotification, .screenLocked),
            (distributed, Notification.Name("com.apple.screenIsLocked"), .screenLocked),
            (application, NSApplication.didChangeScreenParametersNotification, .screensChanged)
        ]
        let observations = names.map { center, name, event in
            (center, center.addObserver(forName: name, object: nil, queue: .main) { _ in MainActor.assumeIsolated { action(event) } })
        }
        return VideoCancellation { observations.forEach { $0.0.removeObserver($0.1) } }
    }
}

@MainActor final class VideoSystemMicrophone: VideoSessionMicrophone {
    var status: AVAuthorizationStatus { AVCaptureDevice.authorizationStatus(for: .audio) }
    func request(_ completion: @escaping (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .audio) { allowed in DispatchQueue.main.async { completion(allowed) } }
    }
}
