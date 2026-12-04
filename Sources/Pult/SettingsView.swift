import AppKit
import ServiceManagement
import PultCore
import ClipboardModule
import Carbon.HIToolbox
import ScreenshotModule
import UniformTypeIdentifiers

public struct SettingsPermissionState {
    public let screenCapture: Bool
    public let inputMonitoring: Bool
    public let accessibility: Bool
    public init(screenCapture: Bool, inputMonitoring: Bool, accessibility: Bool) {
        self.screenCapture = screenCapture
        self.inputMonitoring = inputMonitoring
        self.accessibility = accessibility
    }
    public static var current: Self {
        Self(screenCapture: CGPreflightScreenCaptureAccess(), inputMonitoring: CGPreflightListenEventAccess(), accessibility: AXIsProcessTrusted())
    }
}

public struct SettingsLoginState {
    public let isEnabled: Bool
    public let statusText: String
    public init(isEnabled: Bool, statusText: String) {
        self.isEnabled = isEnabled; self.statusText = statusText
    }
    @MainActor public static var current: Self {
        Self(isEnabled: LoginLaunchController.shared.isEnabled, statusText: LoginLaunchController.shared.statusText)
    }
}

@MainActor private func settingsTypography(_ view: NSView) {
    if let control = view as? NSControl {
        control.font = .systemFont(ofSize: 13, weight: control.identifier?.rawValue == "settingsSectionHeading" ? .semibold : .regular)
    }
    view.subviews.forEach(settingsTypography)
}

@MainActor private func settingsRecorder(_ combo: KeyCombo, apply: @escaping (KeyCombo) -> KeyCombo) -> RecorderButton {
    let recorder = RecorderButton()
    recorder.combo = combo
    recorder.bezelStyle = .rounded
    recorder.target = recorder
    recorder.action = #selector(RecorderButton.beginRecording)
    recorder.onRecorded = { [weak recorder] value in
        let accepted = apply(value)
        if accepted != value { NSSound.beep() }
        recorder?.combo = accepted
    }
    return recorder
}

@MainActor private func settingsNote(_ text: String) -> NSTextField {
    let label = NSTextField(labelWithString: text)
    label.font = .systemFont(ofSize: 13)
    label.textColor = .secondaryLabelColor
    return label
}

@MainActor private class SettingsForm: NSView {
    let stack = NSStackView()
    init(height: CGFloat) {
        super.init(frame: NSRect(x: 0, y: 0, width: 620, height: height))
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 20
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 20)
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
    func group(_ title: String, rows: [(String, NSView)]) {
        let heading = NSTextField(labelWithString: title)
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        heading.identifier = NSUserInterfaceItemIdentifier("settingsSectionHeading")
        let grid = NSGridView(views: rows.map { title, value in
            let label = NSTextField(labelWithString: title)
            label.alignment = .right
            return [label, value]
        })
        grid.rowSpacing = 12
        grid.columnSpacing = 16
        grid.column(at: 0).width = 180
        grid.column(at: 0).xPlacement = .trailing
        grid.column(at: 1).xPlacement = .leading
        grid.yPlacement = .center
        let section = NSStackView(views: [heading, grid])
        section.orientation = .vertical
        section.alignment = .leading
        section.spacing = 12
        stack.addArrangedSubview(section)
        section.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }
    func wideGroup(_ title: String, content: NSView) {
        let heading = NSTextField(labelWithString: title)
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        heading.identifier = NSUserInterfaceItemIdentifier("settingsSectionHeading")
        let section = NSStackView(views: [heading, content])
        section.orientation = .vertical
        section.alignment = .leading
        section.spacing = 10
        stack.addArrangedSubview(section)
        section.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        content.widthAnchor.constraint(equalTo: section.widthAnchor).isActive = true
    }
}

@MainActor public struct SettingsApplication {
    public let name: String
    public let icon: NSImage
    public init(name: String, icon: NSImage) { self.name = name; self.icon = icon }
    public static func fixtures(paths: [String]) throws -> [String: SettingsApplication] {
        var applications: [String: SettingsApplication] = [:]
        for path in paths {
            guard let bundle = Bundle(path: path), let bundleID = bundle.bundleIdentifier,
                  let iconName = bundle.object(forInfoDictionaryKey: "CFBundleIconFile") as? String,
                  let iconURL = bundle.url(forResource: (iconName as NSString).deletingPathExtension, withExtension: "icns"),
                  let icon = NSImage(contentsOf: iconURL) else { continue }
            let displayName = FileManager.default.displayName(atPath: path)
            applications[bundleID] = SettingsApplication(name: displayName.hasSuffix(".app") ? String(displayName.dropLast(4)) : displayName, icon: icon)
        }
        return applications
    }
    static func installed(_ bundleID: String) -> SettingsApplication? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        let displayName = FileManager.default.displayName(atPath: url.path)
        return SettingsApplication(name: displayName.hasSuffix(".app") ? String(displayName.dropLast(4)) : displayName,
                                   icon: NSWorkspace.shared.icon(forFile: url.path))
    }
}

@MainActor private final class ApplicationExclusions: NSView, NSTableViewDataSource, NSTableViewDelegate {
    private let read: () -> [String]
    private let write: ([String]) -> Void
    private let table = NSTableView()
    private let removeButton = NSButton(title: "−", target: nil, action: nil)
    private let applications: [String: SettingsApplication]
    init(read: @escaping () -> [String], write: @escaping ([String]) -> Void, applications: [String: SettingsApplication]) {
        self.read = read; self.write = write
        self.applications = applications
        super.init(frame: .zero)
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("bundle")))
        table.headerView = nil
        table.rowHeight = 22
        table.dataSource = self; table.delegate = self
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.heightAnchor.constraint(equalToConstant: 88).isActive = true
        let plus = NSButton(title: "+", target: self, action: #selector(addApplication(_:)))
        removeButton.target = self; removeButton.action = #selector(removeApplication)
        removeButton.isEnabled = false
        plus.setAccessibilityLabel("Добавить программу в исключения")
        removeButton.setAccessibilityLabel("Удалить программу из исключений")
        let stack = NSStackView(views: [scroll, NSStackView(views: [plus, removeButton])])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func addApplication(_ sender: NSButton) {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        panel.prompt = "Добавить"
        panel.beginSheetModal(for: window) { [weak self, weak panel] response in
            guard response == .OK, let self, let url = panel?.url,
                  let bundleID = Bundle(url: url)?.bundleIdentifier else { return }
            guard !self.read().contains(bundleID) else { return }
            self.write(self.read() + [bundleID])
            self.reload()
        }
    }
    @objc private func removeApplication() {
        var values = read()
        guard values.indices.contains(table.selectedRow) else { return }
        values.remove(at: table.selectedRow); write(values); reload()
    }
    func reload() {
        table.reloadData()
        removeButton.isEnabled = read().indices.contains(table.selectedRow)
    }
    func numberOfRows(in tableView: NSTableView) -> Int { read().count }
    func tableViewSelectionDidChange(_ notification: Notification) {
        removeButton.isEnabled = read().indices.contains(table.selectedRow)
    }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let bundleID = read()[row]
        guard let application = applications[bundleID] ?? SettingsApplication.installed(bundleID) else {
            let name = bundleID.split(separator: ".").last.map(String.init) ?? bundleID
            let label = NSTextField(labelWithString: name)
            label.font = .systemFont(ofSize: 13)
            label.textColor = .secondaryLabelColor
            label.lineBreakMode = .byTruncatingMiddle
            label.toolTip = bundleID
            return label
        }
        let label = NSTextField(labelWithString: application.name)
        label.font = .systemFont(ofSize: 13)
        label.lineBreakMode = .byTruncatingMiddle
        let icon = NSImageView(image: application.icon)
        icon.imageScaling = .scaleProportionallyDown
        icon.widthAnchor.constraint(equalToConstant: 16).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 16).isActive = true
        icon.setAccessibilityElement(false)
        let cell = NSStackView(views: [icon, label])
        cell.spacing = 6
        cell.alignment = .centerY
        cell.toolTip = bundleID
        return cell
    }
}

@MainActor private final class GeneralSettingsView: SettingsForm {
    private let updateStatus = NSTextField(wrappingLabelWithString: "")
    private let updates: UpdatePreferences
    private let loginState: @MainActor () -> SettingsLoginState
    private let automaticUpdates = NSButton(checkboxWithTitle: "Обновлять автоматически", target: nil, action: nil)
    private let checkUpdates = NSButton(title: "Проверить обновления", target: nil, action: nil)
    private let settings: PultSettings
    private let clear: () -> Void
    private let loginStatus = NSTextField(wrappingLabelWithString: "")
    private let login = NSButton(checkboxWithTitle: "Запускать при входе", target: nil, action: nil)
    private let clipboardPart = NSButton(checkboxWithTitle: "История буфера", target: nil, action: nil)
    private let screenshotsPart = NSButton(checkboxWithTitle: "Снимки", target: nil, action: nil)
    private let layoutPart = NSButton(checkboxWithTitle: "Раскладка", target: nil, action: nil)
    private let brath = NSButton(checkboxWithTitle: "Brath", target: nil, action: nil)
    private let brathPreferences: BrathPreferences
    private let pause = NSButton(checkboxWithTitle: "Приостановить запись", target: nil, action: nil)
    private let permissions = NSStackView()
    private let appearanceChoice = NSPopUpButton()
    private let permissionState: () -> SettingsPermissionState
    init(settings: PultSettings, canClear: Bool, clear: @escaping () -> Void, permissionState: @escaping () -> SettingsPermissionState, brathPreferences: BrathPreferences, updates: UpdatePreferences, loginState: @escaping @MainActor () -> SettingsLoginState, version: String) {
        self.updates = updates; self.loginState = loginState
        self.brathPreferences = brathPreferences
        self.settings = settings; self.clear = clear; self.permissionState = permissionState
        super.init(height: 422)
        login.target = self; login.action = #selector(toggleLogin)
        NotificationCenter.default.addObserver(self, selector: #selector(syncLogin), name: LoginLaunchController.statusDidChange, object: nil)
        pause.target = self; pause.action = #selector(togglePause)
        brath.target = self; brath.action = #selector(toggleBrath)
        brath.identifier = NSUserInterfaceItemIdentifier("brathEnabled")
        NotificationCenter.default.addObserver(self, selector: #selector(syncBrath), name: BrathPreferences.didChange, object: brathPreferences)
        let clearButton = NSButton(title: "Очистить историю…", target: self, action: #selector(clearHistory))
        clearButton.isEnabled = canClear
        appearanceChoice.addItems(withTitles: PultAppearance.allCases.map(\.title))
        appearanceChoice.target = self
        appearanceChoice.action = #selector(changeAppearance)
        appearanceChoice.identifier = NSUserInterfaceItemIdentifier("appearanceChoice")
        NotificationCenter.default.addObserver(self, selector: #selector(syncSettings), name: .pultSettingsDidChange, object: settings)
        for (button, key) in [(clipboardPart, "clipboardEnabled"), (screenshotsPart, "screenshotsEnabled"), (layoutPart, "layoutEnabled")] {
            button.identifier = NSUserInterfaceItemIdentifier(key)
            button.target = self
            button.action = #selector(togglePart(_:))
        }
        group("Приложение", rows: [("", login), ("", loginStatus), ("Оформление", appearanceChoice), ("Запись буфера", pause)])
        group("Части Хомяка", rows: [("", clipboardPart), ("", screenshotsPart), ("", layoutPart), ("", brath)])
        group("История", rows: [("Хранение", NSTextField(labelWithString: "на этом Mac, зашифровано")), ("", clearButton)])
        automaticUpdates.target = self; automaticUpdates.action = #selector(toggleUpdates)
        automaticUpdates.identifier = NSUserInterfaceItemIdentifier("automaticUpdates")
        checkUpdates.target = self; checkUpdates.action = #selector(checkForUpdates)
        checkUpdates.identifier = NSUserInterfaceItemIdentifier("checkUpdates")
        group("Обновления", rows: [("", automaticUpdates), ("", checkUpdates), ("Версия", NSTextField(labelWithString: version)), ("", updateStatus)])
        NotificationCenter.default.addObserver(self, selector: #selector(syncUpdateStatus), name: UpdatePreferences.statusDidChange, object: updates)
        syncUpdateStatus()
        permissions.orientation = .vertical; permissions.alignment = .leading; permissions.spacing = 10
        wideGroup("Разрешения", content: permissions)
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { NotificationCenter.default.removeObserver(self) }
    @objc private func changeAppearance() {
        settings.appearance = PultAppearance.allCases[appearanceChoice.indexOfSelectedItem]
    }
    @objc private func syncAppearance() {
        appearanceChoice.selectItem(at: PultAppearance.allCases.firstIndex(of: settings.appearance) ?? 0)
    }
    @objc private func togglePart(_ sender: NSButton) {
        let enabled = sender.state == .on
        switch sender.identifier?.rawValue {
        case "clipboardEnabled": settings.clipboardEnabled = enabled
        case "screenshotsEnabled": settings.screenshotsEnabled = enabled
        case "layoutEnabled": settings.layoutEnabled = enabled
        default: break
        }
    }
    @objc private func syncSettings() {
        syncAppearance()
        clipboardPart.state = settings.clipboardEnabled ? .on : .off
        screenshotsPart.state = settings.screenshotsEnabled ? .on : .off
        layoutPart.state = settings.layoutEnabled ? .on : .off
        pause.state = settings.recordingPaused ? .on : .off
        pause.isEnabled = settings.clipboardEnabled
    }
    @objc private func syncLogin() {
        let state = loginState()
        login.state = state.isEnabled ? .on : .off
        loginStatus.stringValue = state.statusText
    }
    @objc private func toggleBrath() {
        brathPreferences.isEnabled = brath.state == .on
    }
    @objc private func syncBrath() {
        brath.state = brathPreferences.isEnabled ? .on : .off
    }
    @objc private func syncUpdateStatus() {
        updateStatus.stringValue = updates.status
        automaticUpdates.state = updates.isEnabled ? .on : .off
        checkUpdates.title = updates.isReady ? "Обновить и перезапустить" : "Проверить обновления"
        checkUpdates.isEnabled = updates.isEnabled && updates.canInstallImmediately
    }
    @objc private func toggleUpdates() {
        updates.isEnabled = automaticUpdates.state == .on
        syncUpdateStatus()
    }
    @objc private func checkForUpdates() {
        if updates.isReady { updates.installNow() }
        else { updates.checkForUpdates() }
    }
    func refresh() {
        syncUpdateStatus()
        syncSettings()
        syncBrath()
        let state = loginState()
        login.state = state.isEnabled ? .on : .off
        loginStatus.stringValue = state.statusText
        pause.state = settings.recordingPaused ? .on : .off
        permissions.arrangedSubviews.forEach { permissions.removeArrangedSubview($0); $0.removeFromSuperview() }
        let current = permissionState()
        let values = [("Запись экрана", current.screenCapture, "Privacy_ScreenCapture"),
                      ("Мониторинг ввода", current.inputMonitoring, "Privacy_ListenEvent"),
                      ("Универсальный доступ", current.accessibility, "Privacy_Accessibility")]
        let grid = NSGridView(views: values.map { title, granted, pane in
            let label = NSTextField(labelWithString: title); label.alignment = .right
            let state = NSTextField(labelWithString: granted ? "Выдано" : "Не выдано")
            state.textColor = .labelColor
            let icon = NSImageView()
            icon.image = NSImage(systemSymbolName: granted ? "checkmark.circle.fill" : "exclamationmark.circle", accessibilityDescription: nil)
            icon.contentTintColor = granted ? .systemGreen : .systemOrange
            icon.symbolConfiguration = .init(pointSize: 14, weight: .regular)
            icon.widthAnchor.constraint(equalToConstant: 14).isActive = true
            icon.heightAnchor.constraint(equalToConstant: 14).isActive = true
            let status = NSStackView(views: [icon, state])
            status.alignment = .centerY
            status.spacing = 6
            guard !granted else { return [label, status, NSGridCell.emptyContentView] }
            let button = NSButton(title: "Открыть настройки", target: self, action: #selector(openPermission(_:)))
            button.identifier = NSUserInterfaceItemIdentifier(pane)
            button.controlSize = .small
            return [label, status, button]
        })
        grid.identifier = NSUserInterfaceItemIdentifier("settingsPermissions")
        grid.columnSpacing = 16; grid.rowSpacing = 12; grid.yPlacement = .center
        grid.column(at: 0).width = 180; grid.column(at: 0).xPlacement = .trailing
        grid.column(at: 1).xPlacement = .leading; grid.column(at: 2).xPlacement = .leading
        settingsTypography(grid)
        permissions.addArrangedSubview(grid)
    }
    @objc private func togglePause() { settings.recordingPaused = pause.state == .on }
    @objc private func clearHistory() { clear() }
    @objc private func toggleLogin() {
        LoginLaunchController.shared.setEnabled(login.state == .on)
        refresh()
    }
    @objc private func openPermission(_ sender: NSButton) {
        guard let pane = sender.identifier?.rawValue,
              let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?" + pane) else { return }
        NSWorkspace.shared.open(url)
    }
}

@MainActor private final class ClipboardSettingsView: SettingsForm, NSTextFieldDelegate {
    private let settings: PultSettings
    private var fields: [Int: NSTextField] = [:]
    private var steppers: [Int: NSStepper] = [:]
    init(settings: PultSettings, snippets: NSView, applications: [String: SettingsApplication]) {
        self.settings = settings
        super.init(height: 610)
        let recorder = settingsRecorder(settings.clipboardHotkey) { settings.clipboardHotkey = $0; return settings.clipboardHotkey }
        group("История буфера", rows: [
            ("Сочетание", recorder),
            ("Срок хранения", numberControl(tag: 0, value: settings.retentionDays, min: 1, max: 365, increment: 1, unit: "дней")),
            ("Количество записей", numberControl(tag: 1, value: settings.maxItems, min: 100, max: 10000, increment: 100, unit: "записей")),
            ("Размер записи", numberControl(tag: 2, value: settings.maxClipMegabytes, min: 1, max: 1024, increment: 1, unit: "МиБ")),
            ("Размер истории", numberControl(tag: 3, value: settings.maxHistoryMegabytes, min: 1, max: 102400, increment: 1, unit: "МиБ"))
        ])
        wideGroup("Программы-исключения", content: ApplicationExclusions(read: { settings.excludedBundleIDs }, write: { settings.excludedBundleIDs = $0 }, applications: applications))
        wideGroup("Шаблоны", content: snippets)
    }
    required init?(coder: NSCoder) { fatalError() }
    private func numberControl(tag: Int, value: Int, min: Double, max: Double, increment: Double, unit: String) -> NSView {
        let field = NSTextField(string: String(value)); field.tag = tag; field.delegate = self
        let formatter = NumberFormatter(); formatter.allowsFloats = false
        formatter.minimum = NSNumber(value: min); formatter.maximum = NSNumber(value: max)
        field.formatter = formatter
        field.widthAnchor.constraint(equalToConstant: 88).isActive = true
        let stepper = NSStepper(); stepper.tag = tag; stepper.minValue = min; stepper.maxValue = max
        stepper.increment = increment; stepper.integerValue = value
        stepper.target = self; stepper.action = #selector(numberChanged(_:))
        fields[tag] = field; steppers[tag] = stepper
        return NSStackView(views: [field, stepper, NSTextField(labelWithString: unit)])
    }
    @objc private func numberChanged(_ sender: NSStepper) { apply(tag: sender.tag, value: sender.integerValue) }
    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSTextField, let value = Int(field.stringValue) else { return }
        apply(tag: field.tag, value: value)
    }
    private func apply(tag: Int, value: Int) {
        guard let stepper = steppers[tag], (stepper.minValue...stepper.maxValue).contains(Double(value)) else { return }
        switch tag {
        case 0: settings.retentionDays = value
        case 1: settings.maxItems = value
        case 2: settings.maxClipMegabytes = value
        default: settings.maxHistoryMegabytes = value
        }
        fields[tag]?.integerValue = value; stepper.integerValue = value
    }
}

@MainActor private final class ScreenshotSettingsView: SettingsForm {
    private let settings: PultSettings
    private let percent = NSTextField(labelWithString: "")
    init(settings: PultSettings) {
        self.settings = settings
        super.init(height: 300)
        let recorder = settingsRecorder(settings.screenshotHotkey) { settings.screenshotHotkey = $0; return settings.screenshotHotkey }
        let videoRecorder = settingsRecorder(settings.videoHotkey) { settings.videoHotkey = $0; return settings.videoHotkey }
        let folder = NSStackView(views: [NSTextField(labelWithString: "~/Screenshots"), NSButton(title: "Показать в Finder", target: self, action: #selector(showFolder))])
        let slider = NSSlider(value: settings.screenshotDimLevel, minValue: 0, maxValue: 0.9, target: self, action: #selector(dimChanged(_:)))
        slider.widthAnchor.constraint(equalToConstant: 220).isActive = true
        slider.setAccessibilityLabel("Затемнение экрана")
        percent.stringValue = "\(Int((settings.screenshotDimLevel * 100).rounded())) %"
        percent.font = .systemFont(ofSize: 13)
        percent.widthAnchor.constraint(equalToConstant: 48).isActive = true
        group("Снимок области", rows: [("Сочетание", recorder), ("Папка сохранения", folder)])
        group("Запись видео", rows: [("Сочетание", videoRecorder)])
        group("Редактор", rows: [("Затемнение экрана", NSStackView(views: [slider, percent])), ("Сохранить", settingsNote("⌃S — сохранить PNG и закрыть")), ("Скопировать", settingsNote("⌃C — скопировать и закрыть"))])
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func dimChanged(_ sender: NSSlider) {
        settings.screenshotDimLevel = (sender.doubleValue * 100).rounded() / 100
        percent.stringValue = "\(Int((settings.screenshotDimLevel * 100).rounded())) %"
    }
    @objc private func showFolder() {
        guard let folder = try? ShotFiles.directory() else { return }
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: folder.path)
    }
}

@MainActor private final class LayoutSettingsView: SettingsForm {
    private let settings: PultSettings
    private let automatic = NSButton(checkboxWithTitle: "Включено", target: nil, action: nil)
    private let keepQuotes = NSButton(checkboxWithTitle: "Не менять кавычки", target: nil, action: nil)
    private let exclusions: ApplicationExclusions
    private let words: LayoutWordsView
    private var observer: NSObjectProtocol?
    init(settings: PultSettings, applications: [String: SettingsApplication]) {
        self.settings = settings
        words = LayoutWordsView(vocabulary: settings.layoutVocabulary)
        exclusions = ApplicationExclusions(read: { settings.layoutExcludedBundleIDs }, write: { settings.layoutExcludedBundleIDs = $0 }, applications: applications)
        super.init(height: 368)
        automatic.state = settings.layoutAutoSwitch ? .on : .off
        automatic.target = self; automatic.action = #selector(toggleAuto)
        keepQuotes.font = .systemFont(ofSize: 13, weight: .regular)
        keepQuotes.state = settings.layoutKeepQuotes ? .on : .off
        keepQuotes.target = self; keepQuotes.action = #selector(toggleQuotes)
        let recorder = settingsRecorder(settings.layoutCaseHotkey) { settings.layoutCaseHotkey = $0; return settings.layoutCaseHotkey }
        group("Раскладка", rows: [("Автопереключение", automatic), ("", keepQuotes), ("Последнее слово / отмена", NSTextField(labelWithString: "⌥")), ("Сменить регистр", recorder)])
        wideGroup("Программы-исключения", content: exclusions)
        stack.addArrangedSubview(settingsNote("Исключения отключают автоматику; ручные сочетания работают."))
        wideGroup("Слова-исключения", content: words)
        observer = NotificationCenter.default.addObserver(forName: .pultSettingsDidChange, object: settings, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.automatic.state = self.settings.layoutAutoSwitch ? .on : .off
                self.keepQuotes.state = self.settings.layoutKeepQuotes ? .on : .off
                self.exclusions.reload()
                self.words.reload()
            }
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }
    @objc private func toggleAuto() { settings.layoutAutoSwitch = automatic.state == .on }
    @objc private func toggleQuotes() { settings.layoutKeepQuotes = keepQuotes.state == .on }
}

@MainActor private final class LayoutWordsView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    private let vocabulary: LayoutVocabulary
    private let count = NSTextField(labelWithString: "")
    private let table = NSTableView()
    private var rules: [LayoutRule] = []
    init(vocabulary: LayoutVocabulary) {
        self.vocabulary = vocabulary
        super.init(frame: .zero)
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        table.rowHeight = 24
        table.usesAlternatingRowBackgroundColors = true
        for (id, title, width) in [("word", "Слово", 170.0), ("action", "Правило", 168.0), ("source", "Источник", 118.0), ("count", "Счётчик", 82.0)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            column.title = title
            column.width = width
            column.headerCell.font = .systemFont(ofSize: 13, weight: .semibold)
            table.addTableColumn(column)
        }
        table.delegate = self
        table.dataSource = self
        scroll.documentView = table
        let add = NSButton(title: "+", target: self, action: #selector(addWord))
        let remove = NSButton(title: "−", target: self, action: #selector(removeWord))
        add.setAccessibilityLabel("Добавить слово-исключение")
        remove.setAccessibilityLabel("Удалить слово-исключение")
        let buttons = NSStackView(views: [add, remove])
        buttons.spacing = 6
        let content = NSStackView(views: [count, scroll, buttons])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 8
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor), content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.topAnchor.constraint(equalTo: topAnchor), content.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.widthAnchor.constraint(equalTo: content.widthAnchor), scroll.heightAnchor.constraint(equalToConstant: 148)
        ])
        reload()
    }
    required init?(coder: NSCoder) { fatalError() }
    func reload() {
        rules = vocabulary.rules
        count.stringValue = "Слов из словаря: \(rules.filter { $0.source == .dictionary }.count)"
        count.font = .systemFont(ofSize: 13)
        table.reloadData()
    }
    func numberOfRows(in tableView: NSTableView) -> Int { rules.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rules.indices.contains(row) else { return nil }
        let rule = rules[row]
        let text: String
        switch tableColumn?.identifier.rawValue {
        case "word": text = rule.word
        case "action": text = rule.action.title
        case "source": text = rule.source.title
        default: text = String(rule.confirmations)
        }
        let cell = NSTextField(labelWithString: text)
        cell.font = .systemFont(ofSize: 13)
        cell.lineBreakMode = .byTruncatingTail
        return cell
    }
    @objc private func addWord() {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = "Добавить слово-исключение"
        alert.addButton(withTitle: "Добавить")
        alert.addButton(withTitle: "Отмена")
        let word = NSTextField(string: "")
        word.placeholderString = "Слово в набранной раскладке"
        word.font = .systemFont(ofSize: 13)
        let action = NSPopUpButton()
        action.addItems(withTitles: LayoutRuleAction.allCases.map(\.title))
        action.font = .systemFont(ofSize: 13)
        let form = NSStackView(views: [word, action])
        form.orientation = .vertical
        form.alignment = .leading
        form.spacing = 10
        form.frame = NSRect(x: 0, y: 0, width: 340, height: 66)
        word.widthAnchor.constraint(equalTo: form.widthAnchor).isActive = true
        alert.accessoryView = form
        alert.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                guard response == .alertFirstButtonReturn, let self else { return }
                let text = word.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                guard LayoutVocabulary.valid(text) else { NSSound.beep(); return }
                self.vocabulary.add(text, action: LayoutRuleAction.allCases[action.indexOfSelectedItem])
                self.reload()
            }
        }
    }
    @objc private func removeWord() {
        guard rules.indices.contains(table.selectedRow) else { return }
        vocabulary.remove(rules[table.selectedRow].word)
        reload()
    }
}

@MainActor public final class SettingsView: NSView, NSToolbarDelegate {
    public static let sections = [("general", "Общие", "gearshape"), ("clipboard", "Буфер", "doc.on.clipboard"), ("screenshots", "Снимки", "camera.viewfinder"), ("layout", "Раскладка", "keyboard")]
    private let snippetSettings: SnippetSettingsView
    private var pages: [String: SettingsForm] = [:]
    private var selected = "general"
    private lazy var toolbar: NSToolbar = {
        let toolbar = NSToolbar(identifier: "Pult.Settings")
        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        toolbar.allowsUserCustomization = false
        toolbar.selectedItemIdentifier = NSToolbarItem.Identifier(selected)
        return toolbar
    }()
    private var activationObserver: NSObjectProtocol?
    public init(settings: PultSettings, clipboard: ClipboardModule?, clearHistory: @escaping () -> Void = {}, applications: [String: SettingsApplication] = [:], permissionState: @escaping () -> SettingsPermissionState = { .current }, brathPreferences: BrathPreferences? = nil, updates: UpdatePreferences? = nil, loginState: @escaping @MainActor () -> SettingsLoginState = { .current }, version: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—") {
        snippetSettings = SnippetSettingsView(clipboard: clipboard)
        super.init(frame: NSRect(x: 0, y: 0, width: 620, height: 386))
        pages = ["general": GeneralSettingsView(settings: settings, canClear: clipboard != nil, clear: clearHistory, permissionState: permissionState, brathPreferences: brathPreferences ?? .shared, updates: updates ?? .shared, loginState: loginState, version: version),
                 "clipboard": ClipboardSettingsView(settings: settings, snippets: snippetSettings, applications: applications),
                 "screenshots": ScreenshotSettingsView(settings: settings), "layout": LayoutSettingsView(settings: settings, applications: applications)]
        selectSection("general")
    }
    public required init?(coder: NSCoder) { fatalError() }
    deinit { if let activationObserver { NotificationCenter.default.removeObserver(activationObserver) } }
    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        window.toolbar = toolbar
        window.toolbarStyle = .preference
        if let activationObserver { NotificationCenter.default.removeObserver(activationObserver) }
        activationObserver = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { (self?.pages["general"] as? GeneralSettingsView)?.refresh() }
        }
        selectSection(selected)
    }
    public func selectSection(_ id: String) {
        guard let page = pages[id] else { return }
        window?.makeFirstResponder(nil)
        subviews.forEach { $0.removeFromSuperview() }
        selected = id
        toolbar.selectedItemIdentifier = NSToolbarItem.Identifier(id)
        page.frame.origin = .zero
        addSubview(page)
        (page as? GeneralSettingsView)?.refresh()
        settingsTypography(page)
        page.layoutSubtreeIfNeeded()
        page.setFrameSize(NSSize(width: 620, height: page.stack.fittingSize.height + 40))
        if let window {
            let top = window.frame.maxY
            window.setContentSize(page.frame.size)
            window.setFrameOrigin(NSPoint(x: window.frame.minX, y: top - window.frame.height))
            window.title = Self.sections.first { $0.0 == id }?.1 ?? "Настройки Хомяка"
        }
        frame.size = page.frame.size
    }
    public func createSnippet(_ draft: SnippetDraft) {
        selectSection("clipboard")
        snippetSettings.createSnippet(draft)
    }
    public func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { Self.sections.map { NSToolbarItem.Identifier($0.0) } }
    public func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarAllowedItemIdentifiers(toolbar) }
    public func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarAllowedItemIdentifiers(toolbar) }
    public func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard let section = Self.sections.first(where: { $0.0 == id.rawValue }) else { return nil }
        let item = NSToolbarItem(itemIdentifier: id)
        item.label = section.1
        item.image = NSImage(systemSymbolName: section.2, accessibilityDescription: section.1)
        item.target = self; item.action = #selector(selectToolbarItem(_:))
        return item
    }
    @objc private func selectToolbarItem(_ sender: NSToolbarItem) { selectSection(sender.itemIdentifier.rawValue) }
}

@MainActor private final class RecorderButton: NSButton {
    var settings: PultSettings?
    var combo: KeyCombo? { didSet { if !recording { title = combo?.displayString ?? "Назначить…" } } }
    var onRecorded: ((KeyCombo) -> Void)?
    private(set) var recording = false
    private var resignObserver: NSObjectProtocol?
    override var acceptsFirstResponder: Bool { true }

    @objc func beginRecording() {
        guard !recording else { return }
        recording = true
        NotificationCenter.default.post(name: .pultHotkeyRecordingChanged, object: nil, userInfo: ["recording": true])
        title = "Нажмите сочетание…"
        window?.makeFirstResponder(self)
        resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.finish() }
        }
    }

    override func keyDown(with event: NSEvent) {
        guard recording else { super.keyDown(with: event); return }
        if Int(event.keyCode) == kVK_Escape { finish(); return }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option])
        guard !modifiers.isEmpty else { return }
        let value = KeyCombo(event: event)
        combo = value
        settings?.clipboardHotkey = value
        finish()
        onRecorded?(value)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard recording, window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
        keyDown(with: event)
        return true
    }

    override func resignFirstResponder() -> Bool { finish(); return super.resignFirstResponder() }

    private func finish() {
        guard recording else { return }
        recording = false
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        NotificationCenter.default.post(name: .pultHotkeyRecordingChanged, object: nil, userInfo: ["recording": false])
        title = settings?.clipboardHotkey.displayString ?? combo?.displayString ?? "Назначить…"
    }
}

@MainActor private final class SnippetSettingsView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    private let clipboard: ClipboardModule?
    private let table = NSTableView()
    private let titleField = NSTextField(string: "")
    private let textView = NSTextView()
    private let recorder = RecorderButton()
    private let errorLabel = NSTextField(wrappingLabelWithString: "")
    private let saveButton = NSButton(title: "Сохранить", target: nil, action: nil)
    private var rows: [Snippet] = []
    private var reloading = false
    private var editingID: Int64?
    private var hiddenText: String?
    private let revealButton = NSButton(title: "Показать", target: nil, action: nil)
    private var observer: NSObjectProtocol?
    private var editorPanel: NSPanel?

    init(clipboard: ClipboardModule?) {
        self.clipboard = clipboard
        super.init(frame: .zero)
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("snippet")))
        table.headerView = nil
        table.rowHeight = 28
        table.dataSource = self
        table.delegate = self
        let list = NSScrollView()
        list.hasVerticalScroller = true
        list.borderType = .bezelBorder
        list.documentView = table
        list.heightAnchor.constraint(equalToConstant: 84).isActive = true
        let add = NSButton(title: "Создать…", target: self, action: #selector(newSnippet))
        let edit = NSButton(title: "Изменить…", target: self, action: #selector(editSnippet))
        let remove = NSButton(title: "Удалить", target: self, action: #selector(deleteSnippet))
        table.target = self
        table.doubleAction = #selector(editSnippet)
        let buttons = NSStackView(views: [add, edit, remove])
        titleField.placeholderString = "Название"
        let textScroll = NSScrollView()
        textScroll.documentView = textView
        textScroll.hasVerticalScroller = true
        textScroll.borderType = .bezelBorder
        textScroll.heightAnchor.constraint(equalToConstant: 120).isActive = true
        textView.isRichText = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.font = .systemFont(ofSize: 13)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainerInset = NSSize(width: 6, height: 6)
        recorder.combo = nil
        recorder.bezelStyle = .rounded
        recorder.target = recorder
        recorder.action = #selector(RecorderButton.beginRecording)
        recorder.onRecorded = { [weak self] _ in self?.errorLabel.stringValue = "" }
        let clear = NSButton(title: "Снять сочетание", target: self, action: #selector(clearHotkey))
        let hotkeys = NSStackView(views: [NSTextField(labelWithString: "Сочетание"), recorder, clear])
        saveButton.target = self
        saveButton.action = #selector(saveSnippet)
        errorLabel.textColor = .systemRed
        errorLabel.font = .systemFont(ofSize: 13)
        revealButton.target = self
        revealButton.action = #selector(revealText)
        revealButton.isHidden = true
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 580, height: 390), styleMask: [.titled], backing: .buffered, defer: false)
        panel.title = "Шаблон"
        panel.isReleasedWhenClosed = false
        let editor = NSStackView(views: [titleField, textScroll, revealButton, hotkeys, errorLabel,
            NSStackView(views: [NSButton(title: "Отмена", target: self, action: #selector(cancelEditor)), saveButton])])
        editor.orientation = .vertical
        editor.alignment = .leading
        editor.spacing = 12
        editor.translatesAutoresizingMaskIntoConstraints = false
        panel.contentView?.addSubview(editor)
        if let content = panel.contentView {
            NSLayoutConstraint.activate([
                editor.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
                editor.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
                editor.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
                titleField.widthAnchor.constraint(equalTo: editor.widthAnchor),
                textScroll.widthAnchor.constraint(equalTo: editor.widthAnchor),
                errorLabel.widthAnchor.constraint(equalTo: editor.widthAnchor)
            ])
        }
        saveButton.keyEquivalent = "\r"
        settingsTypography(editor)
        editorPanel = panel
        let stack = NSStackView(views: [list, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            list.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        if let clipboard {
            observer = NotificationCenter.default.addObserver(forName: .pultSnippetsDidChange, object: clipboard, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.reload() } }
            clipboard.model.reloadSnippets()
        }
        reload()
        saveButton.isEnabled = clipboard != nil
        add.isEnabled = clipboard != nil
        remove.isEnabled = clipboard != nil
        edit.isEnabled = clipboard != nil
        recorder.isEnabled = clipboard != nil
        if clipboard == nil { errorLabel.stringValue = "Шаблоны недоступны: история не открыта." }
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    private func reload() {
        reloading = true
        defer { reloading = false }
        let previousRow = table.selectedRow
        rows = clipboard?.model.snippets ?? []
        table.reloadData()
        if let id = editingID, let index = rows.firstIndex(where: { $0.id == id }) {
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            errorLabel.stringValue = clipboard?.snippetHotkeyErrors[id] ?? ""
        } else if previousRow >= 0, !rows.isEmpty {
            let index = min(previousRow, rows.count - 1)
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            editingID = rows[index].id
        } else {
            editingID = nil
        }
    }
    @objc private func newSnippet() {
        guard saveButton.isEnabled else { return }
        table.deselectAll(nil)
        editingID = nil
        titleField.stringValue = ""
        setEditorText("")
        recorder.combo = nil
        errorLabel.stringValue = ""
        showEditor()
    }
    private func showEditor() {
        guard let window, let editorPanel, editorPanel.sheetParent == nil else { return }
        window.beginSheet(editorPanel)
        editorPanel.makeFirstResponder(titleField)
    }
    @objc private func cancelEditor() {
        guard saveButton.isEnabled, let editorPanel else { return }
        editorPanel.sheetParent?.endSheet(editorPanel)
    }
    @objc private func editSnippet() {
        guard saveButton.isEnabled, rows.indices.contains(table.selectedRow) else { return }
        loadSelection()
        showEditor()
    }
    public func createSnippet(_ draft: SnippetDraft) {
        guard saveButton.isEnabled else { return }
        newSnippet()
        titleField.stringValue = draft.title
        setEditorText(draft.text)
    }
    private func setEditorText(_ text: String) {
        hiddenText = secretKind(text: text) == nil ? nil : text
        textView.string = snippetDisplayText(text)
        textView.isEditable = hiddenText == nil
        revealButton.isHidden = hiddenText == nil
    }
    @objc private func revealText() {
        guard saveButton.isEnabled, let text = hiddenText else { return }
        textView.string = snippetDisplayText(text, revealed: true)
        hiddenText = nil
        textView.isEditable = true
        revealButton.isHidden = true
    }
    @objc private func clearHotkey() { recorder.combo = nil; errorLabel.stringValue = "" }
    @objc private func deleteSnippet() {
        guard saveButton.isEnabled else { return }
        guard rows.indices.contains(table.selectedRow) else { return }
        clipboard?.deleteSnippet(id: rows[table.selectedRow].id)
        editingID = nil
        reload()
    }
    @objc private func saveSnippet() {
        guard let clipboard else { return }
        let title = titleField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { errorLabel.stringValue = "Укажите название шаблона."; return }
        saveButton.isEnabled = false
        titleField.isEnabled = false
        textView.isEditable = false
        recorder.isEnabled = false
        let previousIDs = Set(rows.map(\.id))
        clipboard.saveSnippet(id: editingID, title: title, text: hiddenText ?? textView.string, hotkey: recorder.combo) { [weak self] error in
            guard let self else { return }
            self.saveButton.isEnabled = true
            self.titleField.isEnabled = true
            self.textView.isEditable = self.hiddenText == nil
            self.recorder.isEnabled = true
            self.errorLabel.stringValue = error ?? ""
            if error == nil {
                if self.editingID == nil { self.editingID = clipboard.model.snippets.first(where: { !previousIDs.contains($0.id) })?.id }
                self.reload()
                self.cancelEditor()
            }
        }
    }
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let snippet = rows[row]
        let label = NSTextField(labelWithString: snippet.title + (snippet.hotkey.map { "    " + $0.displayString } ?? ""))
        label.font = .systemFont(ofSize: 13)
        if clipboard?.snippetHotkeyErrors[snippet.id] != nil { label.textColor = .systemRed }
        return label
    }
    func tableViewSelectionDidChange(_ notification: Notification) { loadSelection() }
    private func loadSelection() {
        guard !reloading, saveButton.isEnabled, rows.indices.contains(table.selectedRow) else { return }
        let snippet = rows[table.selectedRow]
        editingID = snippet.id
        titleField.stringValue = snippet.title
        setEditorText(snippet.text)
        recorder.combo = snippet.hotkey
        errorLabel.stringValue = clipboard?.snippetHotkeyErrors[snippet.id] ?? ""
    }
}
