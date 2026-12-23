import AppKit
import ClipboardModule
import HomyakCore
import HomyakSettingsUI

/// Every access made by this fixture stays in memory, including the typed
/// UserDefaults overloads used by Brath and update preferences.
private final class SettingsHelpDefaults: UserDefaults {
    private let lock = NSRecursiveLock()
    private var values: [String: Any] = [:]
    private var writeCount = 0
    var writes: Int {
        lock.lock(); defer { lock.unlock() }
        return writeCount
    }
    override func object(forKey key: String) -> Any? {
        lock.lock(); defer { lock.unlock() }
        return values[key]
    }
    override func set(_ value: Any?, forKey key: String) {
        lock.lock(); defer { lock.unlock() }
        values[key] = value
        writeCount += 1
    }
    override func set(_ value: Bool, forKey key: String) { set(value as Any, forKey: key) }
    override func set(_ value: Int, forKey key: String) { set(value as Any, forKey: key) }
    override func set(_ value: Float, forKey key: String) { set(value as Any, forKey: key) }
    override func set(_ value: Double, forKey key: String) { set(value as Any, forKey: key) }
    override func set(_ value: URL?, forKey key: String) { set(value as Any?, forKey: key) }
    override func removeObject(forKey key: String) { set(nil as Any?, forKey: key) }
    override func register(defaults dictionary: [String: Any]) {
        lock.lock(); defer { lock.unlock() }
        values.merge(dictionary) { current, _ in current }
    }
    override func integer(forKey key: String) -> Int { object(forKey: key) as? Int ?? 0 }
    override func float(forKey key: String) -> Float { object(forKey: key) as? Float ?? 0 }
    override func double(forKey key: String) -> Double { object(forKey: key) as? Double ?? 0 }
    override func bool(forKey key: String) -> Bool { object(forKey: key) as? Bool ?? false }
    override func data(forKey key: String) -> Data? { object(forKey: key) as? Data }
    override func string(forKey key: String) -> String? { object(forKey: key) as? String }
    override func stringArray(forKey key: String) -> [String]? { object(forKey: key) as? [String] }
    override func array(forKey key: String) -> [Any]? { object(forKey: key) as? [Any] }
    override func dictionary(forKey key: String) -> [String: Any]? { object(forKey: key) as? [String: Any] }
    override func url(forKey key: String) -> URL? { object(forKey: key) as? URL }
    override func dictionaryRepresentation() -> [String: Any] {
        lock.lock(); defer { lock.unlock() }
        return values
    }
}

@MainActor func settingsHelpChecks() throws {
    _ = NSApplication.shared
    let defaults = SettingsHelpDefaults()
    let settings = HomyakSettings(defaults: defaults)
    settings.clipboardEnabled = false
    settings.excludedBundleIDs = []
    settings.layoutExcludedBundleIDs = []
    let updates = UpdatePreferences(defaults: defaults)
    updates.isEnabled = false
    let brath = BrathPreferences(defaults: defaults)
    brath.isEnabled = false
    let store = try makeStore()
    let clipboard = ClipboardModule(settings: settings, store: store, allowsGlobalHotkeys: false,
                                    observesPasteboard: false, hotkeys: HotkeyCenter(register: { _ in true }, unregister: { _ in }))
    let priorWindows = Set(NSApp.windows.map(ObjectIdentifier.init))
    let view = SettingsView(settings: settings, clipboard: clipboard, applications: [:], permissionState: {
        SettingsPermissionState(screenCapture: false, inputMonitoring: false, accessibility: false)
    }, brathPreferences: brath, updates: updates, loginState: {
        SettingsLoginState(isEnabled: false, statusText: "Изолированная проверка")
    }, version: "fixture")
    // SettingsView constructs this panel itself; it is not looked up in another
    // process and its fields contain only this fixture's empty draft.
    let snippetPanels = NSApp.windows.filter { !priorWindows.contains(ObjectIdentifier($0)) && $0.title == "Шаблон" }
    expectEqual(snippetPanels.count, 1)
    let snippetPanel = try require(snippetPanels.first)
    check(!snippetPanel.isVisible, "snippet help is present in the initially hidden own editor")
    let window = NSWindow(contentRect: view.bounds, styleMask: [.titled, .closable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = view
    if let screen = NSScreen.main {
        window.setFrameOrigin(NSPoint(x: screen.visibleFrame.minX + 24, y: screen.visibleFrame.minY + 24))
    }
    // Order only our fixture window. Never activate an app, paste, start a
    // watcher, register global shortcuts, or capture a screen in these checks.
    window.orderFront(nil)
    defer {
        SettingsHelpButton.closeAll(in: view)
        if let content = snippetPanel.contentView { SettingsHelpButton.closeAll(in: content) }
        snippetPanel.orderOut(nil)
        window.orderOut(nil)
        window.close()
        settings.layoutVocabulary.flush()
    }
    func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
    func buttons(in view: NSView) -> [SettingsHelpButton] { descendants(view).compactMap { $0 as? SettingsHelpButton } }
    func settle() {
        view.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.08))
    }
    func waitFor(_ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(1)
        repeat {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
            if condition() { return }
        } while Date() < deadline
    }
    func visibleHelpWindows() -> [NSWindow] {
        NSApp.windows.filter { $0 !== window && $0 !== snippetPanel && !priorWindows.contains(ObjectIdentifier($0)) && $0.isVisible }
    }
    func button(_ topic: SettingsHelpTopic) throws -> SettingsHelpButton {
        try require(buttons(in: view).first { $0.topic == topic })
    }
    let expected: [(String, Set<SettingsHelpTopic>)] = [
        ("general", [.modules, .brath, .recordingPause, .localStorage, .automaticUpdates, .screenPermission, .inputPermission, .accessibilityPermission]),
        ("clipboard", [.clipboardShortcut, .singleClickPaste, .retention, .itemCount, .itemSize, .historySize, .clipboardExclusions, .snippets]),
        ("screenshots", [.screenshotShortcut, .videoShortcut, .dimming]),
        ("layout", [.autoSwitch, .keepQuotes, .typoFix, .optionKey, .caseShortcut, .layoutExclusions, .wordRules, .ruleSources])
    ]
    var covered = Set<SettingsHelpTopic>()
    func validate(_ buttons: [SettingsHelpButton], expected: Set<SettingsHelpTopic>) {
        expectEqual(Set(buttons.map(\.topic)), expected)
        expectEqual(buttons.count, expected.count)
        for help in buttons {
            covered.insert(help.topic)
            check(!help.topic.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            check(!help.topic.explanation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            expectEqual(help.identifier?.rawValue, "settingsHelp." + help.topic.rawValue)
            expectEqual(help.accessibilityLabel(), "Справка: " + help.topic.title)
            expectEqual(help.accessibilityHelp(), help.topic.explanation)
            check(help.isEnabled)
        }
    }
    for (section, topics) in expected {
        view.selectSection(section)
        settle()
        validate(buttons(in: view), expected: topics)
    }
    validate(buttons(in: try require(snippetPanel.contentView)), expected: [.snippetShortcut])
    expectEqual(covered, Set(SettingsHelpTopic.allCases))
    expectEqual(covered.count, 28)
    settings.layoutVocabulary.flush()
    settle()
    let snapshot = defaults.dictionaryRepresentation()
    let writes = defaults.writes
    func unchanged() {
        check(NSDictionary(dictionary: defaults.dictionaryRepresentation()).isEqual(to: snapshot), "help must not mutate preferences")
        expectEqual(defaults.writes, writes)
        check(!settings.clipboardEnabled && !updates.isEnabled && !brath.isEnabled)
        check(try store.list().isEmpty, "help does not create clipboard history")
    }

    view.selectSection("general")
    settle()
    let pause = try require(descendants(view).compactMap { $0 as? NSButton }.first { $0.title == "Приостановить запись" })
    check(!pause.isEnabled, "fixture disables the setting independently of its help")
    let pauseHelp = try button(.recordingPause)
    check(pauseHelp.isEnabled)
    check(window.makeFirstResponder(pauseHelp), "help accepts keyboard focus without activating the app")
    check(window.firstResponder === pauseHelp)
    pauseHelp.performClick(nil)
    waitFor { pauseHelp.isHelpShown }
    check(pauseHelp.isHelpShown, "help opens even for a disabled setting")
    unchanged()
    let storageHelp = try button(.localStorage)
    storageHelp.performClick(nil)
    waitFor { !pauseHelp.isHelpShown && storageHelp.isHelpShown }
    check(!pauseHelp.isHelpShown && storageHelp.isHelpShown, "opening another topic replaces the existing popover")
    unchanged()
    expectEqual(visibleHelpWindows().count, 1)
    storageHelp.performClick(nil)
    waitFor { !storageHelp.isHelpShown }
    check(!storageHelp.isHelpShown, "repeat activation closes help")
    unchanged()

    pauseHelp.performClick(nil)
    waitFor { pauseHelp.isHelpShown && !visibleHelpWindows().isEmpty }
    check(pauseHelp.isHelpShown)
    check(!visibleHelpWindows().isEmpty, "our help has a native visible window")
    let popover = try require(visibleHelpWindows().first)
    let escape = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                            windowNumber: popover.windowNumber, context: nil, characters: "\u{1b}",
                                            charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
    check(escape.window === popover, "Escape targets only our native help window")
    popover.sendEvent(escape)
    waitFor { !pauseHelp.isHelpShown }
    check(!pauseHelp.isHelpShown, "Escape closes help")
    if pauseHelp.isHelpShown { pauseHelp.closeHelp(); waitFor { !pauseHelp.isHelpShown } }
    unchanged()

    pauseHelp.performClick(nil)
    waitFor { pauseHelp.isHelpShown }
    check(pauseHelp.isHelpShown)
    view.selectSection("layout")
    waitFor { !pauseHelp.isHelpShown }
    check(!pauseHelp.isHelpShown, "changing sections closes help from the previous page")
    let typoHelp = try button(.typoFix)
    typoHelp.performClick(nil)
    waitFor { typoHelp.isHelpShown }
    check(typoHelp.isHelpShown)
    window.contentView = nil
    waitFor { !typoHelp.isHelpShown }
    check(!typoHelp.isHelpShown, "detaching settings from its window closes help")
    unchanged()
}
