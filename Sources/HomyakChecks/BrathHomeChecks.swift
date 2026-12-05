import AppKit
import BrathApp
import BrathArt
import BrathCore

@MainActor
func brathHomeChecks() throws {
    let builtIn = CGRect(x: 0, y: 0, width: 1728, height: 1117)
    let external = CGRect(x: -2560, y: 0, width: 2560, height: 1440)
    let notch = CGRect(x: 771.5, y: 1085, width: 185, height: 32)
    expectEqual(BrathDirector.home(screens: []), .menuBar)
    expectEqual(BrathDirector.home(screens: [(external, nil)]), .menuBar)
    expectEqual(BrathDirector.home(screens: [(builtIn, notch)]), .notch(notch))
    expectEqual(BrathDirector.home(screens: [(external, nil), (builtIn, notch)]), .notch(notch))
    expectEqual(BrathDirector.home(screens: [(builtIn, notch), (external, nil)]), .notch(notch))
    expectEqual(BrathDirector.home(screens: [(external, notch), (builtIn, .zero)]), .menuBar)
    check(BrathPresence.notch(frame: external, left: nil, right: nil) == nil)
    check(BrathPresence.notch(frame: builtIn, left: CGRect(x: 0, y: 1085, width: 771.5, height: 32), right: nil) == nil)

    for (reported, expected): (CGFloat, CGFloat) in [(40, 32), (32, 32), (30, 30)] {
        let left = CGRect(x: 0, y: builtIn.maxY - reported, width: 771.5, height: reported)
        let right = CGRect(x: 956.5, y: builtIn.maxY - reported, width: 771.5, height: reported)
        let detected = try require(BrathPresence.notch(frame: builtIn, left: left, right: right))
        expectEqual(detected, CGRect(x: 771.5, y: builtIn.maxY - expected, width: 185, height: expected))
        let window = NotchWindow.windowFrame(notch: detected)
        expectEqual(window.maxY, builtIn.maxY)
        expectEqual(window.height, expected)
        let local = CGRect(x: detected.minX - window.minX, y: 0, width: detected.width, height: detected.height)
        for extent: CGFloat in [-24, 0, 20, 41.5, 56, 84] {
            let shape = BrathGeometry.shadePath(notch: local, extent: extent)
            expectEqual(shape.boundingBoxOfPath.minY, 0)
            expectEqual(shape.boundingBoxOfPath.maxY, expected)
        }
        check(NotchWindow.containsWing(location: CGPoint(x: detected.maxX + 10, y: builtIn.maxY - expected + 0.5), notch: detected), "Наведение внутри ограниченной высоты")
        check(!NotchWindow.containsWing(location: CGPoint(x: detected.maxX + 10, y: builtIn.maxY - expected - 0.5), notch: detected), "Ниже ограниченной высоты наведения нет")
    }

    let director = BrathDirector(now: 0, peek: BrathPeek(random: { 0 }))
    _ = director.tick(now: 0, idleSeconds: 0, locked: false)
    check(director.hover(true, at: 1).contains(.hideBehindNotch))
    expectEqual(director.screensChanged(at: 2), [.hide])
    expectEqual(BrathDirector.home(screens: [(external, nil)]), .menuBar)
    check(director.tick(now: 2.5, idleSeconds: 0, locked: false).contains(.peek(.right)))
    expectEqual(director.screensChanged(at: 3), [.hide])
    expectEqual(BrathDirector.home(screens: [(builtIn, notch), (external, nil)]), .notch(notch))
    check(director.tick(now: 5.5, idleSeconds: 0, locked: false).contains(.peek(.right)))
    _ = director.hover(true, at: 9)
    expectEqual(director.screensChanged(at: 9.1), [.hide])
    check(director.tick(now: 9.5, idleSeconds: 0, locked: false).contains(.peek(.right)))
    _ = director.tick(now: 10, idleSeconds: 0, locked: true)
    expectEqual(director.hover(true, at: 11), [])
    expectEqual(director.screensChanged(at: 12), [.hide])
    check(!director.tick(now: 13, idleSeconds: 0, locked: true).contains(.show))

    let menuDirector = BrathDirector(now: 0, peek: BrathPeek(random: { 0.5 }))
    _ = menuDirector.tick(now: 0, idleSeconds: 0, locked: false)
    check(menuDirector.tick(now: 120, idleSeconds: 120, locked: false).contains(.pose(.fallAsleep(frame: 0))))
    check(menuDirector.tick(now: 121, idleSeconds: 121, locked: false).contains(.pose(.sleep(frame: 0))))
    check(menuDirector.tick(now: 122, idleSeconds: 0, locked: false).contains(.pose(.wake(frame: 0))))
    check(menuDirector.handle(.copied, at: 123).contains(.pose(.eat(frame: 0))))
    for pose in [.run(frame: 0), .lie, .fallAsleep(frame: 1), .sleep(frame: 0), .sleep(frame: 1), .wake(frame: 1)] as [BrathPose] {
        let image = StatusFallback.icon(pose: pose)
        expectEqual(max(image.size.width, image.size.height), 18)
        check(image.size.width > 0 && image.size.height > 0)
        check(!image.isTemplate)
        var rect = CGRect(origin: .zero, size: image.size)
        check(image.cgImage(forProposedRect: &rect, context: nil, hints: nil) != nil)
    }
}
