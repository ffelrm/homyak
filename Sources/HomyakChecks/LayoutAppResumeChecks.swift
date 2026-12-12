import AppKit
import LayoutModule

func layoutAppResumeChecks(table: LayoutTable) throws {
    var memory = LayoutAppResume()
    check(!memory.switched(from: nil, to: 1, startKnown: true, now: 0))
    memory.commandTab(from: 1, startKnown: true)
    check(!memory.switched(from: 1, to: 2, startKnown: false, now: 1))
    check(memory.remembers(1))
    memory.typed()
    memory.commandTab(from: 2, startKnown: false)
    check(memory.switched(from: 2, to: 1, startKnown: false, now: 2), "command tab back resumes a word start")
    check(!memory.remembers(2))

    memory.commandTab(from: 1, startKnown: true)
    memory.commandTab(from: 1, startKnown: false)
    check(!memory.switched(from: 1, to: 2, startKnown: false, now: 3))
    check(memory.remembers(1), "repeated tab in the switcher keeps the first snapshot")

    memory.click(in: 2, startKnown: false, now: 4)
    check(!memory.switched(from: 2, to: 1, startKnown: false, now: 4.2), "a click may move the cursor of the app it activates")

    memory.click(in: 1, startKnown: true, now: 5)
    check(!memory.switched(from: 1, to: 2, startKnown: false, now: 5.3))
    check(memory.remembers(1), "a click into another app keeps the left app's cursor")
    memory.commandTab(from: 2, startKnown: false)
    check(memory.switched(from: 2, to: 1, startKnown: false, now: 6))

    memory.click(in: 1, startKnown: true, now: 7)
    memory.commandTab(from: 1, startKnown: false)
    check(!memory.switched(from: 1, to: 2, startKnown: false, now: 7.5))
    check(!memory.remembers(1), "command tab after a click records the state after the click")

    memory.click(in: 2, startKnown: true, now: 8)
    check(!memory.switched(from: 2, to: 3, startKnown: false, now: 10))
    check(!memory.remembers(2), "an old click falls back to the state at the switch")

    memory.commandTab(from: 3, startKnown: true)
    memory.typed()
    check(!memory.switched(from: 3, to: 4, startKnown: true, now: 11))
    check(memory.remembers(3))
    memory.commandTab(from: 4, startKnown: false)
    memory.passedUntracked()
    check(!memory.switched(from: 4, to: 3, startKnown: false, now: 12), "keys that reached the app untracked block the resume")
    memory.commandTab(from: 3, startKnown: true)
    check(!memory.switched(from: 4, to: 3, startKnown: true, now: 13), "a repeated switch to the current app is not a switch")
    check(memory.remembers(3))

    memory.commandTab(from: 9, startKnown: true)
    check(!memory.switched(from: 9, to: 1, startKnown: true, now: 14), "a desynced previous app resumes nothing")
    check(!memory.remembers(9))
    check(!memory.remembers(3), "a desync forgets the app the memory thought was current")
    memory.commandTab(from: 1, startKnown: true)
    check(!memory.switched(from: 1, to: nil, startKnown: false, now: 15))
    check(memory.remembers(1))
    check(!memory.switched(from: nil, to: 2, startKnown: false, now: 16))
    var reused = memory
    reused.commandTab(from: 2, startKnown: false)
    check(reused.switched(from: 2, to: 1, startKnown: false, now: 17))
    memory.forget(1)
    check(!memory.remembers(1))
    memory.commandTab(from: 2, startKnown: false)
    check(!memory.switched(from: 2, to: 1, startKnown: false, now: 17), "a quit app's pid reused by another app is not resumed")

    for leaving in ["command tab", "click", "state"] {
        var quitting = LayoutAppResume()
        check(!quitting.switched(from: nil, to: 5, startKnown: false, now: 0))
        if leaving == "command tab" { quitting.commandTab(from: 5, startKnown: true) }
        if leaving == "click" { quitting.click(in: 5, startKnown: true, now: 1) }
        quitting.forget(5)
        check(!quitting.switched(from: 5, to: 6, startKnown: true, now: 1.2))
        check(!quitting.remembers(5), "an app forgotten before its switch is not stored again (\(leaving))")
        quitting.commandTab(from: 6, startKnown: false)
        check(!quitting.switched(from: 6, to: 5, startKnown: false, now: 2), "a reused pid after a quit during the switch is not resumed (\(leaving))")
    }
    var quitAfter = LayoutAppResume()
    check(!quitAfter.switched(from: nil, to: 5, startKnown: false, now: 0))
    quitAfter.commandTab(from: 5, startKnown: true)
    check(!quitAfter.switched(from: 5, to: 6, startKnown: false, now: 1))
    quitAfter.forget(5)
    quitAfter.commandTab(from: 6, startKnown: false)
    check(!quitAfter.switched(from: 6, to: 5, startKnown: false, now: 2), "an app forgotten after its switch is not resumed")

    func type(_ text: String, into state: inout LayoutTypingState) throws {
        for stroke in try require(table.strokes(for: text, in: .russian)) { state.keyDown(stroke.code, flags: stroke.flags, table: table, language: .russian) }
    }
    func wordStart(_ setup: (inout LayoutTypingState) throws -> Void) throws -> Bool {
        var state = LayoutTypingState(report: { _ in })
        try setup(&state)
        try type("разбьр", into: &state)
        let completed = try require(state.keyDown(49, flags: [], table: table, language: .russian))
        expectEqual(table.string(completed, in: .russian), "разбьр")
        return state.correction(word: completed, boundary: LayoutReplayStroke(LayoutStroke(49), text: " "), now: 0).startKnown
    }
    var state = LayoutTypingState(report: { _ in })
    check(!state.startKnownAtCursor)
    state.keyDown(36, flags: [], table: table, language: .russian)
    check(state.startKnownAtCursor)
    try type("привет", into: &state)
    check(!state.startKnownAtCursor, "mid word is not a word start")
    state.keyDown(49, flags: [], table: table, language: .russian)
    check(state.startKnownAtCursor)
    state.keyDown(51, flags: [], table: table, language: .russian)
    check(!state.startKnownAtCursor, "backspace into a word is not a word start")
    state.reset(reason: .click)
    check(!state.startKnownAtCursor)
    try type("привет", into: &state)
    state.keyDown(49, flags: [], table: table, language: .russian)
    check(state.startKnownAtCursor, "a space after a word starts the next one")

    var watched = LayoutTypingState(report: { _ in })
    check(!watched.watchesMouse)
    watched.reset(reason: .appSwitch)
    check(!watched.watchesMouse)
    watched.resumeAtWordStart()
    check(watched.watchesMouse, "a resumed word start lets the next click reset it")
    watched.reset(reason: .click)
    check(!watched.watchesMouse)
    watched.keyDown(36, flags: [], table: table, language: .russian)
    watched.resetForLayoutSwitch(via: .tis)
    check(watched.watchesMouse, "a word start kept across a layout switch lets the next click reset it")
    check(try !wordStart { state in state.reset(reason: .appSwitch) })
    check(try wordStart { state in state.reset(reason: .appSwitch); state.resumeAtWordStart() }, "resumed app fixes the first word")
    var partial = LayoutTypingState(report: { _ in })
    partial.reset(reason: .appSwitch)
    try type("раз", into: &partial)
    partial.resumeAtWordStart()
    try type("бьр", into: &partial)
    let fragment = try require(partial.keyDown(49, flags: [], table: table, language: .russian))
    check(!partial.correction(word: fragment, boundary: LayoutReplayStroke(LayoutStroke(49), text: " "), now: 0).startKnown, "resume never marks a word already in progress")
}
