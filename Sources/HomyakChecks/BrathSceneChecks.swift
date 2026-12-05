import AppKit
import BrathArt
import BrathApp
import BrathCore
import BrathProtocol

func brathRefinementChecks() {
    let idle = brathSprite(.idle(frame: 0)).pixels
    for pose: BrathPose in [.lookLeft, .lookRight, .ear, .sniff(frame: 0), .sniff(frame: 1)] {
        let pixels = brathSprite(pose).pixels
        let differences = zip(idle.flatMap { $0 }, pixels.flatMap { $0 }).filter { $0 != $1 }.count
        check(differences > 0 && differences <= 12, "\(pose): от 1 до 12 изменённых клеток относительно принятого idle")
    }
    for (pose, shift): (BrathPose, Int) in [(.crouch, 1), (.airborne, -1)] {
        let pixels = brathSprite(pose).pixels
        for y in 0...4 where y + shift >= 0 {
            expectEqual(pixels[y + shift], idle[y])
        }
    }
    for large in [false, true] {
        let rows = large ? ["sssss", "...s.", "..s..", ".s...", "sssss"] : ["ssss", "..s.", ".s..", "ssss"]
        expectEqual(BrathPixelArt.glyph(large: large).pixels, rows.map { $0.map { $0 == "s" ? 9 : -1 } })
    }
    for offset in [0.0, -0.000000000001] {
        for reduced in [false, true] {
            var previous: BrathScene?
            var changes = 0
            for step in 0..<100 {
                let scene = BrathRoutine.sleep.scene(elapsed: Double(step) / 10 + offset, reduceMotion: reduced)
                if scene != previous { changes += 1 }
                previous = scene
                for letter in scene.letters {
                    expectEqual(letter.x.truncatingRemainder(dividingBy: 2), 0)
                    expectEqual(letter.y.truncatingRemainder(dividingBy: 2), 0)
                }
            }
            check(changes <= (reduced ? 1 : 40), "Сон обновляет видимое не чаще 4 Гц, без движения один раз")
        }
    }
    var idleChanges = 0
    var previousIdle: BrathScene?
    for step in 0..<100 {
        let scene = BrathRoutine.idle.scene(elapsed: Double(step) / 10)
        if scene != previousIdle { idleChanges += 1 }
        previousIdle = scene
    }
    expectEqual(idleChanges, 5)
    let notch = CGRect(x: -185, y: 0, width: 185, height: 32)
    for reduced in [false, true] {
        for step in 0...120 {
            let scene = BrathRoutine.sleep.scene(elapsed: Double(step) / 20, reduceMotion: reduced)
            let frame = scene.spriteFrame(notchMaxX: 0, height: 32)
            let ink = BrathFrames.bounds(scene.pose)
            let body = CGRect(x: frame.minX + 32 - ink.maxX, y: frame.minY + ink.minY, width: ink.width, height: ink.height)
            let shape = BrathGeometry.shadePath(notch: notch, extent: 56)
            for letter in scene.letters {
                let rect = CGRect(x: letter.x, y: letter.y, width: letter.size, height: letter.size)
                check(!rect.intersects(body), "Буква сна не перекрывает голову и тело")
                check(rect.minX > body.maxX && rect.minY < body.minY, "Буква рождается и летит выше и правее головы")
                expectEqual(letter.size, letter.large ? 10 : 8)
                for x in [rect.minX, rect.maxX - 0.01] {
                    for y in [rect.minY, rect.maxY - 0.01] {
                        check(shape.contains(CGPoint(x: x, y: y)), "Буква целиком внутри шторки 56")
                    }
                }
            }
        }
    }
    for routine: BrathRoutine in [.hide, .burrow] {
        let duration = routine == .hide ? 0.3 : 0.4
        for step in 0...8 {
            let t = duration * Double(step) / 8
            let scene = routine.scene(elapsed: t)
            let right = scene.centerX + BrathFrames.bounds(scene.pose).width / 2
            expectEqual(scene.extent, max(-24, right + 8))
            if step == 0 { check(scene.extent >= 38, "Ныряние начинается с открытой шторкой") }
            if step == 8 { expectEqual(scene.extent, -24) }
        }
    }
    for time in [3.4, 3.6, 3.8] {
        let nose = BrathRoutine.burrow.scene(elapsed: time)
        expectEqual(nose.centerX + BrathFrames.bounds(nose.pose).width / 2, 6)
        expectEqual(nose.pose, .walk(frame: 0))
    }
}

func brathShadeChecks() {
    for width: CGFloat in [80, 100, 185, 240] {
        let notch = CGRect(x: 0, y: 0, width: width, height: 32)
        var signature: [CGPathElementType]?
        for extent: CGFloat in [-24, 0, 12, 20, 41.5, 56, 84] {
            let path = BrathGeometry.shadePath(notch: notch, extent: extent)
            var types: [CGPathElementType] = []
            path.applyWithBlock { types.append($0.pointee.type) }
            if let signature { expectEqual(types, signature) } else { signature = types }
            var leftClear = true
            var hiddenContained = true
            for y in stride(from: -1.0, through: 33, by: 0.5) {
                for x in stride(from: -1.0, through: Double(width + 92), by: 0.5) {
                    let point = CGPoint(x: x, y: y)
                    if path.contains(point) {
                        if x <= 30 { leftClear = false }
                        if extent == -24 && (x < 0 || x > width || y < 0 || y > 32) { hiddenContained = false }
                    }
                }
            }
            check(leftClear, "Левый угол физического выреза не закрашен")
            check(hiddenContained, "Норка целиком внутри выреза, сетка 0,5 точки")
        }
        let r = width + 41.5
        let path = BrathGeometry.shadePath(notch: notch, extent: 41.5)
        check(path.contains(CGPoint(x: r + 1.5, y: 0.4)), "Верхнее ушко не обрезано")
        check(!path.contains(CGPoint(x: r + 1.5, y: 4)), "Верхний переход вогнутый")
        check(!path.contains(CGPoint(x: r - 1, y: 31)), "Нижний внешний угол мягкий")
        check(path.contains(CGPoint(x: r - 14, y: 31)), "Низ шторки сохранён")
        check(path.contains(CGPoint(x: r - 1, y: 16)), "Вертикальный край сохранён")
    }
}
