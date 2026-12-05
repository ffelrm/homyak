import AppKit
import AVFoundation
import CoreMedia
import HomyakCore
import HomyakSettingsUI
import BrathProtocol
import ScreenshotModule

@MainActor func videoWorkflowChecks() throws {
    try workflowHotkeyPriorityChecks()
    let modal = WorkflowFixture()
    try workflowAwait { await modal.start() }
    try workflowModalTermination(modal)
    try workflowAwait { await modal.session.idle() }
    try workflowAwait {
        await workflowControlsChecks()
        try await workflowDirectoryLifetimeChecks()
        await workflowHotkeyRecordingChecks()
        try await workflowLaunchHoldChecks()
        await workflowAudioDisabledChecks()
        await workflowStopBoundaryChecks()
        let f = WorkflowFixture()
        await f.start()
        expectEqual(f.recorder.request?.excludedBundleIDs.sorted(), ["local.pult", "local.pult.brath"])
        expectEqual(f.recorder.request?.sourceRect, VideoGeometry.sourceRect(selection: f.result.rect, displayFrame: f.result.screenFrame))
        expectEqual(f.recorder.request?.width, 640)
        check(f.space.isArmed)
        expectEqual(f.indicators.last, .recording(elapsed: 0, microphone: false))
        let destination = try require(f.recorder.temporaryURL).deletingLastPathComponent().appendingPathComponent(VideoFiles.filename(date: f.date))
        let temp = try require(f.recorder.temporaryURL)
        f.clock.advance(2)
        f.recorder.duration = 2
        expectEqual(f.indicators.last, .recording(elapsed: 2, microphone: false))
        f.session.toggle()
        f.session.toggle()
        await f.session.idle()
        expectEqual(f.recorder.stopCalls, 1)
        expectEqual(f.files.moves.map { [$0.0, $0.1] }, [[temp, destination]])
        expectEqual(f.clipboard.objects, [destination as NSURL])
        expectEqual(f.history.files.map { $0.0 }, [f.clipboard.changeCount])
        expectEqual(f.history.files.map { $0.1 }, [destination])
        expectEqual(f.sent, [.snapped])
        expectEqual(f.chrome.toasts.last?.text, "Видео в буфере · 0:02 · 1 МБ")
        expectEqual(Array(f.indicators.suffix(2)), [.saving, .idle])
        check(!f.space.isArmed)
        check(f.history.pending.isEmpty)
        check(f.chrome.selection == nil)
        check(f.events.callback == nil)
        check(f.clock.activeTimers == 0)
        f.chrome.toasts.last?.action?()
        expectEqual(f.chrome.revealed, [destination])

        let button = WorkflowFixture()
        await button.start(microphone: true)
        expectEqual(button.recorder.microphone, [true])
        check(!button.space.isArmed)
        check(button.aura.live)
        await button.finish()

        let held = WorkflowFixture()
        await held.start()
        held.hold()
        await held.session.idle()
        expectEqual(held.recorder.microphone, [true])
        check(held.aura.live)
        expectEqual(held.indicators.last, .recording(elapsed: 0, microphone: true))
        _ = held.space.handle(.keyUp(code: 49), at: 0.3)
        await held.session.idle()
        expectEqual(held.recorder.microphone, [true, false])
        check(!held.aura.live)
        held.hold()
        await held.session.idle()
        await held.finish()
        check(!held.space.isArmed)
        check(!held.aura.live)
        check(held.aura.closed)

        let slowMicrophone = WorkflowFixture()
        await slowMicrophone.start()
        slowMicrophone.recorder.delayMicrophone = true
        slowMicrophone.hold()
        await slowMicrophone.recorder.waitForMicrophone()
        _ = slowMicrophone.space.handle(.keyUp(code: 49), at: 0.3)
        await slowMicrophone.recorder.waitForOff()
        expectEqual(slowMicrophone.recorder.microphone, [true, false])
        slowMicrophone.recorder.microphoneReply?.resume()
        await slowMicrophone.session.idle()
        expectEqual(slowMicrophone.indicators.last, .recording(elapsed: 0, microphone: false))
        check(!slowMicrophone.aura.live)
        await slowMicrophone.finish()

        let pending = WorkflowFixture()
        await pending.start()
        _ = pending.space.handle(.keyDown(code: 49, flags: [], autorepeat: false), at: 0)
        await pending.finish()
        check(pending.space.handle(.keyUp(code: 49), at: 0.1).replayHeldSpaceFirst)
        check(pending.recorder.microphone.isEmpty)

        for (event, reason) in [(VideoSessionEvent.sleep, VideoStopReason.sleep), (.screenLocked, .screenLocked)] {
            let stopped = WorkflowFixture()
            await stopped.start()
            stopped.events.callback?(event)
            await stopped.session.idle()
            expectEqual(stopped.chrome.toasts.last?.reason, VideoText.reason(reason))
        }
        let removed = WorkflowFixture()
        await removed.start()
        removed.displayIDs = [1, 2]
        removed.events.callback?(.screensChanged)
        check(removed.session.isRecording)
        removed.displayIDs = [2]
        removed.events.callback?(.screensChanged)
        await removed.session.idle()
        expectEqual(removed.chrome.toasts.last?.reason, VideoText.reason(.displayRemoved))

        let disk = WorkflowFixture()
        await disk.start()
        disk.files.free = 900_000_000
        disk.clock.advance(5)
        await disk.session.idle()
        expectEqual(disk.chrome.toasts.last?.reason, VideoText.reason(.diskFull))
        let noRoom = WorkflowFixture()
        noRoom.files.free = 900_000_000
        noRoom.session.toggle()
        check(!noRoom.selection.began)
        expectEqual(noRoom.chrome.toasts.last?.text, "На диске меньше 1 ГБ")
        let unknownRoom = WorkflowFixture()
        unknownRoom.files.free = nil
        unknownRoom.hasAura = false
        await unknownRoom.start(microphone: true)
        unknownRoom.clock.advance(10)
        check(unknownRoom.session.isRecording)
        expectEqual(unknownRoom.recorder.microphone, [true])
        await unknownRoom.finish()

        let denied = WorkflowFixture()
        denied.microphone.status = .denied
        var granted: Bool?
        denied.session.requestMicrophone { granted = $0 }
        expectEqual(granted, false)
        expectEqual(denied.chrome.toasts.last?.text, "Нет доступа к микрофону")
        expectEqual(denied.chrome.toasts.last?.actionTitle, "Открыть настройки")
        denied.chrome.toasts.last?.action?()
        expectEqual(denied.chrome.settingsOpened, 1)
        await denied.start()
        denied.hold()
        await denied.session.idle()
        check(!denied.space.isArmed)
        check(denied.recorder.microphone.isEmpty)
        await denied.finish()

        for allowed in [true, false] {
            let permission = WorkflowFixture()
            permission.microphone.status = .notDetermined
            permission.microphone.answer = allowed
            await permission.start(microphone: true)
            expectEqual(permission.microphone.requests, 1)
            expectEqual(permission.recorder.microphone, allowed ? [true] : [])
            expectEqual(permission.indicators.last, .recording(elapsed: 0, microphone: allowed))
            check(!permission.space.isArmed)
            await permission.finish()
        }
        let late = WorkflowFixture()
        late.microphone.status = .notDetermined
        late.microphone.delayed = true
        await late.start()
        late.hold()
        await late.microphone.waitForRequest()
        let permissionReply = try require(late.microphone.reply)
        expectEqual(late.microphone.requests, 1)
        late.session.toggle()
        permissionReply(true)
        await late.session.idle()
        check(late.recorder.microphone.isEmpty)
        check(!late.aura.live)

        let empty = WorkflowFixture()
        empty.clipboard.objects = [NSURL(fileURLWithPath: "/previous")]
        let previousObjects = empty.clipboard.objects
        await empty.start()
        empty.recorder.stopError = .empty
        await empty.finish()
        expectEqual(empty.files.removed, [try require(empty.recorder.temporaryURL)])
        expectEqual(empty.clipboard.objects, previousObjects)
        check(empty.chrome.toasts.isEmpty)
        check(empty.history.pending.isEmpty)
        let error = WorkflowFixture()
        await error.start()
        error.recorder.stopError = .writerFailed
        await error.finish()
        expectEqual(error.chrome.toasts.last?.text, "Не удалось сохранить видео")
        check(error.history.files.isEmpty)
        check(error.history.pending.isEmpty)

        let failure = WorkflowFixture()
        await failure.start()
        failure.recorder.onFailure?(VideoRecorderError.writerFailed)
        await failure.session.idle()
        expectEqual(failure.chrome.toasts.last?.reason, VideoText.reason(.captureFailed))
        let collision = WorkflowFixture()
        await collision.start()
        let original = collision.files.directoryURL.appendingPathComponent(VideoFiles.filename(date: collision.date))
        collision.files.existing.insert(original.path)
        await collision.finish()
        expectEqual(collision.files.moves.last?.1.lastPathComponent, String(original.lastPathComponent.dropLast(4)) + "-2.mp4")

        let racingCollision = WorkflowFixture()
        await racingCollision.start()
        racingCollision.files.moveCollisions = 1
        await racingCollision.finish()
        expectEqual(racingCollision.files.moves.last?.1.lastPathComponent, String(original.lastPathComponent.dropLast(4)) + "-2.mp4")
        let blockedMove = WorkflowFixture()
        await blockedMove.start()
        blockedMove.files.moveCollisions = 100
        await blockedMove.finish()
        expectEqual(blockedMove.chrome.toasts.last?.text, "Не удалось сохранить видео")
        check(blockedMove.history.pending.isEmpty)

        let quit = WorkflowFixture()
        await quit.start()
        var finished = false
        quit.session.finishForTermination { finished = true }
        await quit.session.idle()
        check(finished)
        check(!quit.history.files.isEmpty)
        check(quit.history.pending.isEmpty)
        let cancel = WorkflowFixture()
        cancel.session.toggle()
        check(cancel.session.isActive)
        cancel.session.toggle()
        check(!cancel.session.isActive)
        check(cancel.selection.cancelled)
        let unavailable = WorkflowFixture()
        unavailable.space.setAvailable(false)
        await unavailable.start()
        check(!unavailable.space.isArmed)
        await unavailable.finish()
        let noScreenPermission = WorkflowFixture()
        noScreenPermission.screenPermission = false
        noScreenPermission.session.toggle()
        check(!noScreenPermission.selection.began)
        check(!noScreenPermission.session.isActive)

        let starting = WorkflowFixture()
        starting.recorder.delayStart = true
        starting.begin()
        await starting.recorder.waitForStart()
        starting.session.toggle()
        check(starting.session.isActive)
        expectEqual(starting.session.indicator, .saving)
        starting.recorder.startReply?.resume()
        await starting.session.idle()
        expectEqual(starting.recorder.stopCalls, 1)
        check(!starting.session.isActive)
        check(starting.chrome.selection == nil)
        check(!starting.space.isArmed)
        check(starting.history.pending.isEmpty)

        let startError = WorkflowFixture()
        startError.recorder.startError = .writerFailed
        await startError.start()
        expectEqual(startError.chrome.toasts.last?.text, "Не удалось сохранить видео")
        check(!startError.session.isActive)
        check(startError.events.callback == nil)
        expectEqual(startError.files.removed, [try require(startError.recorder.temporaryURL)])

        let restart = WorkflowFixture()
        await restart.start(microphone: true)
        await restart.finish()
        restart.space.setAvailable(false)
        await restart.start()
        expectEqual(restart.indicators.last, .recording(elapsed: 0, microphone: false))
        check(!restart.space.isArmed)
        await restart.finish()
        restart.space.setAvailable(true)
        await restart.start()
        check(restart.space.isArmed)
        await restart.finish()

        let refusedClipboard = WorkflowFixture()
        refusedClipboard.clipboard.accepts = false
        await refusedClipboard.start()
        await refusedClipboard.finish()
        expectEqual(refusedClipboard.chrome.toasts.last?.text, "Не удалось сохранить видео")
        check(refusedClipboard.history.files.isEmpty)
        check(refusedClipboard.sent.isEmpty)
        check(refusedClipboard.history.pending.isEmpty)

        var available = true
        var selectedAvailability: [Bool] = []
        let factory = VideoSystemSelection {
            selectedAvailability.append(available)
            return WorkflowSelection()
        }
        factory.begin { _ in }
        factory.cancel()
        available = false
        factory.begin { _ in }
        factory.cancel()
        expectEqual(selectedAvailability, [true, false])

        try workflowNotificationChecks()
    }
}

@MainActor private func workflowControlsChecks() async {
    let escape = KeyCombo(keyCode: 53, carbonModifiers: 0)
    let cancelled = WorkflowFixture()
    cancelled.session.toggle()
    check(cancelled.hotkeys.dispatch(combo: escape))
    check(!cancelled.session.isActive)
    check(cancelled.files.moves.isEmpty)
    check(!cancelled.hotkeys.dispatch(combo: escape))
    expectEqual(cancelled.files.releases, 1)
    for starting in [false, true] {
        let f = WorkflowFixture()
        f.recorder.delayStart = starting
        f.begin()
        if starting { await f.recorder.waitForStart() } else { await f.session.idle() }
        f.recorder.delayStop = true
        check(f.hotkeys.dispatch(combo: escape))
        expectEqual(f.chrome.controls.last, .saving)
        check(f.hotkeys.dispatch(combo: escape))
        if starting { f.recorder.startReply?.resume() }
        await f.recorder.waitForStop()
        expectEqual(f.files.releases, 0)
        f.recorder.stopReply?.resume()
        await f.session.idle()
        expectEqual(f.recorder.stopCalls, 1)
        expectEqual(f.files.releases, 1)
        check(!f.hotkeys.dispatch(combo: escape))
        check(!f.files.moves.isEmpty)
    }
    let occupied = WorkflowFixture()
    occupied.allowEscape = false
    await occupied.start()
    check(occupied.session.isRecording)
    check(!occupied.hotkeys.dispatch(combo: escape))
    occupied.chrome.onMicrophone?()
    await occupied.session.idle()
    expectEqual(occupied.recorder.microphone, [true])
    occupied.chrome.onMicrophone?()
    await occupied.session.idle()
    expectEqual(occupied.recorder.microphone, [true, false])
    occupied.chrome.onStop?()
    await occupied.session.idle()
    check(!occupied.files.moves.isEmpty)
    let failedMic = WorkflowFixture()
    await failedMic.start()
    failedMic.recorder.microphoneError = NSError(domain: NSOSStatusErrorDomain, code: -50)
    failedMic.chrome.onMicrophone?()
    await failedMic.session.idle()
    check(failedMic.chrome.toasts.isEmpty)
    expectEqual(failedMic.chrome.controls.last, .recording(elapsed: 0, microphone: false, audioFailure: "микрофон недоступен"))
    await failedMic.finish()

    let noPermission = WorkflowFixture()
    noPermission.microphone.status = .denied
    await noPermission.start()
    noPermission.chrome.onMicrophone?()
    await noPermission.session.idle()
    check(noPermission.chrome.toasts.isEmpty)
    expectEqual(noPermission.chrome.controls.last, .recording(elapsed: 0, microphone: false, audioFailure: "нет доступа к микрофону"))
    await noPermission.finish()

}

@MainActor private func workflowAudioDisabledChecks() async {
    for useButton in [false, true] {
        let fixture = WorkflowFixture()
        await fixture.start(microphone: useButton)
        if !useButton { fixture.hold(); await fixture.session.idle() }
        check(fixture.aura.live)
        let stale = fixture.recorder.onAudioDisabled
        fixture.recorder.disableAudio()
        await fixture.session.idle()
        expectEqual(fixture.indicators.last, .recording(elapsed: 0, microphone: false))
        check(!fixture.aura.live)
        check(!fixture.space.isArmed)
        check(fixture.session.isActive)
        expectEqual(fixture.chrome.controls.last, .recording(elapsed: 0, microphone: false, audioFailure: "микрофон недоступен"))
        check(fixture.chrome.toasts.isEmpty)
        let count = fixture.recorder.microphone.count
        fixture.hold()
        await fixture.session.idle()
        expectEqual(fixture.recorder.microphone.count, count)
        do { try await fixture.recorder.setMicrophone(true); check(false) }
        catch { check(true) }
        await fixture.finish()
        check(!fixture.files.moves.isEmpty)
        let toasts = fixture.chrome.toasts.count
        stale?()
        expectEqual(fixture.chrome.toasts.count, toasts)
        check(fixture.recorder.onAudioDisabled == nil)
    }
    let pending = WorkflowFixture()
    await pending.start()
    pending.recorder.delayMicrophone = true
    pending.hold()
    await pending.recorder.waitForMicrophone()
    pending.recorder.disableAudio()
    pending.recorder.microphoneReply?.resume()
    await pending.session.idle()
    expectEqual(pending.indicators.last, .recording(elapsed: 0, microphone: false))
    check(!pending.space.isArmed)
    check(pending.chrome.toasts.isEmpty)
    await pending.finish()
}

@MainActor private func workflowStopBoundaryChecks() async {
    for ending in 0..<4 {
        let fixture = WorkflowFixture()
        fixture.recorder.delayStart = true
        fixture.clock.hostTime = CMTime(seconds: 100, preferredTimescale: 600)
        fixture.begin()
        await fixture.recorder.waitForStart()
        let boundary = fixture.clock.hostTime
        switch ending {
        case 0: fixture.session.toggle()
        case 1: fixture.events.callback?(.sleep)
        case 2: fixture.events.callback?(.screenLocked)
        default: fixture.session.finishForTermination {}
        }
        expectEqual(fixture.recorder.captureLimit, boundary)
        fixture.clock.hostTime = CMTime(seconds: 120, preferredTimescale: 600)
        fixture.recorder.startReply?.resume()
        await fixture.session.idle()
        expectEqual(fixture.recorder.stopTime, boundary)
        expectEqual(fixture.recorder.stopCalls, 1)
        expectEqual(fixture.captureActivity, [true, false])
    }
}

@MainActor private func workflowLaunchHoldChecks() async throws {
    for ending in 0..<5 {
        let fixture = WorkflowFixture()
        fixture.recorder.delayStart = true
        fixture.begin()
        await fixture.recorder.waitForStart()
        expectEqual(fixture.captureActivity, [true])
        fixture.recorder.startReply?.resume()
        await fixture.session.idle()
        expectEqual(fixture.captureActivity, [true])
        fixture.recorder.delayStop = true
        var terminated = false
        switch ending {
        case 0: fixture.session.toggle()
        case 1: fixture.recorder.onFailure?(VideoRecorderError.writerFailed)
        case 2: fixture.events.callback?(.sleep)
        case 3: fixture.session.finishForTermination { terminated = true }
        default:
            fixture.recorder.stopError = .writerFailed
            fixture.session.toggle()
        }
        await fixture.recorder.waitForStop()
        expectEqual(fixture.session.indicator, .saving)
        expectEqual(fixture.captureActivity, [true])
        check(!terminated)
        fixture.history.onEnd = { expectEqual(fixture.captureActivity, [true]) }
        fixture.recorder.stopReply?.resume()
        await fixture.session.idle()
        expectEqual(fixture.captureActivity, [true, false])
        check(!fixture.session.isActive)
        expectEqual(terminated, ending == 3)
    }
    for cancel in [false, true] {
        let fixture = WorkflowFixture()
        fixture.recorder.delayStart = true
        fixture.recorder.startError = .writerFailed
        fixture.begin()
        await fixture.recorder.waitForStart()
        expectEqual(fixture.captureActivity, [true])
        if cancel { fixture.session.toggle() }
        fixture.recorder.startReply?.resume()
        await fixture.session.idle()
        expectEqual(fixture.captureActivity, [true, false])
        check(!fixture.session.isActive)
    }
    for completeDuringRecording in [false, true] {
        let launchingHelper = BrathHelperSpy()
        let launcher = BrathLauncher(enabled: true, quit: {}, helper: launchingHelper)
        let launching = WorkflowFixture()
        launching.brath = launcher
        launcher.start()
        await launching.start()
        check(launching.recorder.request != nil)
        check(launching.session.isActive)
        expectEqual(launching.captureActivity, [true])
        expectEqual(launchingHelper.launches, 1)
        if completeDuringRecording { launchingHelper.complete(true) }
        launching.recorder.delayStop = true
        launching.session.toggle()
        await launching.recorder.waitForStop()
        expectEqual(launching.session.indicator, .saving)
        expectEqual(launching.captureActivity, [true])
        launching.recorder.stopReply?.resume()
        await launching.session.idle()
        expectEqual(launching.captureActivity, [true, false])
        check(!launching.session.isActive)
        expectEqual(launchingHelper.launches, 1)
        if !completeDuringRecording { launchingHelper.complete(true) }
        expectEqual(launchingHelper.launches, 1)
        launchingHelper.didTerminate?()
        expectEqual(launchingHelper.launches, 2)
    }
    let cancelled = WorkflowFixture()
    cancelled.session.toggle()
    cancelled.selection.completion?(nil)
    check(cancelled.captureActivity.isEmpty)
    check(!cancelled.session.isActive)
}

@MainActor private func workflowHotkeyPriorityChecks() throws {
    for key in ["layoutCaseHotkey", "screenshotHotkey", "clipboardHotkey"] {
        let suite = "HomyakChecks.video.priority.\(UUID().uuidString)"
        let defaults = try require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = HomyakSettings(defaults: defaults)
        defaults.set(try JSONEncoder().encode(settings.videoHotkey), forKey: key)
        let hotkeys = HotkeyCenter(register: { _ in true }, unregister: { _ in })
        let shots = ScreenshotModule(settings: settings, hotkeys: hotkeys)
        shots.refreshHotkey()
        hotkeys.unregister(id: "screenshot.area")
        check(hotkeys.register(id: "legacy", combo: settings.videoHotkey, handler: {}), "saved \(key) wins over video at startup")
        shots.stop()
    }
}

@MainActor private func workflowModalTermination(_ fixture: WorkflowFixture) throws {
    var finished = false
    DispatchQueue.main.async {
        MainActor.assumeIsolated {
            var queueDelivered = false
            DispatchQueue.main.async { queueDelivered = true }
            var saved = false
            fixture.session.finishForTermination { saved = true }
            let deadline = Date().addingTimeInterval(0.3)
            while !saved && Date() < deadline {
                _ = RunLoop.main.run(mode: ShutdownRunLoop.modalMode, before: deadline)
            }
            check(!queueDelivered, "modal termination reproduces main-dispatch starvation")
            check(saved, "active video finishes within modal run loop")
            check(!fixture.history.files.isEmpty, "modal video reaches clipboard history")
            check(fixture.history.pending.isEmpty, "modal video ends history reservation")
            expectEqual(fixture.chrome.toasts.last?.reason, VideoText.reason(.appQuit))
            finished = true
        }
    }
    let deadline = Date().addingTimeInterval(1)
    while !finished && Date() < deadline { _ = RunLoop.main.run(mode: .default, before: deadline) }
    check(finished)
}

@MainActor private func workflowNotificationChecks() throws {
    let workspace = NotificationCenter(), application = NotificationCenter(), distributed = NotificationCenter()
    let events = VideoSystemEvents(workspace: workspace, application: application, distributed: distributed)
    var received: [VideoSessionEvent] = []
    let token = events.observe { received.append($0) }
    workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
    workspace.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
    workspace.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
    distributed.post(name: Notification.Name("com.apple.screenIsLocked"), object: nil)
    application.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
    expectEqual(received, [.sleep, .sleep, .screenLocked, .screenLocked, .screensChanged])
    token.cancel()
    workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
    expectEqual(received.count, 5)
}

@MainActor private func workflowAwait(_ body: @escaping @MainActor () async throws -> Void) throws {
    var result: Result<Void, Error>?
    let task = Task { @MainActor in
        do { try await body(); result = .success(()) }
        catch { result = .failure(error) }
    }
    for _ in 0..<30000 {
        if let result { try result.get(); return }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
    }
    task.cancel()
    throw CheckFailure()
}

@MainActor private final class WorkflowFixture {
    var allowEscape = true
    lazy var hotkeys = HotkeyCenter(register: { [weak self] _ in self?.allowEscape == true }, unregister: { _ in })
    let notifications = NotificationCenter()
    let date = Date(timeIntervalSince1970: 1_800_000_000)
    let recorder = WorkflowRecorder()
    let selection = WorkflowSelection()
    let files = WorkflowFiles()
    let clipboard = WorkflowClipboard()
    let history = WorkflowHistory()
    let clock = WorkflowClock()
    let events = WorkflowEvents()
    let microphone = WorkflowMicrophone()
    let chrome = WorkflowChrome()
    let aura = WorkflowAura()
    let space = SpaceHoldCenter(deliver: { $0() })
    var displayIDs: [UInt32] = [1]
    var indicators: [VideoIndicator] = []
    var sent: [BrathEvent] = []
    var captureActivity: [Bool] = []
    var brath: BrathLauncher?
    var hasAura = true
    var screenPermission = true
    let result = VideoSelectionResult(rect: CGRect(x: 100, y: 120, width: 640, height: 480), screenFrame: CGRect(x: 0, y: 0, width: 1440, height: 900), displayID: 1, microphone: false)
    lazy var session: VideoSession = {
        let session = VideoSession(makeRecorder: { self.recorder }, selection: selection, files: files, clipboard: clipboard,
                                   history: history, clock: clock, events: events, displays: { self.displayIDs },
                                   microphoneAccess: microphone, spaceHold: space, makeAura: { self.hasAura ? self.aura : nil },
                                   chrome: chrome, screenPermission: { self.screenPermission }, snapped: { self.sent.append(.snapped) },
                                   beginCapture: { self.captureActivity.append(true); self.brath?.holdLaunches() },
                                   endCapture: { self.captureActivity.append(false); self.brath?.releaseLaunches() }, hotkeys: hotkeys, notifications: notifications)
        session.onChange = { [weak self, weak session] in
            if let session { self?.indicators.append(session.indicator) }
        }
        return session
    }()
    init() { space.setAvailable(true); clock.date = date }
    func start(microphone: Bool = false) async {
        begin(microphone: microphone)
        await session.idle()
    }
    func begin(microphone: Bool = false) {
        session.toggle()
        var chosen = result
        chosen.microphone = microphone
        selection.completion?(chosen)
    }
    func finish() async { session.toggle(); await session.idle() }
    func hold() {
        _ = space.handle(.keyDown(code: 49, flags: [], autorepeat: false), at: 0)
        _ = space.timerFired(at: 0.25)
    }
}

private final class WorkflowRecorder: VideoSessionRecording, @unchecked Sendable {
    private let lock = NSLock()
    var onLevel: ((Float) -> Void)?
    var onFailure: ((Error) -> Void)?
    var onAudioDisabled: (() -> Void)?
    private var audioDisabled = false
    private var recordedLimit: CMTime?
    private var recordedStopTime: CMTime?
    var captureLimit: CMTime? { lock.withLock { recordedLimit } }
    var stopTime: CMTime? { lock.withLock { recordedStopTime } }
    func limitCapture(at time: CMTime) { lock.withLock { recordedLimit = time } }
    func disableAudio() {
        lock.withLock { audioDisabled = true }
        onAudioDisabled?()
    }
    private var recordedRequest: VideoCaptureRequest?
    private var recordedTemporaryURL: URL?
    private var recordedMicrophone: [Bool] = []
    var request: VideoCaptureRequest? { lock.withLock { recordedRequest } }
    var temporaryURL: URL? { lock.withLock { recordedTemporaryURL } }
    var microphone: [Bool] { lock.withLock { recordedMicrophone } }
    var duration: TimeInterval = 2
    var stopError: VideoRecorderError?
    var stopCalls = 0
    var delayStart = false
    var startError: VideoRecorderError?
    private var pendingStart: CheckedContinuation<Void, Error>?
    var startReply: CheckedContinuation<Void, Error>? { lock.withLock { pendingStart } }
    private var startWaiter: CheckedContinuation<Void, Never>?
    func waitForStart() async {
        await withCheckedContinuation { continuation in
            lock.withLock {
                if recordedRequest != nil { continuation.resume() }
                else { startWaiter = continuation }
            }
        }
    }
    func start(_ request: VideoCaptureRequest, temporaryURL: URL) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            lock.withLock {
                recordedRequest = request; recordedTemporaryURL = temporaryURL
                if delayStart { pendingStart = continuation } else { continuation.resume() }
                startWaiter?.resume(); startWaiter = nil
            }
        }
        if let startError { throw startError }
    }
    var microphoneError: Error?
    var delayMicrophone = false
    private var pendingMicrophone: CheckedContinuation<Void, Never>?
    var microphoneReply: CheckedContinuation<Void, Never>? { lock.withLock { pendingMicrophone } }
    private var microphoneWaiter: CheckedContinuation<Void, Never>?
    private var offWaiter: CheckedContinuation<Void, Never>?
    func waitForMicrophone() async {
        await withCheckedContinuation { continuation in
            lock.withLock {
                if recordedMicrophone.contains(true) { continuation.resume() }
                else { microphoneWaiter = continuation }
            }
        }
    }
    func waitForOff() async {
        await withCheckedContinuation { continuation in
            lock.withLock {
                if recordedMicrophone.contains(false) { continuation.resume() }
                else { offWaiter = continuation }
            }
        }
    }
    func setMicrophone(_ live: Bool) async throws {
        if let microphoneError { throw microphoneError }
        if live && lock.withLock({ audioDisabled }) { throw VideoRecorderError.audioDisabled }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.withLock {
                recordedMicrophone.append(live)
                if live && delayMicrophone { pendingMicrophone = continuation } else { continuation.resume() }
                if live { microphoneWaiter?.resume(); microphoneWaiter = nil }
                else { offWaiter?.resume(); offWaiter = nil }
            }
        }
        if live && lock.withLock({ audioDisabled }) { throw VideoRecorderError.audioDisabled }
    }
    var delayStop = false
    private var pendingStop: CheckedContinuation<Void, Never>?
    var stopReply: CheckedContinuation<Void, Never>? { lock.withLock { pendingStop } }
    private var stopWaiter: CheckedContinuation<Void, Never>?
    func waitForStop() async {
        await withCheckedContinuation { continuation in
            lock.withLock {
                if pendingStop != nil { continuation.resume() }
                else { stopWaiter = continuation }
            }
        }
    }
    func stop(at time: CMTime) async throws -> TimeInterval {
        lock.withLock { recordedStopTime = time }
        return try await stop()
    }
    func stop() async throws -> TimeInterval {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.withLock {
                if delayStop { pendingStop = continuation } else { continuation.resume() }
                stopWaiter?.resume(); stopWaiter = nil
            }
        }
        return try lock.withLock { stopCalls += 1; if let stopError { throw stopError }; return duration }
    }
}

@MainActor private final class WorkflowSelection: VideoSessionSelecting {
    var completion: ((VideoSelectionResult?) -> Void)?
    var began = false
    var cancelled = false
    func begin(completion: @escaping (VideoSelectionResult?) -> Void) { began = true; self.completion = completion }
    func cancel() { cancelled = true; let callback = completion; completion = nil; callback?(nil) }
}

@MainActor private final class WorkflowFiles: VideoSessionFiles {
    let directoryURL = URL(fileURLWithPath: "/workflow/Screenshots", isDirectory: true)
    var free: Int64? = 5_000_000_000
    var existing: Set<String> = []
    var moves: [(URL, URL)] = []
    var removed: [URL] = []
    var moveCollisions = 0
    var directorySource: VideoSystemFiles?
    func directory() throws -> URL { try directorySource?.directory() ?? directoryURL }
    var releases = 0
    func releaseDirectory() { releases += 1; directorySource?.releaseDirectory() }
    func prepare(_ directory: URL) throws { try directorySource?.prepare(directory) }
    func freeBytes(at directory: URL) -> Int64? { free }
    func exists(_ path: String) -> Bool { existing.contains(path) }
    func move(_ source: URL, to destination: URL) throws {
        if moveCollisions > 0 { moveCollisions -= 1; throw CocoaError(.fileWriteFileExists) }
        moves.append((source, destination)); existing.insert(destination.path)
    }
    func remove(_ url: URL) { removed.append(url) }
    func size(_ url: URL) throws -> Int64 { 1_000_000 }
}

@MainActor private final class WorkflowClipboard: VideoSessionClipboard {
    var changeCount = 0
    var objects: [NSURL] = []
    var accepts = true
    func clearContents() { changeCount += 1; objects = [] }
    func writeObjects(_ objects: [NSURL]) -> Bool { guard accepts else { return false }; self.objects = objects; changeCount += 1; return true }
}

@MainActor private final class WorkflowHistory: VideoSessionHistory {
    var pending: Set<UUID> = []
    var files: [(Int, URL)] = []
    var onEnd: (() -> Void)?
    func reserve() -> UUID? { let id = UUID(); pending.insert(id); return id }
    func captureFile(changeCount: Int, url: URL, operation: UUID?) { check(operation.map { pending.contains($0) } == true); files.append((changeCount, url)) }
    func end(operation: UUID) { onEnd?(); pending.remove(operation) }
}

@MainActor private final class WorkflowToken: VideoSessionCancellation {
    var action: (() -> Void)?
    init(_ action: @escaping () -> Void) { self.action = action }
    func cancel() { action?(); action = nil }
}

@MainActor private final class WorkflowClock: VideoSessionClock {
    var date = Date(timeIntervalSince1970: 0)
    var now: TimeInterval = 0
    var hostTime = CMTime.zero
    var timers: [UUID: (TimeInterval, TimeInterval, () -> Void)] = [:]
    var activeTimers: Int { timers.count }
    func every(_ interval: TimeInterval, _ body: @escaping () -> Void) -> VideoSessionCancellation {
        let id = UUID(); timers[id] = (interval, now + interval, body)
        return WorkflowToken { [weak self] in self?.timers.removeValue(forKey: id) }
    }
    func advance(_ seconds: TimeInterval) {
        let end = now + seconds
        while let next = timers.values.map({ $0.1 }).min(), next <= end {
            now = next
            for (id, value) in Array(timers) where value.1 <= now {
                timers[id] = (value.0, value.1 + value.0, value.2)
                value.2()
            }
        }
        now = end
    }
}

@MainActor private final class WorkflowEvents: VideoSessionEvents {
    var callback: ((VideoSessionEvent) -> Void)?
    func observe(_ action: @escaping (VideoSessionEvent) -> Void) -> VideoSessionCancellation {
        callback = action
        return WorkflowToken { [weak self] in self?.callback = nil }
    }
}

@MainActor private final class WorkflowMicrophone: VideoSessionMicrophone {
    var status: AVAuthorizationStatus = .authorized
    var answer = true
    var requests = 0
    var delayed = false
    var reply: ((Bool) -> Void)?
    private var requestWaiter: CheckedContinuation<Void, Never>?
    func waitForRequest() async {
        if reply != nil { return }
        await withCheckedContinuation { requestWaiter = $0 }
    }
    func request(_ completion: @escaping (Bool) -> Void) {
        requests += 1
        if delayed { reply = completion } else { completion(answer) }
        requestWaiter?.resume(); requestWaiter = nil
    }
}

@MainActor private final class WorkflowAura: VideoSessionAura {
    var live = false
    var closed = false
    func show(microphoneFrame: CGRect) {}
    func update(live: Bool, level: Float) { self.live = live }
    func close() { live = false; closed = true }
}

@MainActor private final class WorkflowChrome: VideoSessionChrome {
    var selection: CGRect?
    var toasts: [VideoSessionToast] = []
    var revealed: [URL] = []
    var settingsOpened = 0
    var controls: [VideoControlsState] = []
    var onMicrophone: (() -> Void)?
    var onStop: (() -> Void)?
    var microphoneFrame: CGRect? { CGRect(x: 0, y: 0, width: 40, height: 32) }
    func showControls(_ selection: VideoSelectionResult, state: VideoControlsState, onMicrophone: @escaping () -> Void, onStop: @escaping () -> Void) {
        self.onMicrophone = onMicrophone; self.onStop = onStop; controls.append(state)
    }
    func updateControls(_ state: VideoControlsState) { controls.append(state) }
    func closeControls() { onMicrophone = nil; onStop = nil }
    func showFrame(_ rect: CGRect) { selection = rect }
    func closeFrame() { selection = nil }
    func showToast(_ toast: VideoSessionToast) { toasts.append(toast) }
    func reveal(_ url: URL) { revealed.append(url) }
    func openMicrophoneSettings() { settingsOpened += 1 }
}

@MainActor private func workflowDirectoryLifetimeChecks() async throws {
    let name = "local.pult.workflow-directory.\(UUID().uuidString)"
    let defaults = try require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let settings = HomyakSettings(defaults: defaults)
    let escape = KeyCombo(keyCode: 53, carbonModifiers: 0)
    for ending in ["success", "start-error", "save-error", "esc-ready", "esc-recording", "quit"] {
        let environment = VideoDirectoryCheckEnvironment()
        settings.videoDirectoryBookmark = Data([1])
        let f = WorkflowFixture()
        f.files.directorySource = VideoSystemFiles(settings: settings, dependencies: environment.dependencies, prepare: { _ in })
        if ending == "start-error" { f.recorder.startError = .writerFailed }
        if ending == "save-error" { f.recorder.stopError = .writerFailed }
        if ending == "esc-ready" {
            f.session.toggle()
            expectEqual(environment.active, 1)
            check(f.hotkeys.dispatch(combo: escape))
        } else {
            await f.start()
            if ending != "start-error" { expectEqual(environment.active, 1) }
            switch ending {
            case "esc-recording": check(f.hotkeys.dispatch(combo: escape)); await f.session.idle()
            case "quit": f.session.finishForTermination {}; await f.session.idle()
            case "start-error": break
            default: await f.finish()
            }
        }
        check(!f.session.isActive)
        check(!f.hotkeys.dispatch(combo: escape))
        expectEqual(environment.successfulStarts, 1)
        expectEqual(environment.stops, environment.successfulStarts)
        expectEqual(environment.active, 0)
    }
    for homeFails in [false, true] {
        let environment = VideoDirectoryCheckEnvironment()
        environment.homeFails = homeFails
        settings.resetVideoDirectory()
        let f = WorkflowFixture()
        f.files.directorySource = VideoSystemFiles(settings: settings, dependencies: environment.dependencies, prepare: { _ in throw CocoaError(.fileWriteNoPermission) })
        f.session.toggle()
        check(!f.session.isActive)
        check(!f.selection.began)
        check(!f.hotkeys.dispatch(combo: escape))
        expectEqual(f.chrome.toasts.last?.text, VideoText.saveFailed)
        expectEqual(f.chrome.toasts.last?.reason, homeFails ? "Не удалось найти домашнюю папку" : "Нет доступа к папке «Загрузки»")
        expectEqual(environment.stops, environment.successfulStarts)
    }
}

@MainActor private func workflowHotkeyRecordingChecks() async {
    let escape = KeyCombo(keyCode: 53, carbonModifiers: 0)
    let enter = KeyCombo(keyCode: 36, carbonModifiers: 0)
    for finishDuringRecording in [false, true] {
        let f = WorkflowFixture()
        await f.start()
        var returns = 0
        let returnKey = VideoSessionHotkey(id: "video.return", combo: enter, hotkeys: f.hotkeys, notifications: f.notifications)
        returnKey.activate { returns += 1 }
        f.notifications.post(name: .homyakHotkeyRecordingChanged, object: nil, userInfo: ["recording": true])
        check(!f.hotkeys.dispatch(combo: escape))
        check(!f.hotkeys.dispatch(combo: enter))
        check(f.session.isRecording)
        returnKey.deactivate()
        if finishDuringRecording { await f.finish() }
        f.notifications.post(name: .homyakHotkeyRecordingChanged, object: nil, userInfo: ["recording": false])
        check(!f.hotkeys.dispatch(combo: enter), "Return не возвращается после смены фазы")
        expectEqual(returns, 0)
        if finishDuringRecording {
            check(!f.hotkeys.dispatch(combo: escape))
        } else {
            check(f.hotkeys.dispatch(combo: escape))
            await f.session.idle()
        }
        check(!f.session.isActive)
    }
    let center = NotificationCenter()
    let keys = HotkeyCenter(register: { _ in true }, unregister: { _ in })
    var calls = 0
    let key = VideoSessionHotkey(id: "video.return", combo: enter, hotkeys: keys, notifications: center)
    key.activate { calls += 1 }
    center.post(name: .homyakHotkeyRecordingChanged, object: nil, userInfo: ["recording": true])
    check(!keys.dispatch(combo: enter))
    center.post(name: .homyakHotkeyRecordingChanged, object: nil, userInfo: ["recording": false])
    check(keys.dispatch(combo: enter))
    expectEqual(calls, 1)
    key.deactivate()
}
