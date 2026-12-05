import Foundation
import CoreGraphics
import AppKit
import HomyakCore

public struct VideoSelectionResult: Equatable, Sendable {
    public var rect: CGRect
    public var screenFrame: CGRect
    public var displayID: CGDirectDisplayID
    public var microphone: Bool

    public init(rect: CGRect, screenFrame: CGRect, displayID: CGDirectDisplayID, microphone: Bool) {
        self.rect = rect; self.screenFrame = screenFrame; self.displayID = displayID; self.microphone = microphone
    }
}

public struct VideoSelectionModel {
    private enum Gesture {
        case select
        case move(CGRect)
        case resize(CGRect, ShotHandle)
    }
    private let screens: [(frame: CGRect, displayID: CGDirectDisplayID)]
    private var screenIndex: Int?
    private var gesture: Gesture?
    private var start: CGPoint = .zero
    public private(set) var rect: CGRect?
    public var microphone = false

    public init(screens: [(frame: CGRect, displayID: CGDirectDisplayID)]) { self.screens = screens }

    public mutating func mouseDown(at point: CGPoint) {
        gesture = nil
        guard let index = screens.firstIndex(where: { $0.frame.contains(point) }) else { return }
        start = point
        if screenIndex == index, let rect {
            switch ShotGeometry.selectionZone(at: point, in: rect) {
            case .inside: gesture = .move(rect)
            case .handle(let handle): gesture = .resize(rect, handle)
            case .outside: gesture = .select; self.rect = nil
            }
        } else {
            gesture = .select; rect = nil
        }
        screenIndex = index
    }

    public mutating func mouseDragged(to point: CGPoint) {
        guard let gesture, let screenIndex else { return }
        let bounds = screens[screenIndex].frame
        switch gesture {
        case .select:
            rect = ShotGeometry.selection(from: start, to: point, bounds: bounds, scale: 1)
        case .move(let original):
            rect = ShotGeometry.move(original, delta: CGPoint(x: point.x - start.x, y: point.y - start.y), bounds: bounds, scale: 1)
        case .resize(let original, let handle):
            var point = point
            let minimum = VideoGeometry.minimumSide
            if [.bottomLeft, .topLeft, .left].contains(handle) { point.x = min(point.x, original.maxX - minimum) }
            if [.bottomRight, .topRight, .right].contains(handle) { point.x = max(point.x, original.minX + minimum) }
            if [.bottomLeft, .bottomRight, .bottom].contains(handle) { point.y = min(point.y, original.maxY - minimum) }
            if [.topLeft, .topRight, .top].contains(handle) { point.y = max(point.y, original.minY + minimum) }
            rect = ShotGeometry.resize(original, handle: handle, to: point, bounds: bounds, scale: 1)
        }
    }

    public mutating func mouseUp(at point: CGPoint) {
        guard let gesture, let screenIndex else { return }
        mouseDragged(to: point)
        if case .select = gesture, VideoGeometry.isClick(rect ?? .zero) { rect = screens[screenIndex].frame }
        self.gesture = nil
    }

    public func confirm() -> VideoSelectionResult? {
        guard gesture == nil, let rect, !rect.isEmpty, let screenIndex else { return nil }
        let screen = screens[screenIndex]
        return VideoSelectionResult(rect: rect, screenFrame: screen.frame, displayID: screen.displayID, microphone: microphone)
    }
}

@MainActor public final class VideoSelectionController {
    private let dimLevel: Double
    private let spaceHoldAvailable: Bool
    private let returnHotkey: VideoSessionHotkey
    private let controls: VideoControlsWindow
    private let requestMicrophone: (@escaping (Bool) -> Void) -> Void
    private var model = VideoSelectionModel(screens: [])
    private var windows: [VideoSelectionWindow] = []
    private var completion: ((VideoSelectionResult?) -> Void)?
    private var generation = UUID()
    private var microphoneRequest: UUID?
    private var previousApplication: NSRunningApplication?

    package init(dimLevel: Double, spaceHoldAvailable: Bool, hotkeys: HotkeyCenter, controls: VideoControlsWindow, requestMicrophone: @escaping (@escaping (Bool) -> Void) -> Void) {
        self.dimLevel = dimLevel; self.spaceHoldAvailable = spaceHoldAvailable
        self.returnHotkey = VideoSessionHotkey(id: "video.return", combo: KeyCombo(keyCode: 36, carbonModifiers: 0), hotkeys: hotkeys)
        self.controls = controls; self.requestMicrophone = requestMicrophone
    }

    public func begin(completion: @escaping (VideoSelectionResult?) -> Void) {
        guard self.completion == nil else { completion(nil); return }
        self.completion = completion
        generation = UUID(); microphoneRequest = nil
        let screens = NSScreen.screens.compactMap { screen -> (frame: CGRect, displayID: CGDirectDisplayID)? in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            return (screen.frame, number.uint32Value)
        }
        model = VideoSelectionModel(screens: screens)
        guard !screens.isEmpty else { cancel(); return }
        returnHotkey.activate { [weak self] in self?.record() }
        controls.view.onAction = { [weak self] in self?.record() }
        controls.view.onMicrophone = { [weak self] in self?.toggleMicrophone() }
        for screen in screens {
            let window = VideoSelectionWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.level = NSWindow.Level(rawValue: max(NSWindow.Level.screenSaver.rawValue, Int(CGShieldingWindowLevel())) + 1)
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            window.backgroundColor = .clear; window.isOpaque = false; window.hasShadow = false
            window.hidesOnDeactivate = false; window.acceptsMouseMovedEvents = true
            let view = VideoSelectionView(screenFrame: screen.frame, displayID: screen.displayID, dimLevel: dimLevel, spaceHoldAvailable: spaceHoldAvailable)
            view.onMouseDown = { [weak self] point in self?.model.mouseDown(at: point); self?.refresh() }
            view.onMouseDragged = { [weak self] point in self?.model.mouseDragged(to: point); self?.refresh() }
            view.onMouseUp = { [weak self] point in self?.model.mouseUp(at: point); self?.refresh() }
            window.contentView = view
            windows.append(window)
        }
        refresh()
        let frontmost = NSWorkspace.shared.frontmostApplication
        previousApplication = frontmost?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : frontmost
        NSApp.activate(ignoringOtherApps: true)
        windows.forEach { $0.orderFrontRegardless() }
        let active = windows.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? windows.first
        active?.makeKeyAndOrderFront(nil)
        active?.makeFirstResponder(active?.contentView)
    }

    public func cancel() { finish(nil) }

    private func record() {
        guard microphoneRequest == nil, let result = model.confirm() else { return }
        finish(result)
    }

    private func toggleMicrophone() {
        guard completion != nil, model.confirm() != nil else { return }
        model.microphone.toggle()
        guard model.microphone else { microphoneRequest = nil; refresh(); return }
        let request = UUID(), generation = generation
        microphoneRequest = request
        refresh()
        requestMicrophone { [weak self] allowed in
            Task { @MainActor [weak self] in
                guard let self, self.completion != nil, self.generation == generation, self.microphoneRequest == request else { return }
                self.microphoneRequest = nil
                self.model.microphone = allowed
                self.refresh()
            }
        }
    }

    private func refresh() {
        let result = model.confirm()
        if let result {
            controls.view.update(.ready(microphone: model.microphone, canRecord: microphoneRequest == nil), spaceHoldAvailable: spaceHoldAvailable)
            controls.show(selection: result.rect, screenFrame: result.screenFrame)
        } else { controls.panel.orderOut(nil) }
        for window in windows {
            guard let view = window.contentView as? VideoSelectionView else { continue }
            view.update(rect: model.rect, selected: result?.displayID == view.displayID, microphone: model.microphone, canRecord: microphoneRequest == nil)
        }
    }

    private func finish(_ result: VideoSelectionResult?) {
        guard let completion else { return }
        self.completion = nil
        generation = UUID(); microphoneRequest = nil
        returnHotkey.deactivate()
        if result == nil { controls.close() }
        windows.forEach { $0.orderOut(nil); $0.close() }; windows.removeAll()
        model = VideoSelectionModel(screens: [])
        let previous = previousApplication; previousApplication = nil
        previous?.activate(options: [])
        completion(result)
    }
}

@MainActor private final class VideoSelectionWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

@MainActor private final class VideoSelectionView: NSView {
    let displayID: CGDirectDisplayID
    private let screenFrame: CGRect
    private let dimLevel: Double
    private var selection: CGRect?
    private var dragging = false
    var onMouseDown: ((CGPoint) -> Void)?
    var onMouseDragged: ((CGPoint) -> Void)?
    var onMouseUp: ((CGPoint) -> Void)?

    init(screenFrame: CGRect, displayID: CGDirectDisplayID, dimLevel: Double, spaceHoldAvailable: Bool) {
        self.screenFrame = screenFrame; self.displayID = displayID; self.dimLevel = min(1, max(0, dimLevel))
        super.init(frame: CGRect(origin: .zero, size: screenFrame.size))
    }

    required init?(coder: NSCoder) { fatalError() }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func update(rect: CGRect?, selected: Bool, microphone: Bool, canRecord: Bool) {
        selection = rect.flatMap {
            let clipped = $0.intersection(screenFrame)
            return clipped.isEmpty ? nil : clipped.offsetBy(dx: -screenFrame.minX, dy: -screenFrame.minY)
        }
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(1.0 / 255).setFill(); bounds.fill(using: .copy)
        let shade = NSBezierPath(rect: bounds)
        if let selection { shade.append(NSBezierPath(rect: selection)); shade.windingRule = .evenOdd }
        NSColor.black.withAlphaComponent(dimLevel).setFill(); shade.fill()
        guard let selection else { return }
        NSColor.white.setStroke()
        let outline = NSBezierPath(rect: selection.insetBy(dx: 0.5, dy: 0.5)); outline.lineWidth = 1; outline.stroke()
        for handle in ShotHandle.allCases {
            let point = handle.point(in: selection)
            let shape = NSBezierPath(roundedRect: CGRect(x: point.x - 3, y: point.y - 3, width: 6, height: 6), xRadius: 1, yRadius: 1)
            NSColor.white.setFill(); shape.fill()
            NSColor.black.withAlphaComponent(0.5).setStroke(); shape.lineWidth = 1; shape.stroke()
        }
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
        if let selection {
            addCursorRect(selection, cursor: dragging ? .closedHand : .openHand)
            for handle in ShotHandle.allCases {
                let position: NSCursor.FrameResizePosition
                switch handle {
                case .bottomLeft: position = .bottomLeft
                case .bottom: position = .bottom
                case .bottomRight: position = .bottomRight
                case .right: position = .right
                case .topRight: position = .topRight
                case .top: position = .top
                case .topLeft: position = .topLeft
                case .left: position = .left
                }
                let point = handle.point(in: selection)
                addCursorRect(CGRect(x: point.x - 7, y: point.y - 7, width: 14, height: 14).intersection(bounds), cursor: .frameResize(position: position, directions: .all))
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeKeyAndOrderFront(nil); window?.makeFirstResponder(self)
        dragging = true
        onMouseDown?(globalPoint(event))
    }
    override func mouseDragged(with event: NSEvent) { onMouseDragged?(globalPoint(event)) }
    override func mouseUp(with event: NSEvent) {
        dragging = false
        onMouseUp?(globalPoint(event))
    }
    private func globalPoint(_ event: NSEvent) -> CGPoint {
        window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
    }
}
