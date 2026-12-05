import AppKit
import LayoutModule

func layoutCapsChecks(table: LayoutTable) throws {
    for (physical, flags, original, alternate) in [
        ("ghbdtn", CGEventFlags.maskAlphaShift, "GHBDTN", "ПРИВЕТ"),
        ("ghbdtn", .maskShift, "GHBDTN", "ПРИВЕТ"),
        ("Ghbdtn", [], "Ghbdtn", "Привет"),
        (",eltn", .maskAlphaShift, ",ELTN", "БУДЕТ"),
        (",eltn", .maskShift, "<ELTN", "БУДЕТ"),
        (",;", .maskAlphaShift, ",;", "БЖ"),
        (",;", .maskShift, "<:", "БЖ")
    ] {
        let keys = try require(table.strokes(for: physical, in: .english))
        let strokes = keys.map { flags.isEmpty ? $0 : LayoutStroke($0.code, flags: flags) }
        expectEqual(table.string(strokes, in: .english), original)
        expectEqual(table.string(strokes, in: .russian), alternate)
        var queries: [String] = []
        check(LayoutDecision.shouldConvert(strokes, current: .english, table: table) { text, language in
            queries.append(text)
            if text.rangeOfCharacter(from: .letters) == nil { return true }
            return language == .russian && ["привет", "будет", "бж"].contains(text)
        })
        let expectedQueries = original == "Ghbdtn" ? ["ghbdtn", "Ghbdtn", "привет"] : original.rangeOfCharacter(from: .letters) == nil ? [alternate.lowercased()] : [original.lowercased(), alternate.lowercased()]
        expectEqual(queries, expectedQueries)
        var language = LayoutLanguage.english
        var text = original
        var sent: [LayoutStroke] = []
        check(LayoutReplacement(word: strokes, target: .russian, trailingSpace: false).perform(table: table, select: { language = $0; return true }, send: { stroke in
            sent.append(stroke)
            if stroke.code == 51 { text.removeLast() }
            else { text += table.string([LayoutStroke(stroke.code, flags: stroke.flags)], in: language) }
            return true
        }, sendText: { _, value in text += value; return true }))
        expectEqual(text, alternate)
        expectEqual(sent, Array(repeating: LayoutStroke(51), count: strokes.count))
    }
    for text in ["iPhone", "McDonald", "camelCase", "gHbdtn", "GhBdTn"] {
        let strokes = try require(table.strokes(for: text, in: .english))
        var queried = false
        check(!LayoutDecision.shouldConvert(strokes, current: .english, table: table) { _, language in
            queried = true
            return language == .russian
        })
        check(!queried, "mixed case is rejected before dictionary lookup")
    }
    for physical in [",eltn", ".hbcn", ";fhf", "'nj", "[kt,", "]fv", "`krf"] {
        let strokes = try require(table.strokes(for: physical, in: .english)).map { LayoutStroke($0.code, shift: true) }
        check(LayoutDecision.shouldConvert(strokes, current: .english, table: table) { _, language in language == .russian }, "Shift punctuation keys representing Russian letters are eligible")
    }
    let russianCaps = try require(table.strokes(for: "руддщ", in: .russian)).map { LayoutStroke($0.code, capsLock: true) }
    expectEqual(table.string(russianCaps, in: .english), "HELLO")
    check(LayoutDecision.shouldConvert(russianCaps, current: .russian, table: table) { text, language in language == .english && text == "hello" })
    let correctCaps = try require(table.strokes(for: "hello", in: .english)).map { LayoutStroke($0.code, capsLock: true) }
    check(!LayoutDecision.shouldConvert(correctCaps, current: .english, table: table) { text, language in language == .english && text == "hello" })
    expectEqual(table.string([LayoutStroke(18, capsLock: true)], in: .english), "1")
    expectEqual(table.string([LayoutStroke(18, shift: true, capsLock: true)], in: .english), "!")
    let both = LayoutStroke(0, flags: [.maskAlphaShift, .maskShift])
    check(both.capsLock && both.shift)
    expectEqual(both.flags, [.maskAlphaShift, .maskShift])

    var state = LayoutTypingState()
    let keys = try require(table.strokes(for: "ghbdtn", in: .english))
    state.modifiersChanged(.maskAlphaShift)
    for key in keys { state.keyDown(key.code, flags: .maskAlphaShift, table: table, language: .english) }
    expectEqual(state.strokes.count, 6)
    check(state.strokes.allSatisfy { $0.capsLock && !$0.shift })
    state.modifiersChanged([])
    expectEqual(state.strokes.count, 6)
    state.modifiersChanged(.maskAlphaShift)
    let candidate = try require(state.keyDown(49, flags: .maskAlphaShift, table: table, language: .english))
    expectEqual(candidate.count, 6)
    expectEqual(state.strokes.count, 7)
    check(LayoutDecision.shouldConvert(candidate, current: .english, table: table) { text, language in language == .russian && text == "привет" })
    state.corrected(candidate, from: .english, space: true)
    let undo = try require(state.manualReplacement(current: .russian, table: table))
    expectEqual(undo.target, .english)
    expectEqual(undo.word, candidate)
    check(undo.word.allSatisfy { $0.flags == .maskAlphaShift })

    var gesture = OptionGesture()
    check(!gesture.flags(.maskAlphaShift))
    check(!gesture.flags([.maskAlphaShift, .maskAlternate]))
    check(gesture.flags(.maskAlphaShift), "standalone Option works with Caps Lock")
    check(!gesture.flags(.maskAlphaShift), "release fires only once")
    for initiallyOn in [false, true] {
        gesture.reset()
        let initial: CGEventFlags = initiallyOn ? .maskAlphaShift : []
        let toggled: CGEventFlags = initiallyOn ? [] : .maskAlphaShift
        check(!gesture.flags(initial.union(.maskAlternate), keyCode: 58))
        check(!gesture.flags(toggled.union(.maskAlternate), keyCode: 57))
        check(!gesture.flags(toggled, keyCode: 58), "pressing Caps during Option cancels the gesture")
        check(!gesture.flags(toggled.union(.maskAlternate), keyCode: 58))
        check(gesture.flags(toggled, keyCode: 58), "next standalone Option works with either Caps state")
    }
    for modifier: CGEventFlags in [.maskShift, .maskCommand, .maskControl, .maskSecondaryFn] {
        gesture.reset()
        check(!gesture.flags([.maskAlphaShift, .maskAlternate, modifier]))
        check(!gesture.flags(.maskAlphaShift))
    }
    for modifier: CGEventFlags in [.maskCommand, .maskControl, .maskAlternate, .maskSecondaryFn] {
        state.keyDown(0, flags: .maskAlphaShift, table: table, language: .english)
        state.keyDown(0, flags: [.maskAlphaShift, modifier], table: table, language: .english)
        check(state.strokes.isEmpty, "Caps Lock does not disable shortcut reset")
    }
}
