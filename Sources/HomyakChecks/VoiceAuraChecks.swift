import Foundation
import CoreGraphics
import ImageIO
import Metal
import ScreenshotModule
import UniformTypeIdentifiers

private func run(_ dynamics: inout VoiceAuraDynamics, seconds: TimeInterval, live: Bool, level: Float) -> VoiceAuraUniforms {
    var result = dynamics.step(dt: 0, time: 0, live: live, targetLevel: level)
    for frame in 0..<Int((seconds * 60).rounded()) {
        result = dynamics.step(dt: 1.0 / 60, time: Double(frame) / 60, live: live, targetLevel: level)
    }
    return result
}

private func alpha(_ image: CGImage, x: Int, y: Int) -> Double {
    guard let data = image.dataProvider?.data else { return -1 }
    return Double(CFDataGetBytePtr(data)[y * image.bytesPerRow + x * 4 + 3]) / 255
}

private func savePNG(_ image: CGImage, to path: String) throws {
    let destination = try require(CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    check(CGImageDestinationFinalize(destination), "Запись кадра Aura")
}

@MainActor func voiceAuraChecks() throws {
    var d = VoiceAuraDynamics(reduceMotion: false)
    var u = run(&d, seconds: 2, live: true, level: 0)
    check(d.activity < 0.01); check(abs(u.scale - 0.3) < 0.005); check(abs(u.amplitude - 1) < 0.01); check(abs(u.frequency - 0.7) < 0.01)
    check(u.brightness >= 1.5 && u.brightness <= 2.0); check(u.opacity > 0.99)
    u = run(&d, seconds: 0.5, live: true, level: 1)
    check(d.activity > 0.95); check(abs(u.scale - 0.40) < 0.01); check(abs(u.amplitude - 0.75) < 0.02); check(abs(u.frequency - 1.25) < 0.02); check(abs(u.brightness - 1.5) < 0.03)
    var last = d.phase
    for _ in 0..<60 { _ = d.step(dt: 1.0 / 60, time: 0, live: true, targetLevel: 0); check(d.phase - last >= 0 && d.phase - last <= 70.0 / 60 + 0.001); last = d.phase }
    _ = run(&d, seconds: 1.5, live: false, level: 0); check(!d.isVisible)
    var r = VoiceAuraDynamics(reduceMotion: true); let p0 = r.phase
    u = run(&r, seconds: 1, live: true, level: 0); check(abs((r.phase - p0) - 4) < 0.05); check(abs(u.brightness - 1.75) < 0.001)
    expectEqual([Float](repeating: 0, count: 480).withUnsafeBufferPointer { VoiceAuraLevel.level(samples: $0) }, 0)
    check(abs((0..<480).map { sin(Float($0) * 0.13) }.withUnsafeBufferPointer { VoiceAuraLevel.level(samples: $0) } - 1) < 0.001)
    check(abs([Float](repeating: 0.01, count: 480).withUnsafeBufferPointer { VoiceAuraLevel.level(samples: $0) } - 0.25) < 0.01)
    let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
    expectEqual(VoiceAuraPlacement.frame(selection: CGRect(x: 400, y: 300, width: 600, height: 400), screen: screen), CGRect(x: 625, y: 155, width: 150, height: 150))
    expectEqual(VoiceAuraPlacement.frame(selection: screen, screen: screen), CGRect(x: 681, y: 0, width: 150, height: 150))
    expectEqual(VoiceAuraPlacement.frame(selection: CGRect(x: 0, y: 500, width: 100, height: 100), screen: screen), CGRect(x: 0, y: 355, width: 150, height: 150))
    if MTLCreateSystemDefaultDevice() != nil {
        let listening = VoiceAuraUniforms(time: 3, scale: 0.3, amplitude: 1, frequency: 0.7, brightness: 1.75, opacity: 1, zoom: 1)
        let image = try require(VoiceAuraRender.image(uniforms: listening, dark: true, pixels: 300))
        check(alpha(image, x: 150, y: 150) < 0.02)
        check((0..<72).map { a in alpha(image, x: 150 + Int(90 * cos(Double(a) * .pi / 36)), y: 150 + Int(90 * sin(Double(a) * .pi / 36))) }.max()! > 0.2)
        check([(2, 2), (297, 2), (2, 297), (297, 297)].allSatisfy { alpha(image, x: $0.0, y: $0.1) < 0.02 })
        let light = try require(VoiceAuraRender.image(uniforms: listening, dark: false, pixels: 300))
        check(alpha(light, x: 150, y: 150) < 0.02)
        if let path = ProcessInfo.processInfo.environment["HOMYAK_AURA_SNAPSHOT"] {
            try savePNG(image, to: path)
            let lightPath = URL(fileURLWithPath: path).deletingLastPathComponent().appendingPathComponent("aura-listening-light.png").path
            try savePNG(light, to: lightPath)
        }
    }
    if MTLCreateSystemDefaultDevice() == nil {
        print("SKIP VoiceAuraRender: устройство Metal недоступно; кадры не созданы")
        check(VoiceAuraRender.image(uniforms: u, dark: true, pixels: 300) == nil)
        check(VoiceAuraWindow() == nil)
    }
}
