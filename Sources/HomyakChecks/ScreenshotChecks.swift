import AppKit
import ScreenshotModule
import HomyakCore
import Carbon.HIToolbox

private func shotFixture(width: Int = 100, height: Int = 80) throws -> CGImage {
    var bytes = [UInt8](repeating: 255, count: width * height * 4)
    for y in 0..<height {
        for x in 0..<width {
            let i = (y * width + x) * 4
            bytes[i] = UInt8((x * 13 + y * 7) % 241)
            bytes[i + 1] = UInt8((y * 17 + x * 3) % 239)
            bytes[i + 2] = UInt8((x + y * 5) % 233)
        }
    }
    let provider = try require(CGDataProvider(data: Data(bytes) as CFData))
    return try require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
}

private func shotPixel(_ rep: NSBitmapImageRep, x: Int, y: Int) -> [UInt8] {
    guard let bytes = rep.bitmapData else { return [] }
    let i = y * rep.bytesPerRow + x * 4
    return Array(UnsafeBufferPointer(start: bytes + i, count: 4))
}

@MainActor func screenshotChecks() throws {
    screenshotSelectionZoneChecks()
    let epoch = Date(timeIntervalSince1970: 0), zone = try require(TimeZone(secondsFromGMT: 7200))
    let name = ShotFiles.filename(date: epoch, timeZone: zone)
    expectEqual(name, "Screenshot-1970-01-01-02-00-00.png")
    check(name.unicodeScalars.allSatisfy { $0.isASCII })
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.calendar = Calendar(identifier: .gregorian)
    formatter.timeZone = .current; formatter.dateFormat = "yyyy-MM-dd-HH-mm-ss"
    expectEqual(ShotFiles.filename(date: epoch), "Screenshot-" + formatter.string(from: epoch) + ".png")
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("homyak-shots-check-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let first = try ShotFiles.save(Data([1, 2, 3]), directory: folder, date: epoch)
    let second = try ShotFiles.save(Data([4, 5]), directory: folder, date: epoch)
    let third = try ShotFiles.save(Data([6]), directory: folder, date: epoch)
    expectEqual(first.lastPathComponent, ShotFiles.filename(date: epoch))
    expectEqual(second.lastPathComponent, String(first.lastPathComponent.dropLast(4)) + "-2.png")
    expectEqual(third.lastPathComponent, String(first.lastPathComponent.dropLast(4)) + "-3.png")
    expectEqual(try Data(contentsOf: first), Data([1, 2, 3]))
    expectEqual(try Data(contentsOf: second), Data([4, 5]))
    let bounds = CGRect(x: 0, y: 0, width: 50, height: 40)
    for scale: CGFloat in [1, 2] {
        let r = ShotGeometry.selection(from: CGPoint(x: 45, y: 38), to: CGPoint(x: 60, y: 60), bounds: bounds, scale: scale)
        expectEqual(r, CGRect(x: 45, y: 38, width: 5, height: 2))
        expectEqual(ShotGeometry.pixels(r, bounds: bounds, scale: scale), CGRect(x: 45 * scale, y: 0, width: 5 * scale, height: 2 * scale))
        expectEqual(ShotGeometry.selection(from: .zero, to: .zero, bounds: bounds, scale: scale), .zero)
        let tiny = ShotGeometry.selection(from: CGPoint(x: 1, y: 1), to: CGPoint(x: 1.01, y: 1.01), bounds: bounds, scale: scale)
        expectEqual(tiny.size, CGSize(width: 1 / scale, height: 1 / scale))
        let start = CGRect(x: 10, y: 10, width: 20, height: 15)
        for h in ShotHandle.allCases {
            for p in [CGPoint(x: -100, y: -100), CGPoint(x: 200, y: 200)] {
                let r = ShotGeometry.resize(start, handle: h, to: p, bounds: bounds, scale: scale)
                check(r.minX >= 0 && r.minY >= 0 && r.maxX <= 50 && r.maxY <= 40)
                check(r.width >= 1 / scale && r.height >= 1 / scale)
            }
        }
        expectEqual(ShotGeometry.move(start, delta: CGPoint(x: 999, y: -999), bounds: bounds, scale: scale), CGRect(x: 30, y: 0, width: 20, height: 15))
    }
    let original = try shotFixture()
    try screenshotWorkflowChecks(image: original)
    for scale: CGFloat in [1, 2] {
        for background: NSColor in [.clear, .white, .black] {
            let rep = try require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(200 * scale), pixelsHigh: Int(60 * scale), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            rep.size = CGSize(width: 200, height: 60)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = try require(NSGraphicsContext(bitmapImageRep: rep))
            background.setFill(); CGRect(x: 0, y: 0, width: 200, height: 60).fill(using: .copy)
            ShotRenderer.drawAnnotations([ShotAnnotation(tool: .text, points: [CGPoint(x: 12, y: 16)], color: .red, text: "Согласовать")])
            NSGraphicsContext.restoreGraphicsState()
            var solid = 0, softShadow = 0, paleEdge = 0
            for y in 0..<rep.pixelsHigh {
                for x in 0..<rep.pixelsWide {
                    let pixel = try require(rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                    if pixel.alphaComponent > 0.95 && pixel.redComponent > 0.95 && max(pixel.greenComponent, pixel.blueComponent) < 0.02 { solid += 1 }
                    if background == .clear && pixel.alphaComponent > 0.02 && pixel.alphaComponent < 0.5 && pixel.redComponent < 0.1 { softShadow += 1 }
                    if background != .white && pixel.alphaComponent > 0.02 && max(pixel.greenComponent, pixel.blueComponent) > 0.05 { paleEdge += 1 }
                }
            }
            check(solid > 50, "text has a solid selected-color fill on light and dark backgrounds at both scales")
            check(paleEdge == 0, "red text has no pale outline or extra contour")
            if background == .clear { check(softShadow > 20, "text has a soft shadow beyond its solid fill") }
        }
    }
    let before = try ShotRenderer.bitmap(original)
    let privacy = CGRect(x: 20, y: 12, width: 43, height: 35)
    let sanitized = try ShotRenderer.pixelated(original, regions: [privacy], blockSize: 18)
    let after = try ShotRenderer.bitmap(sanitized)
    for y in 0..<80 {
        for x in 0..<100 {
            let a = shotPixel(before, x: x, y: y), b = shotPixel(after, x: x, y: y)
            if privacy.contains(CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)) { check(a != b, "redaction retained source pixel") }
            else { check(a == b, "redaction changed outside region") }
        }
    }
    let blackBytes = Data(repeating: 0, count: 32 * 32 * 4)
    let blackProvider = try require(CGDataProvider(data: blackBytes as CFData))
    let blackImage = try require(CGImage(width: 32, height: 32, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 128, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: blackProvider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    let doubleBlur = try ShotRenderer.bitmap(ShotRenderer.pixelated(blackImage, regions: [CGRect(x: 0, y: 0, width: 24, height: 24), CGRect(x: 0, y: 0, width: 24, height: 24), CGRect(x: 8, y: 8, width: 24, height: 24)], blockSize: 18))
    for y in 0..<32 {
        for x in 0..<32 where (x < 24 && y < 24) || (x >= 8 && y >= 8) {
            check(Array(shotPixel(doubleBlur, x: x, y: y).prefix(3)) != [0, 0, 0], "overlapping redaction restored source")
        }
    }
    let crop = CGRect(x: 10, y: 10, width: 20, height: 15)
    let state = ShotState(selection: crop)
    let result = try ShotRenderer.result(original, state: state, size: bounds.size, scale: 2)
    expectEqual(result.width, 40); expectEqual(result.height, 30)
    let cropped = try ShotRenderer.bitmap(result)
    for y in 0..<30 {
        for x in 0..<40 { check(shotPixel(cropped, x: x, y: y) == shotPixel(before, x: x + 20, y: y + 30), "crop orientation or scale") }
    }
    let topEdge = try ShotRenderer.result(original, state: ShotState(selection: CGRect(x: 45, y: 38, width: 5, height: 2)), size: bounds.size, scale: 2)
    expectEqual(topEdge.width, 10); expectEqual(topEdge.height, 4)
    expectEqual(shotPixel(try ShotRenderer.bitmap(topEdge), x: 0, y: 0), shotPixel(before, x: 90, y: 0))
    let oneX = try ShotRenderer.result(original, state: ShotState(selection: CGRect(x: 90, y: 75, width: 10, height: 5)), size: CGSize(width: 100, height: 80), scale: 1)
    expectEqual(oneX.width, 10); expectEqual(oneX.height, 5)
    let rectangle = ShotAnnotation(tool: .rectangle, points: [CGPoint(x: 12, y: 12), CGPoint(x: 25, y: 20)], color: .red, width: 2)
    let annotated = try ShotRenderer.result(original, state: ShotState(selection: crop, annotations: [rectangle]), size: bounds.size, scale: 2)
    let annotatedPixels = try ShotRenderer.bitmap(annotated)
    let red = shotPixel(annotatedPixels, x: 14, y: 10)
    check(red[0] > 240 && red[1] < 10 && red[2] < 10, "annotation at expected position")
    expectEqual(shotPixel(annotatedPixels, x: 36, y: 25), shotPixel(cropped, x: 36, y: 25))
    let blur = ShotAnnotation(tool: .blur, points: [CGPoint(x: 13, y: 13), CGPoint(x: 20, y: 18)])
    let blurredResult = try ShotRenderer.result(original, state: ShotState(selection: crop, annotations: [blur]), size: bounds.size, scale: 2)
    let blurPixels = try ShotRenderer.bitmap(blurredResult)
    check(shotPixel(blurPixels, x: 8, y: 18) != shotPixel(cropped, x: 8, y: 18), "logical blur maps to result")
    expectEqual(shotPixel(blurPixels, x: 36, y: 25), shotPixel(cropped, x: 36, y: 25))
    for scale: CGFloat in [1, 2] {
        let width = 32, height = 32
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for i in stride(from: 0, to: pixels.count, by: 4) { pixels[i + 3] = 255 }
        func image(_ pixels: [UInt8]) throws -> CGImage {
            let provider = try require(CGDataProvider(data: Data(pixels) as CFData))
            return try require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        }
        let baseline = try image(pixels)
        let outside = (16 * width + 16) * 4
        pixels[outside] = 255; pixels[outside + 1] = 255; pixels[outside + 2] = 255
        let brightOutside = try image(pixels)
        let screen = CGRect(x: 0, y: 0, width: 32 / scale, height: 32 / scale)
        let originalFrame = CGRect(x: 8 / scale, y: 8 / scale, width: 16 / scale, height: 16 / scale)
        let finalFrame = ShotGeometry.resize(originalFrame, handle: .right, to: CGPoint(x: 16 / scale, y: 16 / scale), bounds: screen, scale: scale)
        let redaction = ShotAnnotation(tool: .blur, points: [CGPoint(x: 15 / scale, y: 14 / scale), CGPoint(x: 17 / scale, y: 16 / scale)])
        let resized = ShotState(selection: finalFrame, annotations: [redaction])
        let a = try ShotRenderer.bitmap(ShotRenderer.result(baseline, state: resized, size: screen.size, scale: scale))
        let b = try ShotRenderer.bitmap(ShotRenderer.result(brightOutside, state: resized, size: screen.size, scale: scale))
        for y in 0..<a.pixelsHigh {
            for x in 0..<a.pixelsWide { expectEqual(shotPixel(a, x: x, y: y), shotPixel(b, x: x, y: y)) }
        }
        let preview = try ShotRenderer.bitmap(ShotRenderer.sanitized(brightOutside, state: resized, size: screen.size, scale: scale))
        for y in 0..<a.pixelsHigh {
            for x in 0..<a.pixelsWide { expectEqual(shotPixel(a, x: x, y: y), shotPixel(preview, x: x, y: y)) }
        }
    }
    var prepareCalls = 0, copyCalls = 0, hidden = 0
    var closed: [Bool] = [], errors: [String] = []
    var prepareFails = false, copySucceeds = false
    let session = ShotSession(prepare: {
        prepareCalls += 1
        if prepareFails { throw CheckFailure() }
        return Data([1, 2, 3])
    }, copy: { data, transient in
        check(!transient)
        copyCalls += 1; expectEqual(data, Data([1, 2, 3])); return copySucceeds
    }, changeCount: { copyCalls }, contains: { _ in true })
    session.onHide = { hidden += 1 }
    session.onClose = { closed.append($0) }
    session.onFailure = { errors.append($0) }
    var reactivations: [UUID] = []
    session.onReactivate = { reactivations.append($0) }
    let captureID = session.startCapture()
    session.deactivate(); session.deactivate()
    expectEqual(session.captureID, captureID)
    check(session.completeCapture(captureID)); check(!session.completeCapture(captureID))
    let cancelledID = session.startCapture()
    session.cancelCapture(); check(!session.completeCapture(cancelledID))
    session.begin(); session.deactivate()
    check(session.isOpen && !session.isSuspended); expectEqual(prepareCalls, 0); expectEqual(copyCalls, 0)
    expectEqual(hidden, 0); expectEqual(closed, []); expectEqual(reactivations.count, 1)
    session.checkActivation(try require(reactivations.last), isActive: true, at: 0)
    session.suspend(reason: .displaySleep)
    check(!session.isOpen); expectEqual(hidden, 1); expectEqual(closed, [false])
    session.begin(); session.selected(); prepareFails = true
    let preparationFailure = try require(session.finish())
    check(preparationFailure.data == nil); check(session.isOpen); expectEqual(copyCalls, 0)
    expectEqual(errors.last, "Не удалось скопировать в буфер"); expectEqual(closed, [false])
    prepareFails = false
    let copyFailure = try require(session.finish())
    check(copyFailure.data != nil); check(!copyFailure.copied); check(session.isOpen)
    expectEqual(copyCalls, 1); expectEqual(closed, [false])
    let savedURL = URL(fileURLWithPath: "/tmp/Screenshot-test.png")
    let failedCopySavedFile = try require(copyFailure.message(file: .success(savedURL)))
    check(failedCopySavedFile.contains("Файл записан: Screenshot-test.png"))
    check(failedCopySavedFile.contains("Не удалось скопировать в буфер"))
    check(!failedCopySavedFile.contains("Сохранено"))
    let failedBoth = try require(copyFailure.message(file: .failure(CheckFailure())))
    check(failedBoth.contains("Не удалось сохранить")); check(failedBoth.contains("Не удалось скопировать в буфер"))
    let previousCopyCalls = copyCalls
    session.deactivate()
    check(session.isOpen && !session.isSuspended); expectEqual(closed, [false]); expectEqual(hidden, 1)
    expectEqual(copyCalls, previousCopyCalls)
    session.checkActivation(try require(reactivations.last), isActive: true, at: 1)
    session.suspend(reason: .sessionInactive)
    check(session.isOpen && session.isSuspended); expectEqual(closed, [false]); expectEqual(hidden, 2)
    let suspendedCalls = copyCalls
    session.deactivate(); expectEqual(copyCalls, suspendedCalls)
    check(session.resume()); check(!session.isSuspended); check(!session.resume())
    copySucceeds = true
    let retried = try require(session.finish())
    check(retried.copied); check(!session.isOpen); expectEqual(closed, [false, true])
    check(try require(retried.message(file: .success(savedURL))).contains("Сохранено: Screenshot-test.png"))
    let copiedFailedFile = try require(retried.message(file: .failure(CheckFailure())))
    check(copiedFailedFile.contains("Не удалось сохранить")); check(copiedFailedFile.contains("Скопировано в буфер"))
    session.begin(); session.selected(); session.deactivate()
    check(session.isOpen && !session.isSuspended); expectEqual(closed, [false, true])
    expectEqual(hidden, 2)
    session.checkActivation(try require(reactivations.last), isActive: true, at: 2)
    session.suspend(reason: .displayDisconnected)
    check(!session.isOpen); expectEqual(closed, [false, true, false])
    try screenshotModalChecks(image: original)
    try screenshotToolbarAndHistoryChecks(image: original)
    let history = ShotHistory(state)
    expectEqual(history.nextNumber, 1)
    var next = state
    next.annotations.append(ShotAnnotation(tool: .number, points: [.zero], number: history.nextNumber))
    history.commit(next); expectEqual(history.nextNumber, 2)
    next.annotations.append(ShotAnnotation(tool: .number, points: [.zero], number: history.nextNumber))
    history.commit(next); expectEqual(history.nextNumber, 3)
    history.undo(); expectEqual(history.nextNumber, 2); check(history.canRedo)
    history.redo(); expectEqual(history.nextNumber, 3)
    history.undo(); history.commit(state); check(!history.canRedo)
    for end in [CGPoint(x: 10, y: 0), CGPoint(x: -10, y: 0), CGPoint(x: 0, y: 10), CGPoint(x: 0, y: -10), CGPoint(x: -10, y: 15)] {
        let head = ShotGeometry.arrowHead(from: .zero, to: end, width: 3)
        expectEqual(head[1], end)
        for p in [head[0], head[2]] { check((p.x - end.x) * end.x + (p.y - end.y) * end.y < 0, "arrow points backwards") }
        let cross0 = end.x * (head[0].y - end.y) - end.y * (head[0].x - end.x)
        let cross2 = end.x * (head[2].y - end.y) - end.y * (head[2].x - end.x)
        check(cross0 * cross2 < 0, "arrow wings straddle direction")
    }
    let item = ShotRenderer.pasteboardItem(png: try ShotRenderer.png(result))
    expectEqual(item.types, [.png]); check(!item.types.map(\.rawValue).contains("local.pult.own"))
    let permission = ShotPermission()
    var requests = 0
    for _ in 0..<4 { check(!permission.check(preflight: { false }, request: { requests += 1 })) }
    expectEqual(requests, 1)
    check(permission.check(preflight: { true }, request: { requests += 1 }))
    check(!permission.check(preflight: { false }, request: { requests += 1 }))
    expectEqual(requests, 1)
}

private func screenshotSelectionZoneChecks() {
    let selection = CGRect(x: 100, y: 100, width: 200, height: 160)
    for handle in ShotHandle.allCases {
        let point = handle.point(in: selection)
        expectEqual(ShotGeometry.selectionZone(at: point, in: selection), .handle(handle))
        for dx: CGFloat in [-7, 7] {
            for dy: CGFloat in [-7, 7] {
                expectEqual(ShotGeometry.selectionZone(at: CGPoint(x: point.x + dx, y: point.y + dy), in: selection), .handle(handle))
            }
        }
    }
    expectEqual(ShotGeometry.selectionZone(at: CGPoint(x: 200, y: 180), in: selection), .inside)
    expectEqual(ShotGeometry.selectionZone(at: CGPoint(x: 50, y: 180), in: selection), .outside)
    expectEqual(ShotGeometry.selectionZone(at: CGPoint(x: 92.99, y: 180), in: selection), .outside)
    expectEqual(ShotGeometry.selectionZone(at: CGPoint(x: 107.01, y: 180), in: selection), .inside)
    expectEqual(ShotGeometry.selectionZone(at: CGPoint(x: 100, y: 130), in: selection), .inside)
    expectEqual(ShotGeometry.selectionZone(at: .zero, in: .zero), .outside)
    let tiny = CGRect(x: 100, y: 100, width: 4, height: 4)
    expectEqual(ShotGeometry.selectionZone(at: CGPoint(x: 102, y: 102), in: tiny), .handle(.bottomLeft))
}
