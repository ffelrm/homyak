import AppKit
import ClipboardModule
import HomyakCore
import HomyakSettingsUI
import ScreenshotModule
import LayoutModule

@MainActor func moduleToggleChecks() throws {
    let suite = "local.pult.checks.modules.\(UUID())"
    let defaults = try require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(true, forKey: "recordingPaused")
    defaults.set(false, forKey: "layoutAutoSwitch")
    let settings = HomyakSettings(defaults: defaults)
    for key in ["clipboardEnabled", "screenshotsEnabled", "layoutEnabled"] {
        check(defaults.bool(forKey: key), "часть включена по умолчанию: \(key)")
    }
    _ = NSApplication.shared
    let view = SettingsView(settings: settings, clipboard: nil,
                            permissionState: { SettingsPermissionState(screenCapture: false, inputMonitoring: false, accessibility: false) },
                            brathPreferences: BrathPreferences(defaults: defaults))
    func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
    let children = descendants(view)
    let pause = try require(children.compactMap { $0 as? NSButton }.first { $0.title == "Приостановить запись" })
    check(pause.isEnabled)
    expectEqual(pause.state, .on)
    check(children.compactMap { $0 as? NSTextField }.contains { $0.stringValue == "Части Хомяка" })
    check(BrathPreferences(defaults: defaults).isEnabled, "Brath включён по умолчанию")
    check(children.compactMap { $0 as? NSButton }.contains { $0.identifier?.rawValue == "brathEnabled" && $0.state == .on }, "выключатель Brath виден и включён при пустых настройках")
    for (key, title) in [("clipboardEnabled", "История буфера"), ("screenshotsEnabled", "Снимки"), ("layoutEnabled", "Раскладка")] {
        check(defaults.bool(forKey: key), "\(title) включён и у существующей установки")
        guard let checkbox = children.compactMap({ $0 as? NSButton }).first(where: { $0.identifier?.rawValue == key }) else {
            check(false, "нет выключателя \(title)")
            continue
        }
        expectEqual(checkbox.title, title)
        expectEqual(checkbox.state, .on)
        checkbox.state = .off
        NSApp.sendAction(try require(checkbox.action), to: checkbox.target, from: checkbox)
        check(!defaults.bool(forKey: key), "выбор \(title) сохранён")
    }
    check(!pause.isEnabled, "пауза недоступна при выключенной истории буфера")
    expectEqual(pause.state, .on)
    check(settings.recordingPaused, "выключатель части не меняет временную паузу")
    check(!settings.layoutAutoSwitch, "выключатель части не меняет автоперевод")
    let restored = HomyakSettings(defaults: defaults)
    check(!restored.clipboardEnabled && !restored.screenshotsEnabled && !restored.layoutEnabled, "выбор частей переживает запуск")
    for (section, heading) in [("clipboard", "История буфера"), ("screenshots", "Снимок области"), ("layout", "Автопереключение")] {
        view.selectSection(section)
        check(descendants(view).compactMap { $0 as? NSTextField }.contains { $0.stringValue == heading }, "настройки выключенной части доступны: \(section)")
    }
    view.selectSection("general")
    settings.clipboardEnabled = true
    settings.screenshotsEnabled = true
    settings.layoutEnabled = true
    for key in ["clipboardEnabled", "screenshotsEnabled", "layoutEnabled"] {
        let checkbox = try require(children.compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == key })
        expectEqual(checkbox.state, .on)
    }
    check(pause.isEnabled, "пауза доступна после включения истории буфера")
    expectEqual(pause.state, .on)
    try stoppedClipboardWorkChecks(settings: settings)
    try moduleLifecycleChecks(settings: settings)
}

@MainActor private func stoppedClipboardWorkChecks(settings: HomyakSettings) throws {
    for stopDuringRead in [false, true] {
        let store = try makeStore()
        let preserved = try insert(store, "Старая история", now: 1)
        let model = HistoryModel(store: store)
        let board = ModuleCheckPasteboard()
        var jobs: [() -> Void] = []
        var completed = false
        let hook = ClipboardHistoryHook()
        let watcher = ClipboardWatcher(settings: settings, model: model, board: board, quiet: QuietPasteboard(), historyHook: hook, shutdown: HistoryShutdown(), wallNow: { 1_800_000_000 }, source: { "test.app" }, enqueue: { jobs.append($0) }, deliver: { $0() })
        settings.recordingPaused = false
        board.count += 1
        if stopDuringRead { board.onRead = { watcher.stop() } }
        hook.captureCurrent { completed = true }
        if !stopDuringRead { watcher.stop() }
        while !jobs.isEmpty { jobs.removeFirst()() }
        check(completed, "отмена буфера завершает ожидающие операции")
        expectEqual(board.reads, stopDuringRead ? 1 : 0)
        check(try store.list().map(\.id) == [preserved], "остановка отменяет отложенную запись и очистку")
    }
    settings.recordingPaused = true
    for restart in [false, true] {
        let store = try makeStore()
        let preserved = try insert(store, "История вне старого срока", now: Date().timeIntervalSince1970 - 60 * 86400)
        let hotkeys = HotkeyCenter(register: { _ in true }, unregister: { _ in })
        let queue = DispatchQueue(label: "HomyakChecks.modules.prune")
        let clipboard = ClipboardModule(settings: settings, store: store, workQueue: queue, observesPasteboard: false, hotkeys: hotkeys)
        settings.retentionDays = 30
        queue.suspend()
        clipboard.start()
        clipboard.stop()
        if restart {
            settings.retentionDays = 365
            clipboard.start()
        }
        queue.resume()
        queue.sync {}
        check(try store.list().map(\.id) == [preserved], "остановка отменяет отложенную очистку модуля, повторный запуск: \(restart)")
        clipboard.stop()
    }
    settings.retentionDays = 30
}

private final class ModuleCheckPasteboard: ClipboardWatchPasteboard {
    var count = 0
    var reads = 0
    var onRead: (() -> Void)?
    func candidate() -> ClipboardReadCandidate {
        ClipboardReadCandidate(types: [["public.utf8-plain-text"]], boardTypes: ["public.utf8-plain-text"]) { [self] _, _ in
            reads += 1
            onRead?()
            return Data("Новая запись".utf8)
        }
    }
}

@MainActor private func moduleLifecycleChecks(settings: HomyakSettings) throws {
    let store = try makeStore()
    let record = try insert(store, "Сохранённая история", now: Date().timeIntervalSince1970)
    let combo = KeyCombo(keyCode: 18, carbonModifiers: 256)
    try store.saveSnippet(title: "Шаблон", text: "Сохранённый текст", hotkey: combo)
    var registrations = 0
    var unregistrations = 0
    let hotkeys = HotkeyCenter(register: { _ in registrations += 1; return true }, unregister: { _ in unregistrations += 1 })
    let clipboard = ClipboardModule(settings: settings, store: store, observesPasteboard: false, hotkeys: hotkeys)
    clipboard.model.snippets = try store.snippets()
    check(registrations > 0, "сочетание шаблона зарегистрировано")
    clipboard.stop()
    check(unregistrations > 0, "остановка снимает сочетания шаблонов")
    let before = registrations
    clipboard.registerSnippetHotkeys()
    clipboard.model.snippets = try store.snippets()
    NotificationCenter.default.post(name: .homyakHotkeyRecordingChanged, object: nil, userInfo: ["recording": false])
    expectEqual(registrations, before)
    check(try store.snippets().count == 1, "остановка сохраняет шаблоны")
    check(try store.list().contains { $0.id == record }, "остановка сохраняет историю")
    let loop = CFRunLoopGetCurrent()
    clipboard.start { CFRunLoopStop(loop) }
    CFRunLoopRun()
    check(registrations > before, "повторное включение возвращает сочетания")
    check(settings.recordingPaused, "повторное включение сохраняет временную паузу")
    check(try store.list().contains { $0.id == record }, "повторное включение возвращает историю")
    clipboard.stop()

    settings.clipboardEnabled = false
    settings.screenshotsEnabled = false
    settings.layoutEnabled = false
    let disabledRegistrations = registrations
    clipboard.start()
    clipboard.registerSnippetHotkeys()
    let screenshots = ScreenshotModule(settings: settings, hotkeys: hotkeys)
    screenshots.start()
    screenshots.refreshHotkey()
    screenshots.captureArea()
    let layout = LayoutModule(settings: settings, hotkeys: hotkeys)
    layout.start()
    layout.refreshHotkey()
    expectEqual(registrations, disabledRegistrations)
    check(!screenshots.isScreenshotOpen, "выключенные снимки не открывают захват и не запрашивают доступ")
    settings.screenshotsEnabled = true
    screenshots.start()
    check(registrations > disabledRegistrations, "включение снимков регистрирует сочетание")
    let activeRegistrations = registrations
    let activeUnregistrations = unregistrations
    settings.screenshotsEnabled = false
    screenshots.stop()
    check(unregistrations > activeUnregistrations, "остановка снимков снимает сочетание")
    screenshots.retryHotkey()
    NotificationCenter.default.post(name: .homyakHotkeyRecordingChanged, object: nil, userInfo: ["recording": false])
    expectEqual(registrations, activeRegistrations)
    settings.screenshotsEnabled = true
    screenshots.start()
    check(registrations > activeRegistrations, "повторное включение снимков возвращает сочетание")
    screenshots.stop()
}
