import AppKit
import HomyakCore

@MainActor final class VideoChrome: NSObject, VideoSessionChrome {
    private let controls: VideoControlsWindow
    init(controls: VideoControlsWindow) { self.controls = controls }
    var microphoneFrame: CGRect? { controls.microphoneFrame }
    func showControls(_ selection: VideoSelectionResult, state: VideoControlsState, onMicrophone: @escaping () -> Void, onStop: @escaping () -> Void) {
        controls.view.onMicrophone = onMicrophone; controls.view.onAction = onStop
        controls.view.update(state, spaceHoldAvailable: SpaceHoldCenter.shared.isAvailable)
        controls.show(selection: selection.rect, screenFrame: selection.screenFrame)
    }
    func updateControls(_ state: VideoControlsState) { controls.view.update(state, spaceHoldAvailable: SpaceHoldCenter.shared.isAvailable) }
    func closeControls() { controls.view.onAction = nil; controls.view.onMicrophone = nil; controls.close() }
    private var frame: NSPanel?
    private var toast: NSPanel?
    private var dismissal: DispatchWorkItem?
    private var action: (() -> Void)?

    func showFrame(_ rect: CGRect) {
        closeFrame()
        let panel = NSPanel(contentRect: rect.insetBy(dx: -2, dy: -2), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        configure(panel)
        panel.ignoresMouseEvents = true
        panel.contentView = VideoFrameView(frame: CGRect(origin: .zero, size: panel.frame.size))
        panel.orderFrontRegardless()
        frame = panel
    }

    func closeFrame() { frame?.orderOut(nil); frame?.close(); frame = nil }

    func showToast(_ message: VideoSessionToast) {
        dismissal?.cancel()
        toast?.orderOut(nil); toast?.close()
        action = message.action
        let width: CGFloat = 390
        let height: CGFloat = message.reason == nil ? 88 : 112
        let screen = NSScreen.main ?? NSScreen.screens.first
        let bounds = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let panel = NSPanel(contentRect: CGRect(x: bounds.maxX - width - 18, y: bounds.maxY - height - 12, width: width, height: height), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        configure(panel)
        panel.hasShadow = true
        let view = NSVisualEffectView(frame: CGRect(x: 0, y: 0, width: width, height: height))
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        view.wantsLayer = true
        view.layer?.cornerRadius = 12
        view.layer?.masksToBounds = true
        let title = NSTextField(labelWithString: message.text)
        title.font = .systemFont(ofSize: 14, weight: .medium)
        title.frame = CGRect(x: 16, y: height - 36, width: width - 32, height: 22)
        view.addSubview(title)
        if let reason = message.reason {
            let label = NSTextField(labelWithString: reason)
            label.font = .systemFont(ofSize: 12)
            label.textColor = .secondaryLabelColor
            label.frame = CGRect(x: 16, y: height - 60, width: width - 32, height: 20)
            view.addSubview(label)
        }
        if let title = message.actionTitle {
            let button = NSButton(title: title, target: self, action: #selector(performAction))
            button.bezelStyle = .rounded
            button.sizeToFit()
            button.setFrameOrigin(CGPoint(x: 12, y: 10))
            view.addSubview(button)
        }
        panel.contentView = view
        panel.orderFrontRegardless()
        toast = panel
        let dismissal = DispatchWorkItem { [weak self, weak panel] in
            panel?.orderOut(nil)
            self?.toast = nil; self?.action = nil
        }
        self.dismissal = dismissal
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: dismissal)
    }

    func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    func openMicrophoneSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") { NSWorkspace.shared.open(url) }
    }
    @objc private func performAction() { action?() }

    private func configure(_ panel: NSPanel) {
        panel.isReleasedWhenClosed = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    }
}

@MainActor private final class VideoFrameView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlAccentColor.setStroke()
        let border = NSBezierPath(rect: bounds.insetBy(dx: 1, dy: 1))
        border.lineWidth = 2
        border.stroke()
    }
}
