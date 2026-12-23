import AppKit
import ClipboardModule
import HomyakCore
import HomyakSettingsUI

@MainActor func historyInteractionChecks() throws {
    _ = NSApplication.shared
    try historyScrollHoverChecks()
    try historyPreviewChecks()
    let suite = "local.pult.history-interaction.\(UUID().uuidString)"
    let defaults = try require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(21, forKey: "retentionDays")
    let settings = HomyakSettings(defaults: defaults)
    expectEqual(settings.appearance, .system)
    expectEqual(settings.retentionDays, 21)
    for value in HomyakAppearance.allCases {
        settings.appearance = value
        expectEqual(HomyakSettings(defaults: defaults).appearance, value)
    }
    defaults.set("unknown", forKey: "appearance")
    expectEqual(settings.appearance, .system)
    let previousAppearance = NSApp.appearance
    defer { NSApp.appearance = previousAppearance }
    for (value, name) in [(HomyakAppearance.light, NSAppearance.Name.aqua), (.dark, .darkAqua)] {
        value.apply()
        expectEqual(NSApp.appearance?.name, name)
    }
    HomyakAppearance.system.apply()
    check(NSApp.appearance == nil)
    var permissions = SettingsPermissionState(screenCapture: false, inputMonitoring: false, accessibility: false)
    let settingsView = SettingsView(settings: settings, clipboard: nil, permissionState: { permissions })
    func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
    let choice = try require(views(settingsView).compactMap { $0 as? NSPopUpButton }.first { $0.identifier?.rawValue == "appearanceChoice" })
    settings.appearance = .light
    expectEqual(choice.titleOfSelectedItem, "Светлое")
    let settingsWindow = NSWindow(contentRect: settingsView.frame, styleMask: [.titled], backing: .buffered, defer: false)
    settingsWindow.isReleasedWhenClosed = false
    settingsWindow.contentView = settingsView
    for appearance in [NSAppearance.Name.aqua, .darkAqua] {
        settingsWindow.appearance = NSAppearance(named: appearance)
        for mask in Array(0..<8) + [0] {
            let granted = [mask & 1 != 0, mask & 2 != 0, mask & 4 != 0]
            permissions = SettingsPermissionState(screenCapture: granted[0], inputMonitoring: granted[1], accessibility: granted[2])
            settingsView.selectSection("general")
            NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: settingsWindow)
            settingsView.layoutSubtreeIfNeeded()
            let grid = try require(views(settingsView).compactMap { $0 as? NSGridView }.first { $0.identifier?.rawValue == "settingsPermissions" })
            for row in 0..<3 {
                let status = try require(grid.cell(atColumnIndex: 1, rowIndex: row).contentView)
                let text = try require(views(status).compactMap { $0 as? NSTextField }.first)
                expectEqual(text.stringValue, granted[row] ? "Выдано" : "Не выдано")
                let button = grid.cell(atColumnIndex: 2, rowIndex: row).contentView as? NSButton
                if granted[row] {
                    check(button == nil, "granted permission has no settings button after grid insertion, attachment and refresh")
                } else {
                    let button = try require(button)
                    expectEqual(button.title, "Открыть настройки")
                    expectEqual(button.controlSize, NSControl.ControlSize.small)
                    check(!button.isHiddenOrHasHiddenAncestor)
                }
            }
            expectEqual(views(grid).compactMap { $0 as? NSButton }.filter { $0.action.map(NSStringFromSelector) == "openPermission:" }.count, granted.filter { !$0 }.count)
        }
        for section in SettingsView.sections {
            settingsView.selectSection(section.0)
            settingsView.layoutSubtreeIfNeeded()
            for control in views(settingsView).compactMap({ $0 as? NSControl }) where control is NSTextField || control is NSButton {
                let heading = control.identifier?.rawValue == "settingsSectionHeading"
                let font = try require(control.font)
                let size: CGFloat = control.identifier?.rawValue == "settingsNote" ? 12 : 13
                let expected = NSFont.systemFont(ofSize: size, weight: heading ? .semibold : .regular)
                check(font.pointSize == size && NSFontManager.shared.weight(of: font) == NSFontManager.shared.weight(of: expected), "attached settings controls share size and weight in both themes")
            }
        }
    }
    settingsView.selectSection("general")
    choice.selectItem(at: 2)
    NSApp.sendAction(try require(choice.action), to: choice.target, from: choice)
    expectEqual(settings.appearance, .dark)

    let store = try makeStore()
    let pinned = try insert(store, "Закреплённая запись", now: 100)
    try store.setPinned(id: pinned, true)
    let recent = try insert(store, "Недавняя запись", now: 101)
    let clean = try insert(store, "https://example.org/article?chapter=2", now: 102)
    let tracking = try insert(store, "Ссылка https://example.org/article?utm_source=mail&chapter=2", now: 103)
    let model = HistoryModel(store: store)
    model.records = try store.list()
    let rendering = HistoryPanelRendering(model: model, visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 900), settings: settings)
    rendering.window.appearance = NSAppearance(named: .darkAqua)
    expectEqual(rendering.window.appearance?.name, NSAppearance.Name.darkAqua)
    rendering.window.appearance = nil
    let root = try require(rendering.window.contentView)
    let table = try require(views(root).compactMap { $0 as? NSTableView }.first)
    root.layoutSubtreeIfNeeded()
    let tabs = try require(views(root).first { $0.identifier?.rawValue == "historyTabBar" })
    for tab in [HistoryTab.pinned, .recent] {
        let button = try require(views(tabs).compactMap { $0 as? NSButton }.first { $0.tag == tab.rawValue })
        let point = NSPoint(x: button.bounds.midX, y: button.bounds.midY)
        let hit = try require(button.hitTest(button.convert(point, to: button.superview)))
        check(hit === button || hit.isDescendant(of: button))
        button.performClick(nil)
        expectEqual(model.tab, tab)
    }
    func waitForPin(_ id: Int64, _ value: Bool) throws {
        let deadline = Date().addingTimeInterval(3)
        repeat { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        while model.records.first(where: { $0.id == id })?.pinned != value && Date() < deadline
        expectEqual(model.records.first(where: { $0.id == id })?.pinned, value)
        expectEqual(try store.list().first { $0.id == id }?.pinned, value)
    }
    func rowButton(_ identifier: String) throws -> NSButton {
        root.layoutSubtreeIfNeeded()
        let cell = try require(table.view(atColumn: 0, row: table.selectedRow, makeIfNecessary: true))
        return try require(views(cell).compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == identifier })
    }
    func press(_ button: NSButton) throws {
        check(NSApp.sendAction(try require(button.action), to: button.target, from: button))
    }
    rendering.selectTab(.pinned)
    rendering.select(ids: [pinned])
    let originalIndex = table.selectedRow
    let originalTrashFrame = try rowButton("historyDelete").frame
    let pin = try rowButton("historyPin")
    let hitPoint = pin.convert(NSPoint(x: -3, y: pin.bounds.midY), to: pin.superview?.superview)
    check(pin.superview?.hitTest(hitPoint) === pin, "pin has a usable hit area around its twelve-point artwork")
    try press(pin)
    try waitForPin(pinned, false)
    expectEqual(table.selectedRow, originalIndex)
    expectEqual(model.filtered.map(\.id), [pinned])
    rendering.resetForOpening()
    rendering.selectTab(.pinned)
    rendering.select(ids: [pinned])
    expectEqual(model.filtered.map(\.id), [pinned])
    let restore = try rowButton("restorePin")
    check(!restore.isHidden && restore.title == "Вернуть")
    expectEqual(restore.toolTip, "Вернуть закрепление — до закрытия окна")
    let pendingTrash = try rowButton("historyDelete")
    let pendingCell = try require(pendingTrash.superview)
    expectEqual(pendingTrash.frame, originalTrashFrame)
    check(abs(pendingTrash.frame.minX - restore.frame.maxX - 8) < 0.5, "restore sits eight points left of the permanent trash cell")
    let pendingDetail = try require(views(pendingCell).compactMap { $0 as? NSTextField }.first { $0.identifier?.rawValue == "historyTime" })
    let pendingRecord = try require(model.records.first { $0.id == pinned })
    expectEqual(pendingDetail.stringValue, "Откреплено · \(historyTimeText(Date(timeIntervalSince1970: pendingRecord.used)))")
    let pendingCheck = try require(views(pendingCell).first { $0.identifier?.rawValue == "selectionCheckmark" })
    check(!pendingCheck.frame.intersects(restore.frame), "pending multiselection checkmark stays clear of restore")
    let pendingTitle = try require(views(pendingCell).first { $0.identifier?.rawValue == "historyTitle" })
    table.deselectAll(nil)
    for (name, dark) in [(NSAppearance.Name.aqua, false), (.darkAqua, true)] {
        rendering.window.appearance = NSAppearance(named: name)
        rendering.setRowState(active: true, hoveredRow: originalIndex)
        let title = try require(pendingTitle as? NSTextField)
        let color = try require(title.attributedStringValue.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor)
        let palette = HistoryRowPalette.colors(dark: dark, selected: false, active: true, hovered: true)
        check(contrast(color, palette.background) >= 4.5, "pending hovered title retains text contrast")
        check(contrast(try require(pendingDetail.textColor), palette.background) >= 4.5, "pending hovered status retains text contrast")
    }
    rendering.window.appearance = nil
    rendering.select(ids: [pinned])
    check(!pendingTitle.frame.intersects(pendingTrash.frame.insetBy(dx: -6, dy: -6)), "pending title stays clear of delete hit area")
    try press(restore)
    try waitForPin(pinned, true)
    check(try rowButton("restorePin").isHidden)
    try press(rowButton("historyPin"))
    try waitForPin(pinned, false)
    NotificationCenter.default.post(name: .homyakScreenshotWillBegin, object: nil)
    check(rendering.screenshotInProgress)
    rendering.resignKeyForRendering()
    expectEqual(model.filtered.map(\.id), [pinned])
    NotificationCenter.default.post(name: .homyakScreenshotDidEnd, object: nil)
    check(!rendering.screenshotInProgress)
    check(model.filtered.isEmpty, "ending capture hides inactive history through its normal close path")
    for focusSequence in 0..<3 {
        rendering.resetForOpening()
        rendering.select(ids: [recent])
        try press(rowButton("historyPin"))
        try waitForPin(recent, true)
        NotificationCenter.default.post(name: .homyakScreenshotWillBegin, object: nil)
        if focusSequence != 2 {
            rendering.resignKeyForRendering()
            check(model.filtered.contains { $0.id == recent }, "capture preserves history on its first loss of focus")
            check(!rendering.screenshotInProgress, "WillBegin permits only one suppressed dismissal")
        }
        if focusSequence != 1 {
            let window = rendering.window
            window.delegate?.windowDidBecomeKey?(Notification(name: NSWindow.didBecomeKeyNotification, object: window))
            check(!rendering.screenshotInProgress, "returning to history clears capture suppression without DidEnd")
            check(model.filtered.contains { $0.id == recent }, "regaining focus keeps the current presentation")
        }
        rendering.resignKeyForRendering()
        check(!model.filtered.contains { $0.id == recent }, "missing DidEnd cannot suppress a later loss of focus in the same presentation")
        try store.setPinned(id: recent, false)
        model.records = try store.list()
    }
    rendering.resetForOpening()
    NotificationCenter.default.post(name: .homyakScreenshotWillBegin, object: nil)
    rendering.window.orderOut(nil)
    check(!rendering.screenshotInProgress, "closing history clears a capture with a missing DidEnd")
    rendering.resetForOpening()
    NotificationCenter.default.post(name: .homyakScreenshotWillBegin, object: nil)
    rendering.resetForOpening()
    check(!rendering.screenshotInProgress, "opening history clears stale capture state")
    rendering.selectTab(.recent)
    rendering.select(ids: [recent])
    try press(rowButton("historyPin"))
    try waitForPin(recent, true)
    rendering.resignKeyForRendering()
    check(!model.filtered.contains { $0.id == recent }, "missing DidEnd cannot suppress dismissal on the next opening")
    try store.setPinned(id: recent, false)
    model.records = try store.list()
    rendering.resetForOpening()
    rendering.select(ids: [recent])
    let recentOrder = model.filtered.map(\.id)
    try press(rowButton("historyPin"))
    try waitForPin(recent, true)
    expectEqual(model.filtered.map(\.id), recentOrder)
    check(try rowButton("historyPin").image != nil)
    try press(rowButton("historyPin"))
    try press(rowButton("historyPin"))
    try waitForPin(recent, true)
    rendering.window.orderOut(nil)
    check(!model.filtered.contains { $0.id == recent })
    rendering.resetForOpening()

    for id in [pinned, clean, tracking] {
        rendering.select(ids: [id])
        let items = try require(rendering.rowMenu()).items
        expectEqual(Array(items.prefix(4).map(\.title)), ["Вставить", "Вставить без форматирования", "Копировать", "Закрепить"])
        expectEqual(items.last?.title, "Удалить")
        expectEqual(items.last?.keyEquivalent, "\u{8}")
        expectEqual(items.last?.keyEquivalentModifierMask, [.command])
        check(items[items.count - 2].isSeparatorItem)
        expectEqual(items.contains { $0.title == "Убрать метки отслеживания" }, id == tracking)
        check(!items.contains { $0.title == "Текст с картинки" })
    }
    let themeButton = try require(views(root).compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == "historyAppearance" })
    expectEqual(themeButton.action.map(NSStringFromSelector), "showAppearanceMenu:")
    let menu = rendering.appearanceMenu()
    expectEqual(menu.items.map(\.title), ["Системное", "Светлое", "Тёмное"])
    expectEqual(menu.items.filter { $0.state == .on }.map(\.title), ["Тёмное"])
    let menuChoice = menu.items[0]
    NSApp.sendAction(try require(menuChoice.action), to: menuChoice.target, from: menuChoice)
    expectEqual(settings.appearance, .system)
    var settingsNotifications = 0
    let observer = NotificationCenter.default.addObserver(forName: .homyakOpenSettings, object: nil, queue: nil) { _ in settingsNotifications += 1 }
    defer { NotificationCenter.default.removeObserver(observer) }
    let gear = try require(views(root).compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == "openSettings" })
    expectEqual(gear.toolTip, "Настройки (⌘,)")
    try press(gear)
    func key(_ code: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags) throws -> NSEvent {
        try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: rendering.window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }
    check(rendering.handleKeyEvent(try key(43, ",", [.command])))
    check(rendering.handleKeyEvent(try key(43, ",", [.command, .capsLock])))
    expectEqual(settingsNotifications, 3)
    check(!rendering.handleKeyEvent(try key(22, "6", [.shift, .command])), "Shift-Command-6 passes to global capture")
    settings.screenshotHotkey = KeyCombo(keyCode: 18, carbonModifiers: 768)
    check(!rendering.handleKeyEvent(try key(18, "1", [.shift, .command])), "custom screenshot shortcut passes before numbered history shortcuts")
    check(!rendering.handleKeyEvent(try key(6, "z", [.control, .option])))
    _ = try store.saveSnippet(title: "Шаблон", text: "Текст шаблона", hotkey: KeyCombo(keyCode: 19, carbonModifiers: 256))
    model.snippets = try store.snippets()
    check(!rendering.handleKeyEvent(try key(19, "2", [.command])), "global snippet shortcut passes before numbered history shortcuts")
    for value in ["Без ссылки", "https://example.org/?chapter=2", "https://example.org/?%75tm_source=x", "А https://example.org/?fbclid=1). Ещё https://other.org/?q=2", "https://example.org/#part?utm_source=x", "Unicode 👨‍👩‍👧‍👦 https://example.org/?UTM_SOURCE=x&keep=ёж#章"] {
        let id = try insert(store, value, now: 110)
        let record = try require(try store.list().first { $0.id == id })
        expectEqual(record.hasTrackingLinks, cleanedLinks(value) != value)
    }

    func contrast(_ a: NSColor, _ b: NSColor) -> Double {
        func luminance(_ color: NSColor) -> Double {
            let rgb = color.usingColorSpace(.sRGB)!
            let linear = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent].map { Double($0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4)) }
            return linear[0] * 0.2126 + linear[1] * 0.7152 + linear[2] * 0.0722
        }
        let values = [luminance(a), luminance(b)]
        return (values.max()! + 0.05) / (values.min()! + 0.05)
    }
    for dark in [false, true] {
        for selected in [false, true] {
            let palette = HistoryRowPalette.tabColors(dark: dark, selected: selected)
            check(contrast(palette.text, palette.background) >= 4.5, "tab labels retain contrast when selected and unselected")
        }
        for (selected, active, hovered) in [(true, true, false), (true, false, false), (false, true, true)] {
            let palette = HistoryRowPalette.colors(dark: dark, selected: selected, active: active, hovered: hovered)
            check(contrast(palette.text, palette.background) >= 4.5, "primary row text contrast")
            check(contrast(palette.secondary, palette.background) >= (dark && hovered ? 4.5 : 3), "secondary row text and symbols contrast")
        }
    }

    let designStore = try makeStore()
    let codeText = "func greet() {\n    let message = \"Привет\"\n    print(message)\n}"
    let codeID = try insert(designStore, codeText, now: Date().timeIntervalSince1970)
    let pinnedID = try insert(designStore, "Удаление закреплённой", now: Date().timeIntervalSince1970 + 1)
    try designStore.setPinned(id: pinnedID, true)
    let otherID = try insert(designStore, "Обычная строка", now: Date().timeIntervalSince1970 + 2)
    _ = try designStore.saveSnippet(title: "Шаблон дизайна", text: "Текст шаблона дизайна", hotkey: nil)
    let designModel = HistoryModel(store: designStore)
    designModel.records = try designStore.list()
    designModel.snippets = try designStore.snippets()
    let design = HistoryPanelRendering(model: designModel, visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 900))
    let designRoot = try require(design.window.contentView)
    let designTable = try require(views(designRoot).compactMap { $0 as? NSTableView }.first)
    design.select(ids: [codeID])
    designRoot.layoutSubtreeIfNeeded()
    let codeView = try require(views(designRoot).compactMap { $0 as? NSTextView }.first { $0.string == codeText })
    expectEqual(codeView.attributedString().attribute(.font, at: 0, effectiveRange: nil) as? NSFont, NSFont.monospacedSystemFont(ofSize: 13, weight: .regular))
    design.search("message")
    designRoot.layoutSubtreeIfNeeded()
    let searchedCode = try require(views(designRoot).compactMap { $0 as? NSTextView }.first { $0.string == codeText })
    let match = (codeText as NSString).range(of: "message")
    expectEqual(searchedCode.attributedString().attribute(.font, at: match.location, effectiveRange: nil) as? NSFont, NSFont.monospacedSystemFont(ofSize: 13, weight: .semibold))
    design.search("")
    design.select(ids: [codeID])
    let otherRow = try require(designModel.filtered.firstIndex { $0.id == otherID })
    func designButton(_ row: Int, _ identifier: String) throws -> NSButton {
        let cell = try require(designTable.view(atColumn: 0, row: row, makeIfNecessary: true))
        return try require(views(cell).compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == identifier })
    }
    func deleteButton(_ row: Int) throws -> NSButton { try designButton(row, "historyDelete") }
    check(try !deleteButton(designTable.selectedRow).isHidden, "selected row exposes delete")
    check(try !designButton(designTable.selectedRow, "historyPin").isHidden, "selected unpinned row exposes pin")
    check(try deleteButton(otherRow).isHidden, "ordinary row hides delete")
    let ordinaryPin = try designButton(otherRow, "historyPin")
    check(ordinaryPin.isHidden, "ordinary unpinned row hides pin")
    let pinFrame = ordinaryPin.frame
    design.setRowState(active: true, hoveredRow: otherRow)
    check(try !deleteButton(otherRow).isHidden, "hovered row exposes delete")
    check(!ordinaryPin.isHidden, "hovered unpinned row exposes pin")
    expectEqual(ordinaryPin.frame, pinFrame)
    expectEqual(try deleteButton(otherRow).toolTip, "Удалить (⌘⌫ в списке)")
    design.setRowState(active: true)
    check(try deleteButton(otherRow).isHidden, "delete hides when pointer leaves")
    check(ordinaryPin.isHidden, "unpinned pin hides when pointer leaves")
    expectEqual(ordinaryPin.frame, pinFrame)
    design.selectTab(.pinned)
    design.select(ids: [pinnedID])
    let pinnedRow = designTable.selectedRow
    designTable.deselectAll(nil)
    check(try !designButton(pinnedRow, "historyPin").isHidden, "pinned row keeps its filled pin without hover or selection")
    design.select(ids: [pinnedID])
    let delete = try deleteButton(designTable.selectedRow)
    let hit = delete.convert(NSPoint(x: -3, y: delete.bounds.midY), to: delete.superview?.superview)
    check(delete.superview?.hitTest(hit) === delete, "trash has the same expanded hit area as pin")
    try press(delete)
    let deletionDeadline = Date().addingTimeInterval(3)
    while designModel.records.contains(where: { $0.id == pinnedID }) && Date() < deletionDeadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    }
    check(!designModel.records.contains { $0.id == pinnedID }, "trash removes a pinned record from presentation")
    check(try !designStore.list().contains { $0.id == pinnedID }, "trash removes a pinned record from storage")
    design.search("Шаблон дизайна")
    designRoot.layoutSubtreeIfNeeded()
    let snippetRow = try require((0..<designTable.numberOfRows).first { row in
        guard let cell = designTable.view(atColumn: 0, row: row, makeIfNecessary: true) else { return false }
        return views(cell).compactMap { $0 as? NSTextField }.contains { $0.stringValue == "Шаблон дизайна" }
    })
    design.setRowState(active: true, hoveredRow: snippetRow)
    designRoot.layoutSubtreeIfNeeded()
    let snippetTrash = try deleteButton(snippetRow)
    let snippetCell = try require(snippetTrash.superview)
    check(!snippetTrash.isHidden && abs(snippetTrash.frame.midY - snippetCell.bounds.midY) < 0.5, "single-line snippet delete stays centered inside its row")
    check(snippetCell.bounds.contains(snippetTrash.frame.insetBy(dx: -6, dy: -6)), "snippet delete hit area fits inside its row")
}

@MainActor func historyRetentionChecks() throws {
    func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
    func flush(_ queue: DispatchQueue, until condition: () -> Bool) {
        queue.sync {}
        let deadline = Date().addingTimeInterval(3)
        repeat { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        while !condition() && Date() < deadline
        check(condition())
    }
    func unpin(_ rendering: HistoryPanelRendering, _ model: HistoryModel, _ queue: DispatchQueue, _ id: Int64) throws -> NSButton {
        rendering.selectTab(.pinned)
        rendering.select(ids: [id])
        let root = try require(rendering.window.contentView)
        let table = try require(views(root).compactMap { $0 as? NSTableView }.first)
        let cell = try require(table.view(atColumn: 0, row: table.selectedRow, makeIfNecessary: true))
        let pin = try require(views(cell).compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == "historyPin" })
        check(NSApp.sendAction(try require(pin.action), to: pin.target, from: pin))
        flush(queue) { model.records.first { $0.id == id }?.pinned == false }
        let updated = try require(table.view(atColumn: 0, row: table.selectedRow, makeIfNecessary: true))
        let restore = try require(views(updated).compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == "restorePin" })
        check(!restore.isHidden)
        return restore
    }
    for (days, items, bytes) in [(1, 100, Int.max), (100, 0, Int.max), (100, 100, 0)] {
        let store = try makeStore()
        let id = try insert(store, "Удержанная запись", now: 100)
        try store.setPinned(id: id, true)
        let queue = DispatchQueue(label: "homyak.checks.retention")
        let model = HistoryModel(store: store, workQueue: queue)
        model.records = try store.list()
        let rendering = HistoryPanelRendering(model: model, visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 900))
        _ = try unpin(rendering, model, queue, id)
        try store.prune(now: 200_000, retentionDays: days, maxItems: items, maxBytes: bytes)
        expectEqual(try store.list().first { $0.id == id }?.pinned, false)
        model.records = try store.list()
        expectEqual(model.filtered.map(\.id), [id])
        rendering.window.orderOut(nil)
        queue.sync {}
        try store.prune(now: 200_000, retentionDays: days, maxItems: items, maxBytes: bytes)
        check(try store.list().isEmpty, "closing history releases every automatic cleanup limit")
    }
    for replacementText in ["Другая запись", "Исходная запись"] {
        let store = try makeStore()
        let id = try insert(store, "Исходная запись", now: 100)
        try store.setPinned(id: id, true)
        let queue = DispatchQueue(label: "homyak.checks.retention")
        let model = HistoryModel(store: store, workQueue: queue)
        model.records = try store.list()
        let rendering = HistoryPanelRendering(model: model, visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 900))
        let restore = try unpin(rendering, model, queue, id)
        let target = restore.target
        let action = try require(restore.action)
        try store.delete(id: id)
        let replacement = try insert(store, replacementText, now: 200)
        check(replacement == id, "SQLite reuses the deleted maximum id")
        check(NSApp.sendAction(action, to: target, from: restore))
        flush(queue) { model.records.contains { $0.id == replacement && $0.created == 200 } }
        check(try store.list().first?.pinned == false, "stale restore cannot pin a replacement record")
        check(model.filtered.isEmpty, "deleted row and its retained tab membership disappear")
        try store.prune(now: 200_000, retentionDays: 1, maxItems: 0, maxBytes: 0)
        check(try store.list().isEmpty, "a replacement never inherits automatic cleanup protection")
        model.records = try store.list()
        check(NSApp.sendAction(action, to: target, from: restore))
        queue.sync {}
        check(try store.list().isEmpty, "restore after deletion cannot recreate a record")
        rendering.window.orderOut(nil)
    }
}
