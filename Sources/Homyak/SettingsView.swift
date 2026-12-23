import AppKit
import ServiceManagement
import HomyakCore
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
        control.font = .systemFont(ofSize: control.identifier?.rawValue == "settingsNote" ? 12 : 13, weight: control.identifier?.rawValue == "settingsSectionHeading" ? .semibold : .regular)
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

@MainActor private func styleSettingsNote(_ label: NSTextField) {
    label.identifier = NSUserInterfaceItemIdentifier("settingsNote")
    label.font = .systemFont(ofSize: 12)
    label.textColor = .secondaryLabelColor
}

@MainActor private func settingsNote(_ text: String) -> NSTextField {
    let label = NSTextField(wrappingLabelWithString: text)
    styleSettingsNote(label)
    return label
}

@MainActor private final class SettingsCard: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.masksToBounds = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 9, yRadius: 9)
        NSColor.controlBackgroundColor.setFill()
        path.fill()
        NSColor.separatorColor.setStroke()
        path.lineWidth = 0.5
        path.stroke()
    }
}

@MainActor private func settingsSeparator() -> NSBox {
    let separator = NSBox()
    separator.boxType = .separator
    return separator
}

@MainActor private func settingsKey(_ text: String, explanation: String? = nil) -> NSView {
    let label = NSTextField(labelWithString: text)
    label.alignment = .center
    let key = SettingsCard()
    label.translatesAutoresizingMaskIntoConstraints = false
    key.addSubview(label)
    NSLayoutConstraint.activate([
        label.leadingAnchor.constraint(equalTo: key.leadingAnchor, constant: 8),
        label.trailingAnchor.constraint(equalTo: key.trailingAnchor, constant: -8),
        label.centerYAnchor.constraint(equalTo: key.centerYAnchor),
        key.heightAnchor.constraint(equalToConstant: 24), key.widthAnchor.constraint(greaterThanOrEqualToConstant: 34)
    ])
    guard let explanation else { return key }
    let row = NSStackView(views: [key, settingsNote(explanation)])
    row.alignment = .centerY
    row.spacing = 8
    return row
}

@MainActor private func settingsTable(_ table: NSTableView, scroll: NSScrollView) {
    table.style = .plain
    table.rowHeight = 24
    table.intercellSpacing = NSSize(width: 0, height: 0)
    table.selectionHighlightStyle = .regular
    table.usesAlternatingRowBackgroundColors = false
    scroll.borderType = .noBorder
    scroll.automaticallyAdjustsContentInsets = false
    scroll.contentInsets = NSEdgeInsets(top: 6, left: 0, bottom: 6, right: 0)
}

@MainActor private func settingsCell(_ content: NSView, trailing: Bool = false, inset: CGFloat = 12) -> NSView {
    let cell = NSTableCellView()
    content.translatesAutoresizingMaskIntoConstraints = false
    cell.addSubview(content)
    if let label = content as? NSTextField { cell.textField = label }
    if let row = content as? NSStackView {
        cell.textField = row.arrangedSubviews.compactMap { $0 as? NSTextField }.first
        cell.imageView = row.arrangedSubviews.compactMap { $0 as? NSImageView }.first
    }
    NSLayoutConstraint.activate([
        content.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: inset),
        content.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -inset),
        content.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
    ])
    if trailing, let label = content as? NSTextField { label.alignment = .right }
    return cell
}

@MainActor private final class SettingsListButton: NSButton {
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0) }
}

@MainActor private final class SettingsListActions: NSStackView {
    let add: NSButton
    let remove: NSButton
    init(add: String, remove: String) {
        self.add = SettingsListButton(image: NSImage(systemSymbolName: "plus", accessibilityDescription: add)!, target: nil, action: nil)
        self.remove = SettingsListButton(image: NSImage(systemSymbolName: "minus", accessibilityDescription: remove)!, target: nil, action: nil)
        super.init(frame: .zero)
        alignment = .centerY
        spacing = 0
        for (button, label) in [(self.add, add), (self.remove, remove)] {
            button.isBordered = false
            button.controlSize = .small
            button.setAccessibilityLabel(label)
            button.widthAnchor.constraint(equalToConstant: 22).isActive = true
            button.heightAnchor.constraint(equalToConstant: 22).isActive = true
            addArrangedSubview(button)
        }
        self.remove.isEnabled = false
    }
    required init?(coder: NSCoder) { fatalError() }
}

@MainActor private func settingsList(_ scroll: NSScrollView, buttons: [NSView], note: NSView? = nil, tableInset: CGFloat = 0) -> NSStackView {
    let actions = NSStackView(views: buttons)
    actions.alignment = .centerY
    actions.spacing = 6
    actions.edgeInsets = NSEdgeInsets(top: 5, left: 12, bottom: 5, right: 12)
    let separator = NSBox()
    separator.boxType = .custom
    separator.borderWidth = 0
    separator.isTransparent = false
    separator.fillColor = .separatorColor
    separator.heightAnchor.constraint(equalToConstant: 1).isActive = true
    let stack = NSStackView()
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 0
    if let note {
        let inset = NSStackView(views: [note])
        inset.orientation = .vertical
        inset.alignment = .leading
        inset.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 2, right: 12)
        stack.addArrangedSubview(inset)
        inset.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }
    var tableContent: NSView = scroll
    if tableInset > 0 {
        let inset = NSStackView(views: [scroll])
        inset.edgeInsets = NSEdgeInsets(top: 0, left: tableInset, bottom: 0, right: tableInset)
        tableContent = inset
    }
    for view in [tableContent, separator, actions] {
        stack.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }
    return stack
}

@MainActor private func settingsEmbed(_ content: NSView, in view: NSView, inset: CGFloat = 0) {
    content.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(content)
    NSLayoutConstraint.activate([
        content.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: inset), content.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -inset),
        content.topAnchor.constraint(equalTo: view.topAnchor, constant: inset), content.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -inset)
    ])
}

@MainActor private class SettingsForm: NSView {
    let stack = NSStackView()
    var rowHeight: CGFloat = 31
    var rowInset: CGFloat = 4
    private(set) var labelWidth: CGFloat = 0
    var valueOffset: CGFloat = 200 {
        didSet { valueLeadingConstraints.forEach { $0.constant = valueOffset } }
    }
    private var valueLeadingConstraints: [NSLayoutConstraint] = []
    init(height: CGFloat) {
        super.init(frame: NSRect(x: 0, y: 0, width: 620, height: height))
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 18
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 22),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -22),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 20)
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
    func group(_ title: String, rows: [(String, NSView)], noteLeading: CGFloat? = nil, noteBottom: CGFloat = 0, help: [String: SettingsHelpTopic] = [:], sectionHelp: SettingsHelpTopic? = nil) {
        let content = NSStackView()
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 0
        content.edgeInsets = NSEdgeInsets(top: 4, left: 12, bottom: 4, right: 12)
        for (index, pair) in rows.enumerated() {
            let (title, value) = pair
            let note = value.identifier?.rawValue == "settingsNote"
            let topic = help[title] ?? (value as? NSButton).flatMap { help[$0.title] }
            if index > 0 && !note {
                let separator = settingsSeparator()
                content.addArrangedSubview(separator)
                separator.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -24).isActive = true
            }
            let row = NSView()
            row.translatesAutoresizingMaskIntoConstraints = false
            value.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(value)
            if !title.isEmpty {
                let label = NSTextField(labelWithString: title)
                let labelView: NSView
                if let topic {
                    let inline = NSStackView(views: [label, SettingsHelpButton(topic: topic)])
                    inline.spacing = 4
                    inline.alignment = .centerY
                    inline.setHuggingPriority(.required, for: .horizontal)
                    label.setContentHuggingPriority(.required, for: .horizontal)
                    labelView = inline
                } else { labelView = label }
                labelWidth = max(labelWidth, label.intrinsicContentSize.width + (topic == nil ? 0 : 26))
                labelView.translatesAutoresizingMaskIntoConstraints = false
                row.addSubview(labelView)
                label.setContentCompressionResistancePriority(.required, for: .horizontal)
                let labelAlignment = (value as? NSStackView).flatMap { $0.orientation == .vertical ? $0.arrangedSubviews.first : nil } ?? row
                NSLayoutConstraint.activate([
                    labelView.leadingAnchor.constraint(equalTo: row.leadingAnchor), labelView.centerYAnchor.constraint(equalTo: labelAlignment.centerYAnchor),
                    labelView.trailingAnchor.constraint(lessThanOrEqualTo: value.leadingAnchor, constant: -16)
                ])
            }
            if title.isEmpty, let button = value as? NSButton, !button.isBordered, button.identifier?.rawValue != "settingsValue" {
                value.leadingAnchor.constraint(equalTo: row.leadingAnchor).isActive = true
            } else {
                let leading = value.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: note ? noteLeading ?? valueOffset : valueOffset)
                if !note || noteLeading == nil { valueLeadingConstraints.append(leading) }
                leading.isActive = true
            }
            if title.isEmpty, let topic {
                let hint = SettingsHelpButton(topic: topic)
                hint.translatesAutoresizingMaskIntoConstraints = false
                row.addSubview(hint)
                NSLayoutConstraint.activate([
                    hint.leadingAnchor.constraint(equalTo: value.trailingAnchor, constant: 4),
                    hint.centerYAnchor.constraint(equalTo: value.centerYAnchor),
                    hint.trailingAnchor.constraint(lessThanOrEqualTo: row.trailingAnchor)
                ])
            }
            if note { value.trailingAnchor.constraint(equalTo: row.trailingAnchor).isActive = true }
            else { value.trailingAnchor.constraint(lessThanOrEqualTo: row.trailingAnchor).isActive = true }
            if note && (noteLeading != nil || noteBottom > 0) {
                NSLayoutConstraint.activate([
                    value.topAnchor.constraint(equalTo: row.topAnchor),
                    value.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -(noteBottom > 0 ? noteBottom : 8))
                ])
            } else {
                NSLayoutConstraint.activate([
                    value.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                    value.topAnchor.constraint(greaterThanOrEqualTo: row.topAnchor, constant: note ? 0 : rowInset)
                ])
            }
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: note ? 22 : rowHeight - 1).isActive = true
            content.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -24).isActive = true
        }
        wideGroup(title, content: content, help: sectionHelp)
    }
    func wideGroup(_ title: String, content: NSView, note: NSTextField? = nil, help: SettingsHelpTopic? = nil) {
        let card = SettingsCard()
        let body = NSStackView(views: [content])
        body.orientation = .vertical
        body.alignment = .leading
        body.spacing = 0
        content.widthAnchor.constraint(equalTo: body.widthAnchor).isActive = true
        settingsEmbed(body, in: card)
        var views: [NSView] = []
        if !title.isEmpty {
            let heading = NSTextField(labelWithString: title)
            heading.font = .systemFont(ofSize: 13, weight: .semibold)
            heading.identifier = NSUserInterfaceItemIdentifier("settingsSectionHeading")
            if let help {
                let inline = NSStackView(views: [heading, SettingsHelpButton(topic: help)])
                inline.alignment = .centerY
                inline.spacing = 4
                views.append(inline)
            } else { views.append(heading) }
        }
        views.append(card)
        var footnote: NSStackView?
        if let note {
            let inset = NSStackView(views: [note])
            inset.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 12)
            views.append(inset)
            footnote = inset
        }
        let section = NSStackView(views: views)
        footnote?.widthAnchor.constraint(equalTo: card.widthAnchor).isActive = true
        section.orientation = .vertical
        section.alignment = .leading
        section.spacing = 7
        stack.addArrangedSubview(section)
        section.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        card.widthAnchor.constraint(equalTo: section.widthAnchor).isActive = true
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
    private let actions = SettingsListActions(add: "Добавить программу в исключения", remove: "Удалить программу из исключений")
    private let applications: [String: SettingsApplication]
    private let presentAddition: (() -> Void)?
    init(read: @escaping () -> [String], write: @escaping ([String]) -> Void, applications: [String: SettingsApplication], presentAddition: (() -> Void)? = nil) {
        self.read = read; self.write = write
        self.presentAddition = presentAddition
        self.applications = applications
        super.init(frame: .zero)
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("bundle")))
        table.headerView = nil
        table.rowHeight = 24
        table.dataSource = self; table.delegate = self
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        settingsTable(table, scroll: scroll)
        scroll.heightAnchor.constraint(equalToConstant: 90).isActive = true
        actions.add.target = self; actions.add.action = #selector(addApplication)
        actions.remove.target = self; actions.remove.action = #selector(removeApplication)
        actions.identifier = NSUserInterfaceItemIdentifier("applicationExclusionActions")
        settingsEmbed(settingsList(scroll, buttons: [actions]), in: self)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func addApplication() {
        if let presentAddition { presentAddition(); return }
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
        actions.remove.isEnabled = read().indices.contains(table.selectedRow)
    }
    func numberOfRows(in tableView: NSTableView) -> Int { read().count }
    func tableViewSelectionDidChange(_ notification: Notification) {
        actions.remove.isEnabled = read().indices.contains(table.selectedRow)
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
            return settingsCell(label)
        }
        let label = NSTextField(labelWithString: application.name)
        label.font = .systemFont(ofSize: 13)
        label.lineBreakMode = .byTruncatingMiddle
        let icon = NSImageView(image: application.icon)
        icon.imageScaling = .scaleProportionallyDown
        icon.widthAnchor.constraint(equalToConstant: 20).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 20).isActive = true
        icon.setAccessibilityElement(false)
        let cell = NSStackView(views: [icon, label])
        cell.spacing = 6
        cell.alignment = .centerY
        cell.toolTip = bundleID
        return settingsCell(cell)
    }
}

@MainActor private final class SettingsUpdateButton: NSButton {
    override var intrinsicContentSize: NSSize {
        let size = super.intrinsicContentSize
        return isBordered ? size : NSSize(width: size.width + 20, height: 22)
    }
    override func draw(_ dirtyRect: NSRect) {
        if !isBordered {
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).addClip()
            super.draw(dirtyRect)
            NSGraphicsContext.restoreGraphicsState()
        } else {
            super.draw(dirtyRect)
        }
    }
}

@MainActor private final class GeneralSettingsView: SettingsForm {
    private let updateStatus = NSTextField(wrappingLabelWithString: "")
    private let updates: UpdatePreferences
    private let loginState: @MainActor () -> SettingsLoginState
    private let automaticUpdates = NSButton(checkboxWithTitle: "Обновлять автоматически", target: nil, action: nil)
    private let checkUpdates = SettingsUpdateButton(title: "Проверить обновления", target: nil, action: nil)
    private let settings: HomyakSettings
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
    var onSizeChange: (() -> Void)?
    init(settings: HomyakSettings, canClear: Bool, clear: @escaping () -> Void, permissionState: @escaping () -> SettingsPermissionState, brathPreferences: BrathPreferences, updates: UpdatePreferences, loginState: @escaping @MainActor () -> SettingsLoginState, version: String) {
        self.updates = updates; self.loginState = loginState
        self.brathPreferences = brathPreferences
        self.settings = settings; self.clear = clear; self.permissionState = permissionState
        super.init(height: 422)
        rowHeight = 28
        rowInset = 3
        login.target = self; login.action = #selector(toggleLogin)
        NotificationCenter.default.addObserver(self, selector: #selector(syncLogin), name: LoginLaunchController.statusDidChange, object: nil)
        pause.target = self; pause.action = #selector(togglePause)
        brath.target = self; brath.action = #selector(toggleBrath)
        brath.identifier = NSUserInterfaceItemIdentifier("brathEnabled")
        NotificationCenter.default.addObserver(self, selector: #selector(syncBrath), name: BrathPreferences.didChange, object: brathPreferences)
        let clearButton = NSButton(title: "Очистить историю…", target: self, action: #selector(clearHistory))
        clearButton.isEnabled = canClear
        appearanceChoice.addItems(withTitles: HomyakAppearance.allCases.map(\.title))
        appearanceChoice.target = self
        appearanceChoice.action = #selector(changeAppearance)
        appearanceChoice.identifier = NSUserInterfaceItemIdentifier("appearanceChoice")
        NotificationCenter.default.addObserver(self, selector: #selector(syncSettings), name: .homyakSettingsDidChange, object: settings)
        for (button, key) in [(clipboardPart, "clipboardEnabled"), (screenshotsPart, "screenshotsEnabled"), (layoutPart, "layoutEnabled")] {
            button.identifier = NSUserInterfaceItemIdentifier(key)
            button.target = self
            button.action = #selector(togglePart(_:))
        }
        styleSettingsNote(loginStatus)
        styleSettingsNote(updateStatus)
        group("Приложение", rows: [("", login), ("", loginStatus), ("Оформление", appearanceChoice)], noteLeading: 20)
        group("Части Хомяка", rows: [("", clipboardPart), ("", screenshotsPart), ("", layoutPart), ("", brath)], help: ["Brath": .brath], sectionHelp: .modules)
        let storage = NSStackView(views: [settingsNote("на этом Mac, зашифровано"), clearButton])
        storage.alignment = .centerY
        storage.spacing = 8
        group("История", rows: [("Запись буфера", pause), ("Хранение", storage)], help: ["Запись буфера": .recordingPause, "Хранение": .localStorage])
        automaticUpdates.target = self; automaticUpdates.action = #selector(toggleUpdates)
        automaticUpdates.identifier = NSUserInterfaceItemIdentifier("automaticUpdates")
        checkUpdates.target = self; checkUpdates.action = #selector(checkForUpdates)
        checkUpdates.identifier = NSUserInterfaceItemIdentifier("checkUpdates")
        group("Обновления", rows: [("", automaticUpdates), ("", checkUpdates), ("", updateStatus), ("Версия", NSStackView(views: [settingsNote(version)]))], noteBottom: 12, help: ["Обновлять автоматически": .automaticUpdates])
        NotificationCenter.default.addObserver(self, selector: #selector(syncUpdateStatus), name: UpdatePreferences.statusDidChange, object: updates)
        syncUpdateStatus()
        permissions.orientation = .vertical; permissions.alignment = .leading; permissions.spacing = 10
        wideGroup("Разрешения", content: permissions)
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { NotificationCenter.default.removeObserver(self) }
    @objc private func changeAppearance() {
        settings.appearance = HomyakAppearance.allCases[appearanceChoice.indexOfSelectedItem]
    }
    @objc private func syncAppearance() {
        appearanceChoice.selectItem(at: HomyakAppearance.allCases.firstIndex(of: settings.appearance) ?? 0)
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
        checkUpdates.bezelStyle = .rounded
        checkUpdates.isBordered = !updates.isReady
        checkUpdates.bezelColor = updates.isReady ? .controlAccentColor : nil
        (checkUpdates.cell as? NSButtonCell)?.backgroundColor = updates.isReady ? .controlAccentColor : nil
        checkUpdates.attributedTitle = NSAttributedString(string: checkUpdates.title, attributes: [
            .font: NSFont.systemFont(ofSize: 13),
            .foregroundColor: checkUpdates.isEnabled ? (updates.isReady ? NSColor.white : NSColor.labelColor) : NSColor.disabledControlTextColor
        ])
        onSizeChange?()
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
            let label = NSTextField(labelWithString: title); label.alignment = .left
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
            let topic: SettingsHelpTopic = pane == "Privacy_ScreenCapture" ? .screenPermission : (pane == "Privacy_ListenEvent" ? .inputPermission : .accessibilityPermission)
            let inline = NSStackView(views: [label, SettingsHelpButton(topic: topic)])
            inline.alignment = .centerY
            inline.spacing = 4
            guard !granted else { return [inline, status, NSGridCell.emptyContentView] }
            let button = NSButton(title: "Открыть настройки", target: self, action: #selector(openPermission(_:)))
            button.identifier = NSUserInterfaceItemIdentifier(pane)
            button.controlSize = .small
            return [inline, status, button]
        })
        grid.identifier = NSUserInterfaceItemIdentifier("settingsPermissions")
        grid.columnSpacing = 8; grid.rowSpacing = 0; grid.yPlacement = .center
        grid.column(at: 0).xPlacement = .leading
        grid.column(at: 1).xPlacement = .leading; grid.column(at: 2).xPlacement = .leading
        grid.column(at: 0).width = valueOffset - grid.columnSpacing
        grid.column(at: 1).width = 87
        settingsTypography(grid)
        let padded = NSStackView(views: [grid])
        padded.edgeInsets = NSEdgeInsets(top: 4, left: 12, bottom: 4, right: 12)
        for index in 0..<grid.numberOfRows { grid.row(at: index).height = rowHeight }
        permissions.addArrangedSubview(padded)
        padded.widthAnchor.constraint(equalTo: permissions.widthAnchor).isActive = true
        grid.widthAnchor.constraint(equalTo: padded.widthAnchor, constant: -24).isActive = true
        for offset in [rowHeight, rowHeight * 2] {
            let separator = settingsSeparator()
            separator.translatesAutoresizingMaskIntoConstraints = false
            padded.addSubview(separator)
            NSLayoutConstraint.activate([
                separator.leadingAnchor.constraint(equalTo: grid.leadingAnchor), separator.trailingAnchor.constraint(equalTo: grid.trailingAnchor),
                separator.topAnchor.constraint(equalTo: grid.topAnchor, constant: offset)
            ])
        }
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
    private let settings: HomyakSettings
    private var fields: [Int: NSTextField] = [:]
    private var steppers: [Int: NSStepper] = [:]
    init(settings: HomyakSettings, snippets: NSView, applications: [String: SettingsApplication], presentAddition: (() -> Void)?) {
        self.settings = settings
        super.init(height: 610)
        let recorder = settingsRecorder(settings.clipboardHotkey) { settings.clipboardHotkey = $0; return settings.clipboardHotkey }
        let singleClick = NSButton(checkboxWithTitle: "Вставлять одним кликом", target: self, action: #selector(toggleSingleClick(_:)))
        singleClick.identifier = NSUserInterfaceItemIdentifier("pasteOnSingleClick")
        singleClick.state = settings.pasteOnSingleClick ? .on : .off
        group("История буфера", rows: [
            ("Сочетание", recorder),
            ("Выбор записи", singleClick),
            ("Срок хранения", numberControl(tag: 0, value: settings.retentionDays, min: 1, max: 365, increment: 1, unit: "дней")),
            ("Количество записей", numberControl(tag: 1, value: settings.maxItems, min: 100, max: 10000, increment: 100, unit: "записей")),
            ("Размер записи", numberControl(tag: 2, value: settings.maxClipMegabytes, min: 1, max: 1024, increment: 1, unit: "МиБ")),
            ("Размер истории", numberControl(tag: 3, value: settings.maxHistoryMegabytes, min: 1, max: 102400, increment: 1, unit: "МиБ"))
        ], help: ["Сочетание": .clipboardShortcut, "Выбор записи": .singleClickPaste, "Срок хранения": .retention, "Количество записей": .itemCount, "Размер записи": .itemSize, "Размер истории": .historySize])
        wideGroup("Программы-исключения", content: ApplicationExclusions(read: { settings.excludedBundleIDs }, write: { settings.excludedBundleIDs = $0 }, applications: applications, presentAddition: presentAddition), help: .clipboardExclusions)
        wideGroup("Шаблоны", content: snippets, help: .snippets)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func toggleSingleClick(_ sender: NSButton) { settings.pasteOnSingleClick = sender.state == .on }
    private func numberControl(tag: Int, value: Int, min: Double, max: Double, increment: Double, unit: String) -> NSView {
        let field = NSTextField(string: String(value)); field.tag = tag; field.delegate = self
        field.bezelStyle = .roundedBezel
        let formatter = NumberFormatter(); formatter.allowsFloats = false
        formatter.minimum = NSNumber(value: min); formatter.maximum = NSNumber(value: max)
        field.formatter = formatter
        field.alignment = .right
        field.widthAnchor.constraint(equalToConstant: 60).isActive = true
        let stepper = NSStepper(); stepper.tag = tag; stepper.minValue = min; stepper.maxValue = max
        stepper.increment = increment; stepper.integerValue = value
        stepper.target = self; stepper.action = #selector(numberChanged(_:))
        fields[tag] = field; steppers[tag] = stepper
        let value = NSStackView(views: [field, stepper])
        value.spacing = 4
        let label = NSTextField(labelWithString: unit)
        label.widthAnchor.constraint(equalToConstant: 56).isActive = true
        let row = NSStackView(views: [value, label])
        row.spacing = 8
        row.alignment = .centerY
        return row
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
    private let settings: HomyakSettings
    private let percent = NSTextField(labelWithString: "")
    private let videoFolder = NSTextField(labelWithString: "")
    private var observer: NSObjectProtocol?
    init(settings: HomyakSettings) {
        self.settings = settings
        super.init(height: 332)
        let recorder = settingsRecorder(settings.screenshotHotkey) { settings.screenshotHotkey = $0; return settings.screenshotHotkey }
        let videoRecorder = settingsRecorder(settings.videoHotkey) { settings.videoHotkey = $0; return settings.videoHotkey }
        let folder = NSStackView(views: [settingsNote("~/Screenshots"), NSButton(title: "Показать в Finder", target: self, action: #selector(showFolder))])
        folder.spacing = 8
        folder.alignment = .centerY
        let slider = NSSlider(value: settings.screenshotDimLevel, minValue: 0, maxValue: 0.9, target: self, action: #selector(dimChanged(_:)))
        slider.widthAnchor.constraint(equalToConstant: 220).isActive = true
        slider.setAccessibilityLabel("Затемнение экрана")
        percent.stringValue = "\(Int((settings.screenshotDimLevel * 100).rounded())) %"
        percent.font = .systemFont(ofSize: 13)
        percent.widthAnchor.constraint(equalToConstant: 48).isActive = true
        group("Снимок области", rows: [("Сочетание", recorder), ("Папка сохранения", folder)], help: ["Сочетание": .screenshotShortcut])
        updateVideoFolder()
        videoFolder.font = .systemFont(ofSize: 13)
        videoFolder.textColor = .secondaryLabelColor
        videoFolder.lineBreakMode = .byTruncatingMiddle
        videoFolder.widthAnchor.constraint(lessThanOrEqualToConstant: 190).isActive = true
        let videoDirectory = NSStackView(views: [videoFolder, NSButton(title: "Выбрать…", target: self, action: #selector(chooseVideoFolder))])
        videoDirectory.spacing = 8
        videoDirectory.alignment = .centerY
        group("Запись видео", rows: [("Сочетание", videoRecorder), ("Папка", videoDirectory)], help: ["Сочетание": .videoShortcut])
        group("Редактор", rows: [("Затемнение экрана", NSStackView(views: [slider, percent])), ("Сохранить", settingsKey("⌃S", explanation: "сохранить PNG и закрыть")), ("Скопировать", settingsKey("⌃C", explanation: "скопировать и закрыть"))], help: ["Затемнение экрана": .dimming])
        observer = NotificationCenter.default.addObserver(forName: .homyakSettingsDidChange, object: settings, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateVideoFolder() }
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }
    @objc private func dimChanged(_ sender: NSSlider) {
        settings.screenshotDimLevel = (sender.doubleValue * 100).rounded() / 100
        percent.stringValue = "\(Int((settings.screenshotDimLevel * 100).rounded())) %"
    }
    private func updateVideoFolder() {
        let url = try? settings.videoDirectory
        videoFolder.stringValue = url == (try? HomyakSettings.downloadsDirectory) ? "Загрузки" : (url?.path ?? "Недоступна")
        videoFolder.toolTip = url?.path
    }
    @objc private func chooseVideoFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = try? settings.videoDirectory
        panel.prompt = "Выбрать"
        guard let window else { return }
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            do { try self.settings.selectVideoDirectory(url); self.updateVideoFolder() }
            catch { NSSound.beep() }
        }
    }
    @objc private func showFolder() {
        guard let folder = try? ShotFiles.directory() else { return }
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: folder.path)
    }
}

@MainActor private final class LayoutSettingsView: SettingsForm {
    private let settings: HomyakSettings
    private let automatic = NSButton(checkboxWithTitle: "Включено", target: nil, action: nil)
    private let typoFix = NSButton(checkboxWithTitle: "Включено", target: nil, action: nil)
    private let keepQuotes = NSButton(checkboxWithTitle: "Не менять кавычки", target: nil, action: nil)
    private let exclusions: ApplicationExclusions
    private let words: LayoutWordsView
    private var observer: NSObjectProtocol?
    init(settings: HomyakSettings, applications: [String: SettingsApplication], presentApplicationAddition: (() -> Void)?, presentWordAddition: (() -> Void)?) {
        self.settings = settings
        words = LayoutWordsView(vocabulary: settings.layoutVocabulary, presentAddition: presentWordAddition)
        exclusions = ApplicationExclusions(read: { settings.layoutExcludedBundleIDs }, write: { settings.layoutExcludedBundleIDs = $0 }, applications: applications, presentAddition: presentApplicationAddition)
        super.init(height: 368)
        automatic.state = settings.layoutAutoSwitch ? .on : .off
        automatic.target = self; automatic.action = #selector(toggleAuto)
        typoFix.state = settings.layoutTypoFix ? .on : .off
        typoFix.target = self; typoFix.action = #selector(toggleTypoFix)
        keepQuotes.font = .systemFont(ofSize: 13, weight: .regular)
        keepQuotes.state = settings.layoutKeepQuotes ? .on : .off
        keepQuotes.target = self; keepQuotes.action = #selector(toggleQuotes)
        keepQuotes.identifier = NSUserInterfaceItemIdentifier("settingsValue")
        let quoteHint = NSStackView(views: [keepQuotes, SettingsHelpButton(topic: .keepQuotes)])
        quoteHint.alignment = .centerY
        quoteHint.spacing = 4
        let switching = NSStackView(views: [automatic, quoteHint])
        switching.orientation = .vertical
        switching.alignment = .leading
        switching.spacing = 6
        let recorder = settingsRecorder(settings.layoutCaseHotkey) { settings.layoutCaseHotkey = $0; return settings.layoutCaseHotkey }
        group("", rows: [("Автопереключение", switching), ("Исправлять опечатки", typoFix), ("Последнее слово / отмена", settingsKey("⌥")), ("Сменить регистр", recorder)], help: ["Автопереключение": .autoSwitch, "Исправлять опечатки": .typoFix, "Последнее слово / отмена": .optionKey, "Сменить регистр": .caseShortcut])
        wideGroup("Программы-исключения", content: exclusions, note: settingsNote("Исключения отключают автоматику; ручные сочетания работают."), help: .layoutExclusions)
        wideGroup("Слова-исключения", content: words, help: .wordRules)
        observer = NotificationCenter.default.addObserver(forName: .homyakSettingsDidChange, object: settings, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.automatic.state = self.settings.layoutAutoSwitch ? .on : .off
                self.typoFix.state = self.settings.layoutTypoFix ? .on : .off
                self.keepQuotes.state = self.settings.layoutKeepQuotes ? .on : .off
                self.exclusions.reload()
                self.words.reload()
            }
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }
    @objc private func toggleAuto() { settings.layoutAutoSwitch = automatic.state == .on }
    @objc private func toggleTypoFix() { settings.layoutTypoFix = typoFix.state == .on }
    @objc private func toggleQuotes() { settings.layoutKeepQuotes = keepQuotes.state == .on }
}

@MainActor private final class LayoutWordsView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    private let vocabulary: LayoutVocabulary
    private let count = NSTextField(labelWithString: "")
    private let table = NSTableView()
    private var rules: [LayoutRule] = []
    private let actions = SettingsListActions(add: "Добавить слово-исключение", remove: "Удалить слово-исключение")
    private let presentAddition: (() -> Void)?
    init(vocabulary: LayoutVocabulary, presentAddition: (() -> Void)?) {
        self.vocabulary = vocabulary
        self.presentAddition = presentAddition
        super.init(frame: .zero)
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        settingsTable(table, scroll: scroll)
        scroll.contentInsets.top = 0
        table.columnAutoresizingStyle = .noColumnAutoresizing
        for (id, title, width) in [("word", "Слово", 170.0), ("action", "Правило", 168.0), ("source", "Источник", 118.0), ("count", "Счётчик", 82.0)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            column.title = title
            column.width = width
            if id == "count" { column.headerCell.alignment = .right }
            table.addTableColumn(column)
        }
        table.delegate = self
        table.dataSource = self
        scroll.documentView = table
        actions.add.target = self; actions.add.action = #selector(addWord)
        actions.remove.target = self; actions.remove.action = #selector(removeWord)
        actions.identifier = NSUserInterfaceItemIdentifier("layoutWordActions")
        styleSettingsNote(count)
        scroll.heightAnchor.constraint(equalToConstant: table.rowHeight * 4 + (table.headerView?.frame.height ?? 0) + scroll.contentInsets.top + scroll.contentInsets.bottom).isActive = true
        let legend = NSStackView(views: [count, SettingsHelpButton(topic: .ruleSources)])
        legend.alignment = .centerY
        legend.spacing = 4
        settingsEmbed(settingsList(scroll, buttons: [actions], note: legend, tableInset: 10), in: self, inset: 1)
        reload()
    }
    required init?(coder: NSCoder) { fatalError() }
    func reload() {
        rules = vocabulary.rules
        count.stringValue = "Слов из словаря: \(rules.filter { $0.source == .dictionary }.count)"
        table.reloadData()
        updateSelection()
        needsLayout = true
    }
    override func layout() {
        super.layout()
        for (column, proportion) in zip(table.tableColumns, [170.0, 168.0, 118.0, 82.0]) {
            column.width = table.bounds.width * proportion / 538
        }
    }
    private func updateSelection() { actions.remove.isEnabled = rules.indices.contains(table.selectedRow) }
    func tableViewSelectionDidChange(_ notification: Notification) { updateSelection() }
    func numberOfRows(in tableView: NSTableView) -> Int { rules.count }
    func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) {
        let colors = NSColor.alternatingContentBackgroundColors
        rowView.backgroundColor = colors[row % colors.count]
    }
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
        return settingsCell(cell, trailing: tableColumn?.identifier.rawValue == "count", inset: 2)
    }
    @objc private func addWord() {
        if let presentAddition { presentAddition(); return }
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

public enum SettingsList: Hashable {
    case clipboardApplications, layoutApplications, layoutWords
}

@MainActor public final class SettingsView: NSView, NSToolbarDelegate {
    public static let sections = [("general", "Общие", "gearshape"), ("clipboard", "Буфер", "doc.on.clipboard"), ("screenshots", "Снимки", "camera.viewfinder"), ("layout", "Раскладка", "keyboard")]
    private let snippetSettings: SnippetSettingsView
    private var pages: [String: SettingsForm] = [:]
    private var selected = "general"
    private lazy var toolbar: NSToolbar = {
        let toolbar = NSToolbar(identifier: "Homyak.Settings")
        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        toolbar.allowsUserCustomization = false
        toolbar.selectedItemIdentifier = NSToolbarItem.Identifier(selected)
        return toolbar
    }()
    private var activationObserver: NSObjectProtocol?
    public init(settings: HomyakSettings, clipboard: ClipboardModule?, clearHistory: @escaping () -> Void = {}, applications: [String: SettingsApplication] = [:], permissionState: @escaping () -> SettingsPermissionState = { .current }, brathPreferences: BrathPreferences? = nil, updates: UpdatePreferences? = nil, loginState: @escaping @MainActor () -> SettingsLoginState = { .current }, version: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—", presentListAddition: ((SettingsList) -> Void)? = nil) {
        snippetSettings = SnippetSettingsView(clipboard: clipboard)
        super.init(frame: NSRect(x: 0, y: 0, width: 620, height: 386))
        pages = ["general": GeneralSettingsView(settings: settings, canClear: clipboard != nil, clear: clearHistory, permissionState: permissionState, brathPreferences: brathPreferences ?? .shared, updates: updates ?? .shared, loginState: loginState, version: version),
                 "clipboard": ClipboardSettingsView(settings: settings, snippets: snippetSettings, applications: applications, presentAddition: presentListAddition.map { present in { present(.clipboardApplications) } }),
                 "screenshots": ScreenshotSettingsView(settings: settings), "layout": LayoutSettingsView(settings: settings, applications: applications, presentApplicationAddition: presentListAddition.map { present in { present(.layoutApplications) } }, presentWordAddition: presentListAddition.map { present in { present(.layoutWords) } })]
        let valueOffset = ceil(pages.values.map(\.labelWidth).max() ?? 0) + 16
        pages.values.forEach { $0.valueOffset = valueOffset }
        (pages["general"] as? GeneralSettingsView)?.onSizeChange = { [weak self] in
            guard let self, let page = self.pages["general"] else { return }
            self.resizePage(page)
        }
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
        SettingsHelpButton.closeAll(in: self)
        window?.makeFirstResponder(nil)
        subviews.forEach { $0.removeFromSuperview() }
        selected = id
        toolbar.selectedItemIdentifier = NSToolbarItem.Identifier(id)
        page.frame.origin = .zero
        addSubview(page)
        (page as? GeneralSettingsView)?.refresh()
        settingsTypography(page)
        resizePage(page)
    }
    private func resizePage(_ page: SettingsForm) {
        guard page.superview === self else { return }
        page.layoutSubtreeIfNeeded()
        page.setFrameSize(NSSize(width: 620, height: page.stack.frame.height + 40))
        frame.size = page.frame.size
        if let window {
            let top = window.frame.maxY
            window.setContentSize(page.frame.size)
            window.setFrameOrigin(NSPoint(x: window.frame.minX, y: top - window.frame.height))
            window.title = Self.sections.first { $0.0 == selected }?.1 ?? "Настройки Хомяка"
        }
        page.layoutSubtreeIfNeeded()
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
        item.image = NSImage(systemSymbolName: section.2, accessibilityDescription: section.1)?.withSymbolConfiguration(.init(pointSize: 20, weight: .regular))
        item.target = self; item.action = #selector(selectToolbarItem(_:))
        return item
    }
    @objc private func selectToolbarItem(_ sender: NSToolbarItem) { selectSection(sender.itemIdentifier.rawValue) }
}

@MainActor private final class RecorderButton: NSButton {
    var settings: HomyakSettings?
    var combo: KeyCombo? { didSet { if !recording { title = combo?.displayString ?? "Назначить…" } } }
    var onRecorded: ((KeyCombo) -> Void)?
    private(set) var recording = false
    private var resignObserver: NSObjectProtocol?
    override var acceptsFirstResponder: Bool { true }

    @objc func beginRecording() {
        guard !recording else { return }
        recording = true
        NotificationCenter.default.post(name: .homyakHotkeyRecordingChanged, object: nil, userInfo: ["recording": true])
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
        NotificationCenter.default.post(name: .homyakHotkeyRecordingChanged, object: nil, userInfo: ["recording": false])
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
    private let edit = NSButton(title: "Изменить…", target: nil, action: nil)
    private let remove = NSButton(title: "Удалить", target: nil, action: nil)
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
        table.rowHeight = 24
        table.dataSource = self
        table.delegate = self
        let list = NSScrollView()
        list.hasVerticalScroller = true
        settingsTable(table, scroll: list)
        list.documentView = table
        list.heightAnchor.constraint(equalToConstant: 90).isActive = true
        let add = NSButton(title: "Создать…", target: self, action: #selector(newSnippet))
        edit.target = self; edit.action = #selector(editSnippet)
        remove.target = self; remove.action = #selector(deleteSnippet)
        table.target = self
        table.doubleAction = #selector(editSnippet)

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
        let hotkeyTitle = NSStackView(views: [NSTextField(labelWithString: "Сочетание"), SettingsHelpButton(topic: .snippetShortcut)])
        hotkeyTitle.alignment = .centerY
        hotkeyTitle.spacing = 4
        let hotkeys = NSStackView(views: [hotkeyTitle, recorder, clear])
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
        settingsEmbed(settingsList(list, buttons: [add, edit, remove]), in: self)
        if let clipboard {
            observer = NotificationCenter.default.addObserver(forName: .homyakSnippetsDidChange, object: clipboard, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.reload() } }
            clipboard.model.reloadSnippets()
        }
        reload()
        saveButton.isEnabled = clipboard != nil
        add.isEnabled = clipboard != nil
        updateSelection()
        recorder.isEnabled = clipboard != nil
        if clipboard == nil { errorLabel.stringValue = "Шаблоны недоступны: история не открыта." }
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    private func reload() {
        reloading = true
        defer { reloading = false; updateSelection() }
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
        return settingsCell(label)
    }
    private func updateSelection() {
        let selected = clipboard != nil && rows.indices.contains(table.selectedRow)
        remove.isEnabled = selected
        edit.isEnabled = selected
    }
    func tableViewSelectionDidChange(_ notification: Notification) { updateSelection(); loadSelection() }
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
