import AppKit
import HomyakCore
import HomyakSettingsUI
import HomyakUpdates
import HomyakUpdateProtocol

@MainActor private final class SettingsUpdateHelper: UpdateHelperLaunching {
    var isRunning = false
    var commands: [UpdateCommand] = []
    func launch(at url: URL, completion: @escaping (Bool) -> Void) { isRunning = true; completion(true) }
    func send(_ command: UpdateCommand, session: UUID) { commands.append(command) }
}

@MainActor func updateSettingsChecks() throws {
    _ = NSApplication.shared
    let suite = "local.pult.update-settings.\(UUID().uuidString)"
    let defaults = try require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let preferences = UpdatePreferences(defaults: defaults)
    let helper = SettingsUpdateHelper()
    var video = false
    var screenshot = false
    let controller = UpdateController(preferences: preferences, launcher: helper, idleTime: { 0 },
        canInstallImmediately: { !video && !screenshot }, hasOpenWindows: { true })
    controller.start()
    controller.receiveHello(UUID())
    controller.receive(.started)
    let view = SettingsView(settings: HomyakSettings(defaults: defaults), clipboard: nil,
        updates: preferences, loginState: { SettingsLoginState(isEnabled: true, statusText: "Запуск при входе и восстановление после падения включены.") }, version: "0.3.6")
    func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
    let buttons = descendants(view).compactMap { $0 as? NSButton }
    let button = try require(buttons.first { $0.identifier?.rawValue == "checkUpdates" })
    expectEqual(button.title, "Проверить обновления")
    check(button.isEnabled)
    let checks = helper.commands.filter { $0 == .check }.count
    let installations = helper.commands.filter { $0 == .install }.count
    button.performClick(nil)
    expectEqual(helper.commands.filter { $0 == .check }.count, checks + 1)
    expectEqual(helper.commands.filter { $0 == .install }.count, installations)
    video = true
    controller.tick()
    check(!button.isEnabled)
    video = false
    screenshot = true
    controller.tick()
    check(!button.isEnabled)
    screenshot = false
    view.layoutSubtreeIfNeeded()
    func checkStatusBottomInset() throws {
        view.layoutSubtreeIfNeeded()
        let status = try require(descendants(view).compactMap { $0 as? NSTextField }.first { $0.identifier?.rawValue == "settingsNote" && $0.stringValue == preferences.status })
        let row = try require(status.superview)
        let rect = status.convert(status.bounds, to: row)
        let inset = row.isFlipped ? row.bounds.maxY - rect.maxY : rect.minY - row.bounds.minY
        check(inset >= 12, "update status bottom inset: \(inset)")
        let permissions = try require(descendants(view).first { $0.identifier?.rawValue == "settingsPermissions" })
        let permissionFrame = permissions.convert(permissions.bounds, to: view)
        let bottom = view.isFlipped ? view.bounds.maxY - permissionFrame.maxY : permissionFrame.minY - view.bounds.minY
        check(bottom >= 20, "permissions bottom inset: \(bottom)")
    }
    try checkStatusBottomInset()
    let normalHeight = view.frame.height
    controller.receive(.ready)
    view.layoutSubtreeIfNeeded()
    try checkStatusBottomInset()
    check(view.frame.height > normalHeight)
    view.selectSection("general")
    expectEqual(button.bezelColor, .controlAccentColor)
    check(!button.isBordered)
    expectEqual((button.cell as? NSButtonCell)?.backgroundColor, .controlAccentColor)
    expectEqual(button.attributedTitle.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor, .white)
    expectEqual(button.attributedTitle.attribute(.font, at: 0, effectiveRange: nil) as? NSFont, .systemFont(ofSize: 13))
    expectEqual(button.keyEquivalent, "")
    expectEqual(button.title, "Обновить и перезапустить")
    check(button.isEnabled)
    for blocked in ["video", "screenshot"] {
        video = blocked == "video"
        screenshot = blocked == "screenshot"
        controller.tick()
        check(!button.isEnabled, blocked)
    }
    video = false; screenshot = false
    controller.tick()
    check(button.isEnabled)
    NSApp.sendAction(try require(button.action), to: button.target, from: button)
    check(helper.commands.contains(.install))
    for state in [UpdateState.upToDate, .error] {
        controller.receive(state)
        try checkStatusBottomInset()
        expectEqual(button.title, "Проверить обновления")
        check(button.bezelColor == nil)
        check(button.isBordered)
        check((button.cell as? NSButtonCell)?.backgroundColor == nil)
        expectEqual(button.attributedTitle.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor, .labelColor)
        controller.receive(.ready)
        expectEqual(button.title, "Обновить и перезапустить")
    }
    helper.isRunning = false
    controller.tick()
    expectEqual(button.title, "Проверить обновления")
    preferences.isEnabled = false
    check(!button.isEnabled)
    preferences.isReady = true
    check(!button.isEnabled)
    expectEqual(button.title, "Обновить и перезапустить")
    check(buttons.filter { ["Проверить обновления", "Обновить и перезапустить"].contains($0.title) }.count == 1)
    expectEqual(try require(buttons.first { $0.title == "Запускать при входе" }).state, .on)
    check(descendants(view).compactMap { $0 as? NSTextField }.contains { $0.stringValue == "0.3.6" })
}

@MainActor func settingsFrameChecks() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    _ = NSApplication.shared
    let suite = "local.pult.settings-sizing.\(UUID().uuidString)"
    let defaults = try require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = HomyakSettings(defaults: defaults)
    let updates = UpdatePreferences(defaults: defaults)
    for theme in ["light", "dark"] {
        let view = SettingsView(settings: settings, clipboard: nil, permissionState: {
            SettingsPermissionState(screenCapture: true, inputMonitoring: false, accessibility: false)
        }, updates: updates, loginState: {
            SettingsLoginState(isEnabled: true, statusText: "Запуск при входе и восстановление после падения включены.")
        }, version: "0.3.6")
        view.appearance = NSAppearance(named: theme == "light" ? .aqua : .darkAqua)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 386), styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        for attached in [false, true] {
            if attached { window.contentView = view }
            for section in ["general", "general-update-ready", "clipboard", "screenshots", "layout"] {
                updates.isReady = section == "general-update-ready"
                updates.status = updates.isReady ? "Обновление готово; установится во время простоя или при выходе" : "Установлена последняя версия"
                view.selectSection(section == "general-update-ready" ? "general" : section)
                let page = try require(view.subviews.first)
                let stack = try require(page.subviews.first as? NSStackView)
                let rect = stack.convert(stack.bounds, to: view)
                check(abs(rect.minY - view.bounds.minY - 20) < 0.5, "\(theme)/\(section): bottom inset after resize")
                check(abs(view.bounds.maxY - rect.maxY - 20) < 0.5, "\(theme)/\(section): top inset after resize")
                expectEqual(page.frame, view.bounds)
                if attached { expectEqual(view.frame.size, window.contentLayoutRect.size) }
            }
        }
        let data = try Data(contentsOf: root.appendingPathComponent("frames/\(theme)/texts.json"))
        let texts = try JSONDecoder().decode([String: [String]].self, from: data)
        for name in ["09-settings-general", "09-settings-general-update-ready"] {
            let values = try require(texts[name]).map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            check(!values.contains { $0.contains("Агент запуска недоступен") })
            check(!values.contains("—"), "version must be supplied by fixture")
            check(values.contains("0.3.6"))
            check(values.contains("Запуск при входе и восстановление после падения включены."))
            let ready = name.hasSuffix("update-ready")
            check(values.contains(ready ? "Обновить и перезапустить" : "Проверить обновления"))
            check(values.contains(ready ? "Обновление готово; установится во время простоя или при выходе" : "Установлена последняя версия"))
        }
    }
}
