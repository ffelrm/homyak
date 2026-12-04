import AppKit
import QuartzCore
import Metal
import BrathArt
import BrathCore
import os

enum BrathLog {
    static let logger = Logger(subsystem: "local.pult.brath", category: "brath")

    static func cue(_ cue: BrathCue) {
        let name: String
        switch cue {
        case .scene: return
        case .pose(.run): name = "pose run"
        case .pose(.eat): name = "pose eat"
        case .pose(.hop): name = "pose hop"
        case .pose(.squint): name = "pose squint"
        case .pose(.idle): name = "pose idle"
        case .pose(.play(let kind, _)): name = "pose play \(kind)"
        case .pose(.lie): name = "pose lie"
        case .pose(.fallAsleep): name = "pose fallAsleep"
        case .pose(.sleep): name = "pose sleep"
        case .pose(.wake): name = "pose wake"
        case .pose: name = "pose detail"
        case .glow(.eat): name = "glow eat"
        case .glow(.snap): name = "glow snap"
        case .hide: name = "hide"
        case .show: name = "show"
        case .peek(.left): name = "peek left"
        case .peek(.right): name = "peek right"
        case .hideBehindNotch: name = "hideBehindNotch"
        }
        logger.notice("cue \(name, privacy: .public)")
    }
}

@MainActor
public class BrathPanel: NSPanel {
    public static let overlayLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 2)

    public static func unconstrainedFrame(_ frame: NSRect) -> NSRect { frame }

    public override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        Self.unconstrainedFrame(frameRect)
    }
}

@MainActor
public final class NotchWindow: BrathPanel {
    private let surface = BrathSurface()
    private let spriteLayer = CALayer()
    private let shapeLayer = CAShapeLayer()
    private let actorsLayer = CALayer()
    private let actorsMask = CAShapeLayer()
    private let letterLayers = (0..<3).map { _ in CALayer() }
    private let letterImages = [render(BrathPixelArt.glyph(large: false), scale: 2), render(BrathPixelArt.glyph(large: true), scale: 2)]
    private var scene = BrathScene()
    private var appliedScene: BrathScene?
    private var lastExtent: CGFloat?
    private var glowLayer: CALayer?
    private var glowWindow: NSPanel?
    private var glow: BrathGlow?
    private var glowEvent: BrathGlowEvent?
    private var glowStart: TimeInterval = 0
    private var notch: CGRect
    private var side: BrathSide? = .right
    private var hiddenByHover = false
    private var lastHoverPoll: TimeInterval = -.infinity
    private var images: [String: CGImage] = [:]
    public var onHover: ((Bool) -> Void)?
    public var reduceMotion = false {
        didSet {
            glowLayer?.contents = nil
            if reduceMotion {
                shapeLayer.removeAllAnimations()
                actorsMask.removeAllAnimations()
            }
        }
    }

    public static func windowFrame(notch: CGRect, side: BrathSide? = .right) -> CGRect {
        CGRect(x: notch.maxX - 64, y: notch.minY, width: 156, height: notch.height)
    }

    public init(notch: CGRect) {
        self.notch = notch
        super.init(contentRect: Self.windowFrame(notch: notch), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenNone]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isFloatingPanel = true
        level = Self.overlayLevel
        acceptsMouseMovedEvents = true
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        surface.wantsLayer = true
        surface.layer?.isGeometryFlipped = true
        contentView = surface
        shapeLayer.fillColor = NSColor.black.cgColor
        surface.layer?.addSublayer(shapeLayer)
        spriteLayer.magnificationFilter = .nearest
        spriteLayer.minificationFilter = .nearest
        surface.layer?.addSublayer(actorsLayer)
        actorsLayer.mask = actorsMask
        actorsLayer.addSublayer(spriteLayer)
        for layer in letterLayers {
            layer.magnificationFilter = .nearest
            layer.minificationFilter = .nearest
            actorsLayer.addSublayer(layer)
        }
        layoutForm()
    }

    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }

    public func apply(_ cue: BrathCue, now: TimeInterval) {
        switch cue {
        case .scene(let value):
            scene = value
            layoutForm()
            if value.hidden { stopGlow() }
        case .pose: break
        case .glow(let event):
            stopGlow()
            guard isVisible && !hiddenByHover && !scene.hidden else { return }
            guard let renderer = BrathGlow(device: MTLCreateSystemDefaultDevice()) else {
                BrathLog.logger.notice("glow unavailable")
                return
            }
            glow = renderer
            glowEvent = event
            glowStart = now
            let overlay = CALayer()
            glowLayer = overlay
            let window = BrathPanel(contentRect: frame.insetBy(dx: -8, dy: -8), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            window.level = level
            window.collectionBehavior = collectionBehavior
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            window.ignoresMouseEvents = true
            window.isReleasedWhenClosed = false
            let view = BrathSurface(frame: CGRect(origin: .zero, size: window.frame.size))
            view.wantsLayer = true
            view.layer?.isGeometryFlipped = true
            view.layer?.addSublayer(overlay)
            window.contentView = view
            glowWindow = window
            addChildWindow(window, ordered: .above)
            window.orderFrontRegardless()
            BrathLog.logger.notice("glow start")
        case .peek(let value):
            side = value
            hiddenByHover = false
            lastHoverPoll = -.infinity
            layoutForm()
        case .hideBehindNotch:
            stopGlow()
            hiddenByHover = true
            ignoresMouseEvents = true
            side = nil
        case .hide:
            hiddenByHover = false
            ignoresMouseEvents = true
            stopGlow()
            orderOut(nil)
        case .show: orderFrontRegardless()
        }
    }

    public func animate(now: TimeInterval) {
        guard isVisible && isOnActiveSpace else { stopGlow(); return }
        pollHover(location: NSEvent.mouseLocation, now: now)
        guard scene != appliedScene || glowEvent != nil else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if scene != appliedScene {
            let previous = appliedScene
            if previous?.hidden != scene.hidden { spriteLayer.isHidden = scene.hidden }
            if previous?.pose != scene.pose { spriteLayer.contents = sprite(scene.pose) }
            let rect = scene.spriteFrame(notchMaxX: notch.maxX - frame.minX, height: notch.height)
            if spriteLayer.bounds.size != rect.size { spriteLayer.bounds = CGRect(origin: .zero, size: rect.size) }
            let position = CGPoint(x: rect.midX, y: rect.midY)
            if spriteLayer.position != position { spriteLayer.position = position }
            if previous?.mirrored != scene.mirrored {
                spriteLayer.setAffineTransform(CGAffineTransform(scaleX: scene.mirrored ? -1 : 1, y: 1))
            }
            for (index, layer) in letterLayers.enumerated() {
                let hidden = scene.hidden || index >= scene.letters.count
                if layer.isHidden != hidden { layer.isHidden = hidden }
                guard index < scene.letters.count else { continue }
                let letter = scene.letters[index]
                let old = previous.flatMap { index < $0.letters.count ? $0.letters[index] : nil }
                if old?.large != letter.large { layer.contents = letterImages[letter.large ? 1 : 0] }
                let rect = CGRect(x: notch.maxX - frame.minX + letter.x, y: letter.y, width: letter.size, height: letter.size)
                if layer.frame != rect { layer.frame = rect }
                if layer.opacity != letter.opacity { layer.opacity = letter.opacity }
            }
            appliedScene = scene
        }
        if let event = glowEvent, let overlay = glowLayer {
            let elapsed = now - glowStart
            let duration: TimeInterval = event == .snap ? 0.4 : 1.8
            if elapsed >= duration { stopGlow() }
            else if let shape = shapeLayer.presentation()?.path ?? shapeLayer.path {
                let size = CGSize(width: surface.bounds.width + 16, height: surface.bounds.height + 16)
                overlay.frame = CGRect(origin: .zero, size: size)
                var translation = CGAffineTransform(translationX: 8, y: 8)
                let outline = shape.copy(using: &translation)!
                if reduceMotion {
                    if overlay.contents == nil { overlay.contents = glow?.render(event: event, shape: outline, size: size, progress: event == .snap ? 0.12 : 0.35) }
                    overlay.opacity = Float(min(1, elapsed / min(0.25, duration / 2)) * min(1, (duration - elapsed) / min(0.4, duration / 2)))
                } else {
                    overlay.opacity = 1
                    overlay.contents = glow?.render(event: event, shape: outline, size: size, progress: elapsed)
                }
            }
        }
        CATransaction.commit()
    }

    private func layoutForm() {
        guard lastExtent != scene.extent else { return }
        let localNotch = CGRect(x: notch.minX - frame.minX, y: 0, width: notch.width, height: notch.height)
        let path = BrathGeometry.shadePath(notch: localNotch, extent: scene.extent)
        let animate = lastExtent != nil && !reduceMotion
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        surface.shape = path
        surface.notchRight = localNotch.maxX
        surface.layer?.masksToBounds = true
        actorsLayer.frame = surface.bounds
        for layer in [shapeLayer, actorsMask] {
            let previous = layer.presentation()?.path ?? layer.path
            layer.frame = surface.bounds
            layer.path = path
            if animate, let previous {
                let animation = CABasicAnimation(keyPath: "path")
                animation.fromValue = previous
                animation.toValue = path
                animation.duration = scene.routine == .hide || scene.routine == .burrow && (scene.mirrored || scene.hidden) ? 0.1 : 0.3
                animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
                layer.add(animation, forKey: "shade")
            } else { layer.removeAnimation(forKey: "shade") }
        }
        lastExtent = scene.extent
        glowLayer?.contents = nil
        CATransaction.commit()
    }

    private func stopGlow() {
        if glowEvent != nil { BrathLog.logger.notice("glow stop") }
        if let glowWindow {
            removeChildWindow(glowWindow)
            glowWindow.orderOut(nil)
        }
        glowWindow = nil
        glowLayer?.removeFromSuperlayer()
        glowLayer = nil
        glow = nil
        glowEvent = nil
    }

    public static func containsWing(location: CGPoint, notch: CGRect, extent: CGFloat = 41.5) -> Bool {
        CGRect(x: notch.maxX, y: notch.minY, width: max(41.5, extent), height: notch.height).contains(location)
    }

    public func pollHover(location: CGPoint, now: TimeInterval, force: Bool = false) {
        guard now.isFinite else { return }
        let visiblePath = shapeLayer.presentation()?.path ?? shapeLayer.path
        let visibleExtent = (visiblePath?.boundingBoxOfPath.maxX ?? 0) - (notch.maxX - frame.minX) - 6
        let inside = Self.containsWing(location: location, notch: notch, extent: visibleExtent)
        let local = CGPoint(x: location.x - frame.minX, y: frame.maxY - location.y)
        let ignores = hiddenByHover || !inside || visiblePath?.contains(local) != true
        if ignoresMouseEvents != ignores { ignoresMouseEvents = ignores }
        onHover?(inside)
    }

    public static func animationPose(_ pose: BrathPose, elapsed: TimeInterval, reduceMotion: Bool) -> BrathPose {
        pose.animated(elapsed: elapsed, reduceMotion: reduceMotion)
    }

    private func sprite(_ pose: BrathPose) -> CGImage {
        let key = String(describing: pose)
        if let image = images[key] { return image }
        let image = render(brathSprite(pose), scale: 2)
        images[key] = image
        return image
    }

    private static func inkBounds(_ pixels: [[Int]]) -> CGRect {
        pixels.enumerated().reduce(CGRect.null) { bounds, row in
            row.element.enumerated().reduce(bounds) { result, cell in
                cell.element < 0 ? result : result.union(CGRect(x: cell.offset * 2, y: row.offset * 2, width: 2, height: 2))
            }
        }
    }
}

@MainActor
private final class BrathSurface: NSView {
    var shape: CGPath?
    var notchRight: CGFloat = 0
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard point.x >= notchRight, bounds.contains(point), shape?.contains(point) == true else { return nil }
        return self
    }
}
