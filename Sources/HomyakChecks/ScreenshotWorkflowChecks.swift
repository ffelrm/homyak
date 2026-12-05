import AppKit
import ClipboardModule
import HomyakCore
import ScreenshotModule

private final class ShotCheckPasteboard: ClipboardWatchPasteboard {
    var count = 0
    var png = Data()
    var types = ["public.png"]
    @MainActor func write(_ data: Data, transient: Bool) {
        let item = ShotRenderer.pasteboardItem(png: data, transient: transient)
        png = item.data(forType: .png) ?? Data()
        types = item.types.map(\.rawValue)
        count += 1
    }
    func candidate() -> ClipboardReadCandidate {
        let data = png
        return ClipboardReadCandidate(types: [types], boardTypes: Set(types)) { _, type in type == "public.png" ? data : Data() }
    }
}

@MainActor func screenshotWorkflowChecks(image: CGImage) throws {
    let suite = "local.pult.shot-workflow.\(UUID().uuidString)"
    let defaults = try require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = HomyakSettings(defaults: defaults)
    let store = try makeStore()
    let model = HistoryModel(store: store)
    let board = ShotCheckPasteboard()
    let hook = ClipboardHistoryHook()
    let watcher = ClipboardWatcher(settings: settings, model: model, board: board, quiet: QuietPasteboard(), historyHook: hook, now: { 100 }, wallNow: { 1_800_000_000 }, source: { "local.pult" }, enqueue: { $0() }, deliver: { $0() })
    defer { watcher.stop() }
    let size = CGSize(width: 50, height: 40)
    let area = CGRect(x: 5, y: 5, width: 30, height: 25)
    func key(_ flags: NSEvent.ModifierFlags) throws -> NSEvent {
        try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil, characters: "c", charactersIgnoringModifiers: "c", isARepeat: false, keyCode: 8))
    }
    func mouse(_ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
        try require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }
    for flags: NSEvent.ModifierFlags in [.control, .command] {
        for variant in 0..<20 {
            try store.clearUnpinned()
            let editor = ShotEditorView(image: image, size: size, scale: 2, dimLevel: settings.screenshotDimLevel)
            var writes = 0, historyExports = 0
            let session = ShotSession(prepare: {
                editor.commitText()
                return try ShotRenderer.png(ShotRenderer.result(image, state: editor.state, size: size, scale: 2))
            }, copy: { data, transient in
                writes += 1
                board.write(data, transient: transient)
                return true
            }, changeCount: { board.count }, contains: { board.png == $0 }, captureHistory: { png, count in
                historyExports += 1
                return hook.captureScreenshot(sourceBundleID: "test.origin", changeCount: count, png: png)
            })
            editor.onSelected = { session.selected(); session.copySelection() }
            editor.onFinish = { _ = session.finish(reason: $0) }
            session.begin()
            editor.keyDown(with: try key(flags))
            check(session.isOpen && writes == 0, "copy before selection has no action")
            editor.mouseDown(with: try mouse(.leftMouseDown, area.origin))
            editor.mouseDragged(with: try mouse(.leftMouseDragged, CGPoint(x: area.maxX, y: area.maxY)))
            editor.mouseUp(with: try mouse(.leftMouseUp, CGPoint(x: area.maxX, y: area.maxY)))
            expectEqual(writes, 1)
            expectEqual(historyExports, 0)
            expectEqual(Set(board.types), Set(["public.png", "org.nspasteboard.TransientType"]))
            watcher.poll()
            check(try store.list().isEmpty, "provisional screenshot never enters history through polling")
            let raw = board.png
            let rep = try require(NSBitmapImageRep(data: raw))
            expectEqual(rep.pixelsWide, 60); expectEqual(rep.pixelsHigh, 50)
            let change = variant % 5
            switch change {
            case 1:
                editor.history.commit(ShotState(selection: area, annotations: [ShotAnnotation(tool: .rectangle, points: [CGPoint(x: 8, y: 8), CGPoint(x: 28, y: 22)])]))
            case 2:
                editor.beginText(at: CGPoint(x: 8, y: 8), value: "Test")
            case 3:
                editor.history.commit(ShotState(selection: CGRect(x: 5, y: 5, width: 25, height: 20)))
            case 4:
                editor.history.commit(ShotState(selection: area, annotations: [ShotAnnotation(tool: .blur, points: [CGPoint(x: 8, y: 8), CGPoint(x: 28, y: 22)])]))
            default: break
            }
            if variant >= 10 { board.write(Data([9]), transient: false) }
            if variant % 10 >= 5 {
                let other = ShotEditorView(image: image, size: size, scale: 2)
                other.otherScreenEditing = true
                other.onFinish = editor.onFinish
                other.keyDown(with: try key(flags))
            } else {
                editor.keyDown(with: try key(flags))
            }
            check(!session.isOpen, "copy closes editor")
            expectEqual(writes, 2)
            expectEqual(historyExports, 1)
            expectEqual(board.types, ["public.png"])
            watcher.poll()
            _ = session.finish()
            expectEqual(historyExports, 1)
            let rows = try store.list()
            expectEqual(rows.count, 1)
            let expected = try ShotRenderer.png(ShotRenderer.result(image, state: editor.state, size: size, scale: 2))
            expectEqual(board.png, expected)
            let stored = try store.representations(id: try require(rows.first).id)
            expectEqual(stored, [[Representation(type: "public.png", data: expected)]])
            if change == 2 { expectEqual(editor.state.annotations.last?.text, "Test") }
            if change != 0 { check(board.png != raw) }
        }
    }
    for reason: ShotFinishReason in [.done, .escape, .returnKey, .outside, .save, .settings] {
        try store.clearUnpinned()
        let png = try ShotRenderer.png(image)
        var writes = 0, historyExports = 0
        let session = ShotSession(prepare: { png }, copy: { data, transient in
            writes += 1; board.write(data, transient: transient)
            return true
        }, changeCount: { board.count }, contains: { board.png == $0 }, captureHistory: { png, count in
            historyExports += 1
            return hook.captureScreenshot(sourceBundleID: "test.origin", changeCount: count, png: png)
        })
        session.begin(); session.selected(); session.copySelection()
        check(try store.list().isEmpty); expectEqual(historyExports, 0)
        board.write(Data([9]), transient: false)
        _ = session.finish(reason: reason)
        check(board.png == png && writes == 2, "external clipboard replacement is restored on completion")
        expectEqual(board.types, ["public.png"])
        _ = session.finish(reason: reason)
        expectEqual(historyExports, 1); expectEqual(writes, 2)
        check(try store.list().count == 1, "clipboard restoration does not duplicate history")
    }
    for rejectedBy in ["pause", "limit", "history budget", "no watcher"] {
        try store.clearUnpinned()
        var png = try ShotRenderer.png(image)
        if rejectedBy == "pause" { settings.recordingPaused = true }
        if rejectedBy == "limit" { settings.maxClipMegabytes = 1 }
        if rejectedBy == "history budget" { settings.maxHistoryMegabytes = 1 }
        if rejectedBy == "limit" || rejectedBy == "history budget" { png.append(Data(repeating: 0, count: 1024 * 1024)) }
        let exportHook = rejectedBy == "no watcher" ? ClipboardHistoryHook() : hook
        var historyExports = 0
        let session = ShotSession(prepare: { png }, copy: { data, transient in
            board.write(data, transient: transient); return true
        }, changeCount: { board.count }, contains: { board.png == $0 }, captureHistory: { png, count in
            historyExports += 1
            return exportHook.captureScreenshot(sourceBundleID: "test.origin", changeCount: count, png: png)
        })
        session.begin(); session.selected(); session.copySelection()
        expectEqual(historyExports, 0)
        check(try store.list().isEmpty, "history export is deferred until completion")
        settings.recordingPaused = false; settings.maxClipMegabytes = 20; settings.maxHistoryMegabytes = 512
        var registration: UUID?
        if rejectedBy == "no watcher" {
            registration = exportHook.registerScreenshot { source, count, png in hook.captureScreenshot(sourceBundleID: source, changeCount: count, png: png) }
        }
        _ = session.finish()
        check(try store.list().count == 1, "completion uses current history limits and registration")
        expectEqual(historyExports, 1)
        if let registration { exportHook.unregister(registration) }
    }
    try store.clearUnpinned()
    let racePNG = try ShotRenderer.png(image)
    var replaceDuringCopy = true
    var raceExports = 0
    let race = ShotSession(prepare: { racePNG }, copy: { data, transient in
        board.write(data, transient: transient)
        if replaceDuringCopy { board.write(Data([8]), transient: false) }
        return true
    }, changeCount: { board.count }, contains: { board.png == $0 }, captureHistory: { png, count in
        raceExports += 1
        return hook.captureScreenshot(sourceBundleID: "test.origin", changeCount: count, png: png)
    })
    race.begin(); race.selected(); race.copySelection()
    check(!hook.captureScreenshot(sourceBundleID: "test.origin", changeCount: board.count - 1, png: racePNG), "screenshot hook rejects a replaced clipboard count")
    check(!hook.captureScreenshot(sourceBundleID: "test.origin", changeCount: board.count, png: racePNG), "screenshot hook rejects foreign bytes even if a later count was observed")
    check(try store.list().isEmpty, "foreign clipboard replacement during export is never attributed to screenshot source")
    _ = race.finish()
    check(race.isOpen); expectEqual(raceExports, 0)
    replaceDuringCopy = false
    _ = race.finish()
    check(board.png == racePNG, "clipboard ownership cannot be acquired from another process's write")
    check(try store.list().count == 1, "only the confirmed screenshot export enters history")
    expectEqual(raceExports, 1)
    try screenshotSourcePrivacyChecks(image: image)
    var value = Data([1]), writes = 0, succeeds = false
    let retry = ShotSession(prepare: { value }, copy: { _, _ in writes += 1; return succeeds }, changeCount: { writes }, contains: { _ in true })
    retry.begin(); retry.selected()
    check(retry.copySelection()?.copied == false)
    succeeds = true
    check(retry.copySelection()?.copied == true)
    _ = retry.finish()
    expectEqual(writes, 3)
    retry.begin(); retry.selected(); retry.copySelection()
    value = Data([2]); _ = retry.finish()
    expectEqual(writes, 5)
}

@MainActor private func screenshotSourcePrivacyChecks(image: CGImage) throws {
    for delay in [0.2, 2.0] {
        let suite = "local.pult.shot-origin.\(UUID().uuidString)"
        let defaults = try require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = HomyakSettings(defaults: defaults)
        settings.excludedBundleIDs = ["test.excluded"]
        let store = try makeStore()
        let model = HistoryModel(store: store)
        let board = ShotCheckPasteboard()
        let hook = ClipboardHistoryHook()
        var clock = 0.0
        var source: String? = "test.excluded"
        let watcher = ClipboardWatcher(settings: settings, model: model, board: board, quiet: QuietPasteboard(), historyHook: hook, now: { clock }, wallNow: { 1_800_000_000 }, source: { source }, enqueue: { $0() }, deliver: { $0() })
        defer { watcher.stop() }
        watcher.start()
        source = "local.pult"
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
        clock = delay
        let png = try ShotRenderer.png(image)
        var historyExports = 0
        let session = ShotSession(prepare: { png }, copy: { data, transient in
            board.write(data, transient: transient); return true
        }, changeCount: { board.count }, contains: { board.png == $0 }, captureHistory: { png, count in
            historyExports += 1
            return hook.captureScreenshot(sourceBundleID: "test.excluded", changeCount: count, png: png)
        })
        session.begin(); session.selected(); session.copySelection()
        watcher.poll()
        check(try store.list().isEmpty); expectEqual(historyExports, 0)
        _ = session.finish()
        check(!session.isOpen); expectEqual(board.types, ["public.png"])
        expectEqual(historyExports, 1)
        clock += 3
        watcher.poll()
        check(try store.list().isEmpty, "timer cannot capture a rejected screenshot changeCount")
        check(model.records.isEmpty)
        board.write(png, transient: false)
        check(hook.captureScreenshot(sourceBundleID: "test.allowed", changeCount: board.count, png: png), "explicit allowed source bypasses previous application's transient exclusion")
        let rows = try store.list()
        check(rows.count == 1 && rows.first?.source == "test.allowed", "history records the originating application, not Homyak")
    }
}
