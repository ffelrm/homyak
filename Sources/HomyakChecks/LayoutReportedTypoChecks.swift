import Foundation
import HomyakCore
import LayoutModule

func layoutReportedTypoChecks(table: LayoutTable) throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("homyak-reported-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    func lexicon(_ counts: [String: Int]) throws -> LayoutLexicon {
        let file = folder.appendingPathComponent(UUID().uuidString + ".txt")
        try counts.map { layoutLexiconLine($0.key, frequency: $0.value) }.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        return LayoutLexicon(url: file)
    }
    func strokes(_ word: String) throws -> [LayoutStroke] { try require(table.strokes(for: word, in: .russian)) }
    func result(_ word: String, counts: [String: Int] = [:], words: Set<String>) throws -> (String?, LayoutLogEvent?) {
        let answer = LayoutTypoFix.replacement(try strokes(word), current: .russian, table: table, enabled: true, lexicon: try lexicon(counts), deadline: 1, now: { 0 }) { text, _ in words.contains(text) }
        return (answer.strokes.map { table.string($0, in: .russian) }, answer.rejection)
    }

    expectEqual(try result("рпибито", words: ["прибито"]).0, "прибито")
    expectEqual(try result("рпибито", counts: ["прибито": 19], words: ["прибито"]).0, "прибито")
    expectEqual(try result("РПИБИТО", words: ["прибито"]).0, "ПРИБИТО")
    expectEqual(try result("Рпибито", words: ["прибито"]).0, nil)
    expectEqual(try result("Рпибито", counts: ["прибито": 20], words: ["прибито"]).0, "Прибито")
    expectEqual(try result("рпибито", words: []).0, nil)
    let competing = try result("рпибито", words: ["прибито", "рпибитто"])
    check(competing.0 == nil && competing.1 == .typoAmbiguous)
    expectEqual(try result("посторить", words: ["построить"]).0, "построить")
    expectEqual(try result("посторить", words: ["построить", "повторить"]).0, nil)
    expectEqual(try result("посторить", counts: ["построить": 5], words: ["построить", "повторить"]).0, nil)
    expectEqual(try result("обсуджления", words: ["обсуждения"]).0, nil)
    let dent: Set<String> = ["Дент", "день", "лент"]
    expectEqual(try result("дент", counts: ["день": 2908], words: dent).0, "день")
    expectEqual(try result("Дент", counts: ["день": 2908], words: dent).0, nil)
    expectEqual(try result("дент", counts: ["день": 2908, "дент": 1], words: dent).0, nil)
    expectEqual(try result("дент", counts: ["день": 999], words: dent).0, nil)
    expectEqual(try result("дент", counts: ["день": 2908, "лент": 300], words: dent).0, nil)
    expectEqual(try result("дент", words: dent).0, nil)

    let gvozd = try strokes("гвоздми")
    var time: TimeInterval = 0
    var lengthLookups = 0
    let fast = LayoutTypoFix.replacement(gvozd, current: .russian, table: table, enabled: true, prepareInsertion: {
        time = 0.05
        return time + LayoutTypoFix.insertionInterval
    }, lexicon: try lexicon(["гвоздями": 67]), deadline: 0.04, now: { time }) { text, _ in
        if text.count != gvozd.count { lengthLookups += 1; time += 0.2 }
        return false
    }
    expectEqual(fast.strokes.map { table.string($0, in: .russian) }, "гвоздями")
    expectEqual(lengthLookups, 0)
    expectEqual(try result("нахдки", counts: ["находки": 268], words: []).0, "находки")
    time = 0
    let slow = LayoutTypoFix.replacement(gvozd, current: .russian, table: table, enabled: true, prepareInsertion: {
        time = 0.05
        return time + LayoutTypoFix.insertionInterval
    }, lexicon: try lexicon(["гвоздями": 67, "гвоздьми": 2]), deadline: 0.04, now: { time }) { text, _ in
        if text.count != gvozd.count { time += 0.2 }
        return false
    }
    check(slow.strokes == nil, "two lexicon candidates still need the whole search")

    let typed = try strokes("рпибито")
    var released = LayoutCorrection(word: typed, boundary: LayoutReplayStroke(LayoutStroke(49), text: " "), now: 0)
    let late = LayoutTypoFix.replacement(typed, current: .russian, table: table, enabled: true, prepareInsertion: {
        check(released.release(now: 0.05))
        return 0.55
    }, deadline: 0.04, now: { 0 }) { text, _ in text == "прибито" }
    released.fixTypo(with: try require(late.strokes))
    check(released.typoWord != nil)
    var visible = "рпибито "
    check(released.perform(table: table, target: released.target(from: .russian), select: { check(false); return false }, send: { item in
        if item.stroke.code == 51 { visible.removeLast() } else { visible += item.text ?? table.string([item.stroke], in: .russian) }
        return true
    }))
    expectEqual(visible, "прибито ")

    func type(_ text: String, into state: inout LayoutTypingState) throws {
        for stroke in try strokes(text) { state.keyDown(stroke.code, flags: stroke.flags, table: table, language: .russian) }
    }
    func space(_ state: inout LayoutTypingState) -> [LayoutStroke]? { state.keyDown(49, flags: [], table: table, language: .russian) }
    func startKnown(_ setup: (inout LayoutTypingState) throws -> Void, end: UInt16 = 49) throws -> Bool {
        var state = LayoutTypingState(report: { _ in })
        try setup(&state)
        try type("ждения", into: &state)
        let completed = try require(state.keyDown(end, flags: [], table: table, language: .russian))
        expectEqual(table.string(completed, in: .russian), "ждения")
        return state.correction(word: completed, boundary: LayoutReplayStroke(LayoutStroke(end), text: end == 49 ? " " : nil), now: 0).startKnown
    }
    let returnKey: (inout LayoutTypingState) throws -> Void = { state in state.keyDown(36, flags: [], table: table, language: .russian) }
    check(try !startKnown { _ in })
    check(try startKnown(returnKey))
    check(try startKnown { state in try returnKey(&state); state.keyDown(48, flags: [], table: table, language: .russian) })
    check(try !startKnown { state in try returnKey(&state); try type("обсу", into: &state); state.reset(reason: .click) })
    check(try !startKnown { state in try returnKey(&state); state.keyDown(123, flags: [], table: table, language: .russian) })
    check(try !startKnown { state in try returnKey(&state); state.keyDown(0, flags: .maskCommand, table: table, language: .russian) })
    check(try !startKnown { state in try returnKey(&state); state.reset(reason: .appSwitch) })
    check(try startKnown { state in try returnKey(&state); try type("привет", into: &state); _ = space(&state) })
    check(try startKnown { state in state.reset(reason: .click); try type("привет", into: &state); _ = space(&state) })
    check(try !startKnown { state in try returnKey(&state); state.keyDown(51, flags: [], table: table, language: .russian) })
    check(try startKnown { state in try returnKey(&state); try type("привет", into: &state); _ = space(&state); state.resetForLayoutSwitch(via: .tis) })
    check(try !startKnown { state in state.reset(reason: .click); state.resetForLayoutSwitch(via: .tis) })
    check(try startKnown({ state in try returnKey(&state) }, end: 36))
    check(try !startKnown({ state in state.reset(reason: .click) }, end: 36))
    check(LayoutCorrection(word: typed, boundary: LayoutReplayStroke(LayoutStroke(49)), now: 0).startKnown)

    var clicked = LayoutTypingState(report: { _ in })
    clicked.reset(reason: .click)
    try type("ждения", into: &clicked)
    let fragment = try require(space(&clicked))
    let plan = clicked.correction(word: fragment, boundary: LayoutReplayStroke(LayoutStroke(49), text: " "), now: 0)
    func fix(enabled: Bool) -> String? {
        LayoutTypoFix.replacement(fragment, current: .russian, table: table, enabled: enabled, deadline: 1, now: { 0 }) { text, _ in text == "жжения" }
            .strokes.map { table.string($0, in: .russian) }
    }
    expectEqual(fix(enabled: true), "жжения")
    expectEqual(fix(enabled: true && plan.startKnown), nil)

    let discussion: Set<String> = ["обсуждения"]
    expectEqual(try result("обсуджления", counts: ["обсуждения": 300], words: discussion).0, "обсуждения")
    expectEqual(try result("обсуджления", counts: ["обсуждения": 299], words: discussion).0, nil)
    expectEqual(try result("обсуджления", counts: ["обсуждения": 300, "обсужлдения": 30], words: discussion).0, "обсуждения")
    expectEqual(try result("обсуджления", counts: ["обсуждения": 300, "обсужлдения": 31], words: discussion).0, nil)
    expectEqual(try result("Обсуджления", counts: ["обсуждения": 3000], words: discussion).0, nil)
    expectEqual(try result("ОБСУДЖЛЕНИЯ", counts: ["обсуждения": 3000], words: discussion).0, nil)
    expectEqual(try result("обсуджления", counts: ["обсуждения": 3000], words: discussion.union(["обсуждления"])).0, "обсуждления")
    expectEqual(try result("обсуджления", counts: ["обсуждения": 3000, "обсуджления": 1], words: discussion).0, nil)
    expectEqual(Array("обсуждения".utf8).withUnsafeBytes { LayoutLexicon.fingerprint(lowercaseUTF8: $0) }, LayoutLexicon.fingerprint("обсуждения"))
    expectEqual(Array("ёжик".utf8).withUnsafeBytes { LayoutLexicon.fingerprint(lowercaseUTF8: $0) }, LayoutLexicon.fingerprint("ёжик"))
    let twoLetters = Array("обсуджления")
    let twoLexicon = try lexicon(["обсуждения": 300])
    expectEqual(LayoutTypoFix.twoEdits(twoLetters, table: table, lexicon: twoLexicon, deadline: 1, now: { 0 }), "обсуждения")
    expectEqual(LayoutTypoFix.twoEdits(twoLetters, table: table, lexicon: twoLexicon, deadline: 1, now: { 2 }), nil)

    let twoTyped = try strokes("обсуджления")
    var twoPlan = LayoutCorrection(word: twoTyped, boundary: LayoutReplayStroke(LayoutStroke(49), text: " "), now: 0)
    let twoLate = LayoutTypoFix.replacement(twoTyped, current: .russian, table: table, enabled: true, prepareInsertion: {
        check(twoPlan.release(now: 0.05))
        return 0.55
    }, lexicon: twoLexicon, deadline: 0.04, now: { 0 }) { text, _ in text == "обсуждения" }
    twoPlan.fixTypo(with: try require(twoLate.strokes))
    check(twoPlan.typoWord != nil)
    var twoVisible = "обсуджления "
    check(twoPlan.perform(table: table, target: twoPlan.target(from: .russian), select: { check(false); return false }, send: { item in
        if item.stroke.code == 51 { twoVisible.removeLast() } else { twoVisible += item.text ?? table.string([item.stroke], in: .russian) }
        return true
    }))
    expectEqual(twoVisible, "обсуждения ")
    var twoState = LayoutTypingState(report: { _ in })
    try returnKey(&twoState)
    try type("обсуджления", into: &twoState)
    _ = space(&twoState)
    twoState.correctionCompleted(twoPlan, from: .russian, table: table)
    let twoUndo = try require(twoState.manualReplacement(current: .russian, table: table))
    expectEqual(twoUndo.wordDeletionCount, "обсуждения".count)
    check(twoUndo.perform(table: table, select: { _ in check(false); return false }, send: { stroke in
        if stroke.code == 51 { twoVisible.removeLast() }
        return true
    }, sendText: { _, text in twoVisible += text; return true }))
    expectEqual(twoVisible, "обсуджления ")
    var threeOff = LayoutCorrection(word: twoTyped, boundary: LayoutReplayStroke(LayoutStroke(49), text: " "), now: 0)
    check(threeOff.release(now: 0.05))
    threeOff.fixTypo(with: try strokes("обсужден"))
    check(threeOff.typoWord == nil)
}
