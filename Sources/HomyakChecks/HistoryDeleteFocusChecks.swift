import AppKit
import ClipboardModule

@MainActor func historyDeleteFocusChecks() throws {
    let store = try makeStore()
    let clip = try insert(store, "Ответ из истории", now: 1)
    let snippet = try store.saveSnippet(title: "Ответ", text: "Спасибо", hotkey: nil, now: 2)
    let queue = DispatchQueue(label: "history.delete.test")
    let model = HistoryModel(store: store, workQueue: queue)
    model.records = try store.list()
    model.snippets = try store.snippets()
    let panel = HistoryPanelRendering(model: model, visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 900))
    defer { panel.window.orderOut(nil) }
    func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
    let controls = views(try require(panel.window.contentView))
    let search = try require(controls.compactMap { $0 as? NSSearchField }.first)
    let table = try require(controls.compactMap { $0 as? NSTableView }.first)
    func deleteKey(repeated: Bool = false) throws -> NSEvent {
        try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 0, windowNumber: panel.window.windowNumber, context: nil, characters: "\u{7f}",
            charactersIgnoringModifiers: "\u{7f}", isARepeat: repeated, keyCode: 51))
    }
    var confirmations = 0
    var confirm = false
    panel.setDeletionConfirmation { alert in
        confirmations += 1
        expectEqual(alert.buttons.first?.title, "Отмена")
        expectEqual(alert.buttons.first?.keyEquivalent, "\r")
        check(alert.buttons.last?.hasDestructiveAction == true)
        return confirm
    }
    panel.search("Спасибо")
    expectEqual(panel.selectedRowKeys, ["s:\(snippet)"])
    check(panel.window.makeFirstResponder(search))
    check(try !panel.handleKeyEvent(deleteKey()), "search editor keeps Command-Delete")
    panel.search("Ответ")
    panel.select(ids: [clip])
    check(try !panel.handleKeyEvent(deleteKey()), "selected clip is safe too")
    expectEqual(confirmations, 0)
    check(panel.window.makeFirstResponder(table))
    let indices = panel.rowKeys.indices.filter { !panel.rowKeys[$0].hasPrefix("h:") }
    table.selectRowIndexes(IndexSet(indices), byExtendingSelection: false)
    expectEqual(panel.selectedRowKeys.count, 2)
    check(try panel.handleKeyEvent(deleteKey(repeated: true)))
    expectEqual(confirmations, 0)
    check(try panel.handleKeyEvent(deleteKey()))
    expectEqual(confirmations, 1)
    queue.sync {}
    expectEqual(try store.list().count, 1)
    expectEqual(try store.snippets().count, 1)

    // A new clip may replace the selected one while the confirmation is open.
    try store.delete(id: clip)
    expectEqual(try insert(store, "Другая запись", now: 3), clip)
    confirm = true
    let item = try require(panel.rowMenu()?.items.last)
    check(NSApp.sendAction(try require(item.action), to: item.target, from: item))
    expectEqual(confirmations, 2)
    queue.sync {}
    expectEqual(try store.list().first?.text, "Другая запись")
    check(try store.snippets().isEmpty)
}
