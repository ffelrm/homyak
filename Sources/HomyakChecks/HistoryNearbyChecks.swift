import AppKit
import ClipboardModule
import HomyakCore

@MainActor func historyNearbyChecks() throws {
    func need<T>(_ value: T?, line: UInt = #line) throws -> T {
        check(value != nil, line: line)
        return try require(value)
    }
    _ = NSApplication.shared
    let suite = "local.pult.history-nearby.\(UUID().uuidString)"
    let defaults = try need(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = HomyakSettings(defaults: defaults)
    let store = try makeStore()
    let now = Date().timeIntervalSince1970
    let base = now - 10 * 86400
    var ids: [Int64] = []
    for index in 1...15 { ids.append(try insert(store, "Запись номер \(index)", now: base + Double(index) * 60)) }
    let secret = try insert(store, "glpat-" + String(repeating: "a", count: 20), now: base + 7.5 * 60)
    let secretRecord = try need(try store.list().first { $0.id == secret })
    check(secretRecord.expires.map { $0 < now } == true, "fixture secret is already expired")
    check(try insert(store, "Запись номер 3", now: now) == ids[2])
    try store.setPinned(id: ids[8], true)
    let model = HistoryModel(store: store)
    model.records = try store.list()
    let rendering = HistoryPanelRendering(model: model, visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 900), settings: settings)
    func key(_ code: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags) throws -> NSEvent {
        try need(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: rendering.window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }
    func clips(_ numbers: [Int]) -> [String] { ["h:Скопировано рядом"] + numbers.map { "c:\(ids[$0 - 1])" } }
    func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }

    rendering.search("номер 8")
    let searchRows = rendering.rowKeys
    expectEqual(searchRows, ["c:\(ids[7])"])
    rendering.select(ids: [ids[7]])
    check(rendering.handleKeyEvent(try key(15, "r", [.command])))
    expectEqual(model.nearbyID, ids[7])
    expectEqual(rendering.rowKeys, clips([13, 12, 11, 10, 9, 8, 7, 6, 5, 4, 3]))
    expectEqual(rendering.selectedRowKeys, ["c:\(ids[7])"])
    check(!rendering.rowKeys.contains("c:\(secret)"), "expired secret stays out of the neighbourhood")

    let root = try need(rendering.window.contentView)
    let table = try need(views(root).compactMap { $0 as? NSTableView }.first)
    root.layoutSubtreeIfNeeded()
    let recopied = try need(rendering.rowKeys.firstIndex(of: "c:\(ids[2])"))
    let cell = try need(table.view(atColumn: 0, row: recopied, makeIfNecessary: true))
    let texts = views(cell).compactMap { ($0 as? NSTextField)?.stringValue }
    check(texts.contains(historyTimeText(Date(timeIntervalSince1970: base + 3 * 60))), "nearby rows show the first copy time")
    check(!texts.contains(historyTimeText(Date(timeIntervalSince1970: now))), "nearby rows do not show the last use time")

    check(rendering.handleKeyEvent(try key(53, "\u{1b}", [])))
    expectEqual(model.nearbyID, nil)
    expectEqual(rendering.rowKeys, searchRows)
    expectEqual(rendering.selectedRowKeys, ["c:\(ids[7])"])

    rendering.search("")
    rendering.select(ids: [ids[14]])
    check(rendering.handleKeyEvent(try key(15, "к", [.command])), "Command-R works in the Russian layout")
    expectEqual(rendering.rowKeys, clips([15, 14, 13, 12, 11, 10]))
    rendering.select(ids: [ids[9]])
    check(rendering.handleKeyEvent(try key(15, "r", [.command])))
    expectEqual(rendering.rowKeys, clips([15, 14, 13, 12, 11, 10, 9, 8, 7, 6, 5]))
    expectEqual(rendering.selectedRowKeys, ["c:\(ids[9])"])
    rendering.select(ids: [ids[4]])
    let item = try need(rendering.rowMenu()?.items.first { $0.title == "Показать рядом" })
    expectEqual(item.keyEquivalent, "r")
    expectEqual(item.keyEquivalentModifierMask, [.command])
    check(NSApp.sendAction(try need(item.action), to: item.target, from: item))
    expectEqual(rendering.rowKeys, clips([10, 9, 8, 7, 6, 5, 4, 3, 2, 1]))
    expectEqual(rendering.selectedRowKeys, ["c:\(ids[4])"])

    rendering.search("номер")
    expectEqual(model.nearbyID, nil)
    check(!rendering.rowKeys.contains("h:Скопировано рядом"), "editing the search leaves the neighbourhood")
    rendering.select(ids: [ids[4]])
    check(rendering.handleKeyEvent(try key(15, "r", [.command])))
    rendering.selectTab(.pinned)
    expectEqual(model.nearbyID, nil)
    check(!rendering.rowKeys.contains("h:Скопировано рядом"), "switching tabs leaves the neighbourhood")

    rendering.selectTab(.recent)
    rendering.search("")
    rendering.select(ids: [ids[4]])
    check(rendering.handleKeyEvent(try key(15, "r", [.command])))
    try store.delete(id: ids[4])
    model.records = try store.list()
    expectEqual(model.nearbyID, nil)
    check(!rendering.rowKeys.contains("h:Скопировано рядом"), "deleting the anchor leaves the neighbourhood")
}
