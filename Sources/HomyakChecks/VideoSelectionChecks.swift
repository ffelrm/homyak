import AppKit
import CoreGraphics
import ScreenshotModule

@MainActor func videoSelectionChecks() throws {
    let visible = CGRect(x: 0, y: 80, width: 1512, height: 877)
    let normal = CGRect(x: 300, y: 300, width: 640, height: 360)
    let placed = VideoControlsPlacement.frame(selection: normal, visibleFrame: visible)
    expectEqual(placed.midX, normal.midX)
    let edge = CGRect(x: 300, y: 80, width: 640, height: 360)
    let inside = VideoControlsPlacement.frame(selection: edge, visibleFrame: visible)
    check(edge.contains(inside))
    let full = CGRect(x: 0, y: 0, width: 1512, height: 982)
    check(visible.contains(VideoControlsPlacement.frame(selection: full, visibleFrame: visible)))
    let negative = CGRect(x: -1920, y: -200, width: 1920, height: 1080)
    let negativeArea = CGRect(x: -1600, y: -190, width: 640, height: 360)
    check(negative.contains(VideoControlsPlacement.frame(selection: negativeArea, visibleFrame: negative)))
    check(negativeArea.contains(VideoControlsPlacement.frame(selection: negativeArea, visibleFrame: negative)))
    let controls = VideoControlsView()
    expectEqual(normal.minY - (placed.minY + controls.capsuleFrame.maxY), 16)
    expectEqual(inside.minY + controls.capsuleFrame.minY - edge.minY, 16)
    controls.update(.recording(elapsed: 12, microphone: true, audioFailure: nil))
    let action = try require(controls.subviews.compactMap { $0 as? NSButton }.first { $0.title == "Стоп" })
    let status = try require(controls.subviews.compactMap { $0 as? NSTextField }.first)
    let ring = VoiceAuraPlacement.ring(around: controls.microphoneFrame)
    check(controls.bounds.contains(ring))
    check(!ring.intersects(action.frame))
    check(!ring.intersects(status.frame))
    expectEqual(ring.size, CGSize(width: 72, height: 72))
    expectEqual(ring.midX, controls.microphoneFrame.midX)
    expectEqual(ring.midY, controls.microphoneFrame.midY)
    expectEqual(ring.maxY - controls.capsuleFrame.maxY, 12)
    for selection in [normal, edge, full, negativeArea] {
        let screen = selection == negativeArea ? negative : visible
        let panel = VideoControlsPlacement.frame(selection: selection, visibleFrame: screen)
        let onScreen = ring.offsetBy(dx: panel.minX, dy: panel.minY)
        check(screen.contains(onScreen))
        if panel.minY + controls.capsuleFrame.maxY < selection.minY { check(!onScreen.intersects(selection)) }
        else { check(selection.contains(onScreen)) }
    }
    controls.update(.saving)
    check(controls.subviews.compactMap { $0 as? NSButton }.allSatisfy { !$0.isEnabled })
    expectEqual(status.stringValue, VideoText.saving)
    controls.update(.starting)
    expectEqual(status.stringValue, "Запускаю…")
    check(action.isEnabled)
    controls.update(.recording(elapsed: 12, microphone: false, audioFailure: "нет доступа"))
    let mic = try require(controls.subviews.compactMap { $0 as? NSButton }.first { $0 !== action })
    check(!mic.isEnabled)
    expectEqual(mic.toolTip, "Звук отключён: нет доступа")

    let main = (frame: CGRect(x: 0, y: 0, width: 1512, height: 982), displayID: CGDirectDisplayID(1))
    let side = (frame: CGRect(x: 1512, y: 0, width: 1920, height: 1080), displayID: CGDirectDisplayID(2))
    var m = VideoSelectionModel(screens: [main, side])
    expectEqual(m.confirm(), nil); expectEqual(m.microphone, false)
    m.mouseDown(at: CGPoint(x: 2000, y: 500)); m.mouseUp(at: CGPoint(x: 2003, y: 502))
    expectEqual(m.confirm(), VideoSelectionResult(rect: side.frame, screenFrame: side.frame, displayID: 2, microphone: false))
    m = VideoSelectionModel(screens: [main, side])
    m.mouseDown(at: CGPoint(x: 10, y: 10)); m.mouseDragged(to: CGPoint(x: 410, y: 310)); m.mouseUp(at: CGPoint(x: 410, y: 310)); m.microphone = true
    expectEqual(m.confirm(), VideoSelectionResult(rect: CGRect(x: 10, y: 10, width: 400, height: 300), screenFrame: main.frame, displayID: 1, microphone: true))
    m = VideoSelectionModel(screens: [main, side])
    m.mouseDown(at: CGPoint(x: 1400, y: 100)); m.mouseDragged(to: CGPoint(x: 1700, y: 200)); m.mouseUp(at: CGPoint(x: 1700, y: 200))
    expectEqual(m.confirm()?.rect.maxX, 1512)

    m = VideoSelectionModel(screens: [main, side])
    m.mouseDragged(to: CGPoint(x: 100, y: 100)); m.mouseUp(at: CGPoint(x: 100, y: 100))
    expectEqual(m.confirm(), nil)
    m.mouseDown(at: CGPoint(x: -10, y: -10)); m.mouseUp(at: CGPoint(x: 100, y: 100))
    expectEqual(m.confirm(), nil)
    m.mouseDown(at: CGPoint(x: 410, y: 310)); m.mouseDragged(to: CGPoint(x: 10, y: 10))
    expectEqual(m.rect, CGRect(x: 10, y: 10, width: 400, height: 300))
    expectEqual(m.confirm(), nil)
    m.mouseUp(at: CGPoint(x: 110, y: 110))
    expectEqual(m.confirm()?.rect, CGRect(x: 110, y: 110, width: 300, height: 200))

    for size in [CGSize(width: 15, height: 100), CGSize(width: 100, height: 15), .zero] {
        m = VideoSelectionModel(screens: [main])
        m.mouseDown(at: CGPoint(x: 100, y: 100))
        m.mouseUp(at: CGPoint(x: 100 + size.width, y: 100 + size.height))
        expectEqual(m.confirm()?.rect, main.frame)
    }
    m = VideoSelectionModel(screens: [main])
    m.mouseDown(at: CGPoint(x: 100, y: 100)); m.mouseUp(at: CGPoint(x: 116, y: 116))
    expectEqual(m.confirm()?.rect, CGRect(x: 100, y: 100, width: 16, height: 16))

    let offset = (frame: CGRect(x: -1920, y: 982, width: 1920, height: 1080), displayID: CGDirectDisplayID(3))
    m = VideoSelectionModel(screens: [main, offset])
    m.mouseDown(at: CGPoint(x: -1800.5, y: 1100.5)); m.mouseUp(at: CGPoint(x: -1500.5, y: 1300.5))
    expectEqual(m.confirm(), VideoSelectionResult(rect: CGRect(x: -1801, y: 1100, width: 301, height: 201), screenFrame: offset.frame, displayID: 3, microphone: false))

    let original = CGRect(x: 100, y: 100, width: 400, height: 300)
    func selected() -> VideoSelectionModel {
        var model = VideoSelectionModel(screens: [main, side])
        model.mouseDown(at: original.origin); model.mouseUp(at: CGPoint(x: original.maxX, y: original.maxY))
        return model
    }
    m = selected(); m.microphone = true
    m.mouseDown(at: CGPoint(x: 200, y: 200)); m.mouseDragged(to: CGPoint(x: 250, y: 240)); m.mouseUp(at: CGPoint(x: 250, y: 240))
    expectEqual(m.confirm()?.rect, CGRect(x: 150, y: 140, width: 400, height: 300))
    expectEqual(m.confirm()?.microphone, true)
    m.mouseDown(at: CGPoint(x: 250, y: 240)); m.mouseUp(at: CGPoint(x: 4000, y: -1000))
    expectEqual(m.confirm()?.rect, CGRect(x: 1112, y: 0, width: 400, height: 300))
    expectEqual(m.confirm()?.displayID, 1)

    for handle in ShotHandle.allCases {
        m = selected()
        let start = handle.point(in: original)
        let end = CGPoint(x: start.x + 20, y: start.y + 20)
        m.mouseDown(at: start); m.mouseDragged(to: end); m.mouseUp(at: end)
        expectEqual(m.confirm()?.rect, ShotGeometry.resize(original, handle: handle, to: end, bounds: main.frame, scale: 1))
    }
    m = selected()
    m.mouseDown(at: CGPoint(x: 500, y: 250)); m.mouseUp(at: CGPoint(x: 3000, y: 250))
    expectEqual(m.confirm()?.rect, CGRect(x: 100, y: 100, width: 1412, height: 300))
    m = selected()
    m.mouseDown(at: CGPoint(x: 500, y: 250)); m.mouseUp(at: CGPoint(x: 101, y: 250))
    expectEqual(m.confirm()?.rect, CGRect(x: 100, y: 100, width: 16, height: 300))

    m = selected()
    m.mouseDown(at: CGPoint(x: 2000, y: 500)); m.mouseUp(at: CGPoint(x: 2000, y: 500))
    expectEqual(m.confirm()?.screenFrame, side.frame)
    expectEqual(m.confirm()?.displayID, 2)
    expectEqual(VideoSelectionModel(screens: []).confirm(), nil)
}
