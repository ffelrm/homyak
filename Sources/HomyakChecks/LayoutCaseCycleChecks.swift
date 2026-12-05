import AppKit
import Carbon.HIToolbox
import LayoutModule
import HomyakCore

func layoutCaseCycleChecks(table: LayoutTable) throws {
    func type(_ text: String, into state: inout LayoutTypingState) throws {
        for stroke in try require(table.strokes(for: text, in: .russian)) {
            state.keyDown(stroke.code, flags: stroke.flags, table: table, language: .russian)
        }
    }
    for (original, sequence) in [
        ("пРИВЕТ", ["Привет", "привет", "пРИВЕТ", "Привет"]),
        ("привет", ["ПРИВЕТ", "Привет", "привет", "ПРИВЕТ"]),
        ("Привет", ["пРИВЕТ", "Привет", "привет", "Привет", "пРИВЕТ"]),
        ("ПРИВЕТ", ["привет", "Привет", "привет", "ПРИВЕТ"])
    ] {
        for tail in ["", " ", "!", ",", "."] {
            var state = LayoutTypingState(report: { _ in })
            try type("раньше " + original + tail, into: &state)
            var visible = "до подхода раньше " + original + tail
            for expected in sequence {
                let change = try require(state.nextCaseChange(current: .russian, table: table))
                check(change.perform(send: { code, text in
                    if code == 51 { visible.removeLast() }
                    else { visible += text ?? "" }
                    return true
                }))
                state.caseCompleted(change, current: .russian, table: table)
                expectEqual(visible, "до подхода раньше " + expected + tail)
            }
        }
    }
    for tail in ["", " ", ",", ".", ";", "'"] {
        var state = LayoutTypingState(report: { _ in })
        for stroke in try require(table.strokes(for: "earlier hELLO" + tail, in: .english)) {
            state.keyDown(stroke.code, flags: stroke.flags, table: table, language: .english)
        }
        let change = try require(state.nextCaseChange(current: .english, table: table))
        expectEqual(change.text, "Hello")
        expectEqual(change.tail, tail)
    }
    var state = LayoutTypingState(report: { _ in })
    try type("пРИВЕТ", into: &state)
    let first = try require(state.nextCaseChange(current: .russian, table: table))
    state.caseCompleted(first, current: .russian, table: table)
    try type("а", into: &state)
    expectEqual(state.nextCaseChange(current: .russian, table: table)?.text, "пРИВЕТА")
    for reason: LayoutEmptyWordReason in [.click, .appSwitch, .arrow] {
        state.reset(reason: reason)
        check(state.nextCaseChange(current: .russian, table: table) == nil, "reset must use selection")
        try type("пРИВЕТ", into: &state)
        expectEqual(state.nextCaseChange(current: .russian, table: table)?.text, "Привет")
    }
    state.reset()
    try type("пРИВЕТ  ", into: &state)
    check(state.nextCaseChange(current: .russian, table: table) == nil, "two boundaries do not reach back")
    state.reset()
    try type("пРИВЕТ", into: &state)
    state.keyDown(123, flags: [], table: table, language: .russian)
    check(state.nextCaseChange(current: .russian, table: table) == nil)

    state.reset()
    let selection = "пРИВЕТ МИР! еЩЁ"
    let selected = state.selectionCaseChange(selection)
    expectEqual(selected.text, LayoutDecision.invertedCase(selection))
    state.caseCompleted(selected, current: .russian, table: table)
    check(state.hasCaseCycle && state.strokes.isEmpty)
    let lock = LayoutTapLock()
    lock.stateIsActive = { state.hasCaseCycle }
    lock.lock(); lock.unlock()
    check(!lock.canPassMouse, "selection cycle keeps mouse resets active after paste")
    var visible = "prefix " + selected.text
    for expected in ["Привет мир! ещё", "привет мир! ещё", selection, LayoutDecision.invertedCase(selection)] {
        let change = try require(state.nextCaseChange(current: .russian, table: table))
        check(change.perform(send: { code, text in
            if code == 51 { visible.removeLast() }
            else { visible += text ?? "" }
            return true
        }))
        state.caseCompleted(change, current: .russian, table: table)
        expectEqual(visible, "prefix " + expected)
    }
    try type("а", into: &state)
    expectEqual(state.nextCaseChange(current: .russian, table: table)?.text, "А")
    state.reset(reason: .click)
    expectEqual(state.selectionCaseChange(selection).text, LayoutDecision.invertedCase(selection))

    let combo = KeyCombo(keyCode: 6, carbonModifiers: UInt32(controlKey | optionKey))
    check(LayoutCaseShortcut.matches(code: 6, flags: [.maskControl, .maskAlternate], combo: combo))
    check(LayoutCaseShortcut.matches(code: 6, flags: [.maskControl, .maskAlternate, .maskAlphaShift], combo: combo))
    check(!LayoutCaseShortcut.matches(code: 6, flags: [.maskControl, .maskAlternate, .maskShift], combo: combo))
    check(!LayoutCaseShortcut.matches(code: 7, flags: [.maskControl, .maskAlternate], combo: combo))
    var attempts = 0
    check(!selected.perform(send: { _, _ in attempts += 1; return false }))
    expectEqual(attempts, 1)
}
