import AppKit
import Metal
import BrathArt

private enum GlowMeasurementError: Error {
    case unavailable(String)
}

private func lowerCorner(_ contour: NSBezierPath) throws -> (CGPoint, CGVector) {
    var points = [NSPoint](repeating: .zero, count: 3)
    var start = CGPoint.zero
    for index in 0..<contour.elementCount {
        switch contour.element(at: index, associatedPoints: &points) {
        case .moveTo, .lineTo: start = points[0]
        case .curveTo:
            let a = points[0], b = points[1], end = points[2]
            if abs(end.y - contour.bounds.maxY) < 0.001, start.y < end.y, start.x < contour.bounds.midX {
                let midpoint = CGPoint(x: start.x * 0.125 + a.x * 0.375 + b.x * 0.375 + end.x * 0.125,
                                       y: start.y * 0.125 + a.y * 0.375 + b.y * 0.375 + end.y * 0.125)
                let dx = 0.75 * (a.x - start.x) + 1.5 * (b.x - a.x) + 0.75 * (end.x - b.x)
                let dy = 0.75 * (a.y - start.y) + 1.5 * (b.y - a.y) + 0.75 * (end.y - b.y)
                let length = hypot(dx, dy)
                guard length > 0 else { throw GlowMeasurementError.unavailable("Касательная угла свечения пуста") }
                return (midpoint, CGVector(dx: -dy / length, dy: dx / length))
            }
            start = end
        default: break
        }
    }
    throw GlowMeasurementError.unavailable("Для замера свечения нужен нижний скруглённый угол")
}

func brathMeasureGlow() throws {
    guard let glow = BrathGlow(device: MTLCreateSystemDefaultDevice() ?? MTLCopyAllDevices().first) else {
        throw GlowMeasurementError.unavailable("Metal недоступен для проверки свечения")
    }
    let contour = NSBezierPath(cgPath: BrathGeometry.shadePath(notch: CGRect(x: 771.5, y: 0, width: 185, height: 32), extent: 41.5))
    var transform = CGAffineTransform(translationX: -414, y: 0)
    let shape = try require(contour.cgPath.copy(using: &transform))
    let origin = CGPoint(x: 414, y: 0)
    let corner = try lowerCorner(contour)
    let probes: [(String, CGPoint, CGVector)] = [
        ("straight", CGPoint(x: 947, y: contour.bounds.maxY), CGVector(dx: 0, dy: 1)),
        ("corner", corner.0, corner.1)
    ]
    let distances = [0, 1, 2, 4, 6, 8, 12]
    for dark in [false, true] {
        var measurements: [String: [String: [Int: [Double]]]] = [:]
        for (name, event, time): (String, Float, Float) in [("eat", 1, 0.45), ("snap", 2, 0.12)] {
            let appearance = try require(NSAppearance(named: dark ? .darkAqua : .aqua))
            var rendered: CGImage?
            appearance.performAsCurrentDrawingAppearance {
                rendered = glow.render(event: event == 1 ? .eat : .snap, shape: shape, size: CGSize(width: 900, height: 90), progress: Double(time))
            }
            let image = try require(rendered)
            guard let data = image.dataProvider?.data else { throw GlowMeasurementError.unavailable("Чтение замера свечения недоступно") }
            let bytes = [UInt8](data as Data)
            for (probe, edge, normal) in probes {
                var profile: [Int: [Double]] = [:]
                for distance in distances {
                    let point = CGPoint(x: edge.x + normal.dx * CGFloat(distance), y: edge.y + normal.dy * CGFloat(distance))
                    let x = (point.x - origin.x) * 2 - 0.5
                    let y = (point.y - origin.y) * 2 - 0.5
                    let left = Int(floor(x)), top = Int(floor(y))
                    guard left >= 0, top >= 0, left + 1 < image.width, top + 1 < image.height else {
                        throw GlowMeasurementError.unavailable("Проба свечения находится за текстурой")
                    }
                    let fx = Double(x - CGFloat(left)), fy = Double(y - CGFloat(top))
                    let rgba = (0..<4).map { channel -> Double in
                        func component(_ col: Int, _ row: Int) -> Double { Double(bytes[row * image.bytesPerRow + col * 4 + channel]) / 255 }
                        let upper = component(left, top) * (1 - fx) + component(left + 1, top) * fx
                        let lower = component(left, top + 1) * (1 - fx) + component(left + 1, top + 1) * fx
                        return upper * (1 - fy) + lower * fy
                    }
                    profile[distance] = rgba
                    print(String(format: "GLOW %@ %@ %@ distance=%dpt point=(%.3f,%.3f) alpha=%.4f premultipliedRGB=(%.4f,%.4f,%.4f)", name, dark ? "dark" : "light", probe, distance, point.x, point.y, rgba[3], rgba[0], rgba[1], rgba[2]))
                }
                measurements[name, default: [:]][probe] = profile
            }
        }
        for (probe, _, _) in probes {
            guard let eat = measurements["eat"]?[probe], let snap = measurements["snap"]?[probe],
                  let peak = eat[0]?[3], let two = eat[2]?[3], let four = eat[4]?[3], let six = eat[6]?[3],
                  peak >= (dark ? 0.37 : 0.41), peak <= (dark ? 0.42 : 0.46),
                  two >= (dark ? 0.22 : 0.25), two <= (dark ? 0.28 : 0.31),
                  four <= peak / 3, six >= 0.025, six <= 0.065 else {
                throw GlowMeasurementError.unavailable("Пик свечения должен быть у кромки, альфа≈0.4/0.25/≤трети пика/0.05 на 0/2/4/6 точках: \(probe)")
            }
            for profile in [eat, snap] {
                for (near, far) in zip(distances, distances.dropFirst()) {
                    guard profile[near]![3] + 0.002 >= profile[far]![3] else {
                        throw GlowMeasurementError.unavailable("Свечение должно монотонно спадать: \(probe) \(near)–\(far)pt")
                    }
                }
                guard profile[8]![3] <= 0.006, profile[12]![3] <= 0.006 else {
                    throw GlowMeasurementError.unavailable("Свечение должно заканчиваться на 8 точках: \(probe)")
                }
            }
            for distance in distances {
                let food = eat[distance]!, flash = snap[distance]!
                let foodLuma = food[0] * 0.2126 + food[1] * 0.7152 + food[2] * 0.0722
                let flashLuma = flash[0] * 0.2126 + flash[1] * 0.7152 + flash[2] * 0.0722
                guard flash[3] <= food[3] + 0.006, flashLuma <= foodLuma + 0.006 else {
                    throw GlowMeasurementError.unavailable("Снимок не ярче еды")
                }
            }
        }
        for name in ["eat", "snap"] {
            for distance in distances {
                let straight = measurements[name]!["straight"]![distance]![3]
                let curved = measurements[name]!["corner"]![distance]![3]
                guard abs(curved - straight) <= 0.015 else {
                    throw GlowMeasurementError.unavailable("Плотность свечения на углу отличается от прямого края: \(name) \(distance)pt")
                }
            }
        }
        print("GLOW OK \(dark ? "dark" : "light"): спад на 0–8 точках, угол совпадает с прямым краем, снимок≤еда")
    }
}
