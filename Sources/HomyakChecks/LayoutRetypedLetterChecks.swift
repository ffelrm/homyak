import CoreGraphics
import Foundation
import HomyakCore
import LayoutModule

private struct SwallowedLetterScreen {
    let table: LayoutTable
    var state = LayoutTypingState(report: { _ in }, reportBackspace: { _ in })
    var text = ""
    var backspaces = 0
    init(table: LayoutTable) {
        self.table = table
        state.resumeAtWordStart()
    }
    mutating func type(_ value: String, swallowed: Bool = false) throws {
        for stroke in try require(table.strokes(for: value, in: .russian)) {
            state.keyDown(stroke.code, flags: stroke.flags, table: table, language: .russian)
            if !swallowed { text += table.string([stroke], in: .russian) }
        }
    }
    mutating func erase(_ count: Int) {
        for _ in 0..<count {
            state.keyDown(51, flags: [], table: table, language: .russian)
            if !text.isEmpty { text.removeLast() }
        }
    }
    mutating func finish(with boundary: String, words: Set<String>) throws -> LayoutLogEvent? {
        let stroke = try require(table.strokes(for: boundary, in: .russian)?.first)
        backspaces = state.wordShapeContext.backspaces
        let word = try require(state.keyDown(stroke.code, flags: stroke.flags, table: table, language: .russian))
        guard !word.isEmpty else { text += boundary; return nil }
        var plan = state.correction(word: word, boundary: LayoutReplayStroke(stroke, text: boundary), now: 0)
        let table = self.table
        let typo = LayoutTypoFix.replacement(plan.word, current: .russian, table: table, enabled: plan.startKnown, prepareInsertion: { 1 }, backspaces: backspaces, deadline: 1, now: { 0 }) { text, _ in words.contains(text) }
        check(plan.release(now: 1))
        text += boundary
        if let fixed = typo.strokes { plan.fixTypo(with: fixed) }
        guard plan.typoWord != nil else { return typo.rejection }
        var screen = text
        check(plan.perform(table: table, target: .russian, select: { true }, send: { item in
            if item.stroke.code == 51 { if !screen.isEmpty { screen.removeLast() } }
            else { screen += item.text ?? table.string([item.stroke], in: .russian) }
            return true
        }))
        text = screen
        return nil
    }
}

func layoutRetypedLetterChecks(table: LayoutTable) throws {
    expectEqual(LayoutLogEvent.typoRetyped.rawValue, "skip typo: repeated letter after backspace")

    var popup = SwallowedLetterScreen(table: table)
    try popup.type("работай с п")
    popup.erase(1)
    try popup.type("ре")
    try popup.type("б", swallowed: true)
    try popup.type("ят")
    popup.erase(2)
    try popup.type("бятами")
    expectEqual(popup.text, "работай с ребятами")
    let popupRejection = try popup.finish(with: " ", words: ["ребятами"])
    expectEqual(popup.backspaces, 3)
    expectEqual(popup.text, "работай с ребятами ")
    expectEqual(popupRejection, .typoRetyped)

    var comma = SwallowedLetterScreen(table: table)
    try comma.type("должно дел")
    try comma.type("а", swallowed: true)
    try comma.type("тс")
    comma.erase(2)
    try comma.type("аться")
    expectEqual(comma.text, "должно делаться")
    let commaRejection = try comma.finish(with: ",", words: ["делаться"])
    expectEqual(comma.text, "должно делаться,")
    expectEqual(commaRejection, .typoRetyped)

    var untouched = SwallowedLetterScreen(table: table)
    try untouched.type("работай с реббятами")
    let untouchedRejection = try untouched.finish(with: " ", words: ["ребятами"])
    expectEqual(untouched.text, "работай с ребятами ")
    expectEqual(untouchedRejection, nil)

    var corrected = SwallowedLetterScreen(table: table)
    try corrected.type("мы додл")
    corrected.erase(2)
    try corrected.type("ложны")
    expectEqual(corrected.text, "мы доложны")
    let correctedRejection = try corrected.finish(with: " ", words: ["должны"])
    expectEqual(corrected.backspaces, 2)
    expectEqual(corrected.text, "мы должны ")
    expectEqual(correctedRejection, nil)

    var previous = SwallowedLetterScreen(table: table)
    try previous.type("даа")
    previous.erase(1)
    try previous.type(" приветт")
    let previousRejection = try previous.finish(with: " ", words: ["привет"])
    expectEqual(previous.backspaces, 0)
    expectEqual(previous.text, "да привет ")
    expectEqual(previousRejection, nil)

    func fix(_ input: String, _ words: Set<String>, backspaces: Int) throws -> (String?, LayoutLogEvent?) {
        let answer = LayoutTypoFix.replacement(try require(table.strokes(for: input, in: .russian)), current: .russian, table: table, enabled: true, backspaces: backspaces, deadline: 1, now: { 0 }) { text, _ in words.contains(text) }
        return (answer.strokes.map { table.string($0, in: .russian) }, answer.rejection)
    }
    for (input, word, fixed) in [("реббятами", "ребятами", "ребятами"), ("РЕББЯТА", "ребята", "РЕБЯТА"), ("приветт", "привет", "привет"), ("классс", "класс", "класс"), ("длиннный", "длинный", "длинный")] {
        let words: Set<String> = [word]
        expectEqual(try fix(input, words, backspaces: 0).0, fixed)
        expectEqual(try fix(input, words, backspaces: 1).0, nil)
        expectEqual(try fix(input, words, backspaces: 1).1, .typoRetyped)
    }
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("homyak-retyped-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("lexicon.txt")
    try layoutLexiconLine("ребята", frequency: 50).write(to: file, atomically: true, encoding: .utf8)
    for (backspaces, fixed) in [(0, "Ребята"), (1, nil)] as [(Int, String?)] {
        let answer = LayoutTypoFix.replacement(try require(table.strokes(for: "Рребята", in: .russian)), current: .russian, table: table, enabled: true, backspaces: backspaces, lexicon: LayoutLexicon(url: file), deadline: 1, now: { 0 }) { _, _ in false }
        expectEqual(answer.strokes.map { table.string($0, in: .russian) }, fixed)
    }
    for (input, word) in [("доложны", "должны"), ("приывет", "привет"), ("првиет", "привет"), ("привт", "привет"), ("приыет", "привет"), ("рассписание", "расписание"), ("програма", "программа")] {
        let words: Set<String> = [word]
        let before = try fix(input, words, backspaces: 0)
        let after = try fix(input, words, backspaces: 1)
        let repeated = input == "рассписание"
        expectEqual(after.0, repeated ? nil : before.0)
        check(before.0 != nil)
    }
}

func layoutPressAndHoldChecks(table: LayoutTable) throws {
    func swallowed(seen: Bool) throws -> SwallowedLetterScreen {
        var screen = SwallowedLetterScreen(table: table)
        try screen.type("разрабатывай даль")
        try screen.type("б", swallowed: true)
        if seen { screen.state.distrustWord() }
        try screen.type("ше")
        expectEqual(screen.text, "разрабатывай дальше")
        return screen
    }
    var missed = try swallowed(seen: false)
    _ = try missed.finish(with: " ", words: ["дальше"])
    expectEqual(missed.text, "разрабатывайдальше ")

    var seen = try swallowed(seen: true)
    check(seen.state.manualReplacement(current: .russian, table: table) == nil)
    check(seen.state.learningInput(current: .russian, table: table) == nil)
    check(seen.state.manualBlocked)
    let rejection = try seen.finish(with: " ", words: ["дальше"])
    expectEqual(seen.text, "разрабатывай дальше ")
    expectEqual(rejection, nil)
    check(seen.state.manualReplacement(current: .russian, table: table) == nil)
    check(seen.state.startKnownAtCursor)
    check(seen.state.manualBlocked)
    try seen.type("приветт")
    check(!seen.state.manualBlocked)
    check(seen.state.manualReplacement(current: .russian, table: table) != nil)
    let nextRejection = try seen.finish(with: " ", words: ["привет"])
    expectEqual(seen.text, "разрабатывай дальше привет ")
    expectEqual(nextRejection, nil)

    var erased = SwallowedLetterScreen(table: table)
    try erased.type("с ре")
    try erased.type("б", swallowed: true)
    erased.state.distrustWord()
    try erased.type("ят")
    erased.erase(2)
    check(erased.state.manualReplacement(current: .russian, table: table) == nil)
    try erased.type("бятами")
    _ = try erased.finish(with: " ", words: ["ребятами"])
    expectEqual(erased.text, "с ребятами ")

    var early = SwallowedLetterScreen(table: table)
    try early.type("с р")
    early.state.distrustWord()
    early.erase(1)
    try early.type("ырус")
    check(early.state.earlyWord.isEmpty)
    check(early.state.word.blocked && early.state.manualBlocked)
    _ = try early.finish(with: " ", words: [])
    try early.type("ырус")
    expectEqual(early.state.earlyWord.count, 4)
    early.state.reset()
    check(!early.state.manualBlocked)

    for (code, text) in [(36, "\n"), (48, "\t"), (49, " ")] as [(UInt16, String)] {
        var closed = SwallowedLetterScreen(table: table)
        try closed.type("даль")
        closed.state.distrustWord()
        try closed.type("ше")
        closed.state.keyDown(code, flags: [], table: table, language: .russian, literal: text)
        check(closed.state.manualBlocked)
        check(closed.state.startKnownAtCursor)
        var returned = closed
        returned.state.keyDown(51, flags: [], table: table, language: .russian)
        try returned.type("ырус")
        check(returned.state.earlyWord.isEmpty && returned.state.manualBlocked)
        check(returned.state.manualReplacement(current: .russian, table: table) == nil)
        returned.state.keyDown(49, flags: [], table: table, language: .russian)
        try returned.type("ырус")
        expectEqual(returned.state.earlyWord.count, 4)
        check(!returned.state.manualBlocked)
        var moved = closed
        moved.state.keyDown(123, flags: [], table: table, language: .russian)
        check(!moved.state.manualBlocked)
        var further = closed
        try further.type("да")
        further.state.keyDown(49, flags: [], table: table, language: .russian)
        check(!further.state.manualBlocked)
        for _ in 0..<4 { further.state.keyDown(51, flags: [], table: table, language: .russian) }
        try further.type("ырус")
        check(further.state.earlyWord.isEmpty && further.state.manualBlocked)
    }

    var cancelled = LayoutTypingState(report: { _ in }, reportBackspace: { _ in })
    cancelled.distrustClosedWord()
    check(cancelled.manualBlocked)
    check(cancelled.watchesMouse)
    _ = cancelled.untrackedKeyDown(49, flags: [], boundary: true)
    check(cancelled.manualBlocked && cancelled.startKnownAtCursor)
    var resumed = cancelled
    for stroke in try require(table.strokes(for: "ырус", in: .russian)) { resumed.keyDown(stroke.code, flags: stroke.flags, table: table, language: .russian) }
    check(!resumed.manualBlocked)
    expectEqual(resumed.earlyWord.count, 4)
    cancelled.keyDown(51, flags: [], table: table, language: .russian)
    for stroke in try require(table.strokes(for: "ырус", in: .russian)) { cancelled.keyDown(stroke.code, flags: stroke.flags, table: table, language: .russian) }
    check(cancelled.earlyWord.isEmpty && cancelled.manualBlocked)

    func continues(_ state: LayoutTypingState) throws -> LayoutTypingState {
        var state = state
        for stroke in try require(table.strokes(for: "ырус", in: .russian)) { state.keyDown(stroke.code, flags: stroke.flags, table: table, language: .russian) }
        return state
    }
    let recipient = LayoutActivation(pid: 1, epoch: 0)
    var queued = LayoutTypingState(report: { _ in }, reportBackspace: { _ in })
    var retained = LayoutRetainedQueue<Int>(report: { _ in })
    check(retained.begin([49], recipient: recipient) != nil)
    queued.distrustClosedWord()
    check(retained.append(0, recipient: recipient, state: &queued))
    check(queued.manualBlocked)
    _ = queued.untrackedKeyDown(49, flags: [], boundary: true)
    check(queued.manualBlocked)
    var queuedBack = queued
    queuedBack.keyDown(51, flags: [], table: table, language: .russian)
    check(try continues(queuedBack).earlyWord.isEmpty)
    var replayedBack = queued
    _ = replayedBack.untrackedKeyDown(51, flags: [])
    let replayedTail = try continues(replayedBack)
    check(replayedTail.earlyWord.isEmpty && replayedTail.manualBlocked)
    var middle = LayoutTypingState(report: { _ in }, reportBackspace: { _ in })
    middle.distrustWord()
    for reason in [LayoutEmptyWordReason.activationRetained, .layoutSwitch, .replayOther, .retainedCopy, .refresh, .unsupported, .otherEvent] {
        middle.reset(reason: reason)
        let tail = try continues(middle)
        check(tail.earlyWord.isEmpty && tail.manualBlocked, "\(reason.rawValue)")
    }
    for reason in [LayoutEmptyWordReason.click, .arrow, .command, .control, .option, .function, .appSwitch, .selection, .secure, .invalidated] {
        var left = middle
        left.reset(reason: reason)
        check(!left.manualBlocked && !left.word.blocked, "\(reason.rawValue)")
        expectEqual(try continues(left).earlyWord.count, 4)
    }

    for early in [false, true] {
        var cancelling = LayoutTypingState(report: { _ in }, reportBackspace: { _ in })
        LayoutPressAndHold.apply(wordClosed: !early, update: { $0(&cancelling) }, cancel: {
            cancelling.reset(reason: .pressAndHold)
            _ = cancelling.untrackedKeyDown(49, flags: [], boundary: true)
            _ = cancelling.untrackedKeyDown(51, flags: [])
        })
        check(cancelling.manualBlocked && cancelling.word.blocked)
        let tail = try continues(cancelling)
        check(tail.earlyWord.isEmpty && tail.manualBlocked)
    }
    var delivered = LayoutTypingState(report: { _ in }, reportBackspace: { _ in })
    LayoutPressAndHold.apply(wordClosed: true, update: { $0(&delivered) }, cancel: {
        delivered.reset(reason: .pressAndHold)
        _ = delivered.untrackedKeyDown(49, flags: [], boundary: true)
    })
    check(delivered.manualBlocked && delivered.startKnownAtCursor && !delivered.word.blocked)
    expectEqual(try continues(delivered).earlyWord.count, 4)
    for closed in [false, true] {
        var function = LayoutTypingState(report: { _ in }, reportBackspace: { _ in })
        if closed { function.distrustClosedWord() } else { function.distrustWord() }
        function.modifiersChanged(.maskSecondaryFn)
        function.modifiersChanged([])
        check(function.manualBlocked)
        expectEqual(function.word.blocked, !closed)
        function.keyDown(51, flags: [], table: table, language: .russian)
        check(try continues(function).earlyWord.isEmpty)
        function.keyDown(123, flags: .maskSecondaryFn, table: table, language: .russian)
        check(!function.manualBlocked)
    }

    let popup: [String: Any] = [kCGWindowOwnerName as String: "com.apple.PressAndHold", kCGWindowLayer as String: 20]
    let editor: [String: Any] = [kCGWindowOwnerName as String: "TextEdit", kCGWindowLayer as String: 0]
    check(LayoutPressAndHold.visible([editor, popup]))
    check(LayoutPressAndHold.visible([[kCGWindowOwnerName as String: "PAH_Extension"]]))
    check(!LayoutPressAndHold.visible([editor, [:]]))
    check(!LayoutPressAndHold.visible([]))

    let queue = DispatchQueue(label: "homyak.checks.press-and-hold")
    check(LayoutPressAndHold.visible(within: 5, on: queue) { true })
    check(!LayoutPressAndHold.visible(within: 5, on: queue) { false })
    let stalled = DispatchSemaphore(value: 0)
    check(!LayoutPressAndHold.visible(within: 0.001, on: queue) { stalled.wait(); return true })
    stalled.signal()
    check(LayoutPressAndHold.visible(within: 5, on: queue) { true })
    check(LayoutPressAndHold.decisionLimit <= 0.01)

    var watch = LayoutPressAndHold()
    let first = watch.keyDown()
    check(watch.isLast(first))
    let second = watch.keyDown()
    check(!watch.isLast(first))
    check(watch.isLast(second))
    watch.reported()
    check(!watch.isLast(second))
    check(zip(LayoutPressAndHold.delays, LayoutPressAndHold.delays.dropFirst()).allSatisfy { $0 < $1 })
}

func layoutRepeatDiagnosticChecks() {
    var repeats = LayoutRepeatDiagnostic()
    var messages: [String] = []
    func press(_ code: UInt16, repeated: Bool = false, at time: TimeInterval) {
        if let message = repeats.keyDown(code: code, autorepeat: repeated, now: time) { messages.append(message) }
    }
    press(0, at: 1)
    press(1, at: 1.1)
    press(1, at: 1.2)
    check(messages.isEmpty)
    for step in 0..<20 { press(1, repeated: true, at: 1.7 + Double(step) * 0.083) }
    check(messages.isEmpty)
    press(2, repeated: true, at: 4)
    expectEqual(messages, ["key repeat: early sameKey=false interval=2800"])
    press(2, repeated: true, at: 4.083)
    expectEqual(messages.count, 1)
    press(3, at: 5)
    press(3, repeated: true, at: 5.09)
    expectEqual(messages.last, "key repeat: early sameKey=true interval=90")
    press(3, repeated: true, at: 5.17)
    expectEqual(messages.count, 2)
    press(4, at: 6)
    press(4, repeated: true, at: 6.225)
    expectEqual(messages.count, 2)
    var first = LayoutRepeatDiagnostic()
    check(first.keyDown(code: 5, autorepeat: true, now: 1) == nil)
}
