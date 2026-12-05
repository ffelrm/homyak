import AppKit
import IOKit.hidsystem
import LayoutModule

func layoutSafetyChecks(table: LayoutTable) throws {
    let modifiers: [(UInt16, CGEventFlags)] = [(54, .maskCommand), (55, .maskCommand), (56, .maskShift), (60, .maskShift), (58, .maskAlternate), (61, .maskAlternate), (59, .maskControl), (62, .maskControl), (63, .maskSecondaryFn)]
    for selection in [false, true] {
        for (code, mask) in modifiers {
            let remaining = CGEventFlags([.maskCommand, .maskControl, .maskShift, .maskAlternate, .maskSecondaryFn]).subtracting(mask)
            let preservesRun = !selection && [54, 55, 59, 62].contains(code)
            expectEqual(LayoutInputAdmission.action(type: .flagsChanged, code: code, flags: remaining, busy: true, selection: selection), !selection ? .normal : .passRelease)
            expectEqual(LayoutInputAdmission.action(type: .flagsChanged, code: code, flags: mask, busy: true, selection: selection), preservesRun ? .normal : .cancelOperation)
        }
        for flags: CGEventFlags in [[], .maskAlphaShift] {
            expectEqual(LayoutInputAdmission.action(type: .flagsChanged, code: 57, flags: flags, busy: true, selection: selection), .cancelOperation)
        }
        expectEqual(LayoutInputAdmission.action(type: .keyUp, code: 6, busy: true, selection: selection), .passRelease)
        expectEqual(LayoutInputAdmission.action(type: .keyDown, code: 6, busy: true, selection: selection), selection ? .cancelSelection : .cancelOperation)
    }
    expectEqual(LayoutInputAdmission.action(type: .keyDown, code: 6, busy: true, selection: false, correction: true), .normal)
    try layoutPendingShortcutChecks(table: table)
    let pairs: [(UInt16, UInt16, CGEventFlags, UInt64, UInt64)] = [
        (55, 54, .maskCommand, UInt64(NX_DEVICELCMDKEYMASK), UInt64(NX_DEVICERCMDKEYMASK)),
        (56, 60, .maskShift, UInt64(NX_DEVICELSHIFTKEYMASK), UInt64(NX_DEVICERSHIFTKEYMASK)),
        (58, 61, .maskAlternate, UInt64(NX_DEVICELALTKEYMASK), UInt64(NX_DEVICERALTKEYMASK)),
        (59, 62, .maskControl, UInt64(NX_DEVICELCTLKEYMASK), UInt64(NX_DEVICERCTLKEYMASK))
    ]
    for (left, right, mask, leftBit, rightBit) in pairs {
        for selection in [false, true] {
            for (code, own, other) in [(left, leftBit, rightBit), (right, rightBit, leftBit)] {
                let preservesRun = !selection && [54, 55, 59, 62].contains(code)
                expectEqual(LayoutInputAdmission.action(type: .flagsChanged, code: code, flags: CGEventFlags(rawValue: mask.rawValue | other), busy: true, selection: selection), !selection ? .normal : .passRelease)
                for bits in [own, own | other] {
                    expectEqual(LayoutInputAdmission.action(type: .flagsChanged, code: code, flags: CGEventFlags(rawValue: mask.rawValue | bits), busy: true, selection: selection), preservesRun ? .normal : .cancelOperation)
                }
            }
        }
    }
    let word = try require(table.strokes(for: "ghbdtn", in: .english))
    for code: UInt16 in [27, 49] {
        var plan = LayoutCorrection(word: word, boundary: LayoutReplayStroke(LayoutStroke(code)), now: 0)
        check(plan.release(now: 0.04))
        plan.append(LayoutReplayStroke(LayoutStroke(code)))
        check(plan.cancelled)
        var sends = 0
        check(!plan.perform(table: table, target: .russian, select: { true }, send: { _ in sends += 1; return true }))
        expectEqual(sends, 0)
    }
    var inside = LayoutCorrection(word: word, boundary: LayoutReplayStroke(LayoutStroke(49)), now: 0)
    check(inside.release(now: 0.04))
    for key in try require(table.strokes(for: "a--b", in: .english)) { inside.append(LayoutReplayStroke(key)) }
    check(inside.cancelled)
    var state = LayoutTypingState()
    for key in word { state.keyDown(key.code, flags: key.flags, table: table, language: .english) }
    state.keyDown(49, flags: [], table: table, language: .english)
    state.corrected(word, from: .english, space: true)
    state.keyDown(49, flags: [], table: table, language: .english)
    check(state.manualReplacement(current: .russian, table: table) == nil)
    check(!LayoutTypingState.maySubstitute(LayoutStroke(27, shift: true), LayoutStroke(27)))
    check(!LayoutTypingState.maySubstitute(LayoutStroke(27), LayoutStroke(27, shift: true)))
    for physical in ["фи ", "ф-"] {
        var typing = LayoutTypingState()
        for key in try require(table.strokes(for: physical, in: .russian)) {
            typing.keyDown(key.code, flags: key.flags, table: table, language: .russian)
        }
        let before = typing.strokes
        let replacement = try require(typing.manualReplacement(current: .russian, table: table))
        let duplicateCode: UInt16 = physical.last == " " ? 49 : 27
        let replay = try require(CGEvent(keyboardEventSource: nil, virtualKey: duplicateCode, keyDown: true))
        LayoutModule.markOwnEvent(replay)
        let letter = try require(LayoutReplayStroke(LayoutStroke(0), text: "a").event(keyDown: true))
        for event in [replay, letter] {
            let copy = try require(event.copy())
            for incoming in [event, copy] {
                check(LayoutModule.isOwnEvent(incoming))
                if !LayoutModule.isOwnEvent(incoming) {
                    typing.keyDown(UInt16(incoming.getIntegerValueField(.keyboardEventKeycode)), flags: incoming.flags, table: table, language: .russian)
                }
                expectEqual(typing.strokes, before)
                expectEqual(typing.manualReplacement(current: .russian, table: table)?.word, replacement.word)
            }
        }
        let user = try require(CGEvent(keyboardEventSource: nil, virtualKey: duplicateCode, keyDown: true))
        user.setIntegerValueField(.eventSourceUnixProcessID, value: Int64(ProcessInfo.processInfo.processIdentifier))
        user.setIntegerValueField(.eventSourceUserData, value: 0)
        check(!LayoutModule.isOwnEvent(user))
        check(typing.maySubstitute(LayoutStroke(duplicateCode)))
        typing.keyDown(duplicateCode, flags: [], table: table, language: .russian)
        check(typing.strokes.isEmpty)
    }
    var logged: [LayoutLogEvent] = []
    var actual: Int32? = 200
    let allowed = { LayoutFrontmost.authorize(100, actual: { actual }, report: { logged.append($0) }) }
    let replacement = LayoutReplacement(word: word, target: .russian, trailingSpace: false)
    var sends = 0
    check(!replacement.perform(table: table, select: { _ in allowed() }, send: { _ in sends += 1; return true }))
    var late = LayoutCorrection(word: word, boundary: LayoutReplayStroke(LayoutStroke(49)), now: 0)
    check(late.release(now: 0.04))
    check(!late.perform(table: table, target: .russian, select: allowed, send: { _ in sends += 1; return true }))
    expectEqual(sends, 0)
    expectEqual(logged, [.appChanged, .appChanged])
    actual = 100
    check(allowed())
    check(replacement.perform(table: table, select: { _ in allowed() }, send: { _ in guard allowed() else { return false }; sends += 1; return true }, sendText: { _, _ in guard allowed() else { return false }; sends += 1; return true }))
    expectEqual(sends, word.count * 2)
    for lateCorrection in [false, true] {
        actual = 100
        sends = 0
        logged.removeAll()
        check(allowed())
        let select = { () -> Bool in
            guard allowed() else { return false }
            actual = 200
            return true
        }
        let send = { () -> Bool in
            guard allowed() else { return false }
            sends += 1
            return true
        }
        if lateCorrection {
            check(!late.perform(table: table, target: .russian, select: select, send: { _ in send() }))
        } else {
            check(!replacement.perform(table: table, select: { _ in select() }, send: { _ in send() }))
        }
        expectEqual(sends, 0)
        expectEqual(logged, [.appChanged])
    }
    actual = nil
    check(!allowed())
    let finished = DispatchSemaphore(value: 0)
    var backgroundAllowed = true
    var queriedWorkspace = false
    DispatchQueue.global().async {
        backgroundAllowed = LayoutFrontmost.authorize(100, actual: { queriedWorkspace = true; return 100 }, report: { _ in })
        finished.signal()
    }
    check(finished.wait(timeout: .now() + 1) == .success)
    check(!backgroundAllowed && !queriedWorkspace)
}

private func layoutPendingShortcutChecks(table: LayoutTable) throws {
    for (code, flags): (UInt16, CGEventFlags) in [(55, .maskCommand), (59, .maskControl)] {
        for heldTyping in [false, true] {
            let target = LayoutEventTarget(pid: 100, generation: 1)
            let recipient = LayoutActivation(pid: 100, epoch: 1)
            let word = try require(table.strokes(for: "ghbdtn", in: .english))
            var typing = LayoutTypingState()
            for key in word { typing.keyDown(key.code, flags: key.flags, table: table, language: .english) }
            typing.keyDown(49, flags: [], table: table, language: .english)
            var correction: LayoutCorrection? = LayoutCorrection(word: word, boundary: LayoutReplayStroke(LayoutStroke(49)), now: 0)
            var queue = LayoutEventQueue<CGEvent>()
            var retained = LayoutRetainedQueue<CGEvent>()
            let trigger = try require(CGEvent(keyboardEventSource: nil, virtualKey: 49, keyDown: true))
            let operation = queue.begin(target: target, trigger: trigger)
            if heldTyping { check(queue.append(try require(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true)))) }
            let modifier = try require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true))
            modifier.type = .flagsChanged
            modifier.flags = flags
            expectEqual(LayoutInputAdmission.action(type: modifier.type, code: code, flags: flags, busy: true, selection: false, correction: true), .normal)
            check(queue.append(modifier))
            check(correction != nil && queue.isPending)
            let shortcut = try require(CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: true))
            shortcut.flags = flags
            let admission = LayoutInputAdmission.action(type: shortcut.type, code: 9, flags: flags, busy: queue.isPending, selection: false, correction: correction != nil)
            expectEqual(admission, .cancelOperation)
            if admission == .cancelOperation {
                let events = queue.cancel(replay: true, current: target)
                correction = nil
                typing.reset()
                _ = try require(retained.begin(events, recipient: recipient))
            }
            if retained.isPending { check(retained.append(shortcut, recipient: recipient, state: &typing)) }
            else { check(queue.append(shortcut)) }
            check(correction == nil)
            check(!queue.isPending)
            check(typing.strokes.isEmpty)
            check(queue.finishProcessed(operation: operation, current: target) == nil)
            var correctionSends = 0
            _ = correction?.perform(table: table, target: .russian, select: { true }, send: { _ in correctionSends += 1; return true })
            expectEqual(correctionSends, 0)
            let ticket = retained.operation
            var delivered: [CGEvent] = []
            if let batch = retained.finish(operation: ticket, recipient: recipient) {
                check(LayoutEventDelivery.deliverRetained(batch.events, pid: recipient.pid, operation: ticket,
                    currentOperation: { retained.operation }, isMainThread: { true }, secure: { false }, currentPID: { recipient.pid }) { event, _ in delivered.append(event) })
            }
            expectEqual(delivered.filter { $0.type == .keyDown && $0.getIntegerValueField(.keyboardEventKeycode) == 9 }.count, 1)
            expectEqual(delivered.count, heldTyping ? 4 : 3)
            check(retained.finish(operation: ticket, recipient: recipient) == nil)
        }
    }
}
