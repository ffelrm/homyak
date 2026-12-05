import Foundation
import CoreGraphics
import Accelerate

public struct VoiceAuraUniforms: Equatable {
    public var time, scale, amplitude, frequency, brightness, opacity, zoom: Float

    public init(time: Float, scale: Float, amplitude: Float, frequency: Float, brightness: Float, opacity: Float, zoom: Float) {
        self.time = time
        self.scale = scale
        self.amplitude = amplitude
        self.frequency = frequency
        self.brightness = brightness
        self.opacity = opacity
        self.zoom = zoom
    }
}

public struct VoiceAuraDynamics {
    public private(set) var level: Float = 0
    public private(set) var activity: Float = 0
    public private(set) var presence: Float = 0
    public private(set) var phase: Float = 0
    private let reduceMotion: Bool

    public init(reduceMotion: Bool) {
        self.reduceMotion = reduceMotion
    }

    private var opacity: Float { 1 - pow(1 - min(1, presence), 3) }
    public var isVisible: Bool { opacity > 0.002 }

    public mutating func step(dt: TimeInterval, time: TimeInterval, live: Bool, targetLevel: Float) -> VoiceAuraUniforms {
        let dt = Float(dt.isFinite ? min(0.05, max(0, dt)) : 0)
        let target = live && targetLevel.isFinite ? min(1, max(0, targetLevel)) : 0
        level += (target - level) * min(1, dt * 20)
        let speaking: Float = level > 0.08 ? 1 : 0
        activity += (speaking - activity) * min(1, dt * (speaking > activity ? 7 : 2))
        presence += ((live ? 1 : 0) - presence) * min(1, dt * (live ? 9 : 6))
        phase += dt * (reduceMotion ? 4 : mix(20, 70, activity))
        let pulse = Float(1.75 + 0.25 * sin((time.isFinite ? time : 0) * .pi / 0.35))
        return VoiceAuraUniforms(time: phase,
                                 scale: mix(0.3, 0.28 + 0.12 * level, activity),
                                 amplitude: mix(1, 0.75, activity),
                                 frequency: mix(0.7, 1.25, activity),
                                 brightness: mix(reduceMotion ? 1.75 : pulse, 1.5, activity),
                                 opacity: opacity, zoom: 0.7 + 0.3 * opacity)
    }

    private func mix(_ a: Float, _ b: Float, _ k: Float) -> Float { a + (b - a) * k }
}

public enum VoiceAuraLevel {
    public static func level(samples: UnsafeBufferPointer<Float>) -> Float {
        guard let base = samples.baseAddress, !samples.isEmpty else { return 0 }
        var rms: Float = 0
        vDSP_rmsqv(base, 1, &rms, vDSP_Length(samples.count))
        guard rms.isFinite, rms > 0 else { return 0 }
        return min(1, max(0, (20 * log10(rms) + 50) / 40))
    }
}

public enum VoiceAuraPlacement {
    public static let canvas: CGFloat = 150, gap: CGFloat = 70
    public static let ringSize: CGFloat = 72

    public static func ring(around microphone: CGRect) -> CGRect {
        CGRect(x: microphone.midX - ringSize / 2, y: microphone.midY - ringSize / 2, width: ringSize, height: ringSize)
    }

    public static func frame(selection: CGRect, screen: CGRect) -> CGRect {
        let x = max(screen.minX, min(selection.midX - canvas / 2, screen.maxX - canvas))
        let below = selection.minY - gap - canvas / 2
        let y = below < screen.minY ? selection.minY : below
        return CGRect(x: x, y: y, width: canvas, height: canvas)
    }
}
