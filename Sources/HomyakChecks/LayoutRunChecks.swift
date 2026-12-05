import AppKit
import LayoutModule

private final class LayoutRunFixture {
    let table: LayoutTable
    var state = LayoutTypingState()
    var language = LayoutLanguage.english
    var receiverLanguage: LayoutLanguage?
    var text = "existing: "
    var sent: [LayoutStroke] = []
    var unicodeSent: [String] = []
    var jobs: [() -> Void] = []
    var generation = 0
    var selections = 0
    var onSend: (() -> Void)?
    init(table: LayoutTable) { self.table = table }
    func send(_ stroke: LayoutStroke) -> Bool {
        sent.append(stroke)
        if stroke.code == 51 { if !text.isEmpty { text.removeLast() } }
        else { text += table.string([stroke], in: receiverLanguage ?? language) }
        onSend?()
        return true
    }
    func sendText(_ stroke: LayoutStroke, _ text: String) -> Bool {
        unicodeSent.append(text)
        self.text += text
        onSend?()
        return true
    }
    @discardableResult func type(_ text: String, flags: CGEventFlags? = nil) throws -> [LayoutStroke]? {
        var candidate: [LayoutStroke]?
        for key in try require(table.strokes(for: text, in: language)) {
            let stroke = LayoutStroke(key.code, flags: flags ?? key.flags)
            candidate = state.keyDown(stroke.code, flags: stroke.flags, table: table, language: language)
            _ = send(stroke)
        }
        return candidate
    }
    func option() {
        guard let replacement = state.manualReplacement(current: language, table: table) else { selections += 1; return }
        let token = generation
        jobs.append { [self] in
            guard token == generation else { return }
            let replaced = replacement.perform(table: table, select: { self.language = $0; return true }, send: {
                guard token == self.generation else { return false }
                return self.send($0)
            }, sendText: {
                guard token == self.generation else { return false }
                return self.sendText($0, $1)
            })
            guard token == generation else { return }
            if replaced {
                state.manualCompleted(replacement, table: table)
            } else { state.reset() }
        }
    }
    @discardableResult func commandLetter(_ letter: String, late: Bool = false, tail: String = "") throws -> LayoutCorrection {
        let source = language
        let initialCount = state.strokes.count
        let stroke = try require(table.strokes(for: letter, in: source)?.first)
        let prefix = try require(state.commandPrefix(stroke.code, flags: stroke.flags, table: table, language: source, auto: true, excluded: false, secure: false))
        state.keyDown(stroke.code, flags: stroke.flags, table: table, language: source)
        var plan = LayoutCorrection(word: prefix, boundary: LayoutReplayStroke(stroke, text: table.string([stroke], in: source.other)), now: 0)
        var queue = LayoutEventQueue<LayoutReplayStroke>()
        let target = LayoutEventTarget(pid: 1, generation: 0)
        let operation = queue.begin(target: target, trigger: LayoutReplayStroke(stroke))
        let keys = try require(table.strokes(for: tail, in: source))
        if late {
            check(plan.release(now: 0.04))
            let released = try require(queue.takeTrigger(operation: operation, current: target))
            _ = send(released.stroke)
            expectEqual(queue.finish(operation: operation, current: target)?.count, 0)
            for key in keys {
                state.keyDown(key.code, flags: key.flags, table: table, language: source)
                _ = send(key)
                plan.append(LayoutReplayStroke(key))
            }
        } else {
            for key in keys { check(queue.append(LayoutReplayStroke(key))) }
        }
        check(plan.perform(table: table, target: source.other, select: { self.language = source.other; return true }, send: { item in
            if let text = item.text { return self.sendText(item.stroke, text) }
            return self.send(item.stroke)
        }))
        state.correctionCompleted(plan, from: source, table: table, command: true)
        if !late {
            let trigger = try require(queue.takeTrigger(operation: operation, current: target))
            _ = sendText(trigger.stroke, try require(plan.boundary.text))
            let events = try require(queue.finish(operation: operation, current: target))
            for item in events {
                state.keyDown(item.stroke.code, flags: item.stroke.flags, table: table, language: language)
                _ = sendText(item.stroke, table.string([item.stroke], in: language))
            }
        }
        check(!queue.isPending)
        expectEqual(state.strokes.count, initialCount + 1 + keys.count)
        return plan
    }
    func advance() {
        let pending = jobs
        jobs.removeAll()
        for job in pending { job() }
    }
    func reset() { generation += 1; state.reset() }
}

func layoutRunChecks(table: LayoutTable) throws {
    for late in [false, true] {
        for (letter, converted) in [("ф", "a"), ("т", "n"), ("Ф", "A"), ("б", ",")] {
            let command = LayoutRunFixture(table: table)
            command.language = .russian
            try command.type(".")
            let plan = try command.commandLetter(letter, late: late)
            expectEqual(plan.deletionCount, late ? 2 : 1)
            expectEqual(command.text, "existing: /" + converted)
            expectEqual(command.language, .english)
            command.option()
            command.advance()
            expectEqual(command.text, "existing: ." + letter)
            expectEqual(command.language, .russian)
        }
        let fast = LayoutRunFixture(table: table)
        fast.language = .russian
        try fast.type(".")
        _ = try fast.commandLetter("ф", late: late, tail: "кс")
        expectEqual(fast.text, "existing: /arc")
        expectEqual(fast.language, .english)
        try fast.type("h")
        expectEqual(fast.text, "existing: /arch")
        let continued = try require(fast.type(" "))
        expectEqual(LayoutDecision.candidate(continued, current: .english, table: table)?.original, "arch")
        let correctedPrefix = LayoutRunFixture(table: table)
        correctedPrefix.language = .russian
        try correctedPrefix.type("раньше .")
        _ = try correctedPrefix.commandLetter("ф", late: late)
        correctedPrefix.state.keyDown(51, flags: [], table: table, language: .english)
        _ = correctedPrefix.send(LayoutStroke(51))
        try correctedPrefix.type(" ")
        correctedPrefix.option()
        correctedPrefix.advance()
        expectEqual(correctedPrefix.text, "existing: раньше / ")
    }
    let russianA = try require(table.strokes(for: "ф", in: .russian)?.first)
    for prefix in [".", "текст ."] {
        let fixture = LayoutRunFixture(table: table)
        fixture.language = .russian
        try fixture.type(prefix)
        check(fixture.state.commandPrefix(russianA.code, flags: [], table: table, language: .russian, auto: true, excluded: false, secure: false) != nil)
    }
    for flags: CGEventFlags in [[], .maskShift] {
        let newline = LayoutRunFixture(table: table)
        newline.language = .russian
        try newline.type("текст")
        newline.state.keyDown(36, flags: flags, table: table, language: .russian)
        _ = newline.send(LayoutStroke(36, flags: flags))
        try newline.type(".")
        _ = try newline.commandLetter("ф")
        expectEqual(newline.text, "existing: текст\r/a")
    }
    for typed in ["...так", "т.е.", "слово.ф", "..ф", ".1ф"] {
        let fixture = LayoutRunFixture(table: table)
        fixture.language = .russian
        for key in try require(table.strokes(for: typed, in: .russian)) {
            check(fixture.state.commandPrefix(key.code, flags: key.flags, table: table, language: .russian, auto: true, excluded: false, secure: false) == nil)
            fixture.state.keyDown(key.code, flags: key.flags, table: table, language: .russian)
            _ = fixture.send(key)
        }
        expectEqual(fixture.text, "existing: " + typed)
        expectEqual(fixture.language, .russian)
    }
    for interrupted in [".1", ". ", ".."] {
        let edited = LayoutRunFixture(table: table)
        edited.language = .russian
        try edited.type(interrupted)
        edited.state.keyDown(51, flags: [], table: table, language: .russian)
        _ = edited.send(LayoutStroke(51))
        check(edited.state.commandPrefix(russianA.code, flags: [], table: table, language: .russian, auto: true, excluded: false, secure: false) == nil)
        try edited.type("ф")
        expectEqual(edited.text, "existing: .ф")
    }
    let gated = LayoutRunFixture(table: table)
    gated.language = .russian
    try gated.type(".")
    for (auto, excluded, secure) in [(false, false, false), (true, true, false), (true, false, true)] {
        check(gated.state.commandPrefix(russianA.code, flags: [], table: table, language: .russian, auto: auto, excluded: excluded, secure: secure) == nil)
    }
    for flag: CGEventFlags in [.maskCommand, .maskControl, .maskAlternate, .maskSecondaryFn] {
        check(gated.state.commandPrefix(russianA.code, flags: flag, table: table, language: .russian, auto: true, excluded: false, secure: false) == nil)
    }
    check(gated.state.commandPrefix(russianA.code, flags: [], table: table, language: .english, auto: true, excluded: false, secure: false) == nil)
    _ = try gated.type("ф")
    expectEqual(gated.text, "existing: .ф")

    for typed in ["раньше .", "раньше .фкс"] {
        let literalTail = LayoutRunFixture(table: table)
        literalTail.language = .russian
        try literalTail.type(typed)
        literalTail.option()
        literalTail.advance()
        if typed.hasSuffix("фкс") {
            for _ in 0..<3 {
                literalTail.state.keyDown(51, flags: [], table: table, language: literalTail.language)
                _ = literalTail.send(LayoutStroke(51))
            }
        }
        try literalTail.type(" ")
        literalTail.option()
        literalTail.advance()
        expectEqual(literalTail.text, "existing: раньше / ")
    }
    for (typed, converted) in [
        (".", "/"), (".,", "/?"), ("раньше .", "раньше /"),
        (".фкс", "/arc"), ("\"ьутешщт", "\"mention"),
        ("№фи", "#ab"), (";фи", "$ab"), (":фи", "^ab"), ("?фи", "&ab"),
        (".,фи, ", "/?ab? ")
    ] {
        let fixture = LayoutRunFixture(table: table)
        fixture.language = .russian
        try fixture.type(typed)
        fixture.receiverLanguage = .russian
        for expected in [converted, typed, converted, typed] {
            fixture.option()
            fixture.advance()
            expectEqual(fixture.text, "existing: " + expected)
        }
        expectEqual(fixture.selections, 0)
    }
    let betweenWords = LayoutRunFixture(table: table)
    try betweenWords.type("hello?ghbdtn")
    for expected in ["hello?привет", "hello?ghbdtn"] {
        betweenWords.option()
        betweenWords.advance()
        expectEqual(betweenWords.text, "existing: " + expected)
    }
    for (typed, converted, source, known): (String, String, LayoutLanguage, String) in [
        (".куыгккусе ", "/resurrect ", .russian, "resurrect"),
        (".фкс ", "/arc ", .russian, "arc"),
        ("\"ьутешщт ", "\"mention ", .russian, "mention"),
        (".ф ", "/a ", .russian, "a"),
        (".и ", ".и ", .russian, "b"),
        ("?e ", ",у ", .english, "у"),
        ("hello?ghbdtn ", "hello?привет ", .english, "привет")
    ] {
        for late in [false, true] {
            let fixture = LayoutRunFixture(table: table)
            fixture.language = source
            try fixture.type(String(typed.dropLast()))
            let candidateWord = try require(fixture.type(" "))
            let candidate = LayoutDecision.candidate(candidateWord, current: source, table: table)
            check(candidate != nil)
            expectEqual(candidate?.alternate, known)
            if candidate?.shouldConvert(known: { text, language in text == known && language == source.other }) == true {
                var plan = LayoutCorrection(word: candidateWord, boundary: LayoutReplayStroke(LayoutStroke(49)), now: 0)
                if late { check(plan.release(now: 0.04)) }
                else { fixture.text.removeLast() }
                check(plan.perform(table: table, target: source.other, select: { fixture.language = source.other; return true }, send: { item in
                    if let text = item.text { return fixture.sendText(item.stroke, text) }
                    return fixture.send(item.stroke)
                }))
                if !late { _ = fixture.send(LayoutStroke(49)) }
                fixture.state.correctionCompleted(plan, from: source, table: table)
                expectEqual(fixture.text, "existing: " + converted)
                fixture.option()
                fixture.advance()
                expectEqual(fixture.text, "existing: " + typed)
            } else { expectEqual(fixture.text, "existing: " + converted) }
        }
    }
    for late in [false, true] {
        let automaticLiteral = LayoutRunFixture(table: table)
        automaticLiteral.language = .russian
        try automaticLiteral.type("раньше .фкс")
        let convertedWord = try require(automaticLiteral.type(" "))
        var plan = LayoutCorrection(word: convertedWord, boundary: LayoutReplayStroke(LayoutStroke(49)), now: 0)
        if late { check(plan.release(now: 0.04)) }
        else { automaticLiteral.text.removeLast() }
        check(plan.perform(table: table, target: .english, select: { automaticLiteral.language = .english; return true }, send: { item in
            if let text = item.text { return automaticLiteral.sendText(item.stroke, text) }
            return automaticLiteral.send(item.stroke)
        }))
        if !late { _ = automaticLiteral.send(LayoutStroke(49)) }
        automaticLiteral.state.correctionCompleted(plan, from: .russian, table: table)
        for _ in 0..<4 {
            automaticLiteral.state.keyDown(51, flags: [], table: table, language: .english)
            _ = automaticLiteral.send(LayoutStroke(51))
        }
        try automaticLiteral.type(" ")
        automaticLiteral.option()
        automaticLiteral.advance()
        expectEqual(automaticLiteral.text, "existing: раньше / ")
    }
    let trailingQuestion = LayoutRunFixture(table: table)
    try trailingQuestion.type("Hjv")
    let questionWord = try require(trailingQuestion.type("?"))
    check(LayoutDecision.shouldConvert(questionWord, current: .english, table: table) { text, language in text == "ром" && language == .russian })
    try trailingQuestion.type(" ")
    let question = try require(table.strokes(for: "?", in: .english)).first!
    var questionPlan = LayoutCorrection(word: questionWord, boundary: LayoutReplayStroke(question, text: "?"), now: 0)
    check(questionPlan.release(now: 0.04))
    questionPlan.append(LayoutReplayStroke(LayoutStroke(49)))
    check(questionPlan.perform(table: table, target: .russian, select: { trailingQuestion.language = .russian; return true }, send: { item in
        if let text = item.text { return trailingQuestion.sendText(item.stroke, text) }
        return trailingQuestion.send(item.stroke)
    }))
    expectEqual(trailingQuestion.text, "existing: Ром, ")
    let pasteFixture = LayoutRunFixture(table: table)
    try pasteFixture.type("a")
    let paste = try require(CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: true))
    paste.flags = .maskCommand
    paste.setIntegerValueField(.eventSourceUnixProcessID, value: Int64(ProcessInfo.processInfo.processIdentifier))
    paste.setIntegerValueField(.eventSourceUserData, value: 0)
    check(!LayoutModule.isOwnEvent(paste))
    if !LayoutModule.isOwnEvent(paste) {
        pasteFixture.state.keyDown(9, flags: paste.flags, table: table, language: pasteFixture.language)
    }
    pasteFixture.text += "inserted snippet"
    let pastedText = pasteFixture.text
    check(pasteFixture.state.strokes.isEmpty)
    pasteFixture.option()
    pasteFixture.advance()
    expectEqual(pasteFixture.text, pastedText)
    expectEqual(pasteFixture.selections, 1)
    for (typed, converted, deletions, tail): (String, String, Int, [String]) in [
        ("у меня большой текст с фи ", "у меня большой текст с ab ", 3, [" "]),
        ("у меня потребность в проведении фи ", "у меня потребность в проведении ab ", 3, [" "]),
        ("фи, ", "ab? ", 4, [",", " "]),
        ("фи123! ", "ab123! ", 7, ["1", "2", "3", "!", " "])
    ] {
        let fixture = LayoutRunFixture(table: table)
        fixture.language = .russian
        try fixture.type(typed)
        fixture.receiverLanguage = fixture.language
        let strokes = fixture.state.strokes
        for expected in [converted, typed, converted, typed] {
            fixture.sent.removeAll()
            fixture.unicodeSent.removeAll()
            fixture.option()
            fixture.advance()
            expectEqual(fixture.text, "existing: " + expected)
            expectEqual(fixture.language, expected == converted ? .english : .russian)
            expectEqual(fixture.sent.filter { $0.code == 51 }.count, deletions)
            check(fixture.sent.allSatisfy { $0.code == 51 })
            let renderedTail = expected == converted && typed == "фи, " ? ["?", " "] : tail
            expectEqual(fixture.unicodeSent, Array(expected == converted ? "ab" : "фи").map(String.init) + renderedTail)
            expectEqual(fixture.state.strokes, strokes)
        }
        expectEqual(fixture.selections, 0)
    }
    for modifier: CGEventFlags in [.maskCommand, .maskControl] {
        let fixture = LayoutRunFixture(table: table)
        fixture.language = .russian
        try fixture.type("у меня большой текст с фи ")
        let strokes = fixture.state.strokes
        fixture.state.modifiersChanged(modifier)
        fixture.state.modifiersChanged([])
        expectEqual(fixture.state.strokes, strokes)
        fixture.option()
        fixture.advance()
        expectEqual(fixture.text, "existing: у меня большой текст с ab ")
        fixture.option()
        fixture.advance()
        expectEqual(fixture.text, "existing: у меня большой текст с фи ")
        expectEqual(fixture.selections, 0)
        for code: UInt16 in [8, 9] {
            fixture.state.keyDown(code, flags: modifier, table: table, language: fixture.language)
            fixture.option()
            fixture.advance()
            check(fixture.state.strokes.isEmpty)
        }
        expectEqual(fixture.selections, 2)
    }
    for typed in [" ", ",!?123 "] {
        let fixture = LayoutRunFixture(table: table)
        fixture.language = .russian
        try fixture.type(typed)
        check(!fixture.state.strokes.isEmpty)
        fixture.sent.removeAll()
        fixture.option()
        fixture.advance()
        expectEqual(fixture.selections, 1)
        expectEqual(fixture.text, "existing: " + typed)
        expectEqual(fixture.language, .russian)
        check(fixture.sent.isEmpty && fixture.unicodeSent.isEmpty)
    }
    let extendedTail = LayoutRunFixture(table: table)
    extendedTail.language = .russian
    try extendedTail.type("фи, ")
    extendedTail.option()
    extendedTail.advance()
    try extendedTail.type("@")
    extendedTail.option()
    extendedTail.advance()
    expectEqual(extendedTail.text, "existing: ab? \"")
    extendedTail.option()
    extendedTail.advance()
    expectEqual(extendedTail.text, "existing: ab? @")
    for _ in 0..<3 {
        extendedTail.state.keyDown(LayoutStroke(51), letter: false)
        _ = extendedTail.send(LayoutStroke(51))
    }
    extendedTail.option()
    extendedTail.advance()
    expectEqual(extendedTail.text, "existing: фи")

    let numbered = LayoutRunFixture(table: table)
    try numbered.type("left a1bc12 ")
    numbered.option()
    numbered.advance()
    expectEqual(numbered.text, "existing: left ф1ис12 ")

    for (typed, visible, expected): (String, String, String) in [
        ("a--", "a—", "a—"), ("a-- ", "a— ", "a— "),
        ("a--b", "a—b", "a—и"), ("--", "—", "—"),
        ("a  ", "a. ", "a. "), ("a  b", "a. b", "a. и")
    ] {
        let fixture = LayoutRunFixture(table: table)
        try fixture.type(typed)
        fixture.text = "existing: " + visible
        fixture.sent.removeAll()
        fixture.option()
        fixture.advance()
        expectEqual(fixture.text, "existing: " + expected)
        check(fixture.sent.filter { $0.code == 51 }.count <= 1)
    }
    for release in [true, false] {
        let fixture = LayoutRunFixture(table: table)
        try fixture.type("ghbdtn")
        fixture.option()
        let action = LayoutInputAdmission.action(type: .flagsChanged, code: 58, flags: release ? [] : .maskAlternate, busy: true, selection: false)
        if action == .cancelOperation { fixture.reset() }
        fixture.advance()
        expectEqual(fixture.text, release ? "existing: привет" : "existing: ghbdtn")
    }
    for trailingSpace in [false, true] {
        let fixture = LayoutRunFixture(table: table)
        fixture.language = .russian
        try fixture.type("ся. ")
        fixture.reset()
        fixture.language = .english
        let keys: [UInt16] = [35, 3, 43, 40, 47, 4, 17, 16, 38]
        for code in keys {
            fixture.state.keyDown(code, flags: [], table: table, language: fixture.language)
            _ = fixture.send(LayoutStroke(code))
        }
        expectEqual(fixture.text, "existing: ся. pf,k.htyj")
        expectEqual(fixture.state.word.strokes.map(\.code), keys)
        if trailingSpace {
            let word = try require(fixture.type(" "))
            check(LayoutDecision.shouldConvert(word, current: .english, table: table) { _, _ in false })
        }
        var gesture = OptionGesture()
        check(!gesture.flags(.maskAlternate, keyCode: 58))
        check(gesture.flags([], keyCode: 58))
        fixture.sent.removeAll()
        fixture.option()
        fixture.advance()
        expectEqual(fixture.text, "existing: ся. заблюрено" + (trailingSpace ? " " : ""))
        expectEqual(fixture.language, .russian)
        expectEqual(fixture.sent.filter { $0.code == 51 }.count, keys.count + (trailingSpace ? 1 : 0))
        expectEqual(fixture.selections, 0)
        fixture.option()
        fixture.advance()
        expectEqual(fixture.text, "existing: ся. pf,k.htyj" + (trailingSpace ? " " : ""))
    }
    for flags: CGEventFlags in [.maskAlphaShift, .maskShift] {
        let caps = LayoutRunFixture(table: table)
        try caps.type("ghbdtn vbh", flags: flags)
        caps.receiverLanguage = caps.language
        let strokes = caps.state.strokes
        expectEqual(caps.text, "existing: GHBDTN VBH")
        for expected in ["GHBDTN МИР", "GHBDTN VBH", "GHBDTN МИР"] {
            caps.sent.removeAll()
            caps.option()
            caps.advance()
            expectEqual(caps.text, "existing: " + expected)
            expectEqual(caps.sent, Array(repeating: LayoutStroke(51), count: 3))
            expectEqual(caps.state.strokes, strokes)
        }
    }
    let toggledCaps = LayoutRunFixture(table: table)
    try toggledCaps.type("ghbdtn", flags: .maskAlphaShift)
    toggledCaps.state.modifiersChanged([])
    try toggledCaps.type(" vbh")
    toggledCaps.option()
    toggledCaps.advance()
    expectEqual(toggledCaps.text, "existing: GHBDTN мир")

    let capsUndo = LayoutRunFixture(table: table)
    let capsWord = try require(capsUndo.type("ghbdtn ", flags: .maskAlphaShift))
    check(LayoutReplacement(word: capsWord, target: .russian, trailingSpace: true).perform(table: table, select: { capsUndo.language = $0; return true }, send: capsUndo.send, sendText: capsUndo.sendText))
    capsUndo.state.corrected(capsWord, from: .english, space: true)
    expectEqual(capsUndo.text, "existing: ПРИВЕТ ")
    capsUndo.option()
    capsUndo.advance()
    expectEqual(capsUndo.text, "existing: GHBDTN ")
    expectEqual(capsUndo.state.strokes.count, 7)

    let fixture = LayoutRunFixture(table: table)
    try fixture.type("ghbdtn vbh")
    fixture.receiverLanguage = fixture.language
    let strokes = fixture.state.strokes
    for expected in ["ghbdtn мир", "ghbdtn vbh", "ghbdtn мир"] {
        fixture.sent.removeAll()
        fixture.option()
        check(fixture.sent.isEmpty, "replacement waits for injected clock")
        fixture.advance()
        expectEqual(fixture.text, "existing: " + expected)
        expectEqual(fixture.sent, Array(repeating: LayoutStroke(51), count: 3))
        expectEqual(fixture.state.strokes, strokes)
    }
    expectEqual(fixture.language, .russian)
    expectEqual(fixture.selections, 0)

    let manualChoice = LayoutRunFixture(table: table)
    try manualChoice.type("hello")
    manualChoice.option()
    manualChoice.advance()
    let manualBoundary = try require(manualChoice.type(" "))
    check(manualBoundary.isEmpty, "space must not autocorrect an explicit manual choice back")
    expectEqual(manualChoice.state.strokes.count, 6)
    expectEqual(manualChoice.text, "existing: руддщ ")

    let corrected = LayoutRunFixture(table: table)
    try corrected.type("hello ")
    let word = try require(corrected.type("ghbdtn "))
    check(LayoutReplacement(word: word, target: .russian, trailingSpace: true).perform(table: table, select: { corrected.language = $0; return true }, send: corrected.send, sendText: corrected.sendText))
    corrected.state.corrected(word, from: .english, space: true)
    let entire = corrected.state.strokes
    expectEqual(corrected.text, "existing: hello привет ")
    corrected.sent.removeAll()
    corrected.option()
    corrected.advance()
    expectEqual(corrected.text, "existing: hello ghbdtn ")
    expectEqual(corrected.language, .english)
    expectEqual(corrected.sent.filter { $0.code == 51 }.count, 7)
    expectEqual(corrected.state.strokes, entire)
    corrected.option()
    corrected.advance()
    expectEqual(corrected.text, "existing: hello привет ")
    expectEqual(corrected.language, .russian)

    for next in [" ", "мир"] {
        let mixed = LayoutRunFixture(table: table)
        try mixed.type("hello ")
        let candidate = try require(mixed.type("ghbdtn "))
        check(LayoutReplacement(word: candidate, target: .russian, trailingSpace: true).perform(table: table, select: { mixed.language = $0; return true }, send: mixed.send, sendText: mixed.sendText))
        mixed.state.corrected(candidate, from: .english, space: true)
        try mixed.type(next)
        let all = mixed.state.strokes
        mixed.sent.removeAll()
        mixed.option()
        mixed.advance()
        if next == " " {
            expectEqual(mixed.text, "existing: hello привет  ")
            expectEqual(mixed.selections, 1)
            check(all.isEmpty)
        } else {
            expectEqual(mixed.text, "existing: hello привет vbh")
        }
        expectEqual(mixed.sent.filter { $0.code == 51 }.count, next == " " ? 0 : 3)
    }

    let edited = LayoutRunFixture(table: table)
    try edited.type("Ghbdtn, vbhs")
    edited.state.keyDown(LayoutStroke(51), letter: false)
    _ = edited.send(LayoutStroke(51))
    let editedStrokes = edited.state.strokes
    edited.sent.removeAll()
    edited.option()
    edited.advance()
    expectEqual(edited.text, "existing: Ghbdtn, мир")
    expectEqual(edited.sent.filter { $0.code == 51 }.count, 3)
    check(editedStrokes.contains { $0.shift }, "Shift retained in run")
    check(editedStrokes.contains { $0.code == 49 }, "space retained in run")
    check(editedStrokes.contains { $0.code == 43 }, "punctuation retained in run")

    for code: UInt16 in [36, 48, 53, 123, 124, 125, 126, 115, 119, 116, 121, 117] {
        let boundary = LayoutRunFixture(table: table)
        try boundary.type("abc def")
        boundary.state.keyDown(LayoutStroke(code), letter: false)
        boundary.option()
        expectEqual(boundary.selections, 1)
        check(boundary.jobs.isEmpty, "boundary never replaces preceding run")
    }
    let cancelled = LayoutRunFixture(table: table)
    try cancelled.type("ghbdtn vbh")
    cancelled.sent.removeAll()
    cancelled.option()
    cancelled.reset()
    cancelled.advance()
    check(cancelled.sent.isEmpty, "invalidated target never receives delayed replacement")
    cancelled.option()
    expectEqual(cancelled.selections, 1)

    let interrupted = LayoutRunFixture(table: table)
    try interrupted.type("ghbdtn vbh")
    interrupted.sent.removeAll()
    interrupted.onSend = {
        interrupted.onSend = nil
        interrupted.reset()
        interrupted.state.keyDown(LayoutStroke(0), letter: true)
    }
    interrupted.option()
    interrupted.advance()
    expectEqual(interrupted.sent, [LayoutStroke(51)])
    expectEqual(interrupted.state.strokes, [LayoutStroke(0)])
    check(interrupted.state.manualReplacement(current: interrupted.language, table: table) != nil, "cancelled completion preserves newly started run")

    let capped = LayoutRunFixture(table: table)
    try capped.type(String(repeating: "a", count: 512))
    expectEqual(capped.state.strokes.count, 512)
    capped.sent.removeAll()
    capped.option()
    capped.advance()
    expectEqual(capped.sent.filter { $0.code == 51 }.count, 512)
    expectEqual(capped.text, "existing: " + String(repeating: "ф", count: 512))
    try capped.type("ф")
    check(capped.state.overflowed && capped.state.strokes.isEmpty, "overflow cannot convert a partial run")
    capped.state.keyDown(LayoutStroke(51), letter: false)
    try capped.type("ф")
    check(capped.state.strokes.isEmpty, "overflow stays blocked until run ends")
    capped.reset()
    try capped.type("ф")
    expectEqual(capped.state.strokes.count, 1)
    capped.state.keyDown(LayoutStroke(51), letter: false)
    capped.option()
    expectEqual(capped.selections, 1)
    check(!LayoutReplacement(word: Array(repeating: LayoutStroke(0), count: 513), target: .english, trailingSpace: false).perform(table: table, select: { _ in check(false); return true }, send: { _ in check(false); return true }))
    check(!table.isText(LayoutStroke(122)), "function key cannot inflate deletion count")
}
