import AppKit
import ClipboardModule
import HomyakCore
import HomyakSettingsUI

@MainActor func focusedPasteChecks() throws {
    _ = NSApplication.shared
    // Opaque identities only. No AX queries, real clipboard writes or generated keystrokes.
    let field = AXUIElementCreateApplication(getpid())
    let original = PasteFocus.element(field, textInput: true)
    let other = PasteFocus.element(AXUIElementCreateSystemWide(), textInput: true)
    check(original.allowsPaste(current: .element(field, textInput: true)))
    check(!original.allowsPaste(current: other), "same app, different focus")
    check(!original.allowsPaste(current: .unavailable))
    check(!original.allowsPaste(current: .permissionRequired))
    check(!PasteFocus.permissionRequired.allowsPaste(current: original))
    check(PasteFocus.unavailable.allowsPaste(current: .unavailable), "explicit paste still has the PID guard")
    let suite = "local.pult.focused-paste.\(UUID().uuidString)"
    let defaults = try require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = HomyakSettings(defaults: defaults)
    check(!settings.pasteOnSingleClick)
    let preferences = SettingsView(settings: settings, clipboard: nil, permissionState: {
        SettingsPermissionState(screenCapture: false, inputMonitoring: false, accessibility: false)
    })
    preferences.selectSection("clipboard")
    func views(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(views) }
    let toggle = try require(views(preferences).compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == "pasteOnSingleClick" })
    expectEqual(toggle.state, .off)
    let store = try makeStore()
    let first = try insert(store, "first", now: 100)
    let second = try insert(store, "second", now: 101)
    let model = HistoryModel(store: store)
    model.records = try store.list()
    var pastes: [[Int64]] = [], copies: [[Int64]] = []
    let rendering = HistoryPanelRendering(model: model, visibleFrame: CGRect(x: 0, y: 0, width: 1024, height: 640),
        destinationName: "Почта", onPaste: { ids, _ in pastes.append(ids) }, onCopy: { copies.append($0) }, settings: settings)
    let root = try require(rendering.window.contentView)
    let table = try require(views(root).compactMap { $0 as? NSTableView }.first)
    check(table.action == nil && table.doubleAction != nil)
    rendering.setPasteFocus(original)
    rendering.select(ids: [first])
    rendering.activateRow(table.selectedRow, single: false)
    expectEqual(pastes, [[first]])
    toggle.performClick(nil)
    check(HomyakSettings(defaults: defaults).pasteOnSingleClick)
    rendering.resetForOpening()
    check(table.action != nil && table.doubleAction != nil)
    rendering.select(ids: [first, second])
    rendering.activateRow(table.selectedRow, single: true)
    rendering.select(ids: [second])
    for flags: NSEvent.ModifierFlags in [.command, .shift, .control, .option] {
        rendering.activateRow(table.selectedRow, flags: flags, single: true)
    }
    rendering.activateRow(-1, single: true)
    check(copies.isEmpty && pastes == [[first]])
    rendering.activateRow(table.selectedRow, single: true)
    expectEqual(pastes, [[first], [second]])
    for focus in [PasteFocus.permissionRequired, .unavailable, .element(field, textInput: false)] {
        rendering.setPasteFocus(focus)
        rendering.select(ids: [first])
        root.layoutSubtreeIfNeeded()
        let buttons = views(root).compactMap { $0 as? NSButton }.filter { !$0.isHiddenOrHasHiddenAncestor }
        let permission = buttons.first { $0.title == "Открыть настройки" }
        expectEqual(permission != nil, focus == .permissionRequired)
        if let permission {
            let copy = try require(buttons.first { $0.title == "Копировать ↩" })
            let plain = try require(buttons.first { $0.title == "Только текст ⇧↩" })
            check(permission.action != nil && permission.isEnabled)
            check(permission.convert(permission.bounds, to: root).maxX < plain.convert(plain.bounds, to: root).minX)
            check(copy.isEnabled)
        }
        rendering.activateRow(table.selectedRow, single: true)
        if focus != .permissionRequired {
            RunLoop.current.run(until: Date().addingTimeInterval(NSEvent.doubleClickInterval + 0.1))
        }
    }
    expectEqual(copies, [[first], [first], [first]])
    expectEqual(pastes, [[first], [second]])
    rendering.setPasteFocus(.unavailable)
    rendering.activateRow(table.selectedRow, single: true)
    rendering.activateRow(table.selectedRow, single: false)
    RunLoop.current.run(until: Date().addingTimeInterval(NSEvent.doubleClickInterval + 0.1))
    expectEqual(copies.count, 3)
    expectEqual(pastes, [[first], [second], [first]])
    rendering.setPasteFocus(original)
    rendering.select(ids: [second])
    check(!views(root).compactMap { $0 as? NSButton }.contains { $0.title == "Открыть настройки" && !$0.isHiddenOrHasHiddenAncestor })
    toggle.performClick(nil)
    rendering.resetForOpening()
    check(!settings.pasteOnSingleClick && table.action == nil && table.doubleAction != nil)
}
