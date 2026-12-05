import AppKit
import LayoutModule

func layoutSpaceChecks(table: LayoutTable) throws {
    try layoutUnknownRecipientChecks()
    try layoutReturnRegressionChecks(table: table)
    for (typed, converted) in [("f", "а"), ("ghbdtn", "привет")] {
        for delay in [0.005, 0.020, 0.060] {
            for dictionaryDelay in [0.005, 0.060] {
                let word = try require(table.strokes(for: typed, in: .english))
                let candidate = try require(LayoutDecision.candidate(word, current: .english, table: table))
                check(candidate.shouldConvert { text, language in text == converted && language == .russian })
                var source = LayoutSourceState()
                _ = source.observe(.english)
                var queue = LayoutEventQueue<LayoutReplayStroke>()
                let target = LayoutEventTarget(pid: 100, generation: 1)
                let boundary = LayoutReplayStroke(LayoutStroke(49), text: " ")
                var state = LayoutTypingState()
                for key in word { state.keyDown(key.code, flags: key.flags, table: table, language: .english) }
                expectEqual(state.keyDown(49, flags: [], table: table, language: .english), word)
                var plan = LayoutCorrection(word: word, boundary: boundary, now: delay)
                var visible = typed
                var spaceDeliveries = 0
                let operation = queue.begin(target: target, trigger: boundary)
                let send: (LayoutReplayStroke, Int32) -> Void = { item, pid in
                    expectEqual(pid, 100)
                    if item.stroke.code == 51 { visible.removeLast() }
                    else {
                        visible += item.text ?? table.string([item.stroke], in: .english)
                        if item.stroke.code == 49 { spaceDeliveries += 1 }
                    }
                }
                if dictionaryDelay > 0.04 {
                    check(plan.release(now: delay + 0.041))
                    if let trigger = queue.takeTrigger(operation: operation, current: target) { send(trigger, 100) }
                    check(queue.finish(operation: operation, current: target)?.isEmpty == true)
                }
                check(LayoutCorrectionContext.cancellation(pid: 100, currentPID: 100, secure: false, stale: false,
                    language: source.read(.english), expected: .english) == nil)
                check(plan.perform(table: table, target: .russian, select: {
                    source.selected(.russian)
                    expectEqual(source.read(.english), .russian)
                    check(LayoutCorrectionContext.cancellation(pid: 100, currentPID: 100, secure: false, stale: false,
                        language: source.value, expected: .russian) == nil)
                    return true
                }, send: { item in
                    send(item, 100)
                    expectEqual(source.read(.english), .russian)
                    return true
                }))
                if let trigger = queue.takeTrigger(operation: operation, current: target) { send(trigger, 100) }
                _ = queue.finish(operation: operation, current: target)
                expectEqual(visible, converted + " ")
                expectEqual(visible.filter { $0 == " " }.count, 1)
                expectEqual(spaceDeliveries, plan.released ? 2 : 1)
                expectEqual(source.observe(.russian), .russian)
                expectEqual(source.observe(.english), .english)
                expectEqual(LayoutCorrectionContext.cancellation(pid: 100, currentPID: 100, secure: false, stale: false,
                    language: source.value, expected: .russian), .correctionLayout)
            }
        }
    }
    let target = LayoutEventTarget(pid: 100, generation: 1)
    for reason in [LayoutLogEvent.correctionApp, .correctionLayout, .correctionSecure, .correctionStale] {
        for boundary: UInt16 in [49, 36, 48, 44] {
            for released in [false, true] {
                var queue = LayoutEventQueue<UInt16>()
                let operation = queue.begin(target: target, trigger: boundary)
                var delivered: [UInt16] = []
                if released, let trigger = queue.takeTrigger(operation: operation, current: target) { delivered.append(trigger) }
                check(queue.append(0))
                check(queue.append(1))
                let current = LayoutEventTarget(pid: reason == .correctionApp ? 200 : 100, generation: 2)
                expectEqual(LayoutCorrectionContext.cancellation(pid: 100, currentPID: current.pid,
                    secure: reason == .correctionSecure, stale: reason == .correctionStale,
                    language: reason == .correctionLayout ? .russian : .english, expected: .english), reason)
                let events = queue.cancel(replay: true, current: current)
                LayoutEventDelivery.deliverRetained(events, pid: target.pid, operation: queue.operation, currentOperation: { queue.operation }, isMainThread: { true }, secure: { reason == .correctionSecure }, currentPID: { current.pid }) { event, pid in
                    expectEqual(pid, 100)
                    delivered.append(event)
                }
                expectEqual(delivered, [.correctionApp, .correctionSecure].contains(reason) ? (released ? [boundary] : []) : [boundary, 0, 1])
                check(queue.cancel(replay: true, current: current).isEmpty)
                check(queue.takeTrigger(operation: operation, current: current) == nil)
                check(queue.finish(operation: operation, current: current) == nil)
                let next = queue.begin(target: current, trigger: 2)
                check(queue.finish(operation: operation, current: current) == nil)
                expectEqual(queue.finish(operation: next, current: current), [2])
            }
        }
    }
    var currentPID: Int32? = 100
    var sent: [Int] = []
    check(!LayoutEventDelivery.deliverRetained([1, 2, 3], pid: 100, operation: 1, currentOperation: { 1 }, isMainThread: { true }, secure: { false }, currentPID: { currentPID }) { event, pid in
        sent.append(event)
        expectEqual(pid, 100)
        currentPID = 200
    })
    expectEqual(sent, [1])
    for failAt in 0...2 {
        var secure = false
        var operation = 7
        var delivered: [Int] = []
        let result = LayoutEventDelivery.deliverRetained([1, 2, 3], pid: 100, operation: 7,
            currentOperation: { operation }, isMainThread: { true }, secure: { secure }, currentPID: { 100 }) { event, _ in
                delivered.append(event)
                if delivered.count == failAt { secure = true }
                if failAt == 0 { operation = 8 }
            }
        check(!result)
        expectEqual(delivered, failAt == 2 ? [1, 2] : [1])
    }
    for main in [false, true] {
        for secure in [false, true] {
            for currentOperation in [6, 7] {
                var delivered: [Int] = []
                let result = LayoutEventDelivery.deliverRetained([1, 2], pid: 100, operation: 7,
                    currentOperation: { currentOperation }, isMainThread: { main }, secure: { secure }, currentPID: { 100 }) { event, _ in delivered.append(event) }
                let allowed = main && !secure && currentOperation == 7
                expectEqual(result, allowed)
                expectEqual(delivered, allowed ? [1, 2] : [])
            }
        }
    }
    for cancellation in ["timeout", "modifier", "watchdog", "layout"] {
        var held = LayoutRetainedQueue<String>()
        var typing = LayoutTypingState()
        let recipient = LayoutActivation(pid: 100, epoch: 1)
        var visible = "f"
        var tasks: [() -> Void] = []
        let operation = try require(held.begin([" "], recipient: recipient))
        tasks.append {
            guard let batch = held.finish(operation: operation, recipient: recipient) else { check(false, cancellation); return }
            LayoutEventDelivery.deliverRetained(batch.events, pid: batch.recipient.pid, operation: operation,
                currentOperation: { held.operation }, isMainThread: { true }, secure: { false }, currentPID: { 100 }) { event, _ in visible += event }
        }
        check(held.isPending)
        check(held.append("x", recipient: recipient, state: &typing))
        check(held.append("y", recipient: recipient, state: &typing))
        expectEqual(visible, "f")
        tasks.removeFirst()()
        expectEqual(visible, "f xy")
        check(!held.isPending)
        check(held.finish(operation: operation, recipient: recipient) == nil)
        let next = try require(held.begin(["z"], recipient: recipient))
        check(held.finish(operation: operation, recipient: recipient) == nil)
        held.cancel()
        check(held.finish(operation: next, recipient: recipient) == nil)
        check(!held.append("stale", recipient: recipient, state: &typing))
    }
    var now: TimeInterval = 10
    var source = LayoutSourceState(now: { now })
    expectEqual(source.observe(.english), .english)
    source.selected(.english)
    check(source.expected == nil)
    source.selected(.russian)
    expectEqual(source.read(.english), .russian)
    now += 0.2
    expectEqual(source.observe(.english), .english)
    check(source.expected == nil)
    expectEqual(source.read(nil), nil)
    check(source.expected == nil)
    _ = source.observe(.english)
    source.selected(.russian)
    expectEqual(source.read(.russian), .russian)
    check(source.expected == nil)
    expectEqual(source.observe(.english), .english)
    source.selected(.russian)
    now += 0.301
    expectEqual(source.read(.english), .english)
    check(source.expected == nil)
    source.selected(.russian)
    expectEqual(source.observe(.russian), .russian)
    check(source.expected == nil)
    source.selected(.russian)
    check(source.expected == nil)
    expectEqual(source.read(.english), .english)
    expectEqual(LayoutLogEvent.correctionApp.rawValue, "correction: cancelled app changed")
    expectEqual(LayoutLogEvent.correctionLayout.rawValue, "correction: cancelled layout changed by user")
    expectEqual(LayoutLogEvent.correctionSecure.rawValue, "correction: cancelled secure input")
    expectEqual(LayoutLogEvent.correctionStale.rawValue, "correction: cancelled stale")
}

private func layoutReturnRegressionChecks(table: LayoutTable) throws {
    var now: TimeInterval = 10
    var source = LayoutSourceState(now: { now })
    _ = source.observe(.english)
    source.selected(.russian)
    now += 0.02
    expectEqual(source.read(.english), .russian)
    expectEqual(source.observe(.english), .english)
    check(source.expected == nil, "source notification cancels own expectation")
    let word = try require(table.strokes(for: "f", in: .english))
    let plan = LayoutCorrection(word: word, boundary: LayoutReplayStroke(LayoutStroke(49), text: " "), now: now)
    let cancellation = LayoutCorrectionContext.cancellation(pid: 100, currentPID: 100, secure: false, stale: false,
        language: source.value, expected: .russian)
    expectEqual(cancellation, .correctionLayout)
    var visible = "f"
    var selections = 0
    if cancellation == nil {
        _ = plan.perform(table: table, target: .russian, select: { selections += 1; return true }, send: { item in
            if item.stroke.code == 51 { visible.removeLast() } else { visible += item.text ?? "" }
            return true
        })
    }
    expectEqual(visible, "f")
    expectEqual(selections, 0)
    let first = LayoutActivation(pid: 100, epoch: 1)
    var beforeActivation = LayoutRetainedQueue<LayoutStroke>()
    var typing = LayoutTypingState()
    let oldReturn = try require(beforeActivation.begin([LayoutStroke(49)], recipient: first))
    var newInput = ""
    var corrections = 0
    var activationGate = LayoutActivationGate()
    for stroke in try require(table.strokes(for: "ghbdtn ", in: .english)) {
        let event = try require(LayoutReplayStroke(stroke).event(keyDown: true))
        event.setIntegerValueField(.eventTargetUnixProcessID, value: 200)
        let recipient = first.recipient(for: event)
        expectEqual(recipient, LayoutActivation(pid: 200, epoch: 1))
        if !activationGate.permits(event, activation: first, retained: beforeActivation.isPending) {
            beforeActivation.cancel()
            typing.reset()
            newInput += table.string([stroke], in: .english)
        } else if beforeActivation.append(stroke, recipient: recipient, state: &typing) {
            check(false, "new app input must not enter old return")
        } else {
            if let word = typing.keyDown(stroke.code, flags: stroke.flags, table: table, language: .english), !word.isEmpty {
                corrections += 1
            } else { newInput += table.string([stroke], in: .english) }
        }
    }
    expectEqual(newInput, "ghbdtn ")
    expectEqual(corrections, 0)
    check(beforeActivation.finish(operation: oldReturn, recipient: first) == nil)
    for retained in [false, true] {
        var gate = LayoutActivationGate()
        let event = try require(LayoutReplayStroke(LayoutStroke(0)).event(keyDown: true))
        event.setIntegerValueField(.eventTargetUnixProcessID, value: 0)
        check(gate.permits(event, activation: first, retained: false))
        expectEqual(gate.permits(event, activation: first, retained: retained, interrupted: true), retained)
        expectEqual(gate.permits(event, activation: first, retained: false), retained)
        gate.confirmed()
        check(gate.permits(event, activation: LayoutActivation(pid: 200, epoch: 2), retained: false))
    }
    var switched = LayoutActivationGate()
    let foreign = try require(LayoutReplayStroke(LayoutStroke(0)).event(keyDown: true))
    foreign.setIntegerValueField(.eventTargetUnixProcessID, value: 200)
    check(!switched.permits(foreign, activation: first, retained: true))
    foreign.setIntegerValueField(.eventTargetUnixProcessID, value: 0)
    check(!switched.permits(foreign, activation: first, retained: true), "unknown event after known app switch remains native")
    switched.confirmed()
    check(switched.permits(foreign, activation: LayoutActivation(pid: 200, epoch: 2), retained: false))
    for next in [LayoutActivation(pid: 200, epoch: 2), LayoutActivation(pid: 100, epoch: 3), LayoutActivation(pid: nil, epoch: 1)] {
        var held = LayoutRetainedQueue<String>()
        var state = LayoutTypingState()
        let operation = try require(held.begin([" "], recipient: first))
        check(held.append("x", recipient: first, state: &state))
        var ordinaryInput = ""
        if !held.append("y", recipient: next, state: &state) { ordinaryInput += "y" }
        expectEqual(ordinaryInput, "y")
        check(!held.isPending, "recipient change cancels pending return")
        check(held.finish(operation: operation, recipient: next) == nil)
        check(held.finish(operation: operation, recipient: first) == nil)
        if next.pid != nil {
            if let fresh = held.begin(["z"], recipient: next) {
                check(held.finish(operation: operation, recipient: next) == nil)
                expectEqual(held.finish(operation: fresh, recipient: next)?.events, ["z"])
            } else { check(false, "new activation can start a return") }
        }
        var beforeDelivery = LayoutRetainedQueue<String>()
        let pending = try require(beforeDelivery.begin([" "], recipient: first))
        check(beforeDelivery.finish(operation: pending, recipient: next) == nil)
        check(!beforeDelivery.isPending)
    }
    var epoch = first.epoch
    var delivered: [Int] = []
    check(!LayoutEventDelivery.deliverRetained([1, 2], pid: first.pid, operation: 1,
        currentOperation: { 1 }, isMainThread: { true }, secure: { false }, currentPID: { first.pid },
        activationEpoch: first.epoch, currentActivationEpoch: { epoch }) { event, _ in
            delivered.append(event)
            epoch += 1
        })
    expectEqual(delivered, [1])
    var watchdog = LayoutBusyWatchdog()
    let timeout = watchdog.begin(now: 0)
    var state = LayoutTypingState()
    for stroke in word { state.keyDown(stroke.code, flags: stroke.flags, table: table, language: .english) }
    state.keyDown(49, flags: [], table: table, language: .english)
    let restored = state
    var held = LayoutRetainedQueue<LayoutStroke>()
    check(watchdog.expire(id: timeout, now: 1))
    state.reset()
    let operation = try require(held.begin([LayoutStroke(49)], recipient: first))
    state = restored
    let x = try require(table.strokes(for: "x", in: .english)).first!
    check(held.append(x, recipient: first, state: &state))
    let batch = try require(held.finish(operation: operation, recipient: first))
    var text = "f"
    for stroke in batch.events { text += table.string([stroke], in: .english) }
    expectEqual(text, "f x")
    var deletions = 0
    if let replacement = state.manualReplacement(current: .english, table: table) {
        _ = replacement.perform(table: table, select: { _ in true }, send: { stroke in
            if stroke.code == 51 { deletions += 1; text.removeLast() }
            return true
        }, sendText: { _, value in text += value; return true })
    }
    expectEqual(deletions, 0)
    expectEqual(text, "f x")
}

private func layoutUnknownRecipientChecks() throws {
    let activation = LayoutActivation(pid: 100, epoch: 1)
    for target: Int64 in [0, -1, Int64.max] {
        for interrupted in [false, true] {
            var gate = LayoutActivationGate()
            var queue = LayoutRetainedQueue<CGEvent>()
            var state = LayoutTypingState()
            let space = try require(LayoutReplayStroke(LayoutStroke(49), text: " ").event(keyDown: true))
            let ticket = try require(queue.begin([space], recipient: activation))
            var delivered: [UInt16] = []
            let shift = try require(LayoutReplayStroke(LayoutStroke(56, flags: .maskShift)).event(keyDown: true))
            shift.type = .flagsChanged
            let letter = try require(LayoutReplayStroke(LayoutStroke(0, flags: .maskShift), text: "A").event(keyDown: true))
            for event in [shift, letter] {
                event.setIntegerValueField(.eventTargetUnixProcessID, value: target)
                if !gate.permits(event, activation: activation, retained: queue.isPending, interrupted: interrupted) {
                    queue.cancel()
                    delivered.append(UInt16(event.getIntegerValueField(.keyboardEventKeycode)))
                } else if !queue.append(event, recipient: activation.retainedRecipient(for: event), state: &state) {
                    delivered.append(UInt16(event.getIntegerValueField(.keyboardEventKeycode)))
                }
            }
            if let batch = queue.finish(operation: ticket, recipient: activation) {
                check(LayoutEventDelivery.deliverRetained(batch.events, pid: batch.recipient.pid, operation: ticket,
                    currentOperation: { queue.operation }, isMainThread: { true }, secure: { false },
                    currentPID: { 100 }, activationEpoch: activation.epoch, currentActivationEpoch: { activation.epoch }) { event, _ in
                        delivered.append(UInt16(event.getIntegerValueField(.keyboardEventKeycode)))
                    })
            }
            expectEqual(delivered, [49, 56, 0])
            expectEqual(delivered.filter { $0 == 49 }.count, 1)
            expectEqual(delivered.filter { $0 == 0 }.count, 1)
            check(queue.finish(operation: ticket, recipient: activation) == nil, "return ticket cannot deliver twice")
        }
    }
    for current in [LayoutActivation(pid: 200, epoch: 2), LayoutActivation(pid: 100, epoch: 2), LayoutActivation(pid: nil, epoch: 1)] {
        var queue = LayoutRetainedQueue<CGEvent>()
        var state = LayoutTypingState()
        let space = try require(LayoutReplayStroke(LayoutStroke(49), text: " ").event(keyDown: true))
        let ticket = try require(queue.begin([space], recipient: activation))
        let event = try require(LayoutReplayStroke(LayoutStroke(0), text: "a").event(keyDown: true))
        event.setIntegerValueField(.eventTargetUnixProcessID, value: 0)
        check(queue.append(event, recipient: activation.retainedRecipient(for: event), state: &state))
        check(queue.finish(operation: ticket, recipient: current) == nil)
        check(!queue.isPending)
    }
    for secure in [false, true] {
        var queue = LayoutRetainedQueue<CGEvent>()
        var state = LayoutTypingState()
        let space = try require(LayoutReplayStroke(LayoutStroke(49), text: " ").event(keyDown: true))
        let ticket = try require(queue.begin([space], recipient: activation))
        let event = try require(LayoutReplayStroke(LayoutStroke(0), text: "a").event(keyDown: true))
        event.setIntegerValueField(.eventTargetUnixProcessID, value: 0)
        check(queue.append(event, recipient: activation.retainedRecipient(for: event), state: &state))
        let batch = try require(queue.finish(operation: ticket, recipient: activation))
        var delivered = 0
        expectEqual(LayoutEventDelivery.deliverRetained(batch.events, pid: batch.recipient.pid, operation: ticket,
            currentOperation: { queue.operation }, isMainThread: { true }, secure: { secure },
            currentPID: { 100 }, activationEpoch: activation.epoch, currentActivationEpoch: { activation.epoch }) { _, _ in
                delivered += 1
            }, !secure)
        expectEqual(delivered, secure ? 0 : 2)
    }

}
