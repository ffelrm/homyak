import AppKit
import HomyakCore
import LayoutModule

func layoutForeignTypoChecks(table: LayoutTable) throws {
    let words: Set<String> = ["меню", "маню", "работаю", "работал", "привет", "Саша", "мерзить", "запкшу", "пкшить"]
    func known(_ text: String, _ language: LayoutLanguage) -> Bool {
        language == .russian ? words.contains(text) : text == "Ivan"
    }
    for (input, output, typo) in [("vty,", "меню", true), ("hf,jnf,", "работаю", true), ("ghbdtn,", "привет,", false), ("ghbdtn", "привет", false), ("Ghbdtn", "Привет", false), ("Cfif", "Саша", false)] {
        for released in [false, true] {
            let original = try require(table.strokes(for: input, in: .english))
            var state = LayoutTypingState(report: { _ in })
            for stroke in original { state.keyDown(stroke.code, flags: stroke.flags, table: table, language: .english) }
            let boundary = LayoutStroke(49)
            let learningInput = state.learningInput(current: .english, table: table)?.ending(with: boundary, language: .english, table: table)
            let completed = try require(state.keyDown(boundary.code, flags: [], table: table, language: .english))
            let decision = LayoutDecision.conversion(completed, current: .english, table: table, typoFix: true, deadline: 0.04, now: { 0 }, known: known)
            check(decision.reason != nil)
            expectEqual(decision.typo != nil, typo)
            var plan = LayoutCorrection(word: completed, boundary: LayoutReplayStroke(boundary, text: " "), now: 0)
            check(decision.apply(to: &plan, now: 0) != nil)
            var visible = input
            var language = LayoutLanguage.english
            if released { check(plan.release(now: 0.05)); visible += " " }
            check(plan.perform(table: table, target: plan.target(from: .english), select: { language = .russian; return true }, send: { item in
                if item.stroke.code == 51 { visible.removeLast() } else { visible += item.text ?? table.string([item.stroke], in: language) }
                return true
            }))
            if !released { visible += " " }
            expectEqual(visible, output + " ")
            expectEqual(language, .russian)
            state.correctionCompleted(plan, from: .english, table: table)
            if typo {
                let undo = try require(state.manualReplacement(current: .russian, table: table))
                check(undo.undoesTypo)
                expectEqual(undo.target, .english)
                expectEqual(undo.retypingLanguage, .english)
                check(undo.perform(table: table, select: { language = $0; return true }, send: { stroke in
                    if stroke.code == 51 { visible.removeLast() } else { visible += table.string([stroke], in: language) }
                    return true
                }, sendText: { _, text in visible += text; return true }))
                expectEqual(visible, input + " ")
                expectEqual(language, .english)
                let vocabulary = LayoutVocabulary(defaults: LayoutTokenDefaults())
                let learning = LayoutLearning(vocabulary: vocabulary, report: { _ in })
                let learned = try require(learningInput)
                learning.automatic(word: learned.word, language: .english, tokenLength: learned.tokenLength, separated: learned.separated, typo: true)
                learning.undoTypo()
                expectEqual(vocabulary.action(for: input), .keep)
                let kept = LayoutDecision.conversion(original, current: .english, table: table, vocabulary: vocabulary, typoFix: true, deadline: 1, now: { 0 }, known: known)
                check(kept.reason == nil && kept.typo == nil)
            }
        }
    }
    let sasha = try require(table.strokes(for: "Cfif", in: .english))
    let question = try require(table.strokes(for: "?", in: .english)?.first)
    var plan = LayoutCorrection(word: sasha, boundary: LayoutReplayStroke(question, text: "?"), now: 0)
    check(plan.release(now: 0.05))
    var visible = "Cfif?"
    check(plan.perform(table: table, target: .russian, select: { true }, send: { item in
        if item.stroke.code == 51 { visible.removeLast() } else { visible += item.text ?? "" }
        return true
    }))
    expectEqual(visible, "Саша,")
    for input in ["cfif", "CFIF"] {
        var queries: [String] = []
        _ = LayoutDecision.conversion(try require(table.strokes(for: input, in: .english)), current: .english, table: table) { text, _ in queries.append(text); return false }
        check(!queries.contains("Саша"))
    }
    for input in ["vty,", "hf,jnf,", "ghbdtn,", "ghbdtn", "Ivan"] {
        let strokes = try require(table.strokes(for: input, in: .english))
        let disabled = LayoutDecision.conversion(strokes, current: .english, table: table, typoFix: false, deadline: 1, now: { 0 }, known: known)
        let previous = LayoutDecision.conversion(strokes, current: .english, table: table, known: known)
        expectEqual(disabled.reason, previous.reason)
        expectEqual(disabled.suffix, previous.suffix)
        expectEqual(disabled.rejection, previous.rejection)
        check(disabled.typo == nil)
    }
    for input in ["vth;bnm", "pfgeie", "geibnm"] {
        let decision = LayoutDecision.conversion(try require(table.strokes(for: input, in: .english)), current: .english, table: table, typoFix: true, deadline: 1, now: { 0 }, known: known)
        check(decision.typo == nil)
    }
    let vocabulary = LayoutVocabulary(defaults: LayoutTokenDefaults())
    let learning = LayoutLearning(vocabulary: vocabulary, report: { _ in })
    learning.automatic(word: "ghbdtn", language: .english)
    learning.manual(word: "привет", source: .russian, target: .english, separated: true, known: { _ in true })
    check(vocabulary.action(for: "ghbdtn") == nil)
    learning.continued(by: LayoutStroke(0), table: table)
    check(vocabulary.action(for: "ghbdtn") == nil)
    check(vocabulary.candidate(for: "ghbdtn", action: .keep) != nil)
    for word in ["vty,", "менб"] {
        vocabulary.add(word, action: .keep)
        let decision = LayoutDecision.conversion(try require(table.strokes(for: "vty,", in: .english)), current: .english, table: table, vocabulary: vocabulary, typoFix: true, deadline: 1, now: { 0 }, known: known)
        check(decision.typo == nil)
        vocabulary.remove(word)
    }
    let expired = LayoutDecision.conversion(try require(table.strokes(for: "vty,", in: .english)), current: .english, table: table, typoFix: true, deadline: 0.04, now: { 0.04 }, known: known)
    check(expired.typo == nil)
    let original = try require(table.strokes(for: "vty,", in: .english))
    let pending = LayoutDecision.conversion(original, current: .english, table: table, typoFix: true, deadline: 0.04, now: { 0 }, known: known)
    check(pending.typo != nil)
    var overdue = LayoutCorrection(word: original, boundary: LayoutReplayStroke(LayoutStroke(49)), now: 0)
    check(pending.apply(to: &overdue, now: 0.04) == nil)
    check(overdue.typoWord == nil)
    var released = LayoutCorrection(word: original, boundary: LayoutReplayStroke(LayoutStroke(49)), now: 0)
    check(released.release(now: 0.04))
    check(pending.apply(to: &released, now: 0) == nil)
    check(released.typoWord == nil)
}
