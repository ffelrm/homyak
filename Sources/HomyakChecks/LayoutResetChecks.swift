import AppKit
import LayoutModule

func layoutResetChecks(table: LayoutTable) throws {
    var reasons: [LayoutEmptyWordReason] = []
    var state = LayoutTypingState(report: { reasons.append($0) })
    let prefix = try require(table.strokes(for: "ghfd", in: .english))
    let suffix = try require(table.strokes(for: "bkmyj", in: .english))
    func append(_ strokes: [LayoutStroke], to state: inout LayoutTypingState) {
        for stroke in strokes { state.keyDown(stroke.code, flags: stroke.flags, table: table, language: .english) }
    }
    append(prefix, to: &state)
    reasons.removeAll()
    state.modifiersChanged(.maskSecondaryFn)
    check(state.word.strokes.isEmpty)
    check(state.strokes.isEmpty)
    check(state.manualReplacement(current: .english, table: table) == nil)
    expectEqual(reasons, [.function])
    state.modifiersChanged([])
    expectEqual(reasons, [.function])
    append(suffix, to: &state)
    state.modifiersChanged(.maskSecondaryFn)
    check(state.word.strokes.isEmpty)
    check(state.strokes.isEmpty)
    expectEqual(reasons, [.function, .function])
    for (code, flags, expected): (UInt16, CGEventFlags, LayoutEmptyWordReason) in [
        (0, .maskCommand, .command), (0, .maskControl, .control), (0, .maskAlternate, .option),
        (0, .maskSecondaryFn, .function), (36, [], .enter), (48, [], .tab), (53, [], .escape),
        (123, [], .arrow), (122, [], .unsupported)
    ] {
        state = LayoutTypingState(report: { reasons.append($0) })
        append(prefix, to: &state)
        reasons.removeAll()
        state.keyDown(code, flags: flags, table: table, language: .english)
        check(reasons.contains(expected), "missing reset reason \(expected)")
    }
    state = LayoutTypingState(report: { reasons.append($0) })
    append(prefix, to: &state)
    reasons.removeAll()
    state.keyDown(LayoutStroke(10), letter: false)
    expectEqual(reasons, [.nonLetter])
    state = LayoutTypingState(report: { reasons.append($0) })
    append(Array(repeating: prefix[0], count: 65), to: &state)
    check(reasons.contains(.overflow))
    state = LayoutTypingState(report: { reasons.append($0) })
    reasons.removeAll()
    append(Array(repeating: prefix[0], count: 8192), to: &state)
    expectEqual(reasons, [.overflow])
    for _ in 0..<32 { _ = state.learningInput(current: .english, table: table) }
    expectEqual(reasons, [.overflow])
    state = LayoutTypingState(report: { reasons.append($0) })
    reasons.removeAll()
    func appendWords(to state: inout LayoutTypingState) {
        for _ in 0..<1200 {
            append(prefix, to: &state)
            state.keyDown(49, flags: [], table: table, language: .english)
        }
    }
    appendWords(to: &state)
    expectEqual(reasons.filter { $0 == .contextLimit }.count, 1)
    appendWords(to: &state)
    expectEqual(reasons.filter { $0 == .contextLimit }.count, 1)
    state.reset()
    appendWords(to: &state)
    expectEqual(reasons.filter { $0 == .contextLimit }.count, 2)
    for (code, expected): (UInt16, LayoutEmptyWordReason) in [(49, .replayBoundary), (122, .replayUnsupported)] {
        state = LayoutTypingState(report: { reasons.append($0) })
        append(prefix, to: &state)
        reasons.removeAll()
        state.replayedKeyDown(code, flags: [], table: table, language: .english, literal: nil)
        expectEqual(reasons.last, expected)
    }
    state = LayoutTypingState(report: { reasons.append($0) })
    append(prefix, to: &state)
    reasons.removeAll()
    let comma = try require(table.strokes(for: ",", in: .english)?.first)
    state.keyDown(comma.code, flags: comma.flags, table: table, language: .russian, literal: ",")
    expectEqual(reasons, [])
    reasons.removeAll()
    let quote = LayoutStroke(19, shift: true).preservingQuote(table: table, language: .russian, enabled: true)
    for _ in 0..<64 { expectEqual(LayoutDecision.wordStrokes([quote] + prefix, table: table), prefix) }
    expectEqual(reasons, [])
    state = LayoutTypingState(report: { reasons.append($0) })
    append(prefix, to: &state)
    reasons.removeAll()
    state.correctionCompleted(LayoutCorrection(word: suffix, boundary: LayoutReplayStroke(LayoutStroke(49)), now: 0), from: .english, table: table)
    expectEqual(reasons, [.historyMismatch])
    state = LayoutTypingState(report: { reasons.append($0) })
    append(prefix, to: &state)
    reasons.removeAll()
    var retained = LayoutRetainedQueue<Int>(report: { reasons.append($0) })
    let activation = LayoutActivation(pid: 1, epoch: 1)
    check(retained.begin([1], recipient: activation) != nil)
    for event in 2..<202 {
        check(retained.append(event, recipient: activation, state: &state))
        expectEqual(reasons, [.activationRetained])
    }
    check(!retained.validate(recipient: LayoutActivation(pid: 2, epoch: 1)))
    check(reasons.contains(.replayRejected))
    expectEqual(reasons, [.activationRetained, .replayRejected])
    retained.cancel()
    expectEqual(reasons, [.activationRetained, .replayRejected])
    for reason in LayoutEmptyWordReason.allCases {
        var diagnostics = LayoutDiagnostics()
        for _ in 0..<64 { diagnostics.reset(reason) }
        expectEqual(diagnostics.boundary(LayoutWordState()).reason, reason)
        expectEqual(LayoutDiagnostics.resetMessage(reason), "run reset: " + reason.rawValue)
    }
    for text in ["\"secret\"", "\"" + String(repeating: "s", count: 2048) + "\""] {
        state = LayoutTypingState(report: { reasons.append($0) })
        reasons.removeAll()
        let input = try require(table.strokes(for: text, in: .english))
        for stroke in input {
            for _ in 0..<4 {
                _ = state.learningInput(current: .english, table: table)
                _ = LayoutDecision.wordStrokes(state.word.strokes, table: table)
            }
            state.keyDown(stroke.code, flags: stroke.flags, table: table, language: .english)
            check(reasons.count <= 1)
        }
        state.keyDown(49, flags: [], table: table, language: .english)
        check(reasons.count <= 1)
    }
    state = LayoutTypingState(report: { reasons.append($0) })
    append(prefix, to: &state)
    reasons.removeAll()
    for _ in 0..<(prefix.count - 1) {
        state.keyDown(51, flags: [], table: table, language: .english)
        expectEqual(reasons, [])
    }
    state.keyDown(51, flags: [], table: table, language: .english)
    expectEqual(reasons, [.backspace])
    for _ in 0..<64 {
        state.keyDown(51, flags: [], table: table, language: .english)
        state.reset(reason: .secure)
        state.reset(reason: .noTable)
        state.modifiersChanged(.maskSecondaryFn)
    }
    expectEqual(reasons, [.backspace])
    for reason: LayoutEmptyWordReason in [.secure, .recording, .noTable, .activationRetained, .unknownLanguage, .stopped, .mainBusy] {
        state = LayoutTypingState(report: { reasons.append($0) })
        append(prefix, to: &state)
        reasons.removeAll()
        for _ in 0..<64 { state.reset(reason: reason) }
        expectEqual(reasons, [reason])
    }
}
