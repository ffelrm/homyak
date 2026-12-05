import AppKit
import ClipboardModule
import HomyakCore
import ScreenshotModule

private final class ShutdownCheckPasteboard: ClipboardWatchPasteboard {
    var count = 0
    func candidate() -> ClipboardReadCandidate {
        ClipboardReadCandidate(types: [], boardTypes: []) { _, _ in nil }
    }
}

@MainActor private func awaitShutdownCheck(_ finished: () -> Bool) {
    let deadline = Date().addingTimeInterval(10)
    while !finished() && Date() < deadline {
        _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.005))
    }
    check(finished(), "asynchronous export or shutdown completes")
}

@MainActor func exportOwnershipAndHistoryShutdownChecks() throws {
    let worker = DispatchQueue(label: "HomyakChecks.shutdown")
    for (mode, renderFails) in (0..<3).flatMap({ mode in [false, true].map { (mode, $0) } }) {
        var jobs: [() -> Void] = []
        var count = 10
        var buffer = Data([1])
        let png = Data([2, 3])
        var writes = 0
        var history = 0
        var failures = 0
        var closed = false
        var restore: Bool?
        var completed = 0
        var fileData: Data?
        let session = ShotSession(prepareWork: { { if renderFails { throw ShotError.image }; return png } }, enqueue: { jobs.append($0) }, copy: { data, _ in
            writes += 1; buffer = data; count += 1
            return true
        }, changeCount: { count }, contains: { buffer == $0 }, captureHistory: { _, _ in history += 1; return true })
        session.onClose = { restore = $0; closed = true }
        session.onFailure = { _ in failures += 1 }
        session.begin(); session.selected()
        if mode == 0 { session.copySelection() }
        else {
            _ = session.finish(reason: mode == 2 ? .save : .done) { attempt in
                completed += 1
                check(!attempt.copied && attempt.clipboardChanged)
                if mode == 2 { fileData = attempt.data }
            }
        }
        expectEqual(jobs.count, 1)
        let external = Data([8, 9])
        buffer = external; count += 1
        let work = jobs.removeFirst()
        worker.async { work() }
        awaitShutdownCheck { closed }
        check(!session.isOpen && restore == false, "clipboard conflict ends the session without stealing focus")
        expectEqual(buffer, external)
        expectEqual(writes, 0)
        expectEqual(history, 0)
        expectEqual(failures, 0)
        expectEqual(completed, mode == 0 ? 0 : 1)
        if mode == 2 { expectEqual(fileData, renderFails ? nil : png) }
    }

    let context = try require(CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 128, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let image = try require(context.makeImage())
    for variant in 0..<4 {
        let edited = variant == 1 || variant == 3, foreignCopy = variant >= 2
        let editor = ShotEditorView(image: image, size: CGSize(width: 32, height: 32), scale: 1)
        var jobs: [() -> Void] = []
        var heavyCalls = 0
        var writes = 0
        var history = 0
        var count = 0
        var buffer = Data()
        var finished = false
        let session = ShotSession(prepareWork: {
            editor.commitText()
            let width = UInt8(editor.state.selection.width)
            return { heavyCalls += 1; return Data([width]) }
        }, revision: { editor.exportRevision }, enqueue: { jobs.append($0) }, copy: { data, transient in
            check(!transient, "in-flight selection export is promoted to final export")
            writes += 1; count += 1; buffer = data
            return true
        }, changeCount: { count }, contains: { buffer == $0 }, captureHistory: { _, _ in history += 1; return true })
        editor.onSelected = { session.selected(); session.copySelection() }
        session.begin()
        let down = try require(NSEvent.mouseEvent(with: .leftMouseDown, location: CGPoint(x: 4, y: 4), modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        let drag = try require(NSEvent.mouseEvent(with: .leftMouseDragged, location: CGPoint(x: 28, y: 28), modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        let up = try require(NSEvent.mouseEvent(with: .leftMouseUp, location: CGPoint(x: 28, y: 28), modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 0))
        editor.mouseDown(with: down); editor.mouseDragged(with: drag); editor.mouseUp(with: up)
        expectEqual(editor.state.selection.width, 24)
        if edited { editor.replaceState(ShotState(selection: CGRect(x: 0, y: 0, width: 16, height: 16))) }
        if foreignCopy { count += 1; buffer = Data([99]) }
        _ = session.finish(reason: .save) { attempt in
            check(attempt.copied == !foreignCopy)
            expectEqual(attempt.data, Data([edited ? 16 : 24]))
            finished = true
        }
        expectEqual(jobs.count, edited ? 2 : 1)
        for job in jobs { worker.async { job() } }
        awaitShutdownCheck { finished }
        expectEqual(heavyCalls, edited ? 2 : 1)
        expectEqual(writes, foreignCopy ? 0 : 1)
        expectEqual(history, foreignCopy ? 0 : 1)
        expectEqual(buffer, Data([foreignCopy ? 99 : edited ? 16 : 24]))
        check(!session.isOpen)
    }

    let suite = "HomyakChecks.shutdown.\(UUID().uuidString)"
    let defaults = try require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = HomyakSettings(defaults: defaults)
    let store = try makeStore()
    let model = HistoryModel(store: store)
    let board = ShutdownCheckPasteboard()
    let hook = ClipboardHistoryHook()
    var deadlines: [TimeInterval] = []
    var timeouts: [() -> Void] = []
    var events: [String] = []
    let shutdown = HistoryShutdown(schedule: { delay, body in deadlines.append(delay); timeouts.append(body) }, deliver: { $0() }, emit: { events.append($0) })
    var jobs: [() -> Void] = []
    var deliveries = 0
    let watcher = ClipboardWatcher(settings: settings, model: model, board: board, quiet: QuietPasteboard(), historyHook: hook, shutdown: shutdown, wallNow: { 1_800_000_000 + Double(board.count) }, source: { "test.shutdown" }, enqueue: { jobs.append($0) }, deliver: { body in
        DispatchQueue.main.async { body(); deliveries += 1 }
    })
    defer { watcher.stop() }
    board.count = 1
    _ = hook.captureScreenshot(sourceBundleID: "test.first", changeCount: board.count, png: Data([1]), owned: true)
    board.count = 2
    _ = hook.captureScreenshot(sourceBundleID: "test.second", changeCount: board.count, png: Data([2]), owned: true)
    expectEqual(jobs.count, 2)
    var replies = 0
    shutdown.drain {
        check(Thread.isMainThread)
        check((try? store.list().count) == 2, "termination reply follows durable history writes")
        replies += 1
    }
    check(!shutdown.isAccepting && replies == 0, "termination waits for accepted captures")
    expectEqual(deadlines, [10])
    board.count = 3
    _ = hook.captureScreenshot(sourceBundleID: "test.rejected", changeCount: board.count, png: Data([3]), owned: true)
    var rejectedCompleted = false
    hook.captureCurrent { rejectedCompleted = true }
    check(rejectedCompleted)
    watcher.poll()
    expectEqual(jobs.count, 2)
    let first = jobs.removeFirst()
    worker.async { first() }
    awaitShutdownCheck { deliveries == 1 }
    expectEqual(replies, 0)
    expectEqual(try store.list().count, 1)
    let second = jobs.removeFirst()
    worker.async { second() }
    awaitShutdownCheck { replies == 1 }
    expectEqual(try store.list().map(\.source), ["test.second", "test.first"])
    timeouts.forEach { $0() }
    expectEqual(replies, 1)
    check(events.isEmpty, "completed drain does not report a timeout")

    for mode in 0..<4 {
        let drainingStore = try makeStore()
        let drainingModel = HistoryModel(store: drainingStore)
        let drainingBoard = ShutdownCheckPasteboard()
        let drainingHook = ClipboardHistoryHook()
        var exportTimeouts: [() -> Void] = []
        var exportEvents: [String] = []
        let draining = HistoryShutdown(schedule: { delay, body in
            expectEqual(delay, 10)
            exportTimeouts.append(body)
        }, deliver: { $0() }, emit: { exportEvents.append($0) })
        var historyJobs: [() -> Void] = []
        let drainingWatcher = ClipboardWatcher(settings: settings, model: drainingModel, board: drainingBoard, quiet: QuietPasteboard(), historyHook: drainingHook, shutdown: draining, source: { "test.export" }, enqueue: { historyJobs.append($0) })
        defer { drainingWatcher.stop() }
        var exportJobs: [() -> Void] = []
        var buffer = Data()
        var writes = 0
        var completed = false
        var renderOnMain = false
        let revision = UUID()
        let pendingSession = ShotSession(prepareWork: { {
            renderOnMain = Thread.isMainThread
            if mode == 3 { throw ShotError.image }
            return try ShotRenderer.png(image)
        } }, revision: { revision }, enqueue: { exportJobs.append($0) }, shutdown: draining, copy: { data, transient in
            check(Thread.isMainThread && !transient)
            buffer = data; writes += 1; drainingBoard.count += 1
            return true
        }, changeCount: { drainingBoard.count }, contains: { buffer == $0 }, captureAcceptedHistory: { data, count, operation in
            check(!draining.isAccepting && operation != nil)
            return drainingHook.captureScreenshot(sourceBundleID: "test.export", changeCount: count, png: data, owned: true, operation: operation)
        })
        pendingSession.begin(); pendingSession.selected()
        if mode == 1 { pendingSession.copySelection() }
        _ = pendingSession.finish { _ in completed = true }
        expectEqual(exportJobs.count, 1)
        check(pendingSession.isFinishingExport)
        var exportReplies = 0
        draining.drain {
            expectEqual(writes, mode < 2 ? 1 : 0)
            expectEqual(try? drainingStore.list().count, mode < 2 ? 1 : 0)
            exportReplies += 1
        }
        check(exportReplies == 0, "termination waits for final PNG rendering")
        guard exportReplies == 0 else { continue }
        check(!draining.begin() && !draining.begin(continuing: UUID()))
        pendingSession.discard()
        check(pendingSession.isOpen && pendingSession.isSuspended && pendingSession.isFinishingExport, "discard preserves an accepted final export")
        if mode == 2 { drainingBoard.count += 1; buffer = Data([99]) }
        let render = exportJobs.removeFirst()
        worker.async { render() }
        awaitShutdownCheck { completed }
        check(!renderOnMain && !pendingSession.isOpen)
        expectEqual(historyJobs.count, mode < 2 ? 1 : 0)
        if mode < 2 {
            expectEqual(buffer, try ShotRenderer.png(image))
            check(exportReplies == 0, "termination also waits for the admitted history write")
            if !historyJobs.isEmpty {
                let write = historyJobs.removeFirst()
                worker.async { write() }
            }
        } else if mode == 2 { expectEqual(buffer, Data([99])) }
        awaitShutdownCheck { exportReplies == 1 }
        exportTimeouts.forEach { $0() }
        expectEqual(exportReplies, 1)
        check(exportEvents.isEmpty)
    }

    var overdueJobs: [() -> Void] = []
    var overdueTimers: [() -> Void] = []
    var overdueEvents: [String] = []
    var overdueWrites = 0
    var overdueReplies = 0
    let overdue = HistoryShutdown(schedule: { _, body in overdueTimers.append(body) }, deliver: { $0() }, emit: { overdueEvents.append($0) })
    let overdueSession = ShotSession(prepareWork: { { Data([7]) } }, enqueue: { overdueJobs.append($0) }, shutdown: overdue, copy: { _, _ in overdueWrites += 1; return true }, changeCount: { 0 }, contains: { _ in true })
    overdueSession.begin(); overdueSession.selected()
    _ = overdueSession.finish()
    overdue.drain { overdueReplies += 1 }
    overdueSession.discard()
    check(overdueSession.isFinishingExport && overdueReplies == 0)
    overdueTimers.forEach { $0() }
    expectEqual(overdueEvents, ["shutdown drain timeout pending=1"])
    expectEqual(overdueReplies, 1)
    check(!overdue.begin())
    overdueSession.discard()
    check(!overdueSession.isOpen)
    var overdueDelivered = false
    let overdueWork = try require(overdueJobs.first)
    worker.async {
        overdueWork()
        DispatchQueue.main.async { overdueDelivered = true }
    }
    awaitShutdownCheck { overdueDelivered }
    expectEqual(overdueWrites, 0)
    overdueTimers.forEach { $0() }
    expectEqual(overdueEvents.count, 1)
    expectEqual(overdueReplies, 1)

    var time = 0.0
    var scheduled: [(TimeInterval, () -> Void)] = []
    var timeoutEvents: [String] = []
    let blocked = HistoryShutdown(schedule: { delay, body in scheduled.append((time + delay, body)) }, deliver: { $0() }, emit: { timeoutEvents.append($0) })
    check(blocked.begin())
    check(blocked.begin())
    var timedReplies = 0
    blocked.drain { timedReplies += 1 }
    expectEqual(scheduled.count, 1)
    expectEqual(scheduled[0].0, 10)
    time = 9.999
    for (deadline, body) in scheduled where deadline <= time { body() }
    expectEqual(timedReplies, 0)
    check(timeoutEvents.isEmpty)
    time = 10
    for (deadline, body) in scheduled where deadline <= time { body() }
    expectEqual(timedReplies, 1)
    expectEqual(timeoutEvents, ["shutdown drain timeout pending=2"])
    check(!blocked.begin())
    blocked.end()
    blocked.end()
    scheduled.forEach { $0.1() }
    expectEqual(timedReplies, 1)
    expectEqual(timeoutEvents.count, 1)
    blocked.drain { timedReplies += 1 }
    expectEqual(timedReplies, 2)

    let empty = HistoryShutdown()
    var emptyFinished = false
    empty.drain { emptyFinished = true }
    check(!emptyFinished, "empty drain still replies asynchronously after terminateLater")
    awaitShutdownCheck { emptyFinished }
    let realTimer = HistoryShutdown()
    check(realTimer.begin())
    var realTimeout = false
    realTimer.drain(timeout: 0.01) { realTimeout = true }
    awaitShutdownCheck { realTimeout }
    realTimer.end()
}
