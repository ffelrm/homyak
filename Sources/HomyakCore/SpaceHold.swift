import Foundation
import CoreGraphics

public enum SpaceHoldInput: Equatable, Sendable {
    case keyDown(code: UInt16, flags: CGEventFlags, autorepeat: Bool)
    case keyUp(code: UInt16)
    case flagsChanged
    case mouseDown
}

public struct SpaceHoldDecision: Equatable, Sendable {
    public enum Disposition: Equatable, Sendable { case pass, swallow }
    public var current: Disposition
    public var replayHeldSpaceFirst: Bool
    public var microphone: Bool?

    public init(current: Disposition, replayHeldSpaceFirst: Bool, microphone: Bool?) {
        self.current = current
        self.replayHeldSpaceFirst = replayHeldSpaceFirst
        self.microphone = microphone
    }
}

public enum SpaceHoldTimerOutcome: Equatable, Sendable { case none, holdBegan, replayHeldSpace }

public struct SpaceHoldGate: Sendable {
    public static let threshold: TimeInterval = 0.25
    public static let spaceKeyCode: UInt16 = 49
    public enum Phase: Equatable, Sendable { case idle, pending(since: TimeInterval), held }
    public var armed = false
    public private(set) var phase: Phase = .idle

    public init() {}

    public var deadline: TimeInterval? {
        guard case let .pending(since) = phase else { return nil }
        return since + Self.threshold
    }

    public mutating func handle(_ input: SpaceHoldInput, at time: TimeInterval) -> SpaceHoldDecision {
        let pass = SpaceHoldDecision(current: .pass, replayHeldSpaceFirst: false, microphone: nil)
        let swallow = SpaceHoldDecision(current: .swallow, replayHeldSpaceFirst: false, microphone: nil)
        guard armed else {
            let wasPending = deadline != nil
            phase = .idle
            return SpaceHoldDecision(current: .pass, replayHeldSpaceFirst: wasPending, microphone: nil)
        }
        switch phase {
        case .idle:
            if case let .keyDown(code, flags, autorepeat) = input,
               code == Self.spaceKeyCode, !autorepeat,
               flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift]).isEmpty {
                phase = .pending(since: time)
                return swallow
            }
        case let .pending(since):
            switch input {
            case .keyDown(code: Self.spaceKeyCode, flags: _, autorepeat: _):
                return swallow
            case .keyUp(code: Self.spaceKeyCode):
                phase = .idle
                return time < since + Self.threshold
                    ? SpaceHoldDecision(current: .pass, replayHeldSpaceFirst: true, microphone: nil)
                    : swallow
            case .keyDown, .flagsChanged, .mouseDown:
                phase = .idle
                return SpaceHoldDecision(current: .pass, replayHeldSpaceFirst: true, microphone: nil)
            case .keyUp:
                break
            }
        case .held:
            switch input {
            case .keyDown(code: Self.spaceKeyCode, flags: _, autorepeat: _):
                return swallow
            case .keyUp(code: Self.spaceKeyCode):
                phase = .idle
                return SpaceHoldDecision(current: .swallow, replayHeldSpaceFirst: false, microphone: false)
            default:
                break
            }
        }
        return pass
    }

    public mutating func timerFired(at time: TimeInterval) -> SpaceHoldTimerOutcome {
        guard case let .pending(since) = phase else { return .none }
        guard armed else {
            phase = .idle
            return .replayHeldSpace
        }
        guard time >= since + Self.threshold else { return .none }
        phase = .held
        return .holdBegan
    }

    public mutating func reset() -> SpaceHoldDecision {
        let previous = phase
        phase = .idle
        switch previous {
        case .idle:
            return SpaceHoldDecision(current: .pass, replayHeldSpaceFirst: false, microphone: nil)
        case .pending:
            return SpaceHoldDecision(current: .pass, replayHeldSpaceFirst: true, microphone: nil)
        case .held:
            return SpaceHoldDecision(current: .pass, replayHeldSpaceFirst: false, microphone: false)
        }
    }
}

public final class SpaceHoldCenter: @unchecked Sendable {
    public static let shared = SpaceHoldCenter()
    private let lock = NSLock()
    private var gate = SpaceHoldGate()
    private var available = false
    private var onMicrophone: ((Bool) -> Void)?
    private let deliver: (@escaping () -> Void) -> Void
    private var notifications: [() -> Void] = []
    private var deliveryScheduled = false

    public init(deliver: @escaping (@escaping () -> Void) -> Void = { DispatchQueue.main.async(execute: $0) }) {
        self.deliver = deliver
    }

    public var isArmed: Bool {
        lock.lock(); defer { lock.unlock() }
        return gate.armed
    }

    public var isAvailable: Bool {
        lock.lock(); defer { lock.unlock() }
        return available
    }

    public var deadline: TimeInterval? {
        lock.lock(); defer { lock.unlock() }
        return gate.deadline
    }

    public func arm(onMicrophone: @escaping (Bool) -> Void) {
        lock.lock(); defer { lock.unlock() }
        self.onMicrophone = onMicrophone
        gate.armed = true
    }

    public func disarm() {
        lock.lock()
        gate.armed = false
        let microphone = gate.phase == .held ? gate.reset().microphone : nil
        let shouldDeliver = enqueueLocked(microphone)
        onMicrophone = nil
        lock.unlock()
        scheduleDelivery(shouldDeliver)
    }

    public func setAvailable(_ available: Bool) {
        lock.lock(); defer { lock.unlock() }
        self.available = available
    }

    public func handle(_ input: SpaceHoldInput, at time: TimeInterval) -> SpaceHoldDecision {
        lock.lock()
        let decision = gate.handle(input, at: time)
        let shouldDeliver = enqueueLocked(decision.microphone)
        lock.unlock()
        scheduleDelivery(shouldDeliver)
        return decision
    }

    public func timerFired(at time: TimeInterval) -> SpaceHoldTimerOutcome {
        lock.lock()
        let outcome = gate.timerFired(at: time)
        let shouldDeliver = enqueueLocked(outcome == .holdBegan ? true : nil)
        lock.unlock()
        scheduleDelivery(shouldDeliver)
        return outcome
    }

    public func reset() -> SpaceHoldDecision {
        lock.lock()
        let decision = gate.reset()
        let shouldDeliver = enqueueLocked(decision.microphone)
        lock.unlock()
        scheduleDelivery(shouldDeliver)
        return decision
    }

    private func enqueueLocked(_ microphone: Bool?) -> Bool {
        guard let microphone, let onMicrophone else { return false }
        notifications.append { onMicrophone(microphone) }
        guard !deliveryScheduled else { return false }
        deliveryScheduled = true
        return true
    }

    private func scheduleDelivery(_ needed: Bool) {
        if needed { deliver { self.drainNotifications() } }
    }

    private func drainNotifications() {
        while true {
            lock.lock()
            guard !notifications.isEmpty else {
                deliveryScheduled = false
                lock.unlock()
                return
            }
            let pending = notifications
            notifications.removeAll(keepingCapacity: true)
            lock.unlock()
            pending.forEach { $0() }
        }
    }
}
