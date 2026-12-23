import AppKit
import HomyakCore
import Carbon.HIToolbox
import ImageIO
import UniformTypeIdentifiers

@MainActor private func historyTextAppearance(_ appearance: NSAppearance) -> NSAppearance {
    let name = appearance.bestMatch(from: [.accessibilityHighContrastDarkAqua, .accessibilityHighContrastAqua, .darkAqua, .aqua]) ?? .aqua
    return NSAppearance(named: name) ?? appearance
}

@MainActor private var historySecondaryTextColor: NSColor { NSColor.labelColor.withAlphaComponent(0.72) }
@MainActor private let historyListServiceColor = NSColor(name: nil) { appearance in
    let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    let component: CGFloat = dark ? 147.0 / 255 : 103.0 / 255
    return NSColor(srgbRed: component, green: component, blue: component, alpha: 1)
}

@MainActor private func historyDrawText(_ draw: () -> Void) {
    guard let context = NSGraphicsContext.current?.cgContext else { draw(); return }
    context.saveGState()
    context.setAllowsFontSmoothing(false)
    context.setShouldSmoothFonts(false)
    draw()
    context.restoreGState()
}

@MainActor private final class HistoryLabel: NSTextField {
    override var allowsVibrancy: Bool { false }
    override var effectiveAppearance: NSAppearance { historyTextAppearance(super.effectiveAppearance) }
    override func draw(_ dirtyRect: NSRect) {
        effectiveAppearance.performAsCurrentDrawingAppearance { historyDrawText { super.draw(dirtyRect) } }
    }
}

@MainActor private final class HistorySearchFieldCell: NSSearchFieldCell {
    private var opticalOffset: CGFloat {
        let font = font ?? .systemFont(ofSize: 16)
        return ((font.ascender - font.xHeight) / 2).rounded(.down)
    }
    override func select(withFrame rect: NSRect, in view: NSView, editor: NSText, delegate: Any?, start: Int, length: Int) {
        super.select(withFrame: rect.offsetBy(dx: 0, dy: opticalOffset), in: view, editor: editor, delegate: delegate, start: start, length: length)
    }
    override func edit(withFrame rect: NSRect, in view: NSView, editor: NSText, delegate: Any?, event: NSEvent?) {
        super.edit(withFrame: rect.offsetBy(dx: 0, dy: opticalOffset), in: view, editor: editor, delegate: delegate, event: event)
    }
    override func drawInterior(withFrame rect: NSRect, in view: NSView) {
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: super.searchTextRect(forBounds: rect)).addClip()
        super.drawInterior(withFrame: rect.offsetBy(dx: 0, dy: opticalOffset), in: view)
        NSGraphicsContext.restoreGraphicsState()
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: super.cancelButtonRect(forBounds: rect)).addClip()
        super.drawInterior(withFrame: rect, in: view)
        NSGraphicsContext.restoreGraphicsState()
    }
}


@MainActor private final class PreviewMetadata: NSView {
    let icon = NSImageView()
    let label = HistoryLabel(labelWithString: "")
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = NSUserInterfaceItemIdentifier("previewMetadata")
        icon.imageScaling = .scaleProportionallyUpOrDown
        label.font = .systemFont(ofSize: 11)
        label.textColor = historySecondaryTextColor
        label.maximumNumberOfLines = 1
        label.lineBreakMode = .byTruncatingTail
        for view in [icon, label] {
            view.translatesAutoresizingMaskIntoConstraints = false
            compressible(view)
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor), icon.centerYAnchor.constraint(equalTo: centerYAnchor), icon.widthAnchor.constraint(equalToConstant: 14), icon.heightAnchor.constraint(equalToConstant: 14),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8), label.trailingAnchor.constraint(equalTo: trailingAnchor), label.centerYAnchor.constraint(equalTo: centerYAnchor), label.heightAnchor.constraint(equalToConstant: 14)
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
    func set(image: NSImage?, fields: [String]) {
        icon.image = image
        label.stringValue = fields.filter { !$0.isEmpty }.joined(separator: " · ")
        needsDisplay = true
        icon.needsDisplay = true
        label.needsDisplay = true
    }
}

private final class PreviewRequests: @unchecked Sendable {
    private let lock = NSLock()
    private var generation = 0
    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        generation += 1
        return generation
    }
    func isCurrent(_ value: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return value == generation
    }
}

@MainActor private final class SourceApplications {
    struct Application { let name: String; let icon: NSImage }
    private var cache: [String: Application] = [:]
    private let genericIcon = NSImage(contentsOfFile: "/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/GenericApplicationIcon.icns") ?? NSWorkspace.shared.icon(for: .applicationBundle)
    func application(_ bundle: String?, localizedName: String? = nil) -> Application? {
        guard let bundle = bundle?.trimmingCharacters(in: .whitespacesAndNewlines), !bundle.isEmpty else { return nil }
        let preferredName = localizedName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let suppliedName = preferredName.flatMap { $0.isEmpty ? nil : $0 }
        if let cached = cache[bundle] {
            guard let name = suppliedName, name != cached.name else { return cached }
            let app = Application(name: name, icon: cached.icon)
            cache[bundle] = app
            return app
        }
        let name = suppliedName ?? NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first?.localizedName
        guard let url = historyApplicationURL(bundleID: bundle) else {
            let app = Application(name: name ?? historyApplicationName(bundleID: bundle), icon: genericIcon)
            if cache.count >= 128 { cache.removeAll() }
            cache[bundle] = app
            return app
        }
        let appBundle = Bundle(url: url)
        let iconName = appBundle?.object(forInfoDictionaryKey: "CFBundleIconFile") as? String
        let iconURL = iconName.flatMap { appBundle?.url(forResource: ($0 as NSString).deletingPathExtension, withExtension: ($0 as NSString).pathExtension.isEmpty ? "icns" : ($0 as NSString).pathExtension) }
        let icon = iconURL.flatMap { NSImage(contentsOf: $0) } ?? NSWorkspace.shared.icon(forFile: url.path)
        let displayName = FileManager.default.displayName(atPath: url.path)
        let app = Application(name: name ?? (displayName.hasSuffix(".app") ? String(displayName.dropLast(4)) : displayName), icon: icon)
        if cache.count >= 128 { cache.removeAll() }
        cache[bundle] = app
        return app
    }
}

@MainActor private final class HistoryTable: NSTableView {
    var contextMenu: ((Int) -> NSMenu?)?
    var updateHover: (() -> Void)?
    private var tracking: NSTrackingArea?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
        updateHover?()
    }
    override func mouseEntered(with event: NSEvent) { updateHover?() }
    override func mouseExited(with event: NSEvent) { updateHover?() }
    override func mouseMoved(with event: NSEvent) { updateHover?() }
    override func layout() { super.layout(); updateHover?() }
    override func menu(for event: NSEvent) -> NSMenu? {
        let row = row(at: convert(event.locationInWindow, from: nil))
        guard row >= 0 else { return nil }
        if !selectedRowIndexes.contains(row) { selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
        return contextMenu?(row)
    }
}

@MainActor private final class HistoryTabs: NSControl {
    private var buttons: [HistoryTabButton] = []
    var selectedTab: HistoryTab = .recent { didSet { updateSelection() } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = NSUserInterfaceItemIdentifier("historyTabBar")
        for (index, title) in ["Недавние", "Закреплённые"].enumerated() {
            let button = HistoryTabButton(title: title)
            button.tag = index
            button.identifier = NSUserInterfaceItemIdentifier(index == 0 ? "historyTabRecent" : "historyTabPinned")
            button.target = self
            button.action = #selector(changed(_:))
            buttons.append(button)
            addSubview(button)
        }
        updateSelection()
    }
    required init?(coder: NSCoder) { fatalError() }

    func updatePinnedCount(_ value: Int) {
        buttons[1].count = value
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: buttons.reduce(0) { $0 + $1.intrinsicContentSize.width } + 16, height: 24)
    }
    override func layout() {
        super.layout()
        var x: CGFloat = 0
        for button in buttons {
            button.frame = NSRect(x: x, y: 0, width: button.intrinsicContentSize.width, height: bounds.height)
            x = button.frame.maxX + 16
        }
    }
    private func updateSelection() {
        for button in buttons { button.state = button.tag == selectedTab.rawValue ? .on : .off }
    }
    @objc private func changed(_ sender: NSButton) {
        guard let tab = HistoryTab(rawValue: sender.tag) else { return }
        selectedTab = tab
        sendAction(action, to: target)
    }
}

@MainActor private final class HistoryTabButton: NSButton {
    private let caption: String
    var count = 0 { didSet { updateTitle() } }
    private var hovered = false { didSet { needsDisplay = true } }
    private var tracking: NSTrackingArea?
    override var state: NSControl.StateValue { didSet { updateTitle() } }
    override var allowsVibrancy: Bool { false }
    override var acceptsFirstResponder: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: ceil(attributedTitle.size().width) + 24, height: 24) }

    init(title: String) {
        caption = title
        super.init(frame: .zero)
        font = .systemFont(ofSize: 13)
        isBordered = false
        setButtonType(.pushOnPushOff)
        setAccessibilityRole(.radioButton)
        updateTitle()
    }
    required init?(coder: NSCoder) { fatalError() }
    private func updateTitle() {
        let attributes: [NSAttributedString.Key: Any] = [.font: font ?? NSFont.systemFont(ofSize: 13), .foregroundColor: state == .on ? NSColor.labelColor : .secondaryLabelColor]
        let text = NSMutableAttributedString(string: caption, attributes: attributes)
        if count > 0 {
            text.append(NSAttributedString(string: " \(count)", attributes: [.font: font ?? NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.secondaryLabelColor]))
        }
        attributedTitle = text
        setAccessibilityLabel(text.string)
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func highlight(_ flag: Bool) { super.highlight(flag); needsDisplay = true }
    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        needsDisplay = true
        return accepted
    }
    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        needsDisplay = true
        return accepted
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
    override func draw(_ dirtyRect: NSRect) {
        if state == .on || hovered || isHighlighted {
            let alpha: CGFloat = isHighlighted ? 0.18 : state == .on ? 0.12 : 0.06
            NSColor.quaternaryLabelColor.withAlphaComponent(alpha).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
        }
        let text = attributedTitle
        let size = text.size()
        historyDrawText { text.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2)) }
        if window?.firstResponder === self {
            NSFocusRingPlacement.only.set()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
        }
    }
}

@MainActor private func historyIsCode(_ record: ClipRecord) -> Bool {
    record.kind == .text && record.expires == nil && String(record.text.prefix(4000)).range(of: #"(?m)^[ \t]*(?:import[ \t]+[A-Za-z_][\w.]*[ \t]*$|(?:let|var)[ \t]+\w+[ \t]*(?:=|:)|func[ \t]+\w+[ \t]*\(|function[ \t]+\w*[ \t]*\(|#!/)"#, options: .regularExpression) != nil
}

@MainActor private final class HistoryRow: NSTableRowView {
    weak var table: NSTableView?
    var index = 0
    var active = true { didSet { updateStyle() } }
    var hovered = false { didSet { if oldValue != hovered { updateStyle() } } }
    override var isSelected: Bool { didSet { updateStyle() } }
    override var allowsVibrancy: Bool { false }
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
    var palette: HistoryRowPalette {
        HistoryRowPalette.colors(dark: effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua, selected: isSelected, active: active, hovered: hovered)
    }
    func updateStyle() {
        needsDisplay = true
        for cell in subviews.compactMap({ $0 as? HistoryCell }) {
            cell.palette = isSelected ? palette : nil
            cell.hoverSecondary = hovered && !isSelected ? palette.secondary : nil
            cell.showsActions = isSelected || hovered
        }
    }
    override func didAddSubview(_ subview: NSView) { super.didAddSubview(subview); updateStyle() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); updateStyle() }
    func updateButtonHover(at location: NSPoint?) {
        for cell in subviews.compactMap({ $0 as? HistoryCell }) { cell.restore.updateHover(at: location) }
    }
    override func draw(_ dirtyRect: NSRect) {
        drawBackground(in: dirtyRect)
        if isSelected || hovered {
            let above = isSelected && table?.selectedRowIndexes.contains(index - 1) == true
            let below = isSelected && table?.selectedRowIndexes.contains(index + 1) == true
            var rect = bounds
            rect.origin.x += 8
            rect.size.width -= 28
            if !above && !below { rect = rect.insetBy(dx: 0, dy: 1) }
            palette.background.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7).fill()
            if above { NSRect(x: rect.minX, y: isFlipped ? rect.minY : rect.maxY - 7, width: rect.width, height: 7).fill() }
            if below { NSRect(x: rect.minX, y: isFlipped ? rect.maxY - 7 : rect.minY, width: rect.width, height: 7).fill() }
        }
        if isTargetForDropOperation { drawDraggingDestinationFeedback(in: dirtyRect) }
    }
}

@MainActor private final class SecondaryButtonCell: NSButtonCell {
    override func drawBezel(withFrame frame: NSRect, in controlView: NSView) {
        super.drawBezel(withFrame: frame.insetBy(dx: 0, dy: -4), in: controlView)
    }
}

@MainActor private final class AccentButtonCell: NSButtonCell {
    override func drawBezel(withFrame frame: NSRect, in controlView: NSView) {
        guard isEnabled, controlView.window?.isKeyWindow != true || !NSApp.isActive else { super.drawBezel(withFrame: frame.insetBy(dx: -3, dy: -4), in: controlView); return }
        let accent = NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? .systemBlue
        func luminance(_ scale: CGFloat) -> CGFloat {
            let components = [accent.redComponent, accent.greenComponent, accent.blueComponent].map { $0 * scale }
            let linear = components.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
            return linear[0] * 0.2126 + linear[1] * 0.7152 + linear[2] * 0.0722
        }
        var low: CGFloat = 0
        var high: CGFloat = 1
        if 1.05 / (luminance(1) + 0.05) < 4.5 {
            for _ in 0..<16 {
                let middle = (low + high) / 2
                if 1.05 / (luminance(middle) + 0.05) >= 4.6 { low = middle } else { high = middle }
            }
        } else { low = 1 }
        let scale = low * (isHighlighted ? 0.9 : 1)
        NSColor(srgbRed: accent.redComponent * scale, green: accent.greenComponent * scale, blue: accent.blueComponent * scale, alpha: 1).setFill()
        let body = controlView.alignmentRect(forFrame: frame).insetBy(dx: 0, dy: -1).offsetBy(dx: 0, dy: -0.5)
        NSBezierPath(roundedRect: body, xRadius: 5, yRadius: 5).fill()
    }
    override func drawTitle(_ title: NSAttributedString, withFrame frame: NSRect, in controlView: NSView) -> NSRect {
        guard isEnabled, controlView.window?.isKeyWindow != true || !NSApp.isActive else { return super.drawTitle(title, withFrame: frame, in: controlView) }
        let text = NSMutableAttributedString(attributedString: title)
        text.addAttribute(.foregroundColor, value: NSColor.white, range: NSRange(location: 0, length: text.length))
        return super.drawTitle(text, withFrame: frame, in: controlView)
    }
}

@MainActor private class HistoryButton: NSButton {
    override var allowsVibrancy: Bool { false }
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }
    override var effectiveAppearance: NSAppearance { historyTextAppearance(super.effectiveAppearance) }
    override func draw(_ dirtyRect: NSRect) {
        effectiveAppearance.performAsCurrentDrawingAppearance { historyDrawText { cell?.draw(withFrame: bounds, in: self) } }
    }
}

@MainActor private final class RestorePinButton: HistoryButton {
    var foreground: NSColor = .labelColor { didSet { needsDisplay = true } }
    private var hovered = false { didSet { if oldValue != hovered { needsDisplay = true } } }
    override var intrinsicContentSize: NSSize { NSSize(width: (title as NSString).size(withAttributes: [.font: font ?? NSFont.systemFont(ofSize: 11)]).width + 16, height: 24) }
    func updateHover(at location: NSPoint?) {
        hovered = location.map { !isHiddenOrHasHiddenAncestor && visibleRect.contains(convert($0, from: nil)) } ?? false
    }
    override func draw(_ dirtyRect: NSRect) {
        foreground.withAlphaComponent(hovered || isHighlighted ? 0.22 : 0.1).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 12, yRadius: 12).fill()
        let attributes: [NSAttributedString.Key: Any] = [.font: font ?? NSFont.systemFont(ofSize: 11), .foregroundColor: foreground]
        let size = (title as NSString).size(withAttributes: attributes)
        historyDrawText { (title as NSString).draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2), withAttributes: attributes) }
    }
}

@MainActor private final class AccentButton: HistoryButton {
    override func draw(_ dirtyRect: NSRect) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            historyDrawText {
                if (window?.isKeyWindow == true && NSApp.isActive) || !isEnabled { super.draw(dirtyRect) }
                else { cell?.draw(withFrame: bounds, in: self) }
            }
        }
    }
}

@MainActor private final class Separator: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = NSUserInterfaceItemIdentifier("historySeparator")
    }
    required init?(coder: NSCoder) { fatalError() }
    override var allowsVibrancy: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        let name = effectiveAppearance.bestMatch(from: [.accessibilityHighContrastDarkAqua, .accessibilityHighContrastAqua, .darkAqua, .aqua]) ?? .aqua
        NSAppearance(named: name)?.performAsCurrentDrawingAppearance {
            NSColor.separatorColor.setFill()
            bounds.fill()
        }
    }
}

@MainActor final class HistoryPanel: NSPanel, NSWindowDelegate, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    override var backingScaleFactor: CGFloat { rendersOffscreen ? 2 : super.backingScaleFactor }
    private enum Row {
        case heading(String), clip(ClipRecord), snippet(Snippet)
        var key: String {
            switch self {
            case .heading(let title): return "h:\(title)"
            case .clip(let record): return "c:\(record.id)"
            case .snippet(let snippet): return "s:\(snippet.id)"
            }
        }
        var selectable: Bool { if case .heading = self { return false }; return true }
    }
    private let model: HistoryModel
    private let settings: HomyakSettings
    private let settingsButton = HistoryButton()
    private let appearanceButton = HistoryButton()
    private var screenshotDepth = 0
    var activeForRendering = true { didSet { updateRowActivity() } }
    var hoveredRowForRendering: Int? { didSet { pointerLocationForRendering = nil; updateRowActivity() } }
    private var pointerLocationForRendering: (() -> NSPoint?)?
    var screenshotInProgress: Bool { screenshotDepth > 0 }
    private let paste: ([HistorySelection], Bool) -> Void
    private let copySelection: ([HistorySelection]) -> Void
    private let pasteSnippet: (Snippet) -> Void
    private let action: (ClipboardAction, ClipRecord) -> Void
    private let applications = SourceApplications()
    private let search = NSSearchField()
    private let tabs = HistoryTabs(frame: .zero)
    private let otherTabResult = HistoryButton(title: "", target: nil, action: nil)
    private let table = HistoryTable()
    private let empty = HistoryLabel(labelWithString: "История пуста")
    private let emptyHint = HistoryLabel(wrappingLabelWithString: "")
    private let emptyBlock = NSStackView()
    private let divider = Separator()
    private var emptyLeftCenter: NSLayoutConstraint!
    private var emptyFullCenter: NSLayoutConstraint!
    private var emptyWidth: NSLayoutConstraint!
    private let preview: NSView = {
        let view = NSView()
        view.identifier = NSUserInterfaceItemIdentifier("historyPreview")
        return view
    }()
    private let metadata = PreviewMetadata()
    private let previewHeading = HistoryLabel(labelWithString: "")
    private struct TextPreviewContent: Equatable {
        let keys: [String]
        let text: String
        let records: [String]
        let code: Bool
    }
    private var textPreviewContent: TextPreviewContent?
    private var textPreviewQuery = ""
    private let destinationPrefix = HistoryLabel(labelWithString: "Вставится в:")
    private let pasteWarning = HistoryLabel(labelWithString: "")
    private let permissionButton = NSButton(title: "Открыть настройки", target: nil, action: nil)
    private var pasteFocus: PasteFocus = .unavailable
    private var pendingCopy: DispatchWorkItem?
    private let destinationName = HistoryLabel(labelWithString: "Приложение неизвестно")
    private let destinationIcon = NSImageView()
    private let insertButton = AccentButton(title: "Вставить ↩", target: nil, action: nil)
    private let textOnlyButton = HistoryButton(title: "Только текст ⇧↩", target: nil, action: nil)
    private var rows: [Row] = []
    private var monitor: Any?
    private let previewRequests = PreviewRequests()
    private let previewQueue = DispatchQueue(label: "local.pult.clipboard.preview", qos: .userInitiated)
    private var navigationIndex = 0
    private var selectionAnchor = 0
    private var refreshing = false
    private var secretTimer: Timer?
    private var contentWidth: NSLayoutConstraint!
    private var contentHeight: NSLayoutConstraint!
    private var fitting = false
    private var displayedTab: HistoryTab = .recent
    private var displayedNearbyID: Int64?
    var rowKeysForRendering: [String] { rows.map(\.key) }
    var selectedRowKeysForRendering: [String] { table.selectedRowIndexes.compactMap { rows.indices.contains($0) ? rows[$0].key : nil } }
    private var listBottom: NSLayoutConstraint!
    var visibleFrameForRendering: CGRect?
    var rendersOffscreen = false
    private(set) var previewPending = false
    var previewScrollOrigin: NSPoint? { (preview.subviews.first as? PreviewTextScroll)?.contentView.bounds.origin }
    override var canBecomeKey: Bool { true }

    private let createSnippet: (SnippetDraft) -> Void

    init(model: HistoryModel, settings: HomyakSettings = .shared, paste: @escaping ([HistorySelection], Bool) -> Void, snippet: @escaping (Snippet) -> Void, action: @escaping (ClipboardAction, ClipRecord) -> Void, createSnippet: @escaping (SnippetDraft) -> Void = { _ in }, copy: @escaping ([HistorySelection]) -> Void = { _ in }) {
        self.model = model
        self.settings = settings
        self.createSnippet = createSnippet
        self.copySelection = copy
        self.paste = paste
        pasteSnippet = snippet
        self.action = action
        super.init(contentRect: NSRect(x: 0, y: 0, width: 880, height: 520), styleMask: [.nonactivatingPanel, .fullSizeContentView, .borderless], backing: .buffered, defer: false)
        level = .floating
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        delegate = self
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        acceptsMouseMovedEvents = true
        let content = HistoryContent()
        contentView = content
        contentWidth = content.widthAnchor.constraint(equalToConstant: 880)
        contentHeight = content.heightAnchor.constraint(equalToConstant: 520)
        NSLayoutConstraint.activate([contentWidth, contentHeight])
        for (button, symbol, hint, selector) in [
            (settingsButton, "gearshape", "Настройки (⌘,)", #selector(openSettings)),
            (appearanceButton, "circle.lefthalf.filled", "Оформление", #selector(showAppearanceMenu(_:)))
        ] {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: hint)
            button.toolTip = hint
            button.setAccessibilityLabel(hint)
            button.isBordered = false
            button.imagePosition = .imageOnly
            button.target = self
            button.action = selector
            button.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(button)
        }
        settingsButton.identifier = NSUserInterfaceItemIdentifier("openSettings")
        appearanceButton.identifier = NSUserInterfaceItemIdentifier("historyAppearance")
        search.cell = HistorySearchFieldCell(textCell: "")
        search.isEditable = true
        search.isSelectable = true
        (search.cell as? NSSearchFieldCell)?.searchButtonCell = nil
        let magnifier = NSImageView(image: NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil) ?? NSImage())
        magnifier.symbolConfiguration = .init(pointSize: 14, weight: .regular)
        magnifier.contentTintColor = historySecondaryTextColor
        magnifier.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(magnifier)
        search.delegate = self
        search.sendsSearchStringImmediately = true
        search.placeholderString = "Поиск"
        search.font = .systemFont(ofSize: 16)
        search.isBordered = false
        search.drawsBackground = false
        search.focusRingType = .none
        search.placeholderAttributedString = NSAttributedString(string: "Поиск", attributes: [.font: NSFont.systemFont(ofSize: 16), .foregroundColor: historySecondaryTextColor])
        tabs.target = self
        tabs.action = #selector(changeTab)
        otherTabResult.font = .systemFont(ofSize: 11)
        otherTabResult.isBordered = false
        otherTabResult.contentTintColor = .linkColor
        otherTabResult.target = self
        otherTabResult.action = #selector(switchToOtherTab)
        otherTabResult.identifier = NSUserInterfaceItemIdentifier("otherTabResult")
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("clip")))
        table.headerView = nil
        table.style = .plain
        table.selectionHighlightStyle = .none
        table.rowHeight = 40
        table.intercellSpacing = NSSize(width: 0, height: 0)
        table.backgroundColor = .clear
        table.allowsMultipleSelection = true
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.contextMenu = { [weak self] row in self?.menu(row: row) }
        table.updateHover = { [weak self] in self?.updateRowHover() }
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.contentView.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = .init()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(updateRowHover), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        divider.identifier = NSUserInterfaceItemIdentifier("historyVerticalDivider")
        insertButton.cell = AccentButtonCell(textCell: insertButton.title)
        insertButton.setButtonType(.momentaryPushIn)
        insertButton.controlSize = .regular
        insertButton.target = self
        insertButton.action = #selector(insertSelected)
        insertButton.bezelStyle = .regularSquare
        insertButton.isBordered = true
        insertButton.keyEquivalent = "\r"
        insertButton.keyEquivalentModifierMask = []
        insertButton.bezelColor = .controlAccentColor
        textOnlyButton.cell = SecondaryButtonCell(textCell: textOnlyButton.title)
        textOnlyButton.setButtonType(.momentaryPushIn)
        textOnlyButton.target = self
        textOnlyButton.action = #selector(insertTextOnly)
        textOnlyButton.bezelStyle = .regularSquare
        textOnlyButton.keyEquivalent = "\r"
        textOnlyButton.keyEquivalentModifierMask = [.shift]
        let buttons = NSStackView(views: [textOnlyButton, insertButton])
        buttons.spacing = 8
        buttons.alignment = .centerY
        for button in [insertButton, textOnlyButton] { button.font = .systemFont(ofSize: 13); button.controlSize = .regular }
        insertButton.bezelColor = .controlAccentColor
        textOnlyButton.isBordered = true
        insertButton.widthAnchor.constraint(equalToConstant: 112).isActive = true
        textOnlyButton.widthAnchor.constraint(equalToConstant: 137).isActive = true
        insertButton.heightAnchor.constraint(equalToConstant: 26).isActive = true
        textOnlyButton.heightAnchor.constraint(equalToConstant: 26).isActive = true
        previewHeading.font = .systemFont(ofSize: 13, weight: .semibold)
        previewHeading.textColor = .labelColor
        previewHeading.isHidden = true
        permissionButton.target = self
        permissionButton.action = #selector(openPastePermission)
        permissionButton.controlSize = .small
        permissionButton.toolTip = "Конфиденциальность и безопасность → Управление устройством и доступ к данным (до macOS 27 — Универсальный доступ). Добавьте Хомяка кнопкой «+»."
        permissionButton.isHidden = true
        pasteWarning.font = .systemFont(ofSize: 12)
        pasteWarning.textColor = .secondaryLabelColor
        pasteWarning.isHidden = true
        pasteWarning.lineBreakMode = .byTruncatingTail
        compressible(pasteWarning)
        let destination = NSStackView(views: [destinationPrefix, destinationIcon, destinationName, pasteWarning, permissionButton])
        destination.spacing = 4
        for label in [destinationPrefix, destinationName] { label.font = .systemFont(ofSize: 11) }
        destinationPrefix.textColor = historySecondaryTextColor
        destinationName.lineBreakMode = .byTruncatingTail
        compressible(destinationName)
        destinationIcon.imageScaling = .scaleProportionallyDown
        for view in [search, tabs, otherTabResult, scroll, divider, preview, metadata, previewHeading] { view.translatesAutoresizingMaskIntoConstraints = false; content.addSubview(view) }
        buttons.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(buttons)
        destination.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(destination)
        let searchDivider = Separator()
        let actionDivider = Separator()
        for line in [searchDivider, actionDivider] { line.translatesAutoresizingMaskIntoConstraints = false; content.addSubview(line) }
        emptyHint.identifier = NSUserInterfaceItemIdentifier("emptyHint")
        emptyHint.font = .systemFont(ofSize: 12)
        emptyHint.textColor = historySecondaryTextColor
        emptyHint.alignment = .center
        empty.font = .systemFont(ofSize: 13, weight: .semibold)
        empty.textColor = .labelColor
        emptyBlock.setViews([empty, emptyHint], in: .leading)
        emptyBlock.identifier = NSUserInterfaceItemIdentifier("emptyHistoryBlock")
        emptyBlock.orientation = .vertical
        emptyBlock.alignment = .centerX
        emptyBlock.spacing = 8
        emptyBlock.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(emptyBlock)
        emptyWidth = emptyBlock.widthAnchor.constraint(equalToConstant: 280)
        emptyWidth.priority = .defaultHigh
        emptyLeftCenter = emptyBlock.centerXAnchor.constraint(equalTo: scroll.centerXAnchor)
        emptyFullCenter = emptyBlock.centerXAnchor.constraint(equalTo: content.centerXAnchor)
        for view in [search, scroll, empty, preview, metadata] { compressible(view) }
        listBottom = scroll.bottomAnchor.constraint(equalTo: actionDivider.topAnchor, constant: -4)
        NSLayoutConstraint.activate([
            settingsButton.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16), settingsButton.centerYAnchor.constraint(equalTo: search.centerYAnchor), settingsButton.widthAnchor.constraint(equalToConstant: 28), settingsButton.heightAnchor.constraint(equalToConstant: 28),
            appearanceButton.trailingAnchor.constraint(equalTo: settingsButton.leadingAnchor, constant: -4), appearanceButton.centerYAnchor.constraint(equalTo: search.centerYAnchor), appearanceButton.widthAnchor.constraint(equalToConstant: 28), appearanceButton.heightAnchor.constraint(equalToConstant: 28),
            magnifier.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 21), magnifier.centerYAnchor.constraint(equalTo: search.centerYAnchor), magnifier.widthAnchor.constraint(equalToConstant: 14), magnifier.heightAnchor.constraint(equalToConstant: 14),
            search.topAnchor.constraint(equalTo: content.topAnchor, constant: 10), search.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 52), search.trailingAnchor.constraint(equalTo: appearanceButton.leadingAnchor, constant: -8), search.heightAnchor.constraint(equalToConstant: 28),
            tabs.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20), tabs.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 8), tabs.heightAnchor.constraint(equalToConstant: 24), tabs.trailingAnchor.constraint(lessThanOrEqualTo: search.trailingAnchor),
            searchDivider.topAnchor.constraint(equalTo: tabs.bottomAnchor, constant: 8), searchDivider.leadingAnchor.constraint(equalTo: content.leadingAnchor), searchDivider.trailingAnchor.constraint(equalTo: content.trailingAnchor), searchDivider.heightAnchor.constraint(equalToConstant: 0.5),
            actionDivider.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -44), actionDivider.leadingAnchor.constraint(equalTo: content.leadingAnchor), actionDivider.trailingAnchor.constraint(equalTo: content.trailingAnchor), actionDivider.heightAnchor.constraint(equalToConstant: 0.5),
            scroll.topAnchor.constraint(equalTo: searchDivider.bottomAnchor, constant: 4), scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor), scroll.widthAnchor.constraint(equalTo: content.widthAnchor, multiplier: 21.0 / 44.0), listBottom,
            otherTabResult.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16), otherTabResult.trailingAnchor.constraint(lessThanOrEqualTo: scroll.trailingAnchor, constant: -16), otherTabResult.bottomAnchor.constraint(equalTo: actionDivider.topAnchor, constant: -8), otherTabResult.heightAnchor.constraint(equalToConstant: 16),
            emptyLeftCenter, emptyBlock.centerYAnchor.constraint(equalTo: scroll.centerYAnchor), emptyWidth, emptyBlock.widthAnchor.constraint(lessThanOrEqualToConstant: 320), emptyBlock.widthAnchor.constraint(lessThanOrEqualTo: content.widthAnchor, constant: -48), emptyHint.widthAnchor.constraint(equalTo: emptyBlock.widthAnchor),
            divider.leadingAnchor.constraint(equalTo: scroll.trailingAnchor), divider.topAnchor.constraint(equalTo: searchDivider.bottomAnchor), divider.bottomAnchor.constraint(equalTo: actionDivider.topAnchor), divider.widthAnchor.constraint(equalToConstant: 0.5),
            metadata.leadingAnchor.constraint(equalTo: divider.trailingAnchor, constant: 20), metadata.topAnchor.constraint(equalTo: searchDivider.bottomAnchor, constant: 20), metadata.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20), metadata.heightAnchor.constraint(equalToConstant: 14),
            preview.leadingAnchor.constraint(equalTo: metadata.leadingAnchor), preview.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20), preview.topAnchor.constraint(equalTo: metadata.bottomAnchor, constant: 12), preview.bottomAnchor.constraint(equalTo: actionDivider.topAnchor, constant: -20),
            previewHeading.leadingAnchor.constraint(equalTo: preview.leadingAnchor), previewHeading.trailingAnchor.constraint(equalTo: preview.trailingAnchor), previewHeading.topAnchor.constraint(equalTo: metadata.topAnchor), previewHeading.heightAnchor.constraint(equalToConstant: 16),
            destination.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16), destination.trailingAnchor.constraint(lessThanOrEqualTo: buttons.leadingAnchor, constant: -12), destination.centerYAnchor.constraint(equalTo: buttons.centerYAnchor), destination.heightAnchor.constraint(equalToConstant: 20),
            destinationIcon.widthAnchor.constraint(equalToConstant: 16), destinationIcon.heightAnchor.constraint(equalToConstant: 16),
            buttons.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16), buttons.centerYAnchor.constraint(equalTo: content.bottomAnchor, constant: -22)
        ])
        model.onChange = { [weak self] in self?.refresh() }
        NotificationCenter.default.addObserver(self, selector: #selector(screenGeometryChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(screenGeometryChanged), name: NSWindow.didChangeScreenNotification, object: self)
        NotificationCenter.default.addObserver(self, selector: #selector(screenshotWillBegin), name: .homyakScreenshotWillBegin, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(screenshotDidEnd), name: .homyakScreenshotDidEnd, object: nil)
        refresh()
        defaultButtonCell = insertButton.cell as? NSButtonCell
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    @objc private func screenGeometryChanged(_ notification: Notification) {
        guard isVisible || rendersOffscreen, !fitting else { return }
        if let frame = (rendersOffscreen ? visibleFrameForRendering : screen?.visibleFrame) ?? NSScreen.main?.visibleFrame {
            fit(visibleFrame: frame)
        }
    }

    @objc private func openSettings() { NotificationCenter.default.post(name: .homyakOpenSettings, object: nil) }

    func appearanceMenu() -> NSMenu {
        let menu = NSMenu()
        for (index, value) in HomyakAppearance.allCases.enumerated() {
            let item = NSMenuItem(title: value.title, action: #selector(chooseAppearance(_:)), keyEquivalent: "")
            item.tag = index
            item.target = self
            item.state = settings.appearance == value ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    @objc private func showAppearanceMenu(_ sender: NSButton) {
        appearanceMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.minY), in: sender)
    }
    @objc private func chooseAppearance(_ sender: NSMenuItem) {
        guard HomyakAppearance.allCases.indices.contains(sender.tag) else { return }
        settings.appearance = HomyakAppearance.allCases[sender.tag]
    }
    @objc private func screenshotWillBegin() { screenshotDepth += 1 }
    @objc private func screenshotDidEnd() {
        screenshotDepth = max(0, screenshotDepth - 1)
        if !screenshotInProgress && !isKeyWindow { orderOut(nil) }
    }
    private func updateRowActivity() {
        table.enumerateAvailableRowViews { [self] view, index in
            guard let row = view as? HistoryRow else { return }
            row.active = rendersOffscreen ? activeForRendering : isKeyWindow
            row.updateStyle()
        }
        updateRowHover()
    }

    func setPointerLocationProviderForRendering(_ provider: @escaping () -> NSPoint?, active: Bool) {
        pointerLocationForRendering = provider
        activeForRendering = active
    }

    @objc private func updateRowHover() {
        let location: NSPoint?
        if rendersOffscreen {
            location = activeForRendering ? pointerLocationForRendering?() : nil
        } else {
            location = isVisible && isKeyWindow ? convertPoint(fromScreen: NSEvent.mouseLocation) : nil
        }
        let hoveredIndex = location.flatMap { location -> Int? in
            let point = table.convert(location, from: nil)
            guard table.visibleRect.contains(point) else { return nil }
            let index = table.row(at: point)
            return rows.indices.contains(index) ? index : nil
        }
        table.enumerateAvailableRowViews { [self] view, index in
            guard let row = view as? HistoryRow else { return }
            row.index = index
            row.hovered = rendersOffscreen && pointerLocationForRendering == nil ? activeForRendering && hoveredRowForRendering == index : hoveredIndex == index
            row.updateButtonHover(at: row.hovered ? location : nil)
        }
    }

    func show() {
        resetForOpening()
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        if let frame = screen?.visibleFrame { fit(visibleFrame: frame) }
        makeKeyAndOrderFront(nil)
        updatePreview()
        makeFirstResponder(search)
        secretTimer?.invalidate()
        secretTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let record = self.selectedRecord, record.expires != nil else { return }
                self.updatePreview()
            }
        }
        if monitor == nil {
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, self.isKeyWindow else { return event }
                return self.handle(event) ? nil : event
            }
        }
    }

    func setPasteDestination(name: String?, bundleID: String?, icon: NSImage? = nil) {
        let app = applications.application(bundleID, localizedName: name)
        destinationName.stringValue = app?.name ?? name ?? "Приложение неизвестно"
        destinationIcon.image = icon ?? app?.icon
    }

    func setPasteFocus(_ focus: PasteFocus) {
        pasteFocus = focus
        let missing = focus == .permissionRequired
        let copyClick = !focus.canPasteOnClick && settings.pasteOnSingleClick
        destinationPrefix.isHidden = missing || copyClick
        destinationIcon.isHidden = missing || copyClick
        destinationName.isHidden = missing || copyClick
        permissionButton.isHidden = !missing
        pasteWarning.isHidden = !missing && !copyClick
        pasteWarning.stringValue = missing ? "Для вставки нужно разрешение macOS" : "Поле неизвестно. Клик скопирует, ↩ вставит"
        pasteWarning.toolTip = missing ? permissionButton.toolTip : pasteWarning.stringValue
    }

    @objc private func openPastePermission() {
        orderOut(nil)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func fit(visibleFrame: CGRect) {
        guard !fitting else { return }
        fitting = true
        defer { fitting = false }
        let ideal = historyPanelSize(visibleFrame: visibleFrame)
        let size = CGSize(width: floor(ideal.width), height: floor(ideal.height))
        contentWidth.constant = size.width
        contentHeight.constant = size.height
        setContentSize(size)
        setFrameOrigin(NSPoint(x: floor(visibleFrame.midX - frame.width / 2), y: floor(visibleFrame.midY - frame.height / 2)))
        contentView?.layoutSubtreeIfNeeded()
    }

    func setSearchQuery(_ query: String) {
        search.stringValue = query
        model.query = query
    }

    func resetForOpening() {
        pendingCopy?.cancel()
        table.action = settings.pasteOnSingleClick ? #selector(singleClicked) : nil
        table.doubleAction = #selector(clicked)
        screenshotDepth = 0
        textPreviewContent = nil
        model.beginPresentation()
        model.tab = .recent
        setSearchQuery("")
    }

    func selectTab(_ tab: HistoryTab) {
        model.tab = tab
        makeFirstResponder(search)
    }

    @objc private func changeTab() {
        selectTab(tabs.selectedTab)
    }

    @objc private func switchToOtherTab() { selectTab(model.tab.other) }

    func selectRecords(ids: [Int64]) {
        let indexes = rows.indices.filter { index in
            if case .clip(let record) = rows[index] { return ids.contains(record.id) }
            return false
        }
        table.selectRowIndexes(IndexSet(indexes), byExtendingSelection: false)
        if let first = indexes.first { table.scrollRowToVisible(first) }
        updatePreview()
    }

    func rowMenu() -> NSMenu? { menu(row: table.selectedRow) }

    private var selectedRecord: ClipRecord? {
        guard rows.indices.contains(table.selectedRow), case .clip(let record) = rows[table.selectedRow] else { return nil }
        return record
    }

    func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let code = Int(event.keyCode)
        let combo = KeyCombo(event: event)
        if combo == settings.screenshotHotkey || combo == settings.clipboardHotkey || combo == settings.layoutCaseHotkey || model.snippets.contains(where: { $0.hotkey == combo }) { return false }
        if code == kVK_Escape { cancel(); return true }
        if code == kVK_Tab, flags.intersection([.command, .control, .option]).isEmpty,
           firstResponder === table || firstResponder === search || (search.currentEditor() != nil && firstResponder === search.currentEditor()) {
            switchToOtherTab()
            return true
        }
        if flags == [.command], code == kVK_ANSI_Comma { openSettings(); return true }
        if flags == [.command] {
            let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
            if let number = Int(key), (1...9).contains(number) {
                let selectable = rows.indices.filter { rows[$0].selectable }
                if selectable.indices.contains(number - 1) { insert(index: selectable[number - 1]) }
                return true
            }
            if isPinShortcut(keyCode: event.keyCode, charactersIgnoringModifiers: event.charactersIgnoringModifiers, command: true) {
                if let record = selectedRecord { model.togglePin(record) }; return true
            }
            if code == kVK_Delete {
                deleteValues(selectedValues); return true
            }
            for (physical, character, action) in [(kVK_ANSI_L, "l", ClipboardAction.layout), (kVK_ANSI_U, "u", .cleanLink), (kVK_ANSI_T, "t", .recognizeText)] {
                if code == physical || key == character {
                    if table.selectedRowIndexes.count == 1, let record = selectedRecord, actionAllowed(action, record: record) { self.action(action, record) }; return true
                }
            }
            if code == kVK_ANSI_R || key == "r" { showNearbySelected(); return true }
        }
        if code == kVK_Return { insert(textOnly: flags.contains(.shift)); return true }
        if firstResponder === table { return false }
        if code == kVK_UpArrow || code == kVK_DownArrow { navigate(code == kVK_UpArrow ? -1 : 1, extending: flags.contains(.shift)); return true }
        return false
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown || event.type == .rightMouseDown || event.type == .keyDown {
            pendingCopy?.cancel()
        }
        super.sendEvent(event)
    }

    override func orderOut(_ sender: Any?) {
        pendingCopy?.cancel()
        screenshotDepth = 0
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        secretTimer?.invalidate()
        secretTimer = nil
        _ = previewRequests.next()
        super.orderOut(sender)
        updateRowHover()
        model.endPresentation()
    }
    override func close() { orderOut(nil); super.close() }
    func windowDidBecomeKey(_ notification: Notification) {
        screenshotDepth = 0
        updateRowActivity()
    }
    func windowDidResignKey(_ notification: Notification) {
        updateRowActivity()
        if screenshotInProgress { screenshotDepth = 0 }
        else { orderOut(nil) }
    }
    func controlTextDidChange(_ notification: Notification) { model.query = search.stringValue }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveUp(_:)): navigate(-1); return true
        case #selector(NSResponder.moveDown(_:)): navigate(1); return true
        case #selector(NSResponder.moveUpAndModifySelection(_:)): navigate(-1, extending: true); return true
        case #selector(NSResponder.moveDownAndModifySelection(_:)): navigate(1, extending: true); return true
        case #selector(NSResponder.insertNewline(_:)): insert(); return true
        case #selector(NSResponder.cancelOperation(_:)): cancel(); return true
        case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)): switchToOtherTab(); return true
        default: return false
        }
    }

    private func cancel() {
        if model.nearbyID != nil { model.closeNearby() } else { orderOut(nil) }
    }

    private func showNearbySelected() {
        guard table.selectedRowIndexes.count == 1, let record = selectedRecord else { return }
        model.showNearby(record.id)
    }

    private func navigate(_ delta: Int, extending: Bool = false) {
        var index = navigationIndex + delta
        while rows.indices.contains(index), !rows[index].selectable { index += delta }
        guard rows.indices.contains(index) else { return }
        if !extending { selectionAnchor = index }
        navigationIndex = index
        let indexes = extending ? IndexSet(integersIn: min(selectionAnchor, index)...max(selectionAnchor, index)).filter { rows[$0].selectable } : [index]
        refreshing = true
        table.selectRowIndexes(IndexSet(indexes), byExtendingSelection: false)
        refreshing = false
        updatePreview()
        table.scrollRowToVisible(index)
    }

    private func refresh() {
        let changedTab = displayedTab != model.tab
        displayedTab = model.tab
        if changedTab { textPreviewContent = nil }
        let previous = changedTab ? Set<String>() : Set(table.selectedRowIndexes.compactMap { rows.indices.contains($0) ? rows[$0].key : nil })
        tabs.selectedTab = model.tab
        let pinnedCount = model.pinnedCount
        tabs.updatePinnedCount(pinnedCount)
        let searching = !model.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let nearby = model.nearbyRecords
        let changedNearby = displayedNearbyID != model.nearbyID
        displayedNearbyID = model.nearbyID
        if let nearby {
            rows = [.heading("Скопировано рядом")] + nearby.map { .clip($0) }
        } else {
            let clips = model.filtered
            let snippets = model.filteredSnippets
            let shown = Set(clips.map(\.id))
            let pinnedMatches = searching && model.tab == .recent ? model.matchingRecords(in: .pinned).filter { !shown.contains($0.id) } : []
            rows = snippets.isEmpty ? [] : [.heading("Шаблоны")] + snippets.map { .snippet($0) }
            if !pinnedMatches.isEmpty { rows += [.heading("Закреплённые")] + pinnedMatches.map { .clip($0) } }
            if !rows.isEmpty, !clips.isEmpty { rows.append(.heading("История")) }
            rows += clips.map { .clip($0) }
        }
        refreshing = true
        table.reloadData()
        let anchor = changedNearby ? model.nearbyID.flatMap { id in rows.firstIndex { $0.key == "c:\(id)" } } : nil
        let restored = anchor.map { IndexSet(integer: $0) } ?? IndexSet(rows.indices.filter { rows[$0].selectable && previous.contains(rows[$0].key) })
        if !restored.isEmpty { table.selectRowIndexes(restored, byExtendingSelection: false) }
        else if let first = rows.indices.first(where: { rows[$0].selectable }) { table.selectRowIndexes(IndexSet(integer: first), byExtendingSelection: false) }
        refreshing = false
        if changedTab, let first = rows.indices.first(where: { rows[$0].selectable }) { table.scrollRowToVisible(first) }
        if changedNearby, table.selectedRow >= 0 {
            if anchor != nil { table.scrollRowToVisible(0) }
            table.scrollRowToVisible(table.selectedRow)
        }
        let otherCount = searching && model.tab == .pinned && nearby == nil ? model.matchingRecords(in: .recent).count : 0
        otherTabResult.isHidden = otherCount == 0
        otherTabResult.title = "Найдено в «Недавних»: \(otherCount)"
        listBottom.constant = otherCount == 0 ? -4 : -32
        empty.stringValue = searching ? "Ничего не найдено" : (model.tab == .recent ? "История пуста" : "Нет закреплённых записей")
        empty.isHidden = rows.contains { $0.selectable }
        emptyHint.isHidden = empty.isHidden
        let emptyHistory = model.records.isEmpty && model.query.isEmpty && !empty.isHidden
        divider.isHidden = emptyHistory
        NSLayoutConstraint.deactivate([emptyLeftCenter, emptyFullCenter])
        (emptyHistory ? emptyFullCenter : emptyLeftCenter).isActive = true
        emptyWidth.constant = emptyHistory ? 320 : 280
        emptyHint.stringValue = searching ? "Попробуйте другое слово или сократите запрос" : (model.tab == .recent ? "Скопируйте текст, ссылку или изображение — запись появится здесь" : "Закрепите запись через ⌘P или контекстное меню")
        navigationIndex = max(0, table.selectedRow)
        selectionAnchor = navigationIndex
        updatePreview()
    }

    private var selectedRecords: [ClipRecord] {
        table.selectedRowIndexes.compactMap { index in if case .clip(let record) = rows[index] { return record }; return nil }
    }
    private var selectedValues: [HistorySelection] {
        table.selectedRowIndexes.compactMap { index in
            switch rows[index] {
            case .clip(let record): return .clip(record)
            case .snippet(let snippet): return .snippet(snippet)
            case .heading: return nil
            }
        }
    }
    private var canJoinSelection: Bool {
        selectedValues.allSatisfy {
            if case .clip(let record) = $0 { return record.kind == .text || record.kind == .url }
            return true
        }
    }
    private func insert(index: Int? = nil, textOnly: Bool = false) {
        pendingCopy?.cancel()
        if let index { table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false) }
        guard rows.indices.contains(table.selectedRow) else { return }
        let selection = selectedValues
        guard selection.count <= 1 || canJoinSelection else { return }
        guard !textOnly || !selection.contains(where: { if case .clip(let record) = $0 { return record.kind == .image }; return false }) else { return }
        if selection.count == 1, case .snippet(let snippet) = selection[0] { pasteSnippet(snippet) }
        else { paste(selection, textOnly) }
    }
    @objc private func insertSelected() { insert() }
    @objc private func insertTextOnly() { insert(textOnly: true) }
    @objc private func singleClicked() {
        guard let event = NSApp.currentEvent, event.type == .leftMouseUp || event.type == .leftMouseDown,
              event.clickCount == 1 else { return }
        activateRow(table.clickedRow, flags: event.modifierFlags, single: true)
    }

    @objc private func clicked() {
        activateRow(table.clickedRow, flags: NSApp.currentEvent?.modifierFlags ?? [], single: false)
    }

    func activateRow(_ row: Int, flags: NSEvent.ModifierFlags, single: Bool) {
        pendingCopy?.cancel()
        guard rows.indices.contains(row), rows[row].selectable, table.selectedRow == row,
              table.selectedRowIndexes.count == 1, flags.isDisjoint(with: [.command, .shift, .control, .option]) else { return }
        guard single, !pasteFocus.canPasteOnClick else { insert(index: row); return }
        if pasteFocus == .permissionRequired { copySelection(selectedValues); return }

        // Give a double click the chance to request explicit paste before copying.
        let key = rows[row].key
        let count = NSPasteboard.general.changeCount
        let copy = DispatchWorkItem { [weak self] in
            guard let self, self.isKeyWindow || self.rendersOffscreen,
                  self.table.selectedRowIndexes.count == 1, self.table.selectedRow == row,
                  self.rows.indices.contains(row), self.rows[row].key == key, NSPasteboard.general.changeCount == count else { return }
            self.copySelection(self.selectedValues)
        }
        pendingCopy = copy
        DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval, execute: copy)
    }
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { rows[row].selectable }
    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { false }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { rows[row].selectable ? 40 : 30 }
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let view = HistoryRow()
        view.table = tableView
        view.index = row
        view.active = rendersOffscreen ? activeForRendering : isKeyWindow
        view.hovered = rendersOffscreen && pointerLocationForRendering == nil && activeForRendering && hoveredRowForRendering == row
        return view
    }
    func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) {
        (rowView as? HistoryRow)?.active = rendersOffscreen ? activeForRendering : isKeyWindow
        updateRowHover()
    }
    func tableView(_ tableView: NSTableView, didRemove rowView: NSTableRowView, forRow row: Int) {
        guard let view = rowView as? HistoryRow else { return }
        view.hovered = false
        view.updateButtonHover(at: nil)
    }
    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !refreshing else { return }
        navigationIndex = max(0, table.selectedRow)
        selectionAnchor = navigationIndex
        updatePreview()
    }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case .heading(let title):
            let heading = HistoryLabel(labelWithString: title)
            heading.font = .systemFont(ofSize: 11, weight: .semibold)
            heading.textColor = historySecondaryTextColor
            let container = NSView()
            heading.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(heading)
            NSLayoutConstraint.activate([heading.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16), heading.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -8)])
            return container
        case .snippet(let snippet):
            let cell = HistoryCell()
            cell.check.isHidden = table.selectedRowIndexes.count <= 1 || !table.selectedRowIndexes.contains(row)
            cell.icon.image = NSImage(systemSymbolName: "text.badge.plus", accessibilityDescription: nil)
            let titleMatches = model.query.split(whereSeparator: { $0.isWhitespace }).contains { snippet.title.range(of: String($0), options: [.caseInsensitive, .diacriticInsensitive]) != nil }
            let title = titleMatches || model.query.isEmpty ? snippet.title : String(snippetDisplayText(snippet.text).prefix(4000))
            cell.setTitle(historySearchTitle(title, query: model.query), query: model.query)
            cell.onDelete = { [weak self] in self?.deleteValues([.snippet(snippet)]) }
            cell.singleLine = true
            let ordinal = rows[...row].filter { $0.selectable }.count
            cell.number.stringValue = ordinal <= 9 ? "⌘\(ordinal)" : ""
            return cell
        case .clip(let record):
            let cell = HistoryCell()
            cell.check.isHidden = table.selectedRowIndexes.count <= 1 || !table.selectedRowIndexes.contains(row)
            let symbols: [ClipKind: String] = [.url: "link", .files: "doc.on.doc", .image: "photo"]
            let appIcon = applications.application(record.source)?.icon
            cell.icon.image = record.kind == .image ? model.thumbnail(for: record) ?? appIcon : appIcon ?? NSImage(systemSymbolName: symbols[record.kind] ?? "doc", accessibilityDescription: nil)
            let code = historyIsCode(record)
            let typeSymbol = record.expires != nil ? "key.horizontal" : code ? "chevron.left.forwardslash.chevron.right" : symbols[record.kind]
            cell.source.image = appIcon ?? NSImage(systemSymbolName: "app.dashed", accessibilityDescription: nil)
            cell.sourceBadge.isHidden = record.kind != .image
            let names = record.kind == .files && record.expires == nil ? record.text.components(separatedBy: "\n") : []
            let count = names.count
            let noun = count % 10 == 1 && count % 100 != 11 ? "файл" : (2...4).contains(count % 10) && !(12...14).contains(count % 100) ? "файла" : "файлов"
            var title = count > 1 ? "\(count) \(noun): " + names.joined(separator: ", ") : record.displayText
            if record.kind == .url, record.expires == nil, let url = URLComponents(string: record.text), let host = url.host {
                title = host + url.percentEncodedPath
            }
            cell.setTitle(historySearchTitle(String(title.prefix(4000)), query: model.query), query: model.query)
            let copiedAt = historyTimeText(Date(timeIntervalSince1970: model.nearbyID == nil ? record.used : record.created))
            cell.detail.stringValue = model.isPendingUnpin(record) ? "Откреплено · \(copiedAt)" : copiedAt
            cell.type.image = typeSymbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
            cell.type.isHidden = cell.type.image == nil
            let ordinal = rows[...row].filter { $0.selectable }.count
            cell.number.stringValue = ordinal <= 9 ? "⌘\(ordinal)" : ""
            cell.pin.image = NSImage(systemSymbolName: model.isPinned(record) ? "pin.fill" : "pin", accessibilityDescription: model.isPinned(record) ? "Открепить" : "Закрепить")
            cell.pin.toolTip = model.isPinned(record) ? "Открепить" : "Закрепить"
            cell.onPin = { [weak self] in self?.model.togglePin(record) }
            cell.onDelete = { [weak self] in self?.deleteValues([.clip(record)]) }
            cell.pendingUnpin = model.isPendingUnpin(record)
            cell.canPin = record.expires == nil
            cell.pinned = model.isPinned(record)
            return cell
        }
    }

    private func actionAllowed(_ action: ClipboardAction, record: ClipRecord) -> Bool {
        switch action {
        case .recognizeText: return record.kind == .image
        case .layout: return record.kind == .text || record.kind == .url
        case .cleanLink: return (record.kind == .text || record.kind == .url) && record.hasTrackingLinks
        }
    }
    private func menu(row: Int) -> NSMenu? {
        guard rows.indices.contains(row), rows[row].selectable else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, key: String = "", modifiers: NSEvent.ModifierFlags = [], tag: Int, enabled: Bool = true) {
            let item = NSMenuItem(title: title, action: #selector(contextAction(_:)), keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            item.tag = tag
            item.target = self
            item.isEnabled = enabled
            menu.addItem(item)
        }
        if pasteFocus != .permissionRequired {
            add("Вставить", key: "\r", tag: 3, enabled: selectedValues.count == 1 || canJoinSelection)
        }
        add(pasteFocus == .permissionRequired ? "Копировать без форматирования" : "Вставить без форматирования", key: "\r", modifiers: [.shift], tag: 6, enabled: !selectedRecords.contains { $0.kind == .image } && (selectedValues.count == 1 || canJoinSelection))
        add("Копировать", tag: 7, enabled: selectedValues.count == 1 || canJoinSelection)
        if table.selectedRowIndexes.count == 1, let record = selectedRecord, record.expires == nil {
            add(model.isPinned(record) ? "Открепить" : "Закрепить", key: "p", modifiers: [.command], tag: 5)
        }
        if table.selectedRowIndexes.count == 1, selectedRecord != nil {
            add("Показать рядом", key: "r", modifiers: [.command], tag: 9)
        }
        if table.selectedRowIndexes.count == 1, let record = selectedRecord {
            for (title, key, tag, action) in [("Исправить раскладку", "l", 0, ClipboardAction.layout), ("Убрать метки отслеживания", "u", 1, .cleanLink), ("Текст с картинки", "t", 2, .recognizeText)] where actionAllowed(action, record: record) {
                add(title, key: key, modifiers: [.command], tag: tag)
            }
        }
        if table.selectedRowIndexes.count == 1, let record = selectedRecord, SnippetDraft(record: record) != nil {
            let item = NSMenuItem(title: "Сохранить как шаблон…", action: #selector(contextAction(_:)), keyEquivalent: "")
            item.tag = 4
            item.target = self
            menu.addItem(item)
        }
        menu.addItem(.separator())
        add("Удалить", key: "\u{8}", tag: 8)
        return menu
    }
    @objc private func contextAction(_ sender: NSMenuItem) {
        if sender.tag == 5 {
            if let record = selectedRecord { model.togglePin(record) }
            return
        }
        if sender.tag == 3 { insert(); return }
        if sender.tag == 6 { insert(textOnly: true); return }
        if sender.tag == 7 { copySelection(selectedValues); return }
        if sender.tag == 9 { showNearbySelected(); return }
        if sender.tag == 8 {
            deleteValues(selectedValues)
            return
        }
        if sender.tag == 4 {
            guard table.selectedRowIndexes.count == 1, let record = selectedRecord, let draft = SnippetDraft(record: record) else { return }
            orderOut(nil)
            createSnippet(draft)
            return
        }
        let actions: [ClipboardAction] = [.layout, .cleanLink, .recognizeText]
        if actions.indices.contains(sender.tag), table.selectedRowIndexes.count == 1, let record = selectedRecord, actionAllowed(actions[sender.tag], record: record) { action(actions[sender.tag], record) }
    }

    private func deleteValues(_ values: [HistorySelection]) {
        let records = values.compactMap { if case .clip(let record) = $0 { return record }; return nil }
        let snippets = values.compactMap { if case .snippet(let snippet) = $0 { return snippet }; return nil }
        model.mutate { store in
            for record in records { try store.delete(id: record.id) }
            for snippet in snippets { try store.deleteSnippet(id: snippet.id) }
        }
        if !snippets.isEmpty { model.reloadSnippets() }
    }

    private func fillPreview(_ view: NSView) {
        textPreviewContent = nil
        preview.subviews.forEach { $0.removeFromSuperview() }
        view.translatesAutoresizingMaskIntoConstraints = false
        compressible(view)
        preview.addSubview(view)
        NSLayoutConstraint.activate([view.leadingAnchor.constraint(equalTo: preview.leadingAnchor), view.trailingAnchor.constraint(equalTo: preview.trailingAnchor), view.topAnchor.constraint(equalTo: preview.topAnchor), view.bottomAnchor.constraint(equalTo: preview.bottomAnchor)])
    }
    private func textPreview(_ text: String, title: String? = nil, records: [String] = [], code: Bool = false) {
        if let title {
            previewHeading.stringValue = title
            previewHeading.isHidden = false
            metadata.isHidden = true
        }
        let content = TextPreviewContent(keys: table.selectedRowIndexes.map { rows[$0].key }, text: text, records: records, code: code)
        let existing = content == textPreviewContent ? preview.subviews.first as? PreviewTextScroll : nil
        if existing != nil && textPreviewQuery == model.query { return }
        let attributed = NSMutableAttributedString(attributedString: historyHighlightedText(text, query: model.query, code: code))
        var offset = 0
        for record in records.dropLast() {
            offset += (record as NSString).length
            if offset < attributed.length {
                let paragraph = NSMutableParagraphStyle()
                paragraph.paragraphSpacing = 8
                let range = (text as NSString).paragraphRange(for: NSRange(location: offset, length: 0))
                attributed.addAttribute(.paragraphStyle, value: paragraph, range: range)
            }
            offset += 1
        }
        textPreviewQuery = model.query
        let typesetter = URLTypesetter()
        typesetter.prepare(attributed)
        if let scroll = existing, let view = scroll.documentView as? PreviewTextView {
            let origin = scroll.contentView.bounds.origin
            let ranges = view.selectedRanges
            view.textStorage?.setAttributedString(attributed)
            view.layoutManager?.typesetter = typesetter
            view.selectedRanges = ranges
            if let container = view.textContainer {
                view.layoutManager?.ensureLayout(forBoundingRect: view.visibleRect, in: container)
            }
            scroll.contentView.scroll(to: origin)
            scroll.reflectScrolledClipView(scroll.contentView)
            return
        }
        let scroll = PreviewTextScroll()
        scroll.contentView = PreviewTextClipView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.contentView.drawsBackground = false
        let view = PreviewTextView(frame: NSRect(x: 0, y: 0, width: max(100, preview.bounds.width), height: max(100, preview.bounds.height)))
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.font = code ? .monospacedSystemFont(ofSize: 13, weight: .regular) : .systemFont(ofSize: 13)
        view.textColor = .labelColor
        view.textContainerInset = NSSize(width: 0, height: 0)
        view.textContainer?.lineFragmentPadding = 0
        view.minSize = .zero
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.textContainer?.containerSize = NSSize(width: max(1, preview.bounds.width - 8), height: CGFloat.greatestFiniteMagnitude)
        view.textContainer?.widthTracksTextView = true
        view.textStorage?.setAttributedString(attributed)
        view.layoutManager?.typesetter = typesetter
        view.setSelectedRange(NSRange(location: 0, length: 0))
        scroll.documentView = view
        fillPreview(scroll)
        textPreviewContent = content
        contentView?.layoutSubtreeIfNeeded()
        scroll.layoutSubtreeIfNeeded()
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
    }
    private func fillSecretPreview(_ text: String) {
        let lines = text.components(separatedBy: "\n")
        let message = HistoryLabel(wrappingLabelWithString: lines.first ?? "")
        message.font = .systemFont(ofSize: 13)
        message.textColor = .labelColor
        let expiry = HistoryLabel(wrappingLabelWithString: lines.dropFirst().joined(separator: "\n"))
        expiry.identifier = NSUserInterfaceItemIdentifier("secretExpiry")
        expiry.font = .systemFont(ofSize: 11)
        expiry.textColor = historySecondaryTextColor
        let stack = NSStackView(views: [message, expiry])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        let container = NSView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor), stack.trailingAnchor.constraint(equalTo: container.trailingAnchor), stack.topAnchor.constraint(equalTo: container.topAnchor),
            message.widthAnchor.constraint(equalTo: stack.widthAnchor), expiry.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        fillPreview(container)
    }
    private func updatePreview() {
        let generation = previewRequests.next()
        previewPending = false
        guard isVisible || rendersOffscreen else { return }
        table.enumerateAvailableRowViews { view, index in
            view.needsDisplay = true
            (view as? HistoryRow)?.updateStyle()
            (table.view(atColumn: 0, row: index, makeIfNecessary: false) as? HistoryCell)?.check.isHidden = table.selectedRowIndexes.count <= 1 || !table.selectedRowIndexes.contains(index)
        }
        previewHeading.isHidden = true
        metadata.isHidden = false
        let selection = selectedValues
        let canInsert = !selection.isEmpty && (selection.count == 1 || canJoinSelection)
        insertButton.isEnabled = canInsert
        textOnlyButton.isEnabled = canInsert && !selection.contains(where: { if case .clip(let record) = $0 { return record.kind == .image }; return false })
        let verb = pasteFocus == .permissionRequired ? "Копировать" : "Вставить"
        insertButton.title = selection.count > 1 ? "\(verb) \(selection.count) ↩" : "\(verb) ↩"
        guard rows.indices.contains(table.selectedRow) else {
            textPreviewContent = nil
            preview.subviews.forEach { $0.removeFromSuperview() }
            metadata.isHidden = true
            metadata.set(image: nil, fields: [])
            return
        }
        if selection.count > 1 {
            let texts = selection.map { value -> String in
                switch value {
                case .clip(let record): return record.expires == nil ? record.text : secretPreview(text: record.text, expires: record.expires!)
                case .snippet(let snippet): return snippetDisplayText(snippet.text)
                }
            }
            textPreview(canJoinSelection ? joinedTexts(texts) : "Выберите только тексты, ссылки или шаблоны.", title: historyJoinTitle(count: selection.count, canJoin: canJoinSelection), records: canJoinSelection ? texts : [])
            metadata.set(image: nil, fields: [])
            return
        }
        switch rows[table.selectedRow] {
        case .heading: return
        case .snippet(let snippet):
            textPreview(snippetDisplayText(snippet.text))
            metadata.set(image: NSImage(systemSymbolName: "text.badge.plus", accessibilityDescription: nil), fields: ["Шаблон", historySizeText(snippet.text.utf8.count)])
        case .clip(let record):
            let app = applications.application(record.source)
            let date = historyTimeText(Date(timeIntervalSince1970: record.created))
            metadata.set(image: app?.icon, fields: [app?.name ?? "Источник неизвестен", date, historySizeText(record.bytes)])
            if let expires = record.expires {
                let text = secretPreview(text: record.text, expires: expires)
                fillSecretPreview(text)
                return
            }
            textPreview(record.text, code: historyIsCode(record))
            guard record.kind == .image || record.kind == .files else { return }
            let store = model.store
            let requests = previewRequests
            previewPending = true
            previewQueue.async { [weak self] in
                guard requests.isCurrent(generation) else { return }
                let items = (try? store.representations(id: record.id)) ?? []
                guard requests.isCurrent(generation) else { return }
                var image: CGImage?
                if record.kind == .image, let rep = items.flatMap({ $0 }).first(where: { $0.type == "public.png" || $0.type == "public.tiff" }), let source = CGImageSourceCreateWithData(rep.data as CFData, nil) {
                    image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 1600, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary)
                }
                let result = image
                DispatchQueue.main.async {
                    guard let self, requests.isCurrent(generation), self.isVisible || self.rendersOffscreen else { return }
                    self.previewPending = false
                    if let result {
                        let view = NSImageView()
                        view.imageScaling = .scaleProportionallyDown
                        view.image = NSImage(cgImage: result, size: NSSize(width: result.width, height: result.height))
                        self.fillPreview(view)
                    } else if record.kind == .files { self.filesPreview(items) }
                }
            }
        }
    }
    private func filesPreview(_ items: [[Representation]]) {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        for rep in items.flatMap({ $0 }) where rep.type == "public.file-url" {
            guard let value = String(data: rep.data, encoding: .utf8), let url = URL(string: value), url.isFileURL else { continue }
            let image = VideoHistoryFileAccess(settings: settings).withAccess(to: [[rep]]) { NSWorkspace.shared.icon(forFile: url.path) }
            let icon = NSImageView(image: image)
            icon.widthAnchor.constraint(equalToConstant: 24).isActive = true
            icon.heightAnchor.constraint(equalToConstant: 24).isActive = true
            let label = HistoryLabel(wrappingLabelWithString: url.path)
            label.font = .systemFont(ofSize: 13)
            label.textColor = .labelColor
            compressible(icon)
            compressible(label)
            let row = NSStackView(views: [icon, label])
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.contentView.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.documentView = stack
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor, constant: -12).isActive = true
        fillPreview(scroll)
    }
}

@MainActor private final class HistoryCell: NSTableCellView {
    override var allowsVibrancy: Bool { false }
    let icon = NSImageView()
    let source = NSImageView()
    let sourceBadge = HistorySourceBadge()
    let type = NSImageView()
    let label = HistoryLabel(labelWithString: "")
    let detail = HistoryLabel(labelWithString: "")
    let number = HistoryLabel(labelWithString: "")
    let pin = HistoryButton()
    let trash = HistoryButton()
    let restore = RestorePinButton(title: "Вернуть", target: nil, action: nil)
    var onPin: (() -> Void)?
    var onDelete: (() -> Void)? { didSet { updateActionVisibility() } }
    var showsActions = false { didSet { updateActionVisibility() } }
    var canPin = false { didSet { updateActionVisibility() } }
    var pinned = false { didSet { updateActionVisibility() } }
    private func updateActionVisibility() {
        trash.isHidden = !showsActions || onDelete == nil
        pin.isHidden = !canPin || pendingUnpin || (!pinned && !showsActions)
    }
    var pendingUnpin = false {
        didSet {
            restore.isHidden = !pendingUnpin
            checkBeforeTrash.isActive = !pendingUnpin
            checkBeforeRestore.isActive = pendingUnpin
            titleTrailing.constant = pendingUnpin ? -104 : -32
            updateActionVisibility()
            updateColors()
        }
    }
    var palette: HistoryRowPalette? { didSet { updateColors() } }
    var hoverSecondary: NSColor? { didSet { updateColors() } }
    private var titleTrailing: NSLayoutConstraint!
    private var trashBeforePin: NSLayoutConstraint!
    private var checkBeforeTrash: NSLayoutConstraint!
    private var checkBeforeRestore: NSLayoutConstraint!
    let check = NSImageView()
    var singleLine = false {
        didSet {
            labelTop.isActive = !singleLine
            labelCenter.isActive = singleLine
            detailRow.isHidden = singleLine
            trashDetailCenter.isActive = !singleLine
            trashLineCenter.isActive = singleLine
            checkCenter.isActive = !singleLine
            checkLineCenter.isActive = singleLine
        }
    }
    private let detailRow = NSStackView()
    private var labelTop: NSLayoutConstraint!
    private var labelCenter: NSLayoutConstraint!
    private var checkCenter: NSLayoutConstraint!
    private var checkLineCenter: NSLayoutConstraint!
    private var trashDetailCenter: NSLayoutConstraint!
    private var trashLineCenter: NSLayoutConstraint!
    private var title = NSAttributedString(string: "")
    func setTitle(_ text: String, query: String) {
        let value = NSMutableAttributedString(attributedString: historyHighlightedText(text, query: query))
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        value.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: value.length))
        title = value
        updateColors()
    }
    @objc private func togglePin() { onPin?() }
    @objc private func deleteRecord() { onDelete?() }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        for button in [pin, trash] where !button.isHidden {
            if button.frame.insetBy(dx: -6, dy: -6).contains(local) { return button }
        }
        return super.hitTest(point)
    }
    override var backgroundStyle: NSView.BackgroundStyle { didSet { updateColors() } }
    private func updateColors() {
        let attributed = NSMutableAttributedString(attributedString: title)
        attributed.addAttribute(.foregroundColor, value: palette?.text ?? (pendingUnpin ? hoverSecondary ?? historyListServiceColor : NSColor.labelColor), range: NSRange(location: 0, length: attributed.length))
        for field in [label, detail, number] { field.cell?.backgroundStyle = .normal }
        restore.foreground = palette?.text ?? .labelColor
        label.attributedStringValue = attributed
        label.needsDisplay = true
        detail.textColor = palette?.secondary ?? hoverSecondary ?? historyListServiceColor
        number.textColor = palette?.secondary ?? hoverSecondary ?? historyListServiceColor
        type.contentTintColor = palette?.secondary ?? hoverSecondary ?? historyListServiceColor
        source.contentTintColor = palette?.secondary ?? hoverSecondary ?? historyListServiceColor
        pin.contentTintColor = palette?.secondary ?? hoverSecondary ?? historyListServiceColor
        trash.contentTintColor = pin.contentTintColor
        check.contentTintColor = palette?.secondary ?? hoverSecondary ?? historyListServiceColor
    }
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        pin.isBordered = false
        pin.imagePosition = .imageOnly
        pin.target = self
        pin.action = #selector(togglePin)
        trash.isBordered = false
        trash.imagePosition = .imageOnly
        trash.image = NSImage(systemSymbolName: "trash", accessibilityDescription: "Удалить")
        trash.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .regular)
        trash.identifier = NSUserInterfaceItemIdentifier("historyDelete")
        trash.toolTip = "Удалить (⌫)"
        trash.target = self
        trash.action = #selector(deleteRecord)
        trash.isHidden = true
        restore.toolTip = "Вернуть закрепление — до закрытия окна"
        restore.isBordered = false
        restore.bezelStyle = .roundRect
        restore.font = .systemFont(ofSize: 11, weight: .medium)
        restore.identifier = NSUserInterfaceItemIdentifier("restorePin")
        restore.isHidden = true
        restore.target = self
        restore.action = #selector(togglePin)
        for view in [icon, source, type, label, detail, number, pin, trash, check] { compressible(view) }
        label.identifier = NSUserInterfaceItemIdentifier("historyTitle")
        label.font = .systemFont(ofSize: 13)
        label.maximumNumberOfLines = 1
        label.lineBreakMode = .byTruncatingTail
        label.cell?.wraps = false
        label.cell?.isScrollable = false
        label.cell?.usesSingleLineMode = true
        detail.font = .systemFont(ofSize: 11)
        number.font = .systemFont(ofSize: 11, weight: .medium)
        number.alignment = .center
        number.identifier = NSUserInterfaceItemIdentifier("historyShortcut")
        source.identifier = NSUserInterfaceItemIdentifier("rowSourceIcon")
        detail.identifier = NSUserInterfaceItemIdentifier("historyTime")
        pin.identifier = NSUserInterfaceItemIdentifier("historyPin")
        icon.imageScaling = .scaleProportionallyUpOrDown
        source.imageScaling = .scaleProportionallyUpOrDown
        source.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .regular)
        source.contentTintColor = historySecondaryTextColor
        sourceBadge.isHidden = true
        sourceBadge.identifier = NSUserInterfaceItemIdentifier("rowSourceBadge")
        icon.identifier = NSUserInterfaceItemIdentifier("rowLeadingIcon")
        icon.clipsToBounds = true
        type.identifier = NSUserInterfaceItemIdentifier("rowTypeSymbol")
        pin.isHidden = true
        type.symbolConfiguration = .init(pointSize: 11, weight: .regular)
        type.isHidden = true
        check.identifier = NSUserInterfaceItemIdentifier("selectionCheckmark")
        check.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)
        check.symbolConfiguration = .init(pointSize: 11, weight: .regular)
        check.isHidden = true
        detailRow.setViews([detail, type], in: .leading)
        detailRow.alignment = .centerY
        detailRow.spacing = 6
        labelTop = label.topAnchor.constraint(equalTo: topAnchor, constant: 5)
        labelCenter = label.centerYAnchor.constraint(equalTo: centerYAnchor)
        checkCenter = check.centerYAnchor.constraint(equalTo: detail.centerYAnchor)
        checkLineCenter = check.centerYAnchor.constraint(equalTo: centerYAnchor)
        trashDetailCenter = trash.centerYAnchor.constraint(equalTo: detail.centerYAnchor)
        trashLineCenter = trash.centerYAnchor.constraint(equalTo: centerYAnchor)
        pin.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .regular)
        trashBeforePin = trash.trailingAnchor.constraint(equalTo: pin.leadingAnchor, constant: -12)
        checkBeforeTrash = check.trailingAnchor.constraint(equalTo: trash.leadingAnchor, constant: -6)
        checkBeforeRestore = check.trailingAnchor.constraint(equalTo: restore.leadingAnchor, constant: -6)
        titleTrailing = label.trailingAnchor.constraint(equalTo: number.leadingAnchor, constant: -32)
        for view in [icon, source, sourceBadge, type, label, detail, number, pin, trash, check, detailRow, restore] { view.translatesAutoresizingMaskIntoConstraints = false }
        for view in [icon, sourceBadge, label, number, pin, trash, check, detailRow, restore] { addSubview(view) }
        sourceBadge.addSubview(source)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16), icon.centerYAnchor.constraint(equalTo: centerYAnchor), icon.widthAnchor.constraint(equalToConstant: 24), icon.heightAnchor.constraint(equalToConstant: 24),
            source.widthAnchor.constraint(equalToConstant: 12), source.heightAnchor.constraint(equalToConstant: 12),
            sourceBadge.trailingAnchor.constraint(equalTo: icon.trailingAnchor), sourceBadge.bottomAnchor.constraint(equalTo: icon.bottomAnchor),
            source.leadingAnchor.constraint(equalTo: sourceBadge.leadingAnchor, constant: 1), source.trailingAnchor.constraint(equalTo: sourceBadge.trailingAnchor, constant: -1), source.topAnchor.constraint(equalTo: sourceBadge.topAnchor, constant: 1), source.bottomAnchor.constraint(equalTo: sourceBadge.bottomAnchor, constant: -1),
            type.widthAnchor.constraint(equalToConstant: 12), type.heightAnchor.constraint(equalToConstant: 12),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 12), labelTop, titleTrailing,
            number.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -28), number.firstBaselineAnchor.constraint(equalTo: label.firstBaselineAnchor), number.widthAnchor.constraint(equalToConstant: 32), number.heightAnchor.constraint(equalToConstant: 18),
            detailRow.leadingAnchor.constraint(equalTo: label.leadingAnchor), detailRow.trailingAnchor.constraint(lessThanOrEqualTo: check.leadingAnchor, constant: -6), detailRow.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 1), detailRow.heightAnchor.constraint(equalToConstant: 13),
            checkBeforeTrash, checkCenter, check.widthAnchor.constraint(equalToConstant: 12), check.heightAnchor.constraint(equalToConstant: 12),
            restore.trailingAnchor.constraint(equalTo: trash.leadingAnchor, constant: -8), restore.centerYAnchor.constraint(equalTo: centerYAnchor), restore.heightAnchor.constraint(equalToConstant: 24),
            trashBeforePin, trashDetailCenter, trash.widthAnchor.constraint(equalToConstant: 12), trash.heightAnchor.constraint(equalToConstant: 12),
            pin.centerXAnchor.constraint(equalTo: number.centerXAnchor), pin.centerYAnchor.constraint(equalTo: detail.centerYAnchor), pin.widthAnchor.constraint(equalToConstant: 12), pin.heightAnchor.constraint(equalToConstant: 12)
        ])
        updateColors()
    }
    required init?(coder: NSCoder) { fatalError() }
}

@MainActor private func compressible(_ view: NSView) {
    view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
}

@MainActor private final class HistoryContent: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 16
        layer?.masksToBounds = true
    }
    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let component: CGFloat = dark ? 36.0 / 255 : 241.0 / 255
        NSColor(srgbRed: component, green: component, blue: component, alpha: 1).setFill()
        bounds.fill()
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
    required init?(coder: NSCoder) { fatalError() }
}

@MainActor private final class HistorySourceBadge: NSView {
    override var allowsVibrancy: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlBackgroundColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 3, yRadius: 3).fill()
    }
}

@MainActor private func historyHighlightedText(_ text: String, query: String, code: Bool = false) -> NSAttributedString {
    let font = code ? NSFont.monospacedSystemFont(ofSize: 13, weight: .regular) : NSFont.systemFont(ofSize: 13)
    let emphasis = code ? NSFont.monospacedSystemFont(ofSize: 13, weight: .semibold) : NSFont.systemFont(ofSize: 13, weight: .semibold)
    let result = NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.labelColor])
    let value = text as NSString
    let searchableLength = (String(text.prefix(4000)) as NSString).length
    for word in query.split(whereSeparator: { $0.isWhitespace }) {
        var remaining = NSRange(location: 0, length: searchableLength)
        while remaining.length > 0 {
            let match = value.range(of: String(word), options: [.caseInsensitive, .diacriticInsensitive], range: remaining)
            guard match.location != NSNotFound, match.length > 0 else { break }
            result.addAttribute(.font, value: emphasis, range: match)
            remaining = NSRange(location: NSMaxRange(match), length: searchableLength - NSMaxRange(match))
        }
    }
    return result
}

private func historySearchTitle(_ text: String, query: String) -> String {
    String(text.prefix(4000)).components(separatedBy: .newlines).joined(separator: " ")
}

private final class URLTypesetter: NSATSTypesetter {
    private static let expression = try? NSRegularExpression(pattern: #"(?:https?|file)://[^\s]+"#, options: .caseInsensitive)
    private var wrappingText: NSAttributedString?
    func prepare(_ source: NSAttributedString) {
        wrappingText = nil
        let range = NSRange(location: 0, length: source.length)
        let matches = Self.expression?.matches(in: source.string, range: range) ?? []
        guard !matches.isEmpty else { return }
        var units = Array(source.string.utf16)
        for match in matches {
            for index in match.range.location..<NSMaxRange(match.range) where [47, 63, 38, 61, 35].contains(units[index]) { units[index] = 32 }
        }
        let shadow = NSMutableAttributedString(string: String(decoding: units, as: UTF16.self))
        source.enumerateAttributes(in: range) { attributes, range, _ in shadow.setAttributes(attributes, range: range) }
        wrappingText = shadow
    }
    override var attributedString: NSAttributedString? {
        get {
            guard let source = super.attributedString else { return nil }
            guard let wrappingText, wrappingText.length == source.length else { return source }
            return wrappingText
        }
        set { super.attributedString = newValue }
    }
}

@MainActor private final class PreviewTextView: NSTextView {
    override var allowsVibrancy: Bool { false }
    override var effectiveAppearance: NSAppearance { historyTextAppearance(super.effectiveAppearance) }
    override func draw(_ dirtyRect: NSRect) {
        effectiveAppearance.performAsCurrentDrawingAppearance { historyDrawText { super.draw(dirtyRect) } }
    }
}

@MainActor private final class PreviewTextClipView: NSClipView {
    override var isFlipped: Bool { true }
}

@MainActor private final class PreviewTextScroll: NSScrollView {
    override func tile() {
        super.tile()
        guard let text = documentView as? NSTextView else { return }
        let width = max(1, contentSize.width)
        if text.frame.width != width {
            text.setFrameSize(NSSize(width: width, height: max(contentSize.height, text.frame.height)))
        }
        text.textContainer?.containerSize = NSSize(width: max(1, width - text.textContainerInset.width * 2), height: CGFloat.greatestFiniteMagnitude)
    }
}
