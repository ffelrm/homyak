import AppKit
import ImageIO
import ClipboardModule
import ScreenshotModule
import HomyakCore

private final class StallCheckPasteboard: ClipboardWatchPasteboard {
    var count = 0
    var png = Data()
    var onRead: (() -> Void)?
    func candidate() -> ClipboardReadCandidate {
        let data = png
        return ClipboardReadCandidate(types: [["public.png"]], boardTypes: ["public.png"]) { [self] _, _ in
            onRead?()
            return data
        }
    }
}

@MainActor private func awaitStallCheck(_ finished: () -> Bool) {
    let deadline = Date().addingTimeInterval(10)
    while !finished() && Date() < deadline {
        _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.005))
    }
    check(finished(), "background work completes")
}

@MainActor func mainStallChecks() throws {
    var time = 0.0
    var probes: [() -> Void] = []
    var messages: [String] = []
    let watchdog = MainStallWatchdog(now: { time }, enqueue: { probes.append($0) }, emit: { messages.append($0) })
    watchdog.probe()
    time = 0.1; probes.removeFirst()()
    check(messages.isEmpty, "responsive main thread is silent")
    watchdog.record(.screenshot)
    watchdog.probe()
    watchdog.probe()
    expectEqual(probes.count, 1)
    time = 0.7; probes.removeFirst()()
    check(messages.count == 1 && messages[0].hasPrefix("main stall 600 ms") && messages[0].contains("action=screenshot"))
    watchdog.probe()
    time = 1.5; probes.removeFirst()()
    expectEqual(messages.count, 1)
    time = 6
    watchdog.probe()
    time = 6.25; probes.removeFirst()()
    expectEqual(messages.count, 1)
    watchdog.record(.paste)
    watchdog.probe()
    time = 7; probes.removeFirst()()
    check(messages.count == 2 && messages[1].contains("action=paste"))

    let width = 6000, height = 3500
    let pixels = Data(repeating: 91, count: width * height * 4)
    let provider = try require(CGDataProvider(data: pixels as CFData))
    let image = try require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    let size = CGSize(width: width, height: height)
    var renderOnMain = false
    var renderCalled = false
    var copiedPNG = Data()
    var copies = 0
    var completed = false
    var count = 0
    let session = ShotSession(prepareWork: {
        check(Thread.isMainThread, "only the editor snapshot is captured on main")
        let state = ShotState(selection: CGRect(origin: .zero, size: size), annotations: [ShotAnnotation(tool: .blur, points: [.zero, CGPoint(x: 96, y: 96)])])
        return {
            renderOnMain = Thread.isMainThread
            renderCalled = true
            return try ShotRenderer.png(ShotRenderer.result(image, state: state, size: size, scale: 1))
        }
    }, copy: { data, _ in
        check(Thread.isMainThread, "pasteboard writes remain on main")
        copies += 1; count += 1; copiedPNG = data
        return true
    }, changeCount: { count }, contains: { copiedPNG == $0 })
    session.begin(); session.selected()
    _ = session.finish { attempt in completed = true; check(attempt.copied) }
    check(!completed, "render/export never waits synchronously on main")
    awaitStallCheck { completed }
    check(renderCalled && !renderOnMain, "6K rasterization, blur and PNG execute off main")
    check(!session.isOpen && copies == 1)
    let source = try require(CGImageSourceCreateWithData(copiedPNG as CFData, nil))
    let properties = try require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    expectEqual((properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue, width)
    expectEqual((properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue, height)

    let suite = "HomyakChecks.stalls.\(UUID().uuidString)"
    let defaults = try require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = HomyakSettings(defaults: defaults)
    settings.maxClipMegabytes = 128
    let store = try makeStore()
    let model = HistoryModel(store: store)
    let board = StallCheckPasteboard()
    let hook = ClipboardHistoryHook()
    var jobs: [() -> Void] = []
    var readOnMain = false
    var reads = 0
    board.onRead = { readOnMain = Thread.isMainThread; reads += 1 }
    let watcher = ClipboardWatcher(settings: settings, model: model, board: board, quiet: QuietPasteboard(), historyHook: hook, wallNow: { 1_800_000_000 }, source: { "test.app" }, enqueue: { jobs.append($0) })
    defer { watcher.stop() }
    board.count += 1; board.png = copiedPNG
    var captured = false
    hook.captureCurrent { captured = true }
    check(!captured && jobs.count == 1 && reads == 0, "history capture is enqueued before any large payload read")
    let read = jobs.removeFirst()
    DispatchQueue(label: "HomyakChecks.large-copy").async { read() }
    awaitStallCheck { captured }
    check(reads == 1 && !readOnMain, "large pasteboard read executes off main")
    expectEqual(try store.list().count, 1)

    let first = Data([1, 2, 3]), second = Data([4, 5, 6])
    board.count += 1; board.png = first
    _ = hook.captureScreenshot(sourceBundleID: "test.first", changeCount: board.count, png: first, owned: true)
    board.count += 1; board.png = second
    _ = hook.captureScreenshot(sourceBundleID: "test.second", changeCount: board.count, png: second, owned: true)
    expectEqual(jobs.count, 2)
    let writes = jobs; jobs.removeAll()
    let queue = DispatchQueue(label: "HomyakChecks.ordered-copies")
    for write in writes { queue.async { write() } }
    awaitStallCheck { model.records.count == 3 }
    let rows = try store.list()
    expectEqual(rows.prefix(2).map(\.source), ["test.second", "test.first"])
    expectEqual(try store.representations(id: rows[0].id), [[Representation(type: "public.png", data: second)]])
    expectEqual(try store.representations(id: rows[1].id), [[Representation(type: "public.png", data: first)]])
    check(reads == 1, "owned screenshots use immutable PNG without reading the pasteboard again")

    let ordinaryStore = try makeStore()
    let ordinaryModel = HistoryModel(store: ordinaryStore)
    let ordinaryBoard = StallCheckPasteboard()
    let ordinaryHook = ClipboardHistoryHook()
    var deliveries: [() -> Void] = []
    var capturedOrder: [Int] = []
    let ordinaryWatcher = ClipboardWatcher(settings: settings, model: ordinaryModel, board: ordinaryBoard, quiet: QuietPasteboard(), historyHook: ordinaryHook, wallNow: { Double(ordinaryBoard.count) + 1_800_000_000 }, source: { "test.ordinary" }, deliver: { body in DispatchQueue.main.async { deliveries.append(body) } })
    defer { ordinaryWatcher.stop() }
    ordinaryBoard.count = 1; ordinaryBoard.png = first
    ordinaryHook.captureCurrent { capturedOrder.append(1) }
    awaitStallCheck { deliveries.count == 1 }
    ordinaryBoard.count = 2; ordinaryBoard.png = second
    ordinaryHook.captureCurrent { capturedOrder.append(2) }
    awaitStallCheck { deliveries.count == 2 }
    check(capturedOrder.isEmpty, "second copy arrives while the first capture is still pending")
    deliveries.forEach { $0() }
    expectEqual(capturedOrder, [1, 2])
    let ordinaryRows = try ordinaryStore.list()
    expectEqual(ordinaryModel.records.map(\.id), ordinaryRows.map(\.id))
    expectEqual(try ordinaryStore.representations(id: ordinaryRows[0].id), [[Representation(type: "public.png", data: second)]])
    expectEqual(try ordinaryStore.representations(id: ordinaryRows[1].id), [[Representation(type: "public.png", data: first)]])

    var exportJobs: [() -> Void] = []
    var staleCopies = 0
    let cancelled = ShotSession(prepareWork: { { Data([7]) } }, enqueue: { exportJobs.append($0) }, copy: { _, _ in staleCopies += 1; return true }, changeCount: { 0 }, contains: { _ in true })
    cancelled.begin(); cancelled.selected(); cancelled.copySelection(); cancelled.discard()
    let cancelledWork = try require(exportJobs.first)
    queue.async { cancelledWork() }
    var drained = false
    queue.async { DispatchQueue.main.async { drained = true } }
    awaitStallCheck { drained }
    expectEqual(staleCopies, 0)

    exportJobs.removeAll()
    var saved = 0
    var restored: Bool?
    var finishing: [Bool] = []
    let saving = ShotSession(prepareWork: { { Data([8]) } }, enqueue: { exportJobs.append($0) }, copy: { _, transient in check(!transient); return true }, changeCount: { 1 }, contains: { _ in true })
    saving.onClose = { restored = $0 }
    saving.onFinishing = { finishing.append($0) }
    saving.begin(); saving.selected()
    _ = saving.finish(reason: .save) { attempt in check(attempt.copied); saved += 1 }
    saving.suspend(reason: .regularApplication)
    _ = saving.finish(reason: .escape)
    saving.copySelection()
    expectEqual(exportJobs.count, 1)
    let saveWork = exportJobs.removeFirst()
    queue.async { saveWork() }
    awaitStallCheck { saved == 1 }
    check(!saving.isOpen && restored == false, "save survives suspension without reactivating the previous app")
    expectEqual(finishing, [true, false])

    let editor = ShotEditorView(image: image, size: CGSize(width: 720, height: 300), scale: 1, state: ShotState(selection: CGRect(x: 50, y: 150, width: 620, height: 100)))
    let toolbar = try require(editor.subviews.first { $0 is NSVisualEffectView })
    let controls = toolbar.subviews.compactMap { $0 as? NSControl }
    editor.beginText(at: CGPoint(x: 80, y: 180), value: "pending text")
    editor.exporting = true
    editor.commitText()
    check(!controls.isEmpty && controls.allSatisfy { !$0.isEnabled }, "committing text cannot unlock controls during final export")
    let frozenState = editor.state
    var finishAttempts = 0
    editor.onFinish = { _ in finishAttempts += 1 }
    let mouse = try require(NSEvent.mouseEvent(with: .leftMouseDown, location: CGPoint(x: 10, y: 10), modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    editor.mouseDown(with: mouse)
    let undo = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0, context: nil, characters: "z", charactersIgnoringModifiers: "z", isARepeat: false, keyCode: 6))
    editor.keyDown(with: undo)
    expectEqual(finishAttempts, 0)
    expectEqual(editor.state.selection, frozenState.selection)
    expectEqual(editor.state.annotations.count, frozenState.annotations.count)
    editor.exporting = false
    check(controls.contains { $0.isEnabled }, "failed final export restores editor controls")
}
