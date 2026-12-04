import AppKit

public enum VideoControlsState: Equatable {
    case ready(microphone: Bool, canRecord: Bool)
    case starting
    case recording(elapsed: TimeInterval, microphone: Bool, audioFailure: String?)
    case saving
}

public enum VideoControlsPlacement {
    public static let size = CGSize(width: 296, height: 48)

    public static func frame(selection: CGRect, visibleFrame: CGRect) -> CGRect {
        let safe = visibleFrame.insetBy(dx: 8, dy: 8)
        let x = min(max(selection.midX - size.width / 2, safe.minX), safe.maxX - size.width)
        let below = selection.minY - size.height - 14
        let y = below >= safe.minY ? below : min(max(selection.minY + 14, safe.minY), safe.maxY - size.height)
        return CGRect(origin: CGPoint(x: x, y: y), size: size)
    }
}

@MainActor public final class VideoControlsView: NSView {
    private let toolbar = ShotToolbarPanel()
    private let microphone = ShotToolbarButton(title: "", target: nil, action: nil)
    private let actionButton = ShotToolbarButton(title: VideoText.record, target: nil, action: nil)
    private let timer = NSTextField(labelWithString: "")
    private let dot = NSTextField(labelWithString: "●")
    private let separator = ShotToolbarSeparator()
    private var ready = true
    public var onMicrophone: (() -> Void)?
    public var onAction: (() -> Void)?
    public var microphoneFrame: CGRect { microphone.frame }

    public init() {
        super.init(frame: CGRect(origin: .zero, size: VideoControlsPlacement.size))
        toolbar.frame = bounds
        toolbar.material = .popover; toolbar.blendingMode = .withinWindow; toolbar.state = .active
        toolbar.wantsLayer = true; toolbar.layer?.cornerRadius = 12
        toolbar.layer?.borderWidth = 1; toolbar.layer?.borderColor = NSColor.separatorColor.cgColor
        addSubview(toolbar)
        for button in [microphone, actionButton] {
            button.target = self; button.isBordered = false
            button.font = .systemFont(ofSize: 13); button.focusRingType = .exterior
            toolbar.addSubview(button)
        }
        microphone.setButtonType(.momentaryPushIn)
        microphone.action = #selector(toggleMicrophone)
        microphone.setAccessibilityLabel(VideoText.microphone)
        actionButton.primary = true; actionButton.action = #selector(performAction)
        timer.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        timer.frame = CGRect(x: 28, y: 15, width: 108, height: 18)
        dot.font = .systemFont(ofSize: 11); dot.textColor = .systemRed
        dot.frame = CGRect(x: 12, y: 16, width: 14, height: 16)
        toolbar.addSubview(timer); toolbar.addSubview(dot); toolbar.addSubview(separator)
        update(.ready(microphone: false, canRecord: true))
    }

    required init?(coder: NSCoder) { fatalError() }
    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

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
        timer.isHidden = ready; dot.isHidden = ready || state == .saving
        microphone.frame = ready ? CGRect(x: 8, y: 8, width: 152, height: 32) : CGRect(x: 145, y: 8, width: 40, height: 32)
        microphone.title = ready ? VideoText.microphone : ""
        microphone.imagePosition = ready ? .imageLeading : .imageOnly
        microphone.image = NSImage(systemSymbolName: live ? "mic.fill" : "mic.slash", accessibilityDescription: VideoText.microphone)
        microphone.state = live ? .on : .off
        microphone.isEnabled = enabled
        microphone.toolTip = failure.map { "Звук отключён: " + $0 } ?? (spaceHoldAvailable ? VideoText.holdSpace : nil)
        microphone.needsDisplay = true
        actionButton.frame = CGRect(x: 193, y: 8, width: 95, height: 32)
        actionButton.title = ready ? VideoText.record : "Стоп"
        actionButton.image = ready ? nil : NSImage(systemSymbolName: "stop.fill", accessibilityDescription: "Стоп")
        actionButton.imagePosition = .imageLeading
        actionButton.isEnabled = canAct
        actionButton.setAccessibilityLabel(actionButton.title)
        separator.frame = CGRect(x: 185, y: 15, width: 1, height: 18)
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
