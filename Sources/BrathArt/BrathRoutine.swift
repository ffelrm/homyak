import Foundation
import CoreGraphics

public struct BrathLetter: Equatable {
    public var x: CGFloat
    public var y: CGFloat
    public var large: Bool
    public var opacity: Float
    public var size: CGFloat { large ? 10 : 8 }
}

public struct BrathScene: Equatable {
    public static let restX: CGFloat = 18.5
    public var routine: BrathRoutine = .idle
    public var pose: BrathPose = .idle(frame: 0)
    public var centerX: CGFloat = restX
    public var lift: CGFloat = 0
    public var mirrored = false
    public var extent: CGFloat = 41.5
    public var hidden = false
    public var letters: [BrathLetter] = []

    public init() {}

    public func spriteFrame(notchMaxX: CGFloat, height: CGFloat) -> CGRect {
        let ink = BrathFrames.bounds(pose)
        let centerY = routine == .sleep || routine == .fallAsleep ? height - 3 - ink.height / 2 : height / 2
        let midX = mirrored ? 32 - ink.midX : ink.midX
        return CGRect(x: notchMaxX + centerX - midX, y: centerY - ink.midY - lift, width: 32, height: 24)
    }
}

public enum BrathFrames {
    public static let poses: [BrathPose] = [BrathPose.run(frame: 0), .idle(frame: 0), .eat(frame: 0), .squint, .hop(frame: 0), .play(kind: .tumble, frame: 0), .play(kind: .groom, frame: 0), .lie, .fallAsleep(frame: 0), .sleep(frame: 0), .wake(frame: 0), .lookLeft, .lookRight, .ear, .sniff(frame: 0), .crouch, .airborne, .walk(frame: 0)].flatMap { pose in (0..<pose.frameCount).map { pose.atFrame($0) } }
    private static let ink: [String: CGRect] = Dictionary(uniqueKeysWithValues: poses.map { pose in
        let bounds = brathSprite(pose).pixels.enumerated().reduce(CGRect.null) { bounds, row in
            row.element.enumerated().reduce(bounds) { result, cell in
                cell.element < 0 ? result : result.union(CGRect(x: cell.offset * 2, y: row.offset * 2, width: 2, height: 2))
            }
        }
        return (String(describing: pose), bounds)
    })
    public static func bounds(_ pose: BrathPose) -> CGRect { ink[String(describing: pose)]! }
}

public enum BrathRoutine: String, CaseIterable {
    case idle, lookLeft, lookRight, ear, sniff, quickGroom
    case burrow, walk, jumps, tumble, groom
    case eat, squint, layoutHop, fallAsleep, sleep, wake, hide, emerge, returnHome

    public var duration: TimeInterval {
        switch self {
        case .idle: return 1.5
        case .lookLeft, .lookRight: return 1
        case .ear: return 0.4
        case .sniff: return 0.8
        case .quickGroom: return 1.2
        case .burrow: return 5.4
        case .walk: return 4.2
        case .jumps: return 2.4
        case .tumble: return 1.2
        case .groom: return 1.8
        case .eat: return 1.5
        case .squint: return 1
        case .layoutHop: return 0.6
        case .fallAsleep: return 0.5
        case .sleep: return 6
        case .wake: return 0.8
        case .hide: return 0.3
        case .emerge: return 1.5
        case .returnHome: return 0.25
        }
    }

    public func scene(elapsed: TimeInterval, reduceMotion: Bool = false, from: BrathScene = BrathScene()) -> BrathScene {
        let t = elapsed.isFinite ? max(0, elapsed) : 0
        var s = BrathScene()
        s.routine = self
        func mix(_ a: CGFloat, _ b: CGFloat, _ progress: Double) -> CGFloat { a + (b - a) * CGFloat(min(1, max(0, progress))) }
        switch self {
        case .idle: s.pose = .idle(frame: t.truncatingRemainder(dividingBy: 4) >= 3.8 ? 1 : 0)
        case .lookLeft: s.pose = .lookLeft
        case .lookRight: s.pose = .lookRight
        case .ear: s.pose = .ear
        case .sniff: s.pose = .sniff(frame: Int(t * 5) % 2)
        case .quickGroom, .groom: s.pose = .play(kind: .groom, frame: Int(t * 10) % 3)
        case .tumble: s.pose = .play(kind: .tumble, frame: Int(t * 10) % 3)
        case .eat: s.pose = .eat(frame: Int(t * 10) % 3)
        case .squint: s.pose = .squint
        case .hide:
            s.pose = .walk(frame: Int(t * 10) % 4)
            s.mirrored = true
            s.centerX = mix(from.centerX, -48, t / 0.3)
            s.extent = max(-24, s.centerX + BrathFrames.bounds(s.pose).width / 2 + 8)
            s.hidden = t >= 0.3
        case .returnHome:
            s.pose = from.pose
            s.centerX = mix(from.centerX, BrathScene.restX, t / 0.25)
            s.extent = 41.5
        case .emerge: s = Self.emergence(elapsed: t, nose: 0.5, head: 0.6)
        case .burrow:
            if t < 0.4 {
                s = BrathRoutine.hide.scene(elapsed: t * 0.75, from: from)
            } else if t < 3.4 {
                s.centerX = -48; s.extent = -24; s.hidden = true
            } else { s = Self.emergence(elapsed: t - 3.4, nose: 0.6, head: 1) }
            s.routine = self
        case .walk:
            let distance: CGFloat = 32
            if t < 1.6 { s.centerX += min(distance, CGFloat(floor((t + 0.000001) * 10)) * 2); s.pose = .walk(frame: Int((t + 0.000001) * 10) % 4) }
            else if t < 2.6 { s.centerX += distance; s.pose = t < 2.1 ? .lookRight : .lookLeft }
            else if t < 4.2 { s.centerX += max(0, distance - CGFloat(floor((t - 2.6 + 0.000001) * 10)) * 2); s.pose = .walk(frame: Int((t + 0.000001) * 10) % 4); s.mirrored = true }
            s.extent = min(84, max(41.5, s.centerX + 16 + 8))
        case .jumps, .layoutHop:
            let phase = self == .jumps ? t.truncatingRemainder(dividingBy: 0.8) : t
            if phase < 0.2 { s.pose = .crouch }
            else if phase < 0.6 { s.pose = .airborne; s.lift = CGFloat(sin((phase - 0.2) / 0.4 * .pi)) * (self == .layoutHop ? 6 : 4) }
            if self == .jumps {
                s.centerX += CGFloat(sin(min(1, t / 2.4) * .pi)) * 8
                s.extent = max(41.5, s.centerX + 24)
            }
        case .fallAsleep: s.pose = .fallAsleep(frame: min(2, Int(t * 10))); s.mirrored = true; s.extent = 56
        case .wake: s.pose = .wake(frame: min(2, Int(t * 10)))
        case .sleep:
            let letterTime = floor((t + 0.000001) * 4) / 4
            s.pose = .sleep(frame: Int(letterTime * 2) % 2); s.mirrored = true; s.extent = 56
            let latest = Int(letterTime / 0.9)
            for birth in max(0, latest - 2)...latest {
                let age = letterTime - Double(birth) * 0.9
                if age < 2 {
                    s.letters.append(BrathLetter(x: 34 + CGFloat((age * 2).rounded()) * 2, y: 8 - CGFloat((age * 2).rounded()) * 2, large: birth % 2 == 1, opacity: Float(1 - age / 2)))
                }
            }
        }
        s.routine = self
        if reduceMotion {
            s.centerX = BrathScene.restX; s.lift = 0
            switch self {
            case .sleep:
                s.pose = .sleep(frame: 0)
                s.letters = [BrathLetter(x: 34, y: 4, large: false, opacity: 1)]
            case .hide: s.extent = -24; s.hidden = true
            case .eat: s.pose = .eat(frame: 0)
            case .squint, .fallAsleep, .wake: s.pose = s.pose.atFrame(0)
            default:
                s.pose = .idle(frame: t.truncatingRemainder(dividingBy: 4) >= 3.8 ? 1 : 0)
                s.extent = 41.5; s.hidden = false; s.mirrored = false
            }
        }
        return s
    }

    private static func emergence(elapsed t: TimeInterval, nose: TimeInterval, head: TimeInterval) -> BrathScene {
        var s = BrathScene()
        s.pose = .walk(frame: 0)
        if t < nose { s.centerX = 6 - BrathFrames.bounds(s.pose).width / 2; s.extent = 12 }
        else if t < nose + head {
            s.centerX = -2; s.extent = 20
            s.pose = t < nose + head / 2 ? .lookRight : .lookLeft
        } else {
            let progress = CGFloat(min(1, max(0, (t - nose - head) / 0.4)))
            s.centerX = -2 + (BrathScene.restX + 2) * progress
            s.extent = 20 + 21.5 * progress
        }
        return s
    }
}
