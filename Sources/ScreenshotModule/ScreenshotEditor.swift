import AppKit
import os
import HomyakCore

private let shotEditorLog = Logger(subsystem: "local.pult", category: "screenshot")

private extension ShotHandle {
    var cursorPosition: NSCursor.FrameResizePosition {
        switch self {
        case .bottomLeft: return .bottomLeft
        case .bottom: return .bottom
        case .bottomRight: return .bottomRight
        case .right: return .right
        case .topRight: return .topRight
        case .top: return .top
        case .topLeft: return .topLeft
        case .left: return .left
        }
    }
}

@MainActor final class ShotWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let view = contentView as? ShotEditorView, view.handleKey(event) { return true }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor private final class ShotOverlayView: NSView {
    weak var editor: ShotEditorView?
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) { editor?.draw(dirtyRect) }
}

@MainActor public final class ShotEditorView: NSView, NSTextFieldDelegate {
    public let source: CGImage
    public let scale: CGFloat
    public var dimLevel: Double {
        didSet { needsDisplay = true }
    }
    public private(set) var history: ShotHistory
    public var onFinish: ((ShotFinishReason) -> Void)?
    public var onSelected: (() -> Void)?
    public var otherScreenEditing = false { didSet { updateCursor() } }
    public var selectingPreview = false { didSet { updateCursor() } }
    public var savedMessage: String? { didSet { positionToolbar(); needsDisplay = true; updateCursor() } }
    public var errorMessage: String? { didSet { needsDisplay = true } }
    public var tool: ShotTool = .crop { didSet { updateButtons(); updateCursor() } }
    private var color: NSColor = .systemRed
    private var strokeWidth: CGFloat = 3
    private var dragStart: CGPoint?
    private var initialSelection: CGRect = .zero
    private var activeHandle: ShotHandle?
    private var cursorTrackingArea: NSTrackingArea?
    private var draft: ShotAnnotation?
    private var previewSelection: CGRect?
    private var renderedBase: CGImage?
    private let overlay = ShotOverlayView()
    private let sanitizedLayer = CALayer()
    private let renderQueue = DispatchQueue(label: "local.pult.screenshot.preview", qos: .userInitiated)
    public private(set) var exportRevision = UUID()
    private var renderID = UUID()
    private var renderWork: DispatchWorkItem?
    private var textField: NSTextField?
    private var textOrigin: CGPoint = .zero
    private let toolbar: NSVisualEffectView = ShotToolbarPanel()
    public var exporting = false {
        didSet {
            toolbar.subviews.compactMap { $0 as? NSControl }.forEach { $0.isEnabled = !exporting }
            if !exporting { updateButtons() }
            updateCursor()
        }
    }
    private var toolButtons: [NSButton] = []
    private var colorButtons: [NSButton] = []
    private var undoButton: NSButton!
    private var redoButton: NSButton!
    private var widthControl: ShotWidthControl!
    private let colors: [NSColor] = [.systemRed, .systemYellow, .systemGreen, .systemBlue, .black, .white]
    private let colorNames = ["Красный", "Жёлтый", "Зелёный", "Синий", "Чёрный", "Белый"]
    private var isEditing: Bool { history.state.selection.width > 0 && !selectingPreview }
    public var state: ShotState {
        var state = history.state
        if let previewSelection { state.selection = previewSelection }
        if let draft { state.annotations.append(draft) }
        return state
    }
    public init(image: CGImage, size: CGSize, scale: CGFloat, state: ShotState = ShotState(), dimLevel: Double = 0.7) {
        source = image; self.scale = scale; self.dimLevel = dimLevel; history = ShotHistory(state)
        super.init(frame: CGRect(origin: .zero, size: size))
        wantsLayer = true
        layer?.contents = source
        layer?.contentsGravity = .resize
        layer?.addSublayer(sanitizedLayer)
        overlay.editor = self
        overlay.frame = bounds
        overlay.autoresizingMask = [.width, .height]
        addSubview(overlay)
        buildToolbar()
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }
    public override var acceptsFirstResponder: Bool { true }
    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let cursorTrackingArea { removeTrackingArea(cursorTrackingArea) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInActiveApp, .mouseMoved, .cursorUpdate], owner: self, userInfo: nil)
        cursorTrackingArea = area
        addTrackingArea(area)
    }
    public override func cursorUpdate(with event: NSEvent) {
        if !updateCursor(at: convert(event.locationInWindow, from: nil)) { super.cursorUpdate(with: event) }
    }
    public override func mouseMoved(with event: NSEvent) {
        if !updateCursor(at: convert(event.locationInWindow, from: nil)) { super.mouseMoved(with: event) }
    }
    private func updateCursor() {
        guard let window, window.isVisible else { return }
        _ = updateCursor(at: convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }
    @discardableResult private func updateCursor(at point: CGPoint) -> Bool {
        guard window != nil else { return false }
        if dragStart == nil {
            guard bounds.contains(point) else { return false }
            if let textField, textField.frame.contains(point) { return false }
            guard hitTest(convert(point, to: superview)) === self else { NSCursor.arrow.set(); return true }
        }
        guard !exporting, savedMessage == nil, !otherScreenEditing else { NSCursor.arrow.set(); return true }
        guard isEditing else { NSCursor.crosshair.set(); return true }
        if let activeHandle {
            NSCursor.frameResize(position: activeHandle.cursorPosition, directions: .all).set()
        } else if dragStart != nil {
            (tool == .crop ? NSCursor.closedHand : NSCursor.arrow).set()
        } else {
            switch ShotGeometry.selectionZone(at: point, in: state.selection) {
            case .handle(let handle): NSCursor.frameResize(position: handle.cursorPosition, directions: .all).set()
            case .inside: (tool == .crop ? NSCursor.openHand : NSCursor.arrow).set()
            case .outside: NSCursor.arrow.set()
            }
        }
        return true
    }
    public override var wantsUpdateLayer: Bool { true }
    public override func updateLayer() {
        layer?.contents = source
        sanitizedLayer.frame = state.selection
        sanitizedLayer.contents = renderedBase
        overlay.needsDisplay = true
    }
    public override func draw(_ dirtyRect: NSRect) {
        let r = state.selection
        NSGraphicsContext.saveGraphicsState()
        let dim = NSBezierPath(rect: bounds)
        if !r.isEmpty { dim.appendRect(r); dim.windingRule = .evenOdd }
        if savedMessage == nil { NSColor.black.withAlphaComponent(HomyakSettings.boundedScreenshotDimLevel(dimLevel)).setFill(); dim.fill() }
        if !r.isEmpty {
            NSBezierPath(rect: r).addClip()
            if renderedBase == nil {
                NSColor.black.setFill()
                for annotation in state.annotations where annotation.tool == .blur { NSBezierPath(rect: annotation.rect).fill() }
            }
            ShotRenderer.drawAnnotations(state.annotations)
        }
        NSGraphicsContext.restoreGraphicsState()
        if !r.isEmpty {
            NSColor.white.setStroke()
            let outline = NSBezierPath(rect: r); outline.lineWidth = 1; outline.stroke()
            let label = "\(Int((r.width * scale).rounded())) × \(Int((r.height * scale).rounded())) px"
            drawLabel(label, at: CGPoint(x: min(bounds.maxX - 175, max(8, r.minX)), y: min(bounds.maxY - 30, r.maxY + 8)))
            if isEditing {
                for handle in ShotHandle.allCases {
                    let p = handle.point(in: r)
                    let box = NSBezierPath(roundedRect: CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8), xRadius: 2, yRadius: 2)
                    NSColor.white.setFill(); box.fill(); NSColor.systemBlue.setStroke(); box.lineWidth = 1.5; box.stroke()
                }
            }
        }
        if let savedMessage { drawLabel(savedMessage, at: CGPoint(x: bounds.midX - 280, y: bounds.midY), width: 560, height: 56) }
        if let errorMessage {
            drawLabel(errorMessage, at: CGPoint(x: toolbar.frame.minX, y: min(bounds.maxY - 66, toolbar.frame.maxY + 8)), width: 560, height: 56)
        }
    }
    private func drawLabel(_ value: String, at p: CGPoint, width: CGFloat = 175, height: CGFloat = 28) {
        let box = CGRect(x: p.x, y: p.y, width: width, height: height)
        NSColor.windowBackgroundColor.withAlphaComponent(0.97).setFill()
        NSBezierPath(roundedRect: box, xRadius: 7, yRadius: 7).fill()
        let style = NSMutableParagraphStyle(); style.lineBreakMode = height > 28 ? .byWordWrapping : .byTruncatingTail
        (value as NSString).draw(in: box.insetBy(dx: 9, dy: 5), withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.labelColor, .paragraphStyle: style])
    }
    private func button(_ title: String, symbol: String? = nil, action: Selector, frame: CGRect) -> NSButton {
        let b = ShotToolbarButton(title: title, target: self, action: action)
        b.isBordered = false; b.focusRingType = .exterior
        b.font = .systemFont(ofSize: 13)
        b.frame = frame
        b.toolTip = title
        b.setAccessibilityLabel(title)
        if let symbol {
            b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)?.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 16, weight: .medium))
            b.imagePosition = .imageOnly; b.imageScaling = .scaleNone
        }
        toolbar.addSubview(b)
        return b
    }
    private func buildToolbar() {
        toolbar.material = .popover; toolbar.blendingMode = .withinWindow; toolbar.state = .active
        toolbar.wantsLayer = true; toolbar.layer?.cornerRadius = 12
        toolbar.layer?.borderWidth = 1; toolbar.layer?.borderColor = NSColor.separatorColor.cgColor
        addSubview(toolbar)
        for frame in [CGRect(x: 48, y: 63, width: 1, height: 18), CGRect(x: 343, y: 63, width: 1, height: 18), CGRect(x: 208, y: 15, width: 1, height: 18), CGRect(x: 429, y: 63, width: 1, height: 18)] {
            toolbar.addSubview(ShotToolbarSeparator(frame: frame))
        }
        for (index, t) in ShotToolbarStyle.tools.enumerated() {
            let x = index == 0 ? 8 : 57 + CGFloat(index - 1) * 41
            let b = button(t.title, symbol: t.symbol, action: #selector(chooseTool(_:)), frame: CGRect(x: x, y: 56, width: 32, height: 32))
            if t == .marker {
                b.image = NSImage(systemSymbolName: "highlighter", accessibilityDescription: t.title)?.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 16, weight: .regular))
            }
            if t == .blur {
                b.image = ScreenshotIcons.blur()
                b.toolTip = "Размытие — скрыть текст"
                b.setAccessibilityLabel("Размытие — скрыть текст")
            }
            b.tag = t.rawValue; b.setButtonType(.toggle); toolButtons.append(b)
        }
        undoButton = button("Отменить", symbol: "arrow.uturn.backward", action: #selector(undoAction), frame: CGRect(x: 352, y: 56, width: 32, height: 32))
        redoButton = button("Повторить", symbol: "arrow.uturn.forward", action: #selector(redoAction), frame: CGRect(x: 389, y: 56, width: 32, height: 32))
        for index in colors.indices {
            let b = button(colorNames[index], action: #selector(chooseColor(_:)), frame: CGRect(x: 8 + CGFloat(index) * 32, y: 8, width: 32, height: 32))
            (b as? ShotToolbarButton)?.swatch = colors[index]
            b.tag = index; b.setButtonType(.toggle); colorButtons.append(b)
        }
        let widths = ShotWidthControl(labels: ["Тонко", "Средне", "Толсто"], trackingMode: .selectOne, target: self, action: #selector(chooseWidth(_:)))
        widths.frame = CGRect(x: 217, y: 8, width: 204, height: 32); widths.selectedSegment = 1
        widths.font = .systemFont(ofSize: 13)
        for index in 0..<3 { widths.setWidth(68, forSegment: index) }
        widthControl = widths
        widths.focusRingType = .exterior
        widths.toolTip = "Толщина штриха"; widths.setAccessibilityLabel("Толщина штриха"); toolbar.addSubview(widths)
        let save = button("Сохранить ⌃S", action: #selector(saveAction), frame: CGRect(x: 478, y: 59, width: 148, height: 26))
        save.cell = ShotSecondaryButtonCell(textCell: save.title)
        save.target = self; save.action = #selector(saveAction); save.font = .systemFont(ofSize: 13)
        save.setButtonType(.momentaryPushIn)
        save.bezelStyle = .regularSquare; save.isBordered = true
        let copy = button("Скопировать ⌃C", action: #selector(doneAction), frame: CGRect(x: 478, y: 11, width: 148, height: 26))
        (copy as? ShotToolbarButton)?.primary = true
        copy.toolTip = "Скопировать и закрыть"
        copy.setAccessibilityLabel("Скопировать и закрыть, Control C")
        _ = button("Настройки", symbol: "gearshape", action: #selector(settingsAction), frame: CGRect(x: 438, y: 56, width: 32, height: 32))
    }
    private func updateButtons() {
        guard !exporting else {
            toolbar.subviews.compactMap { $0 as? NSControl }.forEach { $0.isEnabled = false }
            return
        }
        for b in toolButtons { b.state = b.tag == tool.rawValue ? .on : .off; b.needsDisplay = true }
        for b in colorButtons { b.isEnabled = tool.usesColor; b.state = tool.usesColor && colors[b.tag] == color ? .on : .off; b.needsDisplay = true }
        widthControl.isEnabled = tool.usesWidth
        widthControl.selectedSegment = tool.usesWidth ? ([CGFloat(1.5), 3, 6].firstIndex(of: strokeWidth) ?? 1) : -1
        widthControl.toolTip = tool == .text ? "Размер текста" : tool == .number ? "Размер метки" : "Толщина штриха"
        widthControl.setAccessibilityLabel(widthControl.toolTip)
        widthControl.needsDisplay = true
        undoButton?.isEnabled = history.canUndo; redoButton?.isEnabled = history.canRedo
    }
    private func positionToolbar() {
        let r = state.selection, size = ShotToolbarStyle.size
        let x = min(bounds.maxX - size.width - 8, max(8, r.midX - size.width / 2))
        var y = r.minY - size.height - 14
        if y < 8 { y = r.maxY + 40 }
        if y + size.height > bounds.maxY - 8 { y = max(8, r.minY + 14) }
        y = min(bounds.maxY - size.height - 8, y)
        toolbar.frame = CGRect(origin: CGPoint(x: max(0, x), y: max(0, y)), size: size)
        toolbar.isHidden = !isEditing || savedMessage != nil
    }
    private func refresh() {
        exportRevision = UUID()
        renderWork?.cancel()
        let id = UUID(); renderID = id
        let source = source, state = state, size = bounds.size, scale = scale
        renderedBase = nil
        if !state.selection.isEmpty, state.annotations.contains(where: { $0.tool == .blur }) {
            let work = DispatchWorkItem { [weak self] in
                let image = try? autoreleasepool { try ShotRenderer.sanitized(source, state: state, size: size, scale: scale) }
                DispatchQueue.main.async {
                    guard let self, self.renderID == id else { return }
                    self.renderedBase = image
                    self.needsDisplay = true
                }
            }
            renderWork = work
            renderQueue.async(execute: work)
        }
        updateButtons(); positionToolbar(); needsDisplay = true
        updateCursor()
    }
    @objc private func chooseTool(_ sender: NSButton) { commitText(); tool = ShotTool(rawValue: sender.tag) ?? .crop; window?.makeFirstResponder(self) }
    @objc private func chooseColor(_ sender: NSButton) { guard tool.usesColor && sender.isEnabled else { return }; commitText(); color = colors[sender.tag]; updateButtons() }
    @objc private func chooseWidth(_ sender: NSSegmentedControl) {
        guard tool.usesWidth && sender.isEnabled && (0..<3).contains(sender.selectedSegment) else { return }
        let width = [CGFloat(1.5), 3, 6][sender.selectedSegment]
        commitText(); strokeWidth = width; updateButtons()
    }
    @objc private func undoAction() { commitText(); history.undo(); refresh() }
    @objc private func redoAction() { commitText(); history.redo(); refresh() }
    @objc private func saveAction() { finish(save: true) }
    @objc private func doneAction() { finish(save: false) }
    @objc private func settingsAction() { finish(reason: .settings) }
    public func finish(save: Bool) { finish(reason: save ? .save : .done) }
    private func finish(reason: ShotFinishReason) { commitText(); onFinish?(reason) }
    func handleKey(_ event: NSEvent) -> Bool {
        guard !exporting else { return true }
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if event.keyCode == 8, flags == .control || flags == .command {
            if isEditing || otherScreenEditing { finish(save: false) }
            return true
        }
        if event.keyCode == 1, flags == .control { finish(save: true); return true }
        if event.keyCode == 6, flags == .command { undoAction(); return true }
        if event.keyCode == 6, flags == [.command, .shift] { redoAction(); return true }
        if event.keyCode == 53 { finish(reason: .escape); return true }
        if event.keyCode == 36 || event.keyCode == 76 {
            if textField != nil { commitText() } else { finish(reason: .returnKey) }
            return true
        }
        return false
    }
    public override func keyDown(with event: NSEvent) { if !handleKey(event) { super.keyDown(with: event) } }
    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    public override func mouseDown(with event: NSEvent) {
        guard !exporting else { return }
        shotEditorLog.notice("mouse down")
        guard savedMessage == nil else { return }
        if otherScreenEditing { finish(reason: .outside); return }
        window?.makeKeyAndOrderFront(nil)
        let p = convert(event.locationInWindow, from: nil)
        defer { updateCursor(at: p) }
        commitText()
        window?.makeFirstResponder(self)
        dragStart = p; initialSelection = history.state.selection
        if !isEditing { previewSelection = .zero; return }
        activeHandle = nil
        if case .handle(let handle) = ShotGeometry.selectionZone(at: p, in: initialSelection) { activeHandle = handle }
        if activeHandle != nil { return }
        guard initialSelection.contains(p) else { finish(reason: .outside); return }
        if tool == .crop { return }
        if tool == .text { beginText(at: p); dragStart = nil; return }
        if tool == .number {
            var next = history.state
            next.annotations.append(ShotAnnotation(tool: .number, points: [p], color: color, width: strokeWidth, number: history.nextNumber))
            history.commit(next); dragStart = nil; refresh(); return
        }
        draft = ShotAnnotation(tool: tool, points: [p], color: color, width: strokeWidth)
    }
    public override func mouseDragged(with event: NSEvent) {
        guard !exporting else { return }
        guard let start = dragStart else { return }
        let raw = convert(event.locationInWindow, from: nil)
        let p = CGPoint(x: min(bounds.maxX, max(0, raw.x)), y: min(bounds.maxY, max(0, raw.y)))
        if !isEditing {
            previewSelection = ShotGeometry.selection(from: start, to: p, bounds: bounds, scale: scale)
        } else if let handle = activeHandle {
            previewSelection = ShotGeometry.resize(initialSelection, handle: handle, to: p, bounds: bounds, scale: scale)
        } else if tool == .crop {
            previewSelection = ShotGeometry.move(initialSelection, delta: CGPoint(x: p.x - start.x, y: p.y - start.y), bounds: bounds, scale: scale)
        } else if draft != nil {
            if tool == .pencil || tool == .marker { draft?.points.append(p) }
            else { draft?.points = [start, p] }
        }
        refresh()
    }
    public override func mouseUp(with event: NSEvent) {
        guard !exporting else { return }
        shotEditorLog.notice("mouse up\(self.dragStart == nil ? " without drag" : "", privacy: .public)")
        guard dragStart != nil else { return }
        var notifySelection = false
        defer {
            dragStart = nil; activeHandle = nil; draft = nil; previewSelection = nil; refresh()
            if notifySelection { onSelected?() }
        }
        if !isEditing {
            guard let r = previewSelection, r.width >= 3, r.height >= 3 else { return }
            history = ShotHistory(ShotState(selection: r)); selectingPreview = false; notifySelection = true
        } else if let r = previewSelection {
            var next = history.state; next.selection = r; history.commit(next)
        } else if let a = draft {
            if [.rectangle, .blur, .arrow].contains(a.tool), a.points.count < 2 || (a.rect.width < 1 && a.rect.height < 1) { return }
            var next = history.state; next.annotations.append(a); history.commit(next)
        }
    }
    public func beginText(at p: CGPoint, value: String = "") {
        commitText(); textOrigin = p
        let f = NSTextField(string: value)
        f.font = NSFont.systemFont(ofSize: 17 + strokeWidth * 2, weight: .medium)
        f.placeholderString = "Введите текст"
        f.frame = CGRect(x: p.x, y: p.y, width: max(40, min(360, bounds.maxX - p.x)), height: 34 + strokeWidth * 2)
        f.delegate = self; f.isEditable = true; f.isSelectable = true
        textField = f; addSubview(f); window?.makeFirstResponder(f)
    }
    public func commitText() {
        guard let f = textField else { return }
        let value = f.stringValue
        textField = nil; f.delegate = nil; f.removeFromSuperview()
        if !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            var next = history.state
            next.annotations.append(ShotAnnotation(tool: .text, points: [textOrigin], color: color, width: strokeWidth, text: value))
            history.commit(next)
        }
        window?.makeFirstResponder(self); refresh()
    }
    public func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) { commitText(); return true }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) { finish(reason: .escape); return true }
        return false
    }
    public func controlTextDidEndEditing(_ obj: Notification) { commitText() }
    public func replaceState(_ state: ShotState) { commitText(); history = ShotHistory(state); refresh() }
}
