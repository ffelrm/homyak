import Foundation
import CoreGraphics
import HomyakCore

public final class LayoutSpaceHold {
    public typealias Scheduler = (TimeInterval, @escaping () -> Void) -> () -> Void
    private let center: SpaceHoldCenter
    private let now: () -> TimeInterval
    private let schedule: Scheduler
    private let serialize: (@escaping () -> Void) -> Void
    private let secure: () -> Bool
    private let spacePressed: () -> Bool
    private let pipeline: (CGEvent) -> Bool
    private let send: (CGEvent, Int32) -> Void
    private var held: (event: CGEvent, pid: Int32)?
    private var cancelTimer: (() -> Void)?
    private var timerGeneration = 0
    private var monitoringHold = false
    public var hasPendingSpace: Bool { held != nil }

    public init(center: SpaceHoldCenter = .shared, now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }, schedule: Scheduler? = nil, serialize: @escaping (@escaping () -> Void) -> Void, secure: @escaping () -> Bool = { false }, spacePressed: @escaping () -> Bool = { CGEventSource.keyState(.combinedSessionState, key: 49) }, pipeline: @escaping (CGEvent) -> Bool, send: @escaping (CGEvent, Int32) -> Void) {
        self.center = center
        self.now = now
        self.schedule = schedule ?? { deadline, work in
            let timer = CFRunLoopTimerCreateWithHandler(nil, CFAbsoluteTimeGetCurrent() + max(0, deadline - now()), 0, 0, 0) { _ in work() }!
            CFRunLoopAddTimer(CFRunLoopGetCurrent(), timer, .commonModes)
            return { CFRunLoopTimerInvalidate(timer) }
        }
        self.serialize = serialize
        self.secure = secure
        self.spacePressed = spacePressed
        self.pipeline = pipeline
        self.send = send
    }

    public func setAvailable(_ available: Bool) {
        if !available { reset() }
        center.setAvailable(available)
    }

    public func receive(_ type: CGEventType, _ event: CGEvent, pid: @autoclosure () -> Int32?) -> Bool {
        guard center.isArmed else {
            guard held != nil else { return false }
            _ = center.reset()
            replayHeld(throughPipeline: true)
            replay(event, pid: pid())
            return true
        }
        let input: SpaceHoldInput
        let code = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        switch type {
        case .keyDown: input = .keyDown(code: code, flags: event.flags, autorepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0)
        case .keyUp: input = .keyUp(code: code)
        case .flagsChanged: input = .flagsChanged
        case .leftMouseDown, .rightMouseDown: input = .mouseDown
        default: return false
        }
        let decision = center.handle(input, at: now())
        if decision.replayHeldSpaceFirst {
            replayHeld(throughPipeline: true)
            if decision.current == .pass { replay(event, pid: pid()) }
            return true
        }
        if decision.current == .swallow {
            if held == nil, let deadline = center.deadline {
                guard let pid = pid(), let copy = event.copy() else { _ = center.reset(); return false }
                copy.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(pid))
                held = (copy, pid)
                armTimer(deadline)
            } else if center.deadline == nil && (!monitoringHold || decision.microphone == false) {
                clearHeld()
            }
            return true
        }
        return false
    }

    public func reset() {
        let decision = center.reset()
        if decision.replayHeldSpaceFirst { replayHeld(throughPipeline: false) }
        else { clearHeld() }
    }

    private func armTimer(_ deadline: TimeInterval) {
        cancelTimer?()
        timerGeneration += 1
        let generation = timerGeneration
        cancelTimer = schedule(deadline) { [weak self] in
            guard let self else { return }
            self.serialize { [weak self] in
                guard let self, self.timerGeneration == generation else { return }
                if self.secure() { self.reset(); return }
                switch self.center.timerFired(at: self.now()) {
                case .none:
                    if let deadline = self.center.deadline { self.armTimer(deadline) }
                    else { self.clearHeld() }
                case .holdBegan:
                    self.clearHeld()
                    self.monitoringHold = true
                    self.armHoldTimer()
                case .replayHeldSpace: self.replayHeld(throughPipeline: true)
                }
            }
        }
    }

    private func armHoldTimer() {
        cancelTimer?()
        timerGeneration += 1
        let generation = timerGeneration
        cancelTimer = schedule(now() + 0.25) { [weak self] in
            guard let self else { return }
            self.serialize { [weak self] in
                guard let self, self.timerGeneration == generation, self.monitoringHold else { return }
                guard self.center.isArmed, !self.secure(), self.spacePressed() else { self.reset(); return }
                self.armHoldTimer()
            }
        }
    }

    private func clearHeld() {
        cancelTimer?()
        cancelTimer = nil
        timerGeneration += 1
        monitoringHold = false
        held = nil
    }

    private func replayHeld(throughPipeline: Bool) {
        let previous = held
        clearHeld()
        guard let previous else { return }
        if throughPipeline { replay(previous.event, pid: previous.pid) }
        else { post(previous.event, pid: previous.pid) }
    }

    private func replay(_ event: CGEvent, pid: Int32?) {
        if pipeline(event), let pid { post(event, pid: pid) }
    }

    private func post(_ event: CGEvent, pid: Int32) {
        LayoutModule.markOwnEvent(event)
        send(event, pid)
    }
}
