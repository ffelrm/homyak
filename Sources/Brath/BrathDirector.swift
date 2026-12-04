import Foundation
import BrathCore
import BrathArt
import BrathProtocol

public enum BrathHome: Equatable {
    case notch(CGRect), menuBar
}

public enum BrathSide: Equatable {
    case left, right
}

public enum BrathCue: Equatable {
    case pose(BrathPose), scene(BrathScene), glow(BrathGlowEvent), hide, show
    case peek(BrathSide), hideBehindNotch
}

public final class BrathDirector {
    public static func home(screens: [(frame: CGRect, notch: CGRect?)]) -> BrathHome {
        for screen in screens {
            if let notch = screen.notch, !notch.isEmpty, screen.frame.contains(notch) { return .notch(notch) }
        }
        return .menuBar
    }

    public static let tourRoutines: [BrathRoutine] = [.idle, .lookLeft, .lookRight, .ear, .sniff, .burrow, .walk, .jumps, .tumble, .groom, .eat, .squint, .layoutHop, .fallAsleep, .sleep, .wake]
    private static let majors: [BrathRoutine] = [.burrow, .walk, .jumps, .tumble, .groom]
    private static let minors: [BrathRoutine] = [.lookLeft, .lookRight, .ear, .sniff, .quickGroom]
    private var gate = BrathReactionGate()
    private var schedule: BrathPeek
    private var lastTime: TimeInterval
    private var activeTime: TimeInterval = 0
    private var nextMajor: TimeInterval
    private var nextMinor: TimeInterval
    private var pendingMajor: BrathRoutine?
    private var bag: [BrathRoutine] = []
    private var routine: BrathRoutine = .idle
    private var routineStart: TimeInterval = 0
    private var origin = BrathScene()
    private var pendingReaction: (BrathRoutine, BrathGlowEvent?, TimeInterval)?
    private var reactionDuration: TimeInterval?
    private var sleeping = false
    private var lastEvent: TimeInterval?
    private var locked = false
    private var started = false
    private var inside = false
    private var returnAfterHover: TimeInterval?
    private var tourIndex: Int?
    private var emitted: BrathScene?
    public private(set) var scene = BrathScene()
    public private(set) var minorStarted: TimeInterval = 0
    public private(set) var majorStarted: TimeInterval = -1
    public private(set) var lastMajor: BrathRoutine?
    public var reduceMotion = false
    public var isTouring: Bool { tourIndex != nil }
    public var hoverReturnDeadline: TimeInterval? { returnAfterHover }
    private var hiddenByHover: Bool { inside || returnAfterHover != nil || routine == .hide }

    public init(now: TimeInterval, peek: BrathPeek = BrathPeek(), peekImmediately: Bool = false) {
        lastTime = now.isFinite ? now : 0
        var schedule = peek
        nextMajor = peekImmediately ? -0.4 : schedule.next(now: 0) - 0.4
        nextMinor = schedule.minorInterval()
        self.schedule = schedule
    }

    public func handle(_ event: BrathEvent, at now: TimeInterval) -> [BrathCue] {
        guard event != .quit, now.isFinite, now >= lastTime, !locked else { return [] }
        advance(to: now)
        refresh()
        lastEvent = now
        if event == .tour {
            guard !hiddenByHover else { return [] }
            sleeping = false
            pendingReaction = nil
            pendingMajor = nil
            tourIndex = 0
            begin(.idle)
            return presentIfNeeded() + publish()
        }
        let reaction = gate.react(to: event, at: now)
        guard reaction != .none else { return [] }
        tourIndex = nil
        pendingMajor = nil
        sleeping = false
        guard !hiddenByHover else { return [] }
        let kind: BrathRoutine
        let glow: BrathGlowEvent?
        let duration: TimeInterval
        switch reaction {
        case .eat(let light): kind = .eat; glow = light ? .eat : nil; duration = 1.5
        case .chew: kind = .eat; glow = nil; duration = 0.8
        case .squint: kind = .squint; glow = .snap; duration = 1
        case .hop: kind = .layoutHop; glow = nil; duration = 0.6
        case .none: return []
        }
        var cues = presentIfNeeded()
        if !reduceMotion && (abs(scene.centerX - BrathScene.restX) > 0.1 || scene.hidden) {
            pendingReaction = (kind, glow, duration)
            begin(.returnHome)
        } else {
            pendingReaction = nil
            begin(kind)
            reactionDuration = duration
            if let glow { cues.append(.glow(glow)) }
        }
        cues += publish()
        return cues
    }

    public func tick(now: TimeInterval, idleSeconds: TimeInterval, locked: Bool) -> [BrathCue] {
        guard now.isFinite, now >= lastTime else { return [] }
        advance(to: now, paused: self.locked || locked)
        if locked != self.locked {
            self.locked = locked
            if locked {
                inside = false; returnAfterHover = nil; pendingReaction = nil; pendingMajor = nil; tourIndex = nil
                begin(sleeping ? .sleep : .idle)
                nextMajor = schedule.next(now: activeTime)
                started = false
                return [.hide]
            }
        }
        guard !locked else { return [] }
        var cues = presentIfNeeded()
        if let deadline = returnAfterHover, now + 0.000001 >= deadline {
            returnAfterHover = nil
            begin(reduceMotion ? .idle : .emerge)
            cues.append(.peek(.right))
        }
        let inputIdle = idleSeconds.isFinite && idleSeconds >= 0 ? idleSeconds : 0
        let eventIdle = lastEvent.map { max(0, now - $0) } ?? .infinity
        let shouldSleep = min(inputIdle, eventIdle) >= 120
        if !hiddenByHover && routine != .emerge && !isTouring {
            if shouldSleep && !sleeping {
                sleeping = true; pendingReaction = nil; pendingMajor = nil; begin(.fallAsleep)
            } else if !shouldSleep && sleeping {
                sleeping = false; begin(.wake)
                nextMajor = schedule.next(now: activeTime)
            }
        }
        let elapsed = activeTime - routineStart
        if routine != .idle && routine != .hide && routine != .sleep && elapsed + 0.000001 >= (reactionDuration ?? routine.duration) || isTouring && elapsed + 0.000001 >= routine.duration {
            if let index = tourIndex {
                if index + 1 < Self.tourRoutines.count {
                    tourIndex = index + 1
                    begin(Self.tourRoutines[index + 1])
                    if routine == .eat { cues.append(.glow(.eat)) }
                    if routine == .squint { cues.append(.glow(.snap)) }
                } else {
                    tourIndex = nil
                    begin(.idle)
                    nextMajor = schedule.next(now: activeTime)
                    nextMinor = activeTime + schedule.minorInterval()
                }
            } else if let major = pendingMajor {
                pendingMajor = nil
                bag.removeAll { $0 == major }
                majorStarted = activeTime; lastMajor = major
                nextMajor = schedule.next(now: activeTime) - 0.4
                begin(major)
            } else if routine == .returnHome, let pending = pendingReaction {
                pendingReaction = nil
                begin(pending.0)
                reactionDuration = pending.2
                if let glow = pending.1 { cues.append(.glow(glow)) }
            } else {
                begin(sleeping ? .sleep : .idle)
            }
        }
        if !sleeping && !hiddenByHover && !isTouring {
            if activeTime + 0.000001 >= nextMinor && routine == .idle {
                minorStarted = activeTime
                nextMinor = activeTime + schedule.minorInterval()
                if !reduceMotion { begin(Self.minors[schedule.index(count: Self.minors.count)]) }
            }
            if !reduceMotion && pendingMajor == nil && activeTime + 0.000001 >= nextMajor && (routine == .idle || Self.minors.contains(routine)) {
                pendingMajor = nextGame()
                minorStarted = activeTime
                nextMinor = activeTime + schedule.minorInterval()
                begin(.ear)
            }
        }
        refresh()
        cues += publish()
        return cues
    }

    public func hover(_ inside: Bool, at now: TimeInterval) -> [BrathCue] {
        guard now.isFinite, now >= lastTime, !locked, inside != self.inside else { return [] }
        advance(to: now)
        refresh()
        self.inside = inside
        if inside {
            tourIndex = nil; pendingReaction = nil; pendingMajor = nil; returnAfterHover = nil
            begin(.hide)
            return [.hideBehindNotch] + publish()
        }
        returnAfterHover = now + 0.4
        return []
    }

    public func resetPresentation(at now: TimeInterval) -> [BrathCue] {
        guard now.isFinite else { return [] }
        advance(to: now)
        resetHover()
        started = false
        return locked ? [.hide] : presentIfNeeded() + publish()
    }

    public func screensChanged(at now: TimeInterval) -> [BrathCue] {
        guard now.isFinite else { return [] }
        advance(to: now)
        resetHover()
        started = false
        return [.hide]
    }

    private func resetHover() {
        inside = false; returnAfterHover = nil; pendingReaction = nil; pendingMajor = nil; tourIndex = nil
        begin(sleeping ? .sleep : .idle)
        emitted = nil
    }

    private func nextGame() -> BrathRoutine {
        var candidates = bag.filter { $0 != lastMajor }
        if candidates.isEmpty {
            bag = Self.majors
            candidates = bag.filter { $0 != lastMajor }
        }
        return candidates[schedule.index(count: candidates.count)]
    }

    private func begin(_ routine: BrathRoutine) {
        origin = scene
        self.routine = routine
        routineStart = activeTime
        reactionDuration = nil
        refresh()
    }

    private func refresh() { scene = routine.scene(elapsed: activeTime - routineStart, reduceMotion: reduceMotion, from: origin) }

    private func publish() -> [BrathCue] {
        guard scene != emitted else { return [] }
        var cues: [BrathCue] = []
        if emitted?.routine != scene.routine { cues.append(.pose(scene.pose)) }
        cues.append(.scene(scene))
        emitted = scene
        return cues
    }

    private func presentIfNeeded() -> [BrathCue] {
        guard !started else { return [] }
        started = true
        emitted = nil
        return [.show, hiddenByHover ? .hideBehindNotch : .peek(.right)]
    }

    private func advance(to now: TimeInterval, paused: Bool = false) {
        guard now >= lastTime else { return }
        let elapsed = now - lastTime
        lastTime = now
        if !locked && !paused { activeTime += elapsed }
    }
}
