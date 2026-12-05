import AppKit
import MetalKit
import QuartzCore

private final class VoiceAuraMetal {
    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState

    init?(device: MTLDevice) {
        guard let queue = device.makeCommandQueue(),
              let library = try? device.makeLibrary(source: VoiceAuraShader.source, options: nil) else { return nil }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "auraVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "auraFragment")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: descriptor) else { return nil }
        self.device = device
        self.queue = queue
        self.pipeline = pipeline
    }

    func draw(uniforms: VoiceAuraUniforms, dark: Bool, pass: MTLRenderPassDescriptor, texture: MTLTexture, drawable: CAMetalDrawable? = nil) -> MTLCommandBuffer? {
        guard let command = queue.makeCommandBuffer(),
              let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        let values: [Float] = [Float(texture.width), Float(texture.height), uniforms.time, uniforms.scale,
                               uniforms.amplitude, uniforms.frequency, uniforms.brightness, dark ? 0 : 1]
        encoder.setRenderPipelineState(pipeline)
        values.withUnsafeBytes { encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 0) }
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        if let drawable { command.present(drawable) }
        command.commit()
        return command
    }
}

public enum VoiceAuraRender {
    public static func image(uniforms: VoiceAuraUniforms, dark: Bool, pixels: Int) -> CGImage? {
        guard pixels > 0, pixels <= 4096,
              let device = MTLCreateSystemDefaultDevice(), let renderer = VoiceAuraMetal(device: device) else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: pixels, height: pixels, mipmapped: false)
        descriptor.usage = .renderTarget
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
        guard let command = renderer.draw(uniforms: uniforms, dark: dark, pass: pass, texture: texture) else { return nil }
        command.waitUntilCompleted()
        guard command.status == .completed else { return nil }
        var bytes = [UInt8](repeating: 0, count: pixels * pixels * 4)
        texture.getBytes(&bytes, bytesPerRow: pixels * 4, from: MTLRegionMake2D(0, 0, pixels, pixels), mipmapLevel: 0)
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        let bitmap = CGBitmapInfo.byteOrder32Little.union(CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue))
        return CGImage(width: pixels, height: pixels, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: pixels * 4,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: bitmap, provider: provider,
                       decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}

@MainActor private final class VoiceAuraViewDelegate: NSObject, MTKViewDelegate {
    weak var owner: VoiceAuraWindow?

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}
    func draw(in view: MTKView) { owner?.draw(in: view) }
}

@MainActor public final class VoiceAuraWindow {
    private let panel: NSPanel
    private let canvas: NSView
    private let view: MTKView
    private let renderer: VoiceAuraMetal
    private let delegate = VoiceAuraViewDelegate()
    private var dynamics = VoiceAuraDynamics(reduceMotion: false)
    private var live = false
    private var targetLevel: Float = 0
    private var previousTime: TimeInterval = 0

    public init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let renderer = VoiceAuraMetal(device: device) else { return nil }
        self.renderer = renderer
        let bounds = CGRect(x: 0, y: 0, width: VoiceAuraPlacement.canvas, height: VoiceAuraPlacement.canvas)
        panel = NSPanel(contentRect: bounds, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        canvas = NSView(frame: bounds)
        view = MTKView(frame: bounds, device: device)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let content = NSView(frame: bounds)
        content.wantsLayer = true
        canvas.wantsLayer = true
        content.addSubview(canvas)
        panel.contentView = content
        canvas.layer?.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        canvas.layer?.position = CGPoint(x: bounds.midX, y: bounds.midY)
        canvas.layer?.opacity = 0
        view.colorPixelFormat = .bgra8Unorm
        view.clearColor = MTLClearColorMake(0, 0, 0, 0)
        view.wantsLayer = true
        view.layer?.isOpaque = false
        (view.layer as? CAMetalLayer)?.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        view.preferredFramesPerSecond = 60
        view.autoResizeDrawable = false
        view.isPaused = true
        delegate.owner = self
        view.delegate = delegate
        canvas.addSubview(view)
    }

    public func show(microphoneFrame: CGRect) {
        dynamics = VoiceAuraDynamics(reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        live = false
        targetLevel = 0
        view.isPaused = true
        canvas.layer?.opacity = 0
        panel.setFrame(VoiceAuraPlacement.ring(around: microphoneFrame), display: false)
        panel.contentView?.bounds = CGRect(x: 0, y: 0, width: VoiceAuraPlacement.canvas, height: VoiceAuraPlacement.canvas)
        panel.level = NSWindow.Level(rawValue: max(NSWindow.Level.screenSaver.rawValue, Int(CGShieldingWindowLevel())) + 3)
        panel.orderFrontRegardless()
        resizeDrawable()
        previousTime = CACurrentMediaTime()
    }

    public func update(live: Bool, level: Float) {
        self.live = live
        targetLevel = level
        if live && view.isPaused {
            previousTime = CACurrentMediaTime()
            view.isPaused = false
        }
    }

    public func close() {
        live = false
        targetLevel = 0
        view.isPaused = true
        canvas.layer?.opacity = 0
        panel.orderOut(nil)
    }

    fileprivate func draw(in view: MTKView) {
        let now = CACurrentMediaTime()
        let uniforms = dynamics.step(dt: now - previousTime, time: now, live: live, targetLevel: targetLevel)
        previousTime = now
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        canvas.layer?.opacity = uniforms.opacity
        canvas.layer?.transform = CATransform3DMakeScale(CGFloat(uniforms.zoom), CGFloat(uniforms.zoom), 1)
        CATransaction.commit()
        guard dynamics.isVisible else {
            view.isPaused = true
            return
        }
        resizeDrawable()
        guard let drawable = view.currentDrawable, let pass = view.currentRenderPassDescriptor else { return }
        let dark = NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        _ = renderer.draw(uniforms: uniforms, dark: dark, pass: pass, texture: drawable.texture, drawable: drawable)
    }

    private func resizeDrawable() {
        let density = min(2, max(1, panel.backingScaleFactor))
        let size = CGSize(width: VoiceAuraPlacement.canvas * density, height: VoiceAuraPlacement.canvas * density)
        if view.drawableSize != size { view.drawableSize = size }
    }
}
