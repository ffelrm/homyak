import AppKit
import ClipboardModule

@MainActor func waitForHistorySearch(_ model: HistoryModel, file: StaticString = #fileID, line: UInt = #line) throws {
    let deadline = Date().addingTimeInterval(5)
    while model.searchPending && Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.005))
    }
    if model.searchPending {
        check(false, "search timed out", file: file, line: line)
        throw CheckFailure()
    }
}

@MainActor func historySearchChecks() throws {
    _ = NSApplication.shared
    let store = try makeStore()
    let text = String(repeating: "🧭", count: 4010) + " Проверки Café"
    let long = try insert(store, text, now: 1)
    let pin = try insert(store, "hello world", now: 2)
    try store.setPinned(id: pin, true)
    let snippet = try store.saveSnippet(title: "Ответ", text: String(repeating: "я", count: 5000) + " готов", hotkey: nil)
    let model = HistoryModel(store: store)
    model.records = try store.list()
    model.snippets = try store.snippets()
    var pasted = false
    let panel = HistoryPanelRendering(model: model, visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                                      onPaste: { _, _ in pasted = true })
    defer { panel.window.orderOut(nil) }
    func search(_ query: String) throws {
        panel.search(query)
        try waitForHistorySearch(model)
        expectEqual(model.query, query)
    }
    panel.search("missing")
    check(model.searchPending && !panel.isReady)
    check(panel.selectedRowKeys.isEmpty, "no stale selection while searching")
    let enter = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: panel.window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
    panel.handleKeyEvent(enter)
    check(!pasted)
    try search("CAFE проверки")
    expectEqual(panel.rowKeys, ["c:\(long)"])
    try search("ghjdthrb")
    expectEqual(panel.rowKeys, ["h:Другая раскладка · проверки", "c:\(long)"])
    func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
    let controls = views(try require(panel.window.contentView))
    expectEqual(controls.compactMap { $0 as? NSSearchField }.first?.stringValue, "ghjdthrb")
    let preview = try require(controls.compactMap { $0 as? NSTextView }.first { $0.string == text })
    let offset = (text as NSString).range(of: "Проверки").location
    expectEqual(preview.attributedString().attribute(.font, at: offset, effectiveRange: nil) as? NSFont,
                NSFont.systemFont(ofSize: 13, weight: .semibold))
    try search("руддщ")
    expectEqual(panel.selectedRowKeys, ["c:\(pin)"])
    panel.selectTab(.pinned)
    expectEqual(panel.selectedRowKeys, ["c:\(pin)"])
    panel.selectTab(.recent)
    try search("ответ готов")
    expectEqual(panel.selectedRowKeys, ["s:\(snippet)"])
    try search("ujnjd")
    expectEqual(panel.selectedRowKeys, ["s:\(snippet)"])
    try search("ghjdthrb")
    let exact = try insert(store, "ghjdthrb", now: 3)
    model.records = try store.list()
    try waitForHistorySearch(model)
    check(panel.rowKeys == ["c:\(exact)"], "literal matches take priority across all groups")
    panel.search("hello")
    panel.search("no-such-text")
    panel.search("")
    check(!model.searchPending)
    RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    expectEqual(panel.rowKeys, ["c:\(exact)", "c:\(long)"])
    panel.search("ghjdthrb")
    panel.window.orderOut(nil)
    check(!model.searchPending && model.query.isEmpty)
}
