import AppKit
import ClipboardModule
import HomyakCore
import HomyakSettingsUI

@MainActor func settingsSelectionChecks() throws {
    _ = NSApplication.shared
    let suite = "local.pult.settings-selection.\(UUID().uuidString)"
    let defaults = try require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = HomyakSettings(defaults: defaults)
    let store = try makeStore()
    try store.saveSnippet(title: "Template", text: "Text", hotkey: nil, now: 1_800_000_000)
    let clipboard = ClipboardModule(settings: settings, store: store, observesPasteboard: false, hotkeys: HotkeyCenter(register: { _ in true }, unregister: { _ in }))
    clipboard.model.snippets = try store.snippets()
    settings.excludedBundleIDs = ["local.pult.fixture", "local.pult.second"]
    settings.layoutExcludedBundleIDs = ["local.pult.fixture", "local.pult.second"]
    settings.layoutVocabulary.add("vexora", action: .convert)
    settings.layoutVocabulary.add("zebra", action: .convert)
    defer { settings.layoutVocabulary.flush() }
    let applications = ["local.pult.fixture": SettingsApplication(name: "Fixture", icon: NSImage(size: NSSize(width: 16, height: 16))),
                        "local.pult.second": SettingsApplication(name: "Second", icon: NSImage(size: NSSize(width: 16, height: 16)))]
    var additions: [SettingsList] = []
    let view = SettingsView(settings: settings, clipboard: clipboard, applications: applications, presentListAddition: { additions.append($0) })
    func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
    for (section, column, actionID) in [("clipboard", "snippet", ""), ("clipboard", "bundle", "applicationExclusionActions"), ("layout", "bundle", "applicationExclusionActions"), ("layout", "word", "layoutWordActions")] {
        view.selectSection(section)
        let children = descendants(view)
        let table = try require(children.compactMap { $0 as? NSTableView }.first { $0.tableColumns.first?.identifier.rawValue == column })
        let buttons = column == "snippet" ? children.compactMap { $0 as? NSButton }.filter { ["Изменить…", "Удалить"].contains($0.title) } : []
        let actions = children.compactMap { $0 as? NSStackView }.first { $0.identifier?.rawValue == actionID }
        let listButtons = actions?.arrangedSubviews.compactMap { $0 as? NSButton } ?? []
        if column == "snippet" { expectEqual(buttons.count, 2) }
        else {
            expectEqual(listButtons.count, 2)
            expectEqual(try require(actions).spacing, 0)
            view.layoutSubtreeIfNeeded()
            for button in listButtons {
                check(!button.isBordered)
                expectEqual(button.frame.size, NSSize(width: 22, height: 22))
            }
            expectEqual(listButtons[0].frame.maxX, listButtons[1].frame.minX)
        }
        check(table.numberOfRows > 0, "selection fixture contains a row")
        expectEqual(table.rowHeight, 24)
        expectEqual(table.selectionHighlightStyle, .regular)
        if column == "word" {
            check(!table.usesAlternatingRowBackgroundColors, "layout words: empty area below the last row has no stripes")
            for row in 0..<2 {
                let rowView = NSTableRowView()
                table.delegate?.tableView?(table, didAdd: rowView, forRow: row)
                expectEqual(rowView.backgroundColor, NSColor.alternatingContentBackgroundColors[row % 2])
            }
        }
        for selected in [false, true, false] {
            if selected { table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false) }
            else { table.deselectAll(nil) }
            for button in buttons { check(button.isEnabled == selected, "\(section): \(button.title) follows selection") }
            if !listButtons.isEmpty {
                check(listButtons[0].isEnabled, "\(section): add button stays enabled")
                check(listButtons[1].isEnabled == selected, "\(section): remove button follows selection")
            }
        }
        if !listButtons.isEmpty {
            let list: SettingsList = column == "word" ? .layoutWords : section == "clipboard" ? .clipboardApplications : .layoutApplications
            func entries() -> [String] {
                switch list {
                case .clipboardApplications: return settings.excludedBundleIDs
                case .layoutApplications: return settings.layoutExcludedBundleIDs
                case .layoutWords: return settings.layoutVocabulary.rules.map(\.word)
                }
            }
            let original = entries()
            func send(_ index: Int) throws {
                let button = listButtons[index]
                let action = try require(button.action)
                let target = try require(button.target)
                check(NSApp.sendAction(action, to: target, from: button), "\(list): button target/action dispatched")
            }
            try send(1)
            expectEqual(entries(), original)
            expectEqual(table.numberOfRows, original.count)
            try send(0)
            expectEqual(additions, [list])
            expectEqual(entries(), original)
            additions.removeAll()
            table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
            try send(1)
            expectEqual(entries(), [original[0]])
            expectEqual(table.numberOfRows, 1)
            table.deselectAll(nil)
            check(!listButtons[1].isEnabled, "\(list): removal disabled after deselection")
            try send(1)
            expectEqual(entries(), [original[0]])
        }
    }
    let unavailable = SettingsView(settings: settings, clipboard: nil, applications: applications)
    unavailable.selectSection("clipboard")
    for button in descendants(unavailable).compactMap({ $0 as? NSButton }).filter({ ["Изменить…", "Удалить"].contains($0.title) }) {
        check(!button.isEnabled, "unavailable snippets have no row actions")
    }
}
