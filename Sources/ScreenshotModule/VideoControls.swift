import AppKit

public enum VideoControlsState: Equatable {
    case ready(microphone: Bool, canRecord: Bool)
    case starting
    case recording(elapsed: TimeInterval, microphone: Bool, audioFailure: String?)
    case saving
}

public enum VideoControlsPlacement {
    public static let size = CGSize(width: 328, height: 80)

    public static func frame(selection: CGRect, visibleFrame: CGRect) -> CGRect {
        let safe = visibleFrame.insetBy(dx: 8, dy: 0)
        let x = min(max(selection.midX - size.width / 2, safe.minX), safe.maxX - size.width)
        let below = selection.minY - size.height
        let y = below >= safe.minY ? below : min(max(selection.minY, safe.minY), safe.maxY - size.height)
        return CGRect(origin: CGPoint(x: x, y: y), size: size)
    }
}

@MainActor private final class VideoCapsuleButton: NSButton {
    var microphoneControl = false
    var recordingAction = false
    private var hovering = false
    var circle: CGRect { CGRect(x: title.isEmpty ? bounds.midX - 16 : 0, y: bounds.midY - 16, width: 32, height: 32) }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: 16, yRadius: 16).fill()
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }
    override func draw(_ dirtyRect: NSRect) {
        let selected = isEnabled && state == .on
        let neutral = NSColor.labelColor.withAlphaComponent(isEnabled ? 0.07 : 0.035)
        var fill: NSColor = microphoneControl ? (selected ? (title.isEmpty ? .darkGray : ShotToolbarStyle.actionBackground) : neutral) : (isEnabled && recordingAction ? ShotToolbarStyle.actionBackground : neutral)
        if isEnabled && (hovering || isHighlighted) {
            fill = fill.blended(withFraction: isHighlighted ? 0.16 : 0.08, of: .labelColor) ?? fill
        }
        fill.setFill()
        let shape = microphoneControl ? circle : bounds
        NSBezierPath(roundedRect: shape, xRadius: 16, yRadius: 16).fill()
        if isEnabled && (microphoneControl ? !selected : !recordingAction) {
            NSColor.labelColor.withAlphaComponent(0.45).setStroke()
            let outline = NSBezierPath(roundedRect: shape.insetBy(dx: 0.5, dy: 0.5), xRadius: 15.5, yRadius: 15.5)
            outline.lineWidth = 1
            outline.stroke()
        }
        if microphoneControl && !title.isEmpty && isEnabled && (hovering || isHighlighted) {
            NSColor.labelColor.withAlphaComponent(0.04).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 16, yRadius: 16).fill()
        }
        let foreground: NSColor = !isEnabled ? .disabledControlTextColor : microphoneControl ? (selected ? .white : .labelColor) : recordingAction ? .white : .labelColor
        let attributes: [NSAttributedString.Key: Any] = [.font: (font ?? NSFont.systemFont(ofSize: 13, weight: .medium)), .foregroundColor: microphoneControl && !title.isEmpty && isEnabled ? NSColor.labelColor : foreground]
        let textSize = (title as NSString).size(withAttributes: attributes)
        let iconSize: CGFloat = microphoneControl ? 18 : recordingAction ? 10 : 12
        let contentWidth = iconSize + (title.isEmpty ? 0 : 6 + textSize.width)
        let icon = microphoneControl ? CGRect(x: circle.midX - iconSize / 2, y: bounds.midY - iconSize / 2, width: iconSize, height: iconSize) : CGRect(x: bounds.midX - contentWidth / 2, y: bounds.midY - iconSize / 2, width: iconSize, height: iconSize)
        if let image, let context = NSGraphicsContext.current?.cgContext {
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            image.draw(in: icon)
            foreground.setFill(); icon.fill(using: .sourceIn)
            context.endTransparencyLayer()
        }
        if !title.isEmpty {
            (title as NSString).draw(at: CGPoint(x: microphoneControl ? circle.maxX + 8 : icon.maxX + 6, y: bounds.midY - textSize.height / 2), withAttributes: attributes)
        }
    }
}

@MainActor public final class VideoControlsView: NSView {
    private let microphone = VideoCapsuleButton(title: "", target: nil, action: nil)
    private let actionButton = VideoCapsuleButton(title: VideoText.record, target: nil, action: nil)
    private let timer = NSTextField(labelWithString: "")
    private var ready = true
    private var showsDot = false
    public var onMicrophone: (() -> Void)?
    public var onAction: (() -> Void)?
    public var microphoneFrame: CGRect { microphone.circle.offsetBy(dx: microphone.frame.minX, dy: microphone.frame.minY) }
    public var capsuleFrame: CGRect { bounds.insetBy(dx: 16, dy: 16) }

    public init() {
        super.init(frame: CGRect(origin: .zero, size: VideoControlsPlacement.size))
        for button in [microphone, actionButton] {
            button.target = self; button.isBordered = false
            button.setButtonType(.momentaryPushIn)
            button.font = .systemFont(ofSize: 13, weight: .semibold)
            button.focusRingType = .exterior
            addSubview(button)
        }
        microphone.font = .systemFont(ofSize: 13, weight: .regular)
        microphone.microphoneControl = true
        microphone.action = #selector(toggleMicrophone)
        microphone.setAccessibilityLabel(VideoText.microphone)
        actionButton.action = #selector(performAction)
        timer.font = .monospacedDigitSystemFont(ofSize: 15, weight: .medium)
        timer.textColor = .labelColor
        addSubview(timer)
        update(.ready(microphone: false, canRecord: true))
    }

    required init?(coder: NSCoder) { fatalError() }
    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    public override func mouseDown(with event: NSEvent) {}
    public override func mouseDragged(with event: NSEvent) {}
    public override func mouseUp(with event: NSEvent) {}
    public override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: capsuleFrame, xRadius: 24, yRadius: 24)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        shadow.shadowColor = NSColor.black.withAlphaComponent(dark ? 0.22 : 0.14)
        shadow.shadowBlurRadius = dark ? 12 : 10
        shadow.shadowOffset = CGSize(width: 0, height: dark ? -4 : -3)
        shadow.set()
        NSColor.windowBackgroundColor.withAlphaComponent(1).setFill()
        path.fill()
        NSGraphicsContext.restoreGraphicsState()
        let base = NSColor.windowBackgroundColor.withAlphaComponent(1)
        let top = base.blended(withFraction: 0.025, of: .white) ?? base
        NSGradient(starting: base, ending: top)?.draw(in: path, angle: 90)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: CGRect(x: capsuleFrame.minX, y: capsuleFrame.midY, width: capsuleFrame.width, height: capsuleFrame.height / 2)).addClip()
        NSColor.white.withAlphaComponent(dark ? 0.16 : 0.75).setStroke()
        let highlight = NSBezierPath(roundedRect: capsuleFrame.insetBy(dx: 0.5, dy: 0.5), xRadius: 23.5, yRadius: 23.5)
        highlight.lineWidth = 0.5
        highlight.stroke()
        NSGraphicsContext.restoreGraphicsState()
        NSColor.separatorColor.setStroke()
        path.lineWidth = 0.5; path.stroke()
        if !ready {
            NSColor.separatorColor.setFill()
            CGRect(x: 136, y: 30, width: 0.5, height: 20).fill()
        }
        if showsDot {
            NSColor.systemRed.setFill()
            NSBezierPath(ovalIn: CGRect(x: 32, y: 36, width: 8, height: 8)).fill()
        }
    }

    public func update(_ state: VideoControlsState, spaceHoldAvailable: Bool = false) {
        let live: Bool
        let failure: String?
        let enabled: Bool
        let canAct: Bool
        switch state {
        case let .ready(microphone, canRecord):
            ready = true; live = microphone; failure = nil; enabled = true; canAct = canRecord
            timer.stringValue = ""
        case .starting:
            ready = false; live = false; failure = nil; enabled = false; canAct = true
            timer.stringValue = "Запускаю…"
        case let .recording(elapsed, microphone, audioFailure):
            ready = false; live = microphone; failure = audioFailure; enabled = audioFailure == nil; canAct = true
            timer.stringValue = VideoText.elapsed(elapsed)
        case .saving:
            ready = false; live = false; failure = nil; enabled = false; canAct = false
            timer.stringValue = VideoText.saving
        }
        timer.isHidden = ready
        showsDot = false
        if case .recording = state { showsDot = true }
        timer.font = showsDot ? .monospacedDigitSystemFont(ofSize: 15, weight: .medium) : .systemFont(ofSize: 13, weight: .medium)
        timer.frame = CGRect(x: showsDot ? 48 : 30, y: 30, width: showsDot ? 84 : 104, height: 20)
        microphone.frame = ready ? CGRect(x: 32, y: 24, width: 160, height: 32) : CGRect(x: 168, y: 24, width: 32, height: 32)
        microphone.title = ready ? VideoText.microphone : ""
        microphone.image = NSImage(systemSymbolName: live && failure == nil ? "mic.fill" : "mic.slash", accessibilityDescription: VideoText.microphone)?.withSymbolConfiguration(.init(pointSize: 18, weight: live && failure == nil ? .semibold : .medium))
        microphone.state = live && failure == nil ? .on : .off
        microphone.isEnabled = enabled
        microphone.toolTip = failure.map { "Звук отключён: " + $0 } ?? (spaceHoldAvailable ? VideoText.holdSpace : nil)
        microphone.needsDisplay = true
        actionButton.frame = ready ? CGRect(x: 200, y: 24, width: 104, height: 32) : CGRect(x: 240, y: 24, width: 64, height: 32)
        actionButton.title = ready ? VideoText.record : "Стоп"
        actionButton.font = .systemFont(ofSize: 13, weight: ready ? .semibold : .medium)
        actionButton.recordingAction = ready
        actionButton.image = NSImage(systemSymbolName: ready ? "circle.fill" : "stop.fill", accessibilityDescription: actionButton.title)?.withSymbolConfiguration(.init(pointSize: ready ? 10 : 12, weight: .semibold))
        actionButton.isEnabled = canAct
        actionButton.setAccessibilityLabel(actionButton.title)
        actionButton.needsDisplay = true
        needsDisplay = true
    }

    @objc private func toggleMicrophone() { onMicrophone?() }
    @objc private func performAction() { onAction?() }
}

@MainActor package final class VideoControlsWindow {
    package let view = VideoControlsView()
    package let panel: NSPanel
    package init() {
        panel = NSPanel(contentRect: view.bounds, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.backgroundColor = .clear; panel.isOpaque = false; panel.hasShadow = false
        panel.hidesOnDeactivate = false; panel.ignoresMouseEvents = false
        panel.level = NSWindow.Level(rawValue: max(NSWindow.Level.screenSaver.rawValue, Int(CGShieldingWindowLevel())) + 2)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.contentView = view
    }
    package var microphoneFrame: CGRect { panel.convertToScreen(view.microphoneFrame) }
    package func show(selection: CGRect, screenFrame: CGRect) {
        let screen = NSScreen.screens.first { $0.frame == screenFrame }
        panel.setFrame(VideoControlsPlacement.frame(selection: selection, visibleFrame: screen?.visibleFrame ?? screenFrame), display: true)
        panel.orderFrontRegardless()
    }
    package func close() { panel.orderOut(nil); panel.close() }
}
