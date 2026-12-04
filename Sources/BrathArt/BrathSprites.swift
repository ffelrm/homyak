import AppKit

public enum BrathPlayKind: CaseIterable {
    case tumble, groom
}

public enum BrathPose: Equatable {
    case run(frame: Int), eat(frame: Int), squint, hop(frame: Int)
    case idle(frame: Int), play(kind: BrathPlayKind, frame: Int)

    case lookLeft, lookRight, ear, sniff(frame: Int), crouch, airborne, walk(frame: Int)

    case lie, fallAsleep(frame: Int), sleep(frame: Int), wake(frame: Int)

    public var frameCount: Int {
        switch self {
        case .run, .walk: return 4
        case .eat, .hop, .play, .fallAsleep, .wake: return 3
        case .idle, .sleep, .sniff: return 2
        case .squint, .lie, .lookLeft, .lookRight, .ear, .crouch, .airborne: return 1
        }
    }

    public func atFrame(_ frame: Int) -> BrathPose {
        let index = (frame % frameCount + frameCount) % frameCount
        switch self {
        case .walk: return .walk(frame: index)
        case .sniff: return .sniff(frame: index)
        case .run: return .run(frame: index)
        case .eat: return .eat(frame: index)
        case .hop: return .hop(frame: index)
        case .idle: return .idle(frame: index)
        case .play(let kind, _): return .play(kind: kind, frame: index)
        case .fallAsleep: return .fallAsleep(frame: index)
        case .sleep: return .sleep(frame: index)
        case .wake: return .wake(frame: index)
        case .squint, .lie, .lookLeft, .lookRight, .ear, .crouch, .airborne: return self
        }
    }

    public var isPlayful: Bool {
        switch self {
        case .run, .play, .walk, .airborne, .crouch: return true
        default: return false
        }
    }

    public var animationRate: Double {
        if case .sleep = self { return 2 }
        return 10
    }

    public func animated(elapsed: TimeInterval, reduceMotion: Bool) -> BrathPose {
        if reduceMotion { return isPlayful ? .idle(frame: 0) : atFrame(0) }
        let time = elapsed.isFinite ? max(0, elapsed) : 0
        if case .idle = self { return .idle(frame: time.truncatingRemainder(dividingBy: 4) >= 3.8 ? 1 : 0) }
        switch self {
        case .fallAsleep, .wake:
            return atFrame(Int(min(Double(frameCount - 1), time * animationRate)))
        default: break
        }
        let cycle = Double(frameCount) / animationRate
        return atFrame(Int((time.truncatingRemainder(dividingBy: cycle) * animationRate + 0.0000001).rounded(.down)))
    }

    fileprivate var frame: Int {
        switch self {
        case .walk(let frame), .sniff(let frame), .run(let frame), .eat(let frame), .hop(let frame), .idle(let frame), .play(_, let frame), .fallAsleep(let frame), .sleep(let frame), .wake(let frame): return frame
        case .squint, .lie, .lookLeft, .lookRight, .ear, .crouch, .airborne: return 0
        }
    }
}

private enum Mood: String, CaseIterable {
    case idleLight = "idle-light", idleDark = "idle-dark", eat, snap, hover, screen
}

private func color(_ hex: UInt32, alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

public struct PixelSprite {
    public private(set) var pixels: [[Int]]

    init(width: Int, height: Int) {
        pixels = Array(repeating: Array(repeating: -1, count: width), count: height)
    }

    mutating func box(_ x: Int, _ y: Int, _ width: Int, _ height: Int, _ ink: Int) {
        guard width > 0, height > 0, x < pixels[0].count, y < pixels.count, x + width > 0, y + height > 0 else { return }
        for row in max(0, y)..<min(pixels.count, y + height) {
            for col in max(0, x)..<min(pixels[0].count, x + width) { pixels[row][col] = ink }
        }
    }

    mutating func stamp(_ pattern: [String], x: Int, y: Int, ink: Int, border: Int? = nil) {
        let cells = pattern.enumerated().flatMap { row, line in
            line.enumerated().compactMap { col, value in value == "." ? nil : (x + col, y + row) }
        }
        if let border {
            for (col, row) in cells {
                for (dx, dy) in [(-1, 0), (1, 0), (0, -1), (0, 1)] { box(col + dx, row + dy, 1, 1, border) }
            }
        }
        for (col, row) in cells { box(col, row, 1, 1, ink) }
    }

    mutating func oval(_ x: Int, _ y: Int, _ width: Int, _ height: Int, _ ink: Int) {
        for row in y..<(y + height) {
            for col in x..<(x + width) {
                let dx = (Double(col - x) + 0.5) / Double(width) * 2 - 1
                let dy = (Double(row - y) + 0.5) / Double(height) * 2 - 1
                if dx * dx + dy * dy <= 1 { box(col, row, 1, 1, ink) }
            }
        }
    }
}

private struct SpriteArt {
    func hamster(_ state: Mood) -> PixelSprite {
        var sprite = PixelSprite(width: 16, height: 12)
        let running = state == .idleLight || state == .idleDark || state == .screen
        if running {
            sprite.oval(3, 0, 3, 3, 0)
            sprite.oval(9, 0, 3, 3, 0)
            sprite.box(4, 1, 1, 1, 7)
            sprite.box(10, 1, 1, 1, 7)
            sprite.oval(2, 2, 11, 9, 0)
            sprite.oval(3, 2, 9, 8, 2)
            sprite.oval(4, 3, 7, 3, 3)
            sprite.oval(2, 5, 5, 4, 4)
            sprite.oval(8, 5, 5, 4, 4)
            sprite.oval(5, 8, 5, 3, 4)
            sprite.box(4, 2, 3, 4, 4)
            sprite.box(8, 2, 3, 4, 4)
            sprite.box(5, 3, 1, 2, 5)
            sprite.box(9, 3, 1, 2, 5)
            sprite.box(5, 3, 1, 1, 6)
            sprite.box(9, 3, 1, 1, 6)
            sprite.box(7, 6, 1, 1, 7)
            sprite.oval(2, 7, 3, 2, 0)
            sprite.oval(10, 7, 3, 2, 0)
            sprite.box(3, 8, 1, 1, 3)
            sprite.box(11, 8, 1, 1, 3)
            sprite.box(4, 11, 3, 1, 8)
            sprite.box(8, 10, 3, 1, 8)
            return sprite
        }
        let squeezed = state == .snap
        let earY = squeezed ? 1 : 0
        let headY = squeezed ? 3 : 2
        sprite.oval(3, earY, 3, 3, 0)
        sprite.oval(10, earY, 3, 3, 0)
        sprite.box(4, earY + 1, 1, 1, 7)
        sprite.box(11, earY + 1, 1, 1, 7)
        sprite.oval(2, headY, 12, squeezed ? 8 : 9, 0)
        sprite.oval(3, headY, 10, squeezed ? 7 : 8, 2)
        sprite.oval(4, headY + 1, 8, 3, 3)
        sprite.oval(2, headY + 3, 5, 4, 4)
        sprite.oval(8, headY + 3, state == .eat ? 7 : 6, 4, 4)
        sprite.oval(5, 8, 6, 3, 4)
        if state == .snap {
            sprite.oval(3, 4, 10, 5, 4)
            sprite.box(7, 7, 1, 1, 7)
            sprite.stamp(["#.", ".#"], x: 7, y: 8, ink: 5)
            sprite.oval(3, 7, 2, 2, 0)
            sprite.oval(11, 7, 2, 2, 0)
            sprite.stamp(["#..", ".#.", "#.."], x: 4, y: 4, ink: 5)
            sprite.stamp(["..#", ".#.", "..#"], x: 9, y: 4, ink: 5)
            sprite.box(4, 10, 3, 1, 8)
            sprite.box(10, 10, 3, 1, 8)
        } else {
            sprite.stamp([".#.", "#.#"], x: 4, y: 3, ink: 5)
            sprite.stamp([".#.", "#.#"], x: 9, y: 3, ink: 5)
            sprite.box(7, 4, 1, 1, 7)
            sprite.box(5, 5, 6, 6, -1)
            sprite.box(7, 5, 1, 1, 5)
            sprite.stamp(["..##", ".###", ".###", "###.", "###."], x: 6, y: 5, ink: 9)
            sprite.box(7, 7, 2, 1, 5)
            sprite.box(5, 5, 1, 1, 9)
            sprite.oval(3, 7, 3, 3, 0)
            sprite.oval(10, 6, 3, 3, 0)
            sprite.box(4, 8, 1, 1, 3)
            sprite.box(11, 7, 1, 1, 3)
            sprite.box(3, 11, 3, 1, 8)
            sprite.box(10, 11, 3, 1, 8)
        }
        return sprite
    }

    func run(_ frame: Int) -> PixelSprite {
        var sprite = hamster(.idleLight)
        guard frame != 0 else { return sprite }
        sprite.box(4, 10, 7, 2, -1)
        sprite.oval(5, 8, 5, 3, 4)
        if frame == 1 {
            sprite.box(4, 11, 3, 1, 8)
            sprite.box(8, 11, 3, 1, 8)
            sprite.oval(2, 6, 3, 2, 0)
            sprite.box(3, 7, 1, 1, 3)
        } else if frame == 2 {
            sprite.box(4, 10, 3, 1, 8)
            sprite.box(8, 11, 3, 1, 8)
            sprite.oval(10, 6, 3, 2, 0)
            sprite.box(11, 7, 1, 1, 3)
        } else {
            sprite.box(5, 11, 2, 1, 8)
            sprite.box(8, 11, 2, 1, 8)
            sprite.box(3, 8, 1, 1, 0)
            sprite.box(11, 8, 1, 1, 0)
        }
        return sprite
    }

    func idle(_ frame: Int) -> PixelSprite {
        var sprite = hamster(.idleLight)
        if frame == 1 {
            sprite.box(5, 3, 1, 2, 4)
            sprite.box(9, 3, 1, 2, 4)
            sprite.box(4, 4, 2, 1, 5)
            sprite.box(9, 4, 2, 1, 5)
        }
        return sprite
    }

    func eat(_ frame: Int) -> PixelSprite {
        var sprite = hamster(.eat)
        guard frame != 0 else { return sprite }
        sprite.box(5, 5, 6, 6, -1)
        sprite.box(7, 5, 2, 1, 5)
        if frame == 1 {
            sprite.stamp([".##", "###", "###", "##."], x: 6, y: 6, ink: 9)
            sprite.box(7, 6, 1, 1, 5)
            sprite.oval(3, 6, 3, 3, 0)
            sprite.box(4, 7, 1, 1, 3)
            sprite.oval(10, 7, 3, 3, 0)
            sprite.box(11, 8, 1, 1, 3)
        } else {
            sprite.stamp([".##", "###", "##."], x: 6, y: 7, ink: 9)
            sprite.box(7, 6, 1, 1, 7)
            sprite.oval(3, 8, 3, 3, 0)
            sprite.box(4, 9, 1, 1, 3)
            sprite.oval(10, 8, 3, 3, 0)
            sprite.box(11, 9, 1, 1, 3)
        }
        return sprite
    }

    func hop(_ frame: Int) -> PixelSprite {
        var sprite = hamster(.idleLight)
        guard frame != 0 else { return sprite }
        if frame == 1 {
            sprite.box(2, 7, 3, 2, 4)
            sprite.box(10, 7, 3, 2, 4)
            sprite.oval(1, 5, 3, 2, 0)
            sprite.oval(11, 5, 3, 2, 0)
            sprite.box(2, 6, 1, 1, 3)
            sprite.box(12, 6, 1, 1, 3)
            sprite.box(3, 10, 9, 2, -1)
            sprite.box(5, 10, 2, 1, 8)
            sprite.box(8, 10, 2, 1, 8)
        } else {
            sprite.box(4, 10, 7, 2, -1)
            sprite.oval(5, 8, 5, 3, 4)
            sprite.box(3, 11, 4, 1, 8)
            sprite.box(8, 11, 4, 1, 8)
            sprite.oval(1, 8, 3, 2, 0)
            sprite.oval(11, 8, 3, 2, 0)
            sprite.box(2, 9, 1, 1, 3)
            sprite.box(12, 9, 1, 1, 3)
        }
        return sprite
    }

    func lying(closed: Bool, breathing: Bool = false) -> PixelSprite {
        var sprite = PixelSprite(width: 16, height: 12)
        let top = breathing ? 3 : 4
        sprite.oval(2, top, 12, 11 - top, 0)
        sprite.oval(3, top, 10, 10 - top, 2)
        sprite.oval(4, top + 1, 8, 3, 3)
        sprite.oval(2, 5, 7, 5, 4)
        sprite.oval(3, 3, 3, 3, 0)
        sprite.box(4, 4, 1, 1, 7)
        sprite.box(4, 7, 2, 1, 5)
        if !closed { sprite.box(5, 6, 1, 1, 6) }
        sprite.box(2, 8, 1, 1, 7)
        sprite.oval(5, 9, 4, 2, 0)
        sprite.box(6, 9, 2, 1, 3)
        sprite.box(10, 10, 3, 1, 8)
        return sprite
    }

    func fallingAsleep(_ frame: Int) -> PixelSprite {
        if frame == 0 { return lying(closed: false) }
        var sprite = lying(closed: true)
        if frame == 1 { sprite.box(4, 7, 1, 1, 4) }
        return sprite
    }

    func waking(_ frame: Int) -> PixelSprite {
        if frame == 0 { return lying(closed: false) }
        if frame == 2 { return idle(0) }
        var sprite = idle(1)
        sprite.oval(1, 2, 3, 3, 0)
        sprite.oval(11, 2, 3, 3, 0)
        sprite.box(2, 3, 1, 1, 3)
        sprite.box(12, 3, 1, 1, 3)
        sprite.box(7, 6, 1, 2, 5)
        return sprite
    }

    func play(_ kind: BrathPlayKind, _ frame: Int) -> PixelSprite {
        if kind == .groom {
            var sprite = idle(frame == 1 ? 1 : 0)
            sprite.box(3, 8, 1, 1, 0)
            sprite.box(11, 8, 1, 1, 0)
            let y = frame == 0 ? 5 : (frame == 1 ? 3 : 6)
            sprite.oval(3, y, 3, 3, 0)
            sprite.oval(9, y, 3, 3, 0)
            sprite.box(4, y + 1, 1, 1, 3)
            sprite.box(10, y + 1, 1, 1, 3)
            return sprite
        }
        let source = idle(1)
        var sprite = PixelSprite(width: 16, height: 12)
        for y in 0..<12 {
            for x in 0..<16 where source.pixels[y][x] >= 0 {
                let targetX = frame == 1 ? 15 - x : (frame == 0 ? y + 2 : 13 - y)
                let targetY = frame == 1 ? 11 - y : (frame == 0 ? 13 - x : x - 2)
                sprite.box(targetX, targetY, 1, 1, source.pixels[y][x])
            }
        }
        return sprite
    }

}

public func brathSprite(_ pose: BrathPose) -> PixelSprite {
    let art = SpriteArt()
    switch pose.atFrame(pose.frame) {
    case .lookLeft, .lookRight, .ear, .sniff, .crouch, .airborne, .walk: return BrathPixelArt.sprite(pose.atFrame(pose.frame))
    case .run(let frame): return art.run(frame)
    case .hop(let frame): return art.hop(frame)
    case .eat(let frame): return art.eat(frame)
    case .squint: return art.hamster(.snap)
    case .idle(let frame): return art.idle(frame)
    case .play(let kind, let frame): return art.play(kind, frame)
    case .lie: return art.lying(closed: false)
    case .fallAsleep(let frame): return art.fallingAsleep(frame)
    case .sleep(let frame): return art.lying(closed: true, breathing: frame == 1)
    case .wake(let frame): return art.waking(frame)
    }
}

public func render(_ sprite: PixelSprite, scale: CGFloat) -> CGImage {
    precondition(scale.isFinite && scale > 0, "Масштаб должен быть положительным")
    let width = Int(ceil(CGFloat(sprite.pixels[0].count * 2) * scale))
    let height = Int(ceil(CGFloat(sprite.pixels.count * 2) * scale))
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setShouldAntialias(false)
    context.translateBy(x: 0, y: CGFloat(height))
    context.scaleBy(x: scale, y: -scale)
    let palette: [NSColor] = [color(0x87583E), color(0xB87543), color(0xE2A260), color(0xF5C788), color(0xFFE6B8), color(0x302325), color(0xFFF5DD), color(0xE79F86), color(0xCC884F), color(0xF4F6F8)]
    for (row, line) in sprite.pixels.enumerated() {
        for (col, ink) in line.enumerated() where ink >= 0 {
            context.setFillColor(palette[ink].cgColor)
            context.fill(CGRect(x: col * 2, y: row * 2, width: 2, height: 2))
        }
    }
    return context.makeImage()!
}
