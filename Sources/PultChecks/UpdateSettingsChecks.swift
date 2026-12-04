import AppKit
import PultCore
import PultSettingsUI
import PultUpdates
import PultUpdateProtocol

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
    let view = SettingsView(settings: PultSettings(defaults: defaults), clipboard: nil,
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
    controller.receive(.ready)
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
        expectEqual(button.title, "Проверить обновления")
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
    for theme in ["light", "dark"] {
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
