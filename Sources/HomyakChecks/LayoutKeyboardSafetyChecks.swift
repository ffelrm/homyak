import Foundation
import CoreGraphics
import LayoutModule

func layoutKeyboardSafetyChecks() throws {
    var now: TimeInterval = 10
    var deadline = LayoutDecisionDeadline(now: { now })
    let id = UUID()
    let target = LayoutEventTarget(pid: 100, generation: 1)
    var queue = LayoutEventQueue<Int>()
    var retained = LayoutRetainedQueue<Int>()
    let operation = queue.begin(target: target, trigger: 49)
    check(queue.append(1))
    check(queue.append(2))
    deadline.begin(id: id)
    now = 10.149
    check(!deadline.expired)
    expectEqual(queue.count, 2)
    now = 10.15
    check(deadline.expired)
    check(!deadline.start(id: id))
    var delivered: [Int] = []
    var recipients: [Int32] = []
    LayoutEmergencyRelease.drain(queue: &queue, retained: &retained, secure: { false }) { event, pid in
        delivered.append(event)
        recipients.append(pid)
    }
    deadline.cancel()
    expectEqual(delivered, [49, 1, 2])
    expectEqual(recipients, [100, 100, 100])
    check(!queue.isPending)
    check(queue.finish(operation: operation, current: target) == nil)
    check(!deadline.start(id: id))
    check(deadline.shouldLogRelease())
    now = 10.8
    check(!deadline.shouldLogRelease())
    now = 11.15
    check(deadline.shouldLogRelease())
    expectEqual(LayoutLogEvent.correctionMainBusy.rawValue, "correction: released main busy")

    let normal = UUID()
    now = 20
    deadline.begin(id: normal)
    let normalOperation = queue.begin(target: target, trigger: 49)
    check(queue.append(3))
    now = 20.001
    check(deadline.start(id: normal))
    now = 21
    check(!deadline.expired)
    expectEqual(queue.finish(operation: normalOperation, current: target), [49, 3])

    let early = UUID()
    now = 22
    deadline.begin(id: early)
    let earlyOperation = queue.begin(target: target, trigger: 4)
    now = 22.001
    check(deadline.start(id: early, keepDeadline: true))
    now = 22.149
    check(!deadline.expired)
    check(deadline.start(id: early))
    now = 22.151
    check(!deadline.expired)
    check(deadline.remaining == nil)
    expectEqual(queue.finish(operation: earlyOperation, current: target), [4])

    let retainedOperation = retained.begin([10, 11], recipient: LayoutActivation(pid: 100, epoch: 1))!
    queue.begin(target: target, trigger: 12)
    check(queue.append(13))
    delivered.removeAll()
    LayoutEmergencyRelease.drain(queue: &queue, retained: &retained, secure: { false }) { event, _ in delivered.append(event) }
    expectEqual(delivered, [10, 11, 12, 13])
    check(retained.finish(operation: retainedOperation, recipient: LayoutActivation(pid: 100, epoch: 1)) == nil)
    queue.begin(target: target, trigger: 14)
    LayoutEmergencyRelease.drain(queue: &queue, retained: &retained, secure: { true }) { _, _ in check(false, "secure input must not receive retained events") }
    check(!queue.isPending)

    let shutdown = LayoutTapShutdown()
    check(!shutdown.isRequested)
    let ready = DispatchSemaphore(value: 0)
    let done = DispatchSemaphore(value: 0)
    var releasedOnTap = false
    var stopEvents: [Int] = []
    let thread = Thread {
        let loop = CFRunLoopGetCurrent()!
        let keepAlive = CFRunLoopTimerCreateWithHandler(nil, CFAbsoluteTimeGetCurrent() + 60, 60, 0, 0) { _ in }
        CFRunLoopAddTimer(loop, keepAlive, .commonModes)
        var held = LayoutRetainedQueue<Int>()
        var empty = LayoutEventQueue<Int>()
        _ = held.begin([20, 21, 22], recipient: LayoutActivation(pid: 100, epoch: 1))
        shutdown.connect(loop: loop) {
            releasedOnTap = !Thread.isMainThread && shutdown.isRequested
            LayoutEmergencyRelease.drain(queue: &empty, retained: &held, secure: { false }) { event, _ in stopEvents.append(event) }
        }
        ready.signal()
        CFRunLoopRun()
        shutdown.disconnect()
        done.signal()
    }
    thread.start()
    check(ready.wait(timeout: .now() + 5) == .success)
    shutdown.begin()
    check(shutdown.isRequested)
    check(shutdown.finish(timeout: 5), "immediate stop waits for tap delivery without serving main queue")
    check(done.wait(timeout: .now() + 5) == .success)
    check(releasedOnTap)
    expectEqual(stopEvents, [20, 21, 22])
    var acquisitions = 0
    var heldAfterExit = 0
    let tapLock = LayoutTapLock(acquire: { acquisitions += 1 }, release: {})
    let input = LayoutTapInput(lock: tapLock)
    for event in 0..<20 {
        expectEqual(input.receive(type: .keyDown, passthrough: event, bypass: shutdown.isRequested) {
            heldAfterExit += 1
            return -1
        }, event)
    }
    expectEqual(acquisitions, 0)
    expectEqual(heldAfterExit, 0)
    shutdown.cancel(after: {})
    check(!shutdown.isRequested)
    expectEqual(input.receive(type: .keyDown, passthrough: 1, bypass: shutdown.isRequested) { 2 }, 2)
    expectEqual(acquisitions, 1)
    layoutBlockedMainDeadlineChecks(early: false)
    layoutBlockedMainDeadlineChecks(early: true)
    layoutSupersededTerminationChecks()
    try layoutResponsiveMainChecks()
}

private func layoutBlockedMainDeadlineChecks(early: Bool) {
    let gate = LayoutTapShutdown()
    let ready = DispatchSemaphore(value: 0)
    let serviced = DispatchSemaphore(value: 0)
    let done = DispatchSemaphore(value: 0)
    let timeLock = NSLock()
    var now: TimeInterval = 30
    var delivered: [Int] = []
    var onTap = false
    var started = false
    var lateResultRejected = false
    var nextJobPreserved = false
    let thread = Thread {
        let loop = CFRunLoopGetCurrent()!
        let keepAlive = CFRunLoopTimerCreateWithHandler(nil, CFAbsoluteTimeGetCurrent() + 60, 60, 0, 0) { _ in }
        CFRunLoopAddTimer(loop, keepAlive, .commonModes)
        var deadline = LayoutDecisionDeadline(now: {
            timeLock.lock(); defer { timeLock.unlock() }
            return now
        })
        var queue = LayoutEventQueue<Int>()
        var retained = LayoutRetainedQueue<Int>()
        let target = LayoutEventTarget(pid: 100, generation: 1)
        let operation = queue.begin(target: target, trigger: 49)
        _ = queue.append(30)
        _ = queue.append(31)
        let id = UUID()
        deadline.begin(id: id)
        if early { started = deadline.start(id: id, keepDeadline: true) }
        gate.connect(loop: loop) {
            if deadline.expired {
                onTap = !Thread.isMainThread
                LayoutEmergencyRelease.drain(queue: &queue, retained: &retained, secure: { false }) { event, _ in delivered.append(event) }
                deadline.cancel()
                lateResultRejected = !deadline.start(id: id) && queue.finish(operation: operation, current: target) == nil
                let nextID = UUID()
                deadline.begin(id: nextID)
                let nextOperation = queue.begin(target: target, trigger: 32)
                nextJobPreserved = !deadline.start(id: id) && queue.finish(operation: operation, current: target) == nil
                    && queue.finish(operation: nextOperation, current: target) == [32]
                deadline.cancel()
            }
            serviced.signal()
        }
        ready.signal()
        CFRunLoopRun()
        gate.disconnect()
        done.signal()
    }
    thread.start()
    check(ready.wait(timeout: .now() + 5) == .success)
    expectEqual(started, early)
    timeLock.lock(); now = 30.149; timeLock.unlock()
    gate.wake()
    check(serviced.wait(timeout: .now() + 5) == .success)
    expectEqual(delivered, [])
    timeLock.lock(); now = 30.15; timeLock.unlock()
    gate.wake()
    check(serviced.wait(timeout: .now() + 5) == .success)
    expectEqual(delivered, [49, 30, 31])
    check(onTap)
    check(lateResultRejected)
    check(nextJobPreserved)
    let cancelled = DispatchSemaphore(value: 0)
    gate.begin()
    gate.cancel(after: {}, completion: { cancelled.signal() })
    check(cancelled.wait(timeout: .now() + 5) == .success)
    check(!gate.isRequested)
    check(gate.finish(timeout: 5))
    check(done.wait(timeout: .now() + 5) == .success)
}

private func layoutSupersededTerminationChecks() {
    let gate = LayoutTapShutdown()
    let ready = DispatchSemaphore(value: 0)
    let resume = DispatchSemaphore(value: 0)
    let cancelled = DispatchSemaphore(value: 0)
    let done = DispatchSemaphore(value: 0)
    var resetCount = 0
    let thread = Thread {
        let loop = CFRunLoopGetCurrent()!
        let keepAlive = CFRunLoopTimerCreateWithHandler(nil, CFAbsoluteTimeGetCurrent() + 60, 60, 0, 0) { _ in }
        CFRunLoopAddTimer(loop, keepAlive, .commonModes)
        gate.connect(loop: loop, service: {})
        ready.signal()
        resume.wait()
        CFRunLoopRun()
        gate.disconnect()
        done.signal()
    }
    thread.start()
    check(ready.wait(timeout: .now() + 5) == .success)
    gate.begin()
    gate.cancel(after: { resetCount += 1 }, completion: { cancelled.signal() })
    gate.begin()
    resume.signal()
    check(cancelled.wait(timeout: .now() + 5) == .success)
    check(gate.isRequested, "an old cancellation cannot undo the next termination")
    expectEqual(resetCount, 0)
    check(gate.finish(timeout: 5))
    check(done.wait(timeout: .now() + 5) == .success)
}

private func layoutResponsiveMainChecks() throws {
    let table = try LayoutTable()
    let word = try require(table.strokes(for: "ghbdtn", in: .english))
    let candidate = try require(LayoutDecision.candidate(word, current: .english, table: table))
    let plan = LayoutCorrection(word: word, boundary: LayoutReplayStroke(LayoutStroke(49), text: " "), now: 0)
    var now: TimeInterval = 0
    var deadline = LayoutDecisionDeadline(now: { now })
    let id = UUID()
    deadline.begin(id: id)
    now = 0.001
    check(deadline.start(id: id))
    check(candidate.shouldConvert { text, language in text == "привет" && language == .russian })
    var text = "ghbdtn"
    check(plan.perform(table: table, target: .russian, select: { true }) { item in
        if item.stroke.code == 51 { text.removeLast() }
        else { text += item.text ?? table.string([item.stroke], in: .russian) }
        return true
    })
    expectEqual(text, "привет")
    check(!deadline.expired)
}
