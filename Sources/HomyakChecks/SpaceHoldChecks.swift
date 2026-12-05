import CoreGraphics
import HomyakCore

@MainActor
func spaceHoldChecks() {
    func gate() -> SpaceHoldGate {
        var result = SpaceHoldGate()
        result.armed = true
        return result
    }

    let bare: CGEventFlags = []
    let down = SpaceHoldInput.keyDown(code: 49, flags: bare, autorepeat: false)
    let pass = SpaceHoldDecision(current: .pass, replayHeldSpaceFirst: false, microphone: nil)
    var g = gate()
    expectEqual(SpaceHoldGate.threshold, 0.25)
    expectEqual(SpaceHoldGate.spaceKeyCode, 49)
    expectEqual(g.phase, .idle)
    expectEqual(g.deadline, nil)
    expectEqual(g.handle(down, at: 0).current, .swallow)
    expectEqual(g.phase, .pending(since: 0))
    expectEqual(g.deadline, 0.25)
    expectEqual(g.handle(.keyUp(code: 49), at: 0.1), SpaceHoldDecision(current: .pass, replayHeldSpaceFirst: true, microphone: nil))
    expectEqual(g.deadline, nil)
    expectEqual(g.timerFired(at: 1), .none)

    g = gate()
    _ = g.handle(down, at: 0)
    expectEqual(g.timerFired(at: 0.2), .none)
    expectEqual(g.timerFired(at: 0.25), .holdBegan)
    expectEqual(g.phase, .held)
    expectEqual(g.deadline, nil)
    expectEqual(g.timerFired(at: 0.3), .none)
    expectEqual(g.handle(.keyDown(code: 49, flags: bare, autorepeat: true), at: 0.5).current, .swallow)
    expectEqual(g.handle(.keyDown(code: 0, flags: bare, autorepeat: false), at: 0.6).current, .pass)
    expectEqual(g.handle(.flagsChanged, at: 0.7), pass)
    expectEqual(g.handle(.mouseDown, at: 0.8), pass)
    expectEqual(g.phase, .held)
    expectEqual(g.handle(.keyUp(code: 49), at: 1), SpaceHoldDecision(current: .swallow, replayHeldSpaceFirst: false, microphone: false))
    expectEqual(g.phase, .idle)

    g = gate()
    _ = g.handle(down, at: 0)
    expectEqual(g.handle(.keyDown(code: 11, flags: bare, autorepeat: false), at: 0.05), SpaceHoldDecision(current: .pass, replayHeldSpaceFirst: true, microphone: nil))
    expectEqual(g.handle(.keyUp(code: 49), at: 0.07).current, .pass)
    expectEqual(g.phase, .idle)

    for flags in [CGEventFlags.maskControl, .maskCommand, .maskShift, .maskAlternate] {
        g = gate()
        expectEqual(g.handle(.keyDown(code: 49, flags: flags, autorepeat: false), at: 0), pass)
        expectEqual(g.phase, .idle)
        expectEqual(g.handle(.keyUp(code: 49), at: 0.1), pass)
    }
    for flags in [CGEventFlags([.maskNonCoalesced, .maskAlphaShift]), .maskNumericPad] {
        g = gate()
        expectEqual(g.handle(.keyDown(code: 49, flags: flags, autorepeat: false), at: 0).current, .swallow)
        expectEqual(g.phase, .pending(since: 0))
    }

    g = SpaceHoldGate()
    expectEqual(g.handle(down, at: 0).current, .pass)
    expectEqual(g.phase, .idle)
    for input in [SpaceHoldInput.mouseDown, .flagsChanged] {
        g = gate()
        _ = g.handle(down, at: 0)
        expectEqual(g.handle(input, at: 0.1).replayHeldSpaceFirst, true)
        expectEqual(g.phase, .idle)
    }
    for releaseTime in [0.25, 0.3] {
        g = gate()
        _ = g.handle(down, at: 0)
        expectEqual(g.handle(.keyUp(code: 49), at: releaseTime), SpaceHoldDecision(current: .swallow, replayHeldSpaceFirst: false, microphone: nil))
        expectEqual(g.timerFired(at: 1), .none)
        expectEqual(g.phase, .idle)
    }

    g = gate()
    expectEqual(g.handle(.keyDown(code: 49, flags: bare, autorepeat: true), at: 0), pass)
    _ = g.handle(down, at: 10)
    expectEqual(g.handle(.keyDown(code: 49, flags: bare, autorepeat: true), at: 10.1).current, .swallow)
    expectEqual(g.deadline, 10.25)
    expectEqual(g.handle(.keyUp(code: 11), at: 10.15), pass)
    expectEqual(g.phase, .pending(since: 10))
    g.armed = false
    expectEqual(g.timerFired(at: 10.2), .replayHeldSpace)
    expectEqual(g.phase, .idle)
    expectEqual(g.timerFired(at: 10.25), .none)
    g = gate()
    _ = g.handle(down, at: 0)
    g.armed = false
    expectEqual(g.timerFired(at: 0.25), .replayHeldSpace)

    g = gate()
    _ = g.handle(down, at: 0)
    expectEqual(g.reset().replayHeldSpaceFirst, true)
    expectEqual(g.phase, .idle)
    check(g.armed)
    expectEqual(g.reset(), pass)
    _ = g.handle(down, at: 0)
    _ = g.timerFired(at: 0.3)
    expectEqual(g.reset().microphone, false)
    expectEqual(g.phase, .idle)

    var queued: [() -> Void] = []
    var mic: [Bool] = []
    let center = SpaceHoldCenter(deliver: { queued.append($0) })
    check(!center.isAvailable)
    center.setAvailable(true)
    check(center.isAvailable)
    center.setAvailable(false)
    check(!center.isAvailable)
    center.arm { mic.append($0) }
    check(center.isArmed)
    _ = center.handle(down, at: 0)
    expectEqual(center.deadline, 0.25)
    expectEqual(center.timerFired(at: 0.25), .holdBegan)
    expectEqual(mic, [])
    queued.forEach { $0() }
    expectEqual(mic, [true])
    queued = []
    center.disarm()
    expectEqual(mic, [true])
    queued.forEach { $0() }
    expectEqual(mic, [true, false])
    check(!center.isArmed)

    queued = []
    center.arm { mic.append($0) }
    _ = center.handle(down, at: 1)
    center.disarm()
    check(!center.isArmed)
    expectEqual(center.deadline, 1.25)
    check(queued.isEmpty)
    expectEqual(center.timerFired(at: 1.25), .replayHeldSpace)
    expectEqual(center.deadline, nil)
    expectEqual(mic, [true, false])

    center.arm { mic.append($0) }
    _ = center.handle(down, at: 1.5)
    center.disarm()
    let afterDisarm = center.handle(.keyDown(code: 0, flags: [], autorepeat: false), at: 1.6)
    expectEqual(afterDisarm.current, .pass)
    expectEqual(afterDisarm.replayHeldSpaceFirst, true)
    expectEqual(center.deadline, nil)
    expectEqual(center.timerFired(at: 1.75), .none)

    center.arm { mic.append($0) }
    _ = center.handle(down, at: 2)
    expectEqual(center.reset().replayHeldSpaceFirst, true)
    check(center.isArmed)
    expectEqual(center.timerFired(at: 2.25), .none)
    _ = center.handle(down, at: 3)
    _ = center.timerFired(at: 3.25)
    expectEqual(center.handle(.keyUp(code: 49), at: 4).microphone, false)
    expectEqual(mic, [true, false])
    queued.forEach { $0() }
    expectEqual(mic, [true, false, true, false])

    var synchronousMic: [Bool] = []
    let synchronous = SpaceHoldCenter(deliver: { $0() })
    synchronous.arm {
        check(synchronous.isArmed)
        expectEqual(synchronous.deadline, nil)
        synchronousMic.append($0)
    }
    _ = synchronous.handle(down, at: 0)
    _ = synchronous.timerFired(at: 0.25)
    expectEqual(synchronous.reset().microphone, false)
    expectEqual(synchronousMic, [true, false])
}
