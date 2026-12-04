import AppKit
import BrathArt

@MainActor
func brathSheet(path: String) throws {
    let width = 2400
    let spriteRows = (BrathFrames.poses.count + 5) / 6
    let boards: [(BrathRoutine, Double)] = [(.burrow, 5.4), (.walk, 4.2), (.sleep, 6)]
    let boardRows = boards.map { Int(ceil(($0.1 / 0.2 + 1) / 5)) }.reduce(0, +)
    let height = 80 + spriteRows * 185 + 80 + 3 * 170 + 120 + boardRows * 132
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(NSColor.black.cgColor)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    context.translateBy(x: 0, y: CGFloat(height))
    context.scaleBy(x: 1, y: -1)
    context.interpolationQuality = .none
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
    defer { NSGraphicsContext.restoreGraphicsState() }
    func label(_ text: String, _ x: CGFloat, _ y: CGFloat, size: CGFloat = 18) {
        (text as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: size, weight: .regular), .foregroundColor: NSColor.white])
    }
    func draw(_ image: CGImage, _ rect: CGRect, mirrored: Bool = false) {
        context.saveGState()
        context.translateBy(x: mirrored ? rect.maxX : rect.minX, y: rect.maxY)
        context.scaleBy(x: mirrored ? -1 : 1, y: -1)
        context.draw(image, in: CGRect(origin: .zero, size: rect.size))
        context.restoreGState()
    }
    let images = Dictionary(uniqueKeysWithValues: BrathFrames.poses.map { (String(describing: $0), render(brathSprite($0), scale: 6)) })
    let glyphs = [render(BrathPixelArt.glyph(large: false), scale: 6), render(BrathPixelArt.glyph(large: true), scale: 6)]
    label("Brath · все кадры ×6 · клетка 2×2 точки", 20, 20, size: 26)
    for (index, pose) in BrathFrames.poses.enumerated() {
        let x = CGFloat(index % 6 * 400 + 20)
        let y = CGFloat(70 + index / 6 * 185)
        draw(images[String(describing: pose)]!, CGRect(x: x, y: y, width: 192, height: 144))
        let name: String
        if case .play(let kind, let frame) = pose { name = "\(kind) \(frame)" }
        else { name = String(describing: pose) }
        label(name, x, y + 149, size: 16)
    }
    var y = CGFloat(80 + spriteRows * 185)
    label("Шторка ×4 · вырез 185×32 · нижние углы макета 8", 20, y, size: 26)
    y += 60
    func mock(_ notch: CGRect, width: CGFloat) {
        context.setFillColor(NSColor(white: 0.78, alpha: 1).cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: 32))
        context.setFillColor(NSColor(white: 0.22, alpha: 1).cgColor)
        let p = CGMutablePath()
        p.move(to: CGPoint(x: notch.minX, y: 0))
        p.addLine(to: CGPoint(x: notch.minX, y: 24))
        p.addQuadCurve(to: CGPoint(x: notch.minX + 8, y: 32), control: CGPoint(x: notch.minX, y: 32))
        p.addLine(to: CGPoint(x: notch.maxX - 8, y: 32))
        p.addQuadCurve(to: CGPoint(x: notch.maxX, y: 24), control: CGPoint(x: notch.maxX, y: 32))
        p.addLine(to: CGPoint(x: notch.maxX, y: 0))
        p.closeSubpath()
        context.addPath(p); context.fillPath()
    }
    for (index, extent) in [CGFloat(-24), 0, 20, 41.5, 56, 84].enumerated() {
        let x = CGFloat(index % 2 * 1200 + 20)
        let top = y + CGFloat(index / 2 * 170)
        label("extent \(extent)", x, top)
        context.saveGState()
        context.translateBy(x: x, y: top + 28); context.scaleBy(x: 4, y: 4)
        let notch = CGRect(x: 4, y: 0, width: 185, height: 32)
        mock(notch, width: 285)
        context.setFillColor(NSColor.black.cgColor)
        context.addPath(BrathGeometry.shadePath(notch: notch, extent: extent)); context.fillPath()
        context.restoreGState()
    }
    y += 3 * 170 + 20
    for (routine, duration) in boards {
        label("\(routine.rawValue) · каждые 0,2 с · ×3 · срез у правого края камеры", 20, y, size: 24)
        y += 40
        let count = Int((duration / 0.2).rounded()) + 1
        for index in 0..<count {
            let time = Double(index) * 0.2
            let s = routine.scene(elapsed: time)
            let x = CGFloat(index % 5 * 480 + 5)
            let top = y + CGFloat(index / 5 * 132)
            label(String(format: "%.1f с · x %.1f", time, Double(s.centerX)), x, top, size: 16)
            context.saveGState()
            context.translateBy(x: x, y: top + 24); context.scaleBy(x: 3, y: 3)
            context.clip(to: CGRect(x: 0, y: 0, width: 156, height: 32))
            let notch = CGRect(x: -121, y: 0, width: 185, height: 32)
            mock(notch, width: 156)
            let shape = BrathGeometry.shadePath(notch: notch, extent: s.extent)
            context.addPath(shape); context.setFillColor(NSColor.black.cgColor); context.fillPath()
            context.addPath(shape); context.clip()
            context.clip(to: CGRect(x: notch.maxX, y: 0, width: 92, height: 32))
            if !s.hidden {
                draw(images[String(describing: s.pose)]!, s.spriteFrame(notchMaxX: notch.maxX, height: 32), mirrored: s.mirrored)
                for z in s.letters {
                    context.setAlpha(CGFloat(z.opacity))
                    draw(glyphs[z.large ? 1 : 0], CGRect(x: notch.maxX + z.x, y: z.y, width: z.size, height: z.size))
                }
            }
            context.restoreGState()
        }
        y += CGFloat((count + 4) / 5 * 132)
    }
    let image = context.makeImage()!
    let bitmap = NSBitmapImageRep(cgImage: image)
    let data = try require(bitmap.representation(using: .png, properties: [:]))
    try data.write(to: URL(fileURLWithPath: path))
    print("Лист Brath: \(path), \(width)×\(height)")
}
