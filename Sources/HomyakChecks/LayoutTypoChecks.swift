import AppKit
import HomyakCore
import LayoutModule

func layoutTypoChecks(table: LayoutTable) throws {
    let suite = "HomyakTypoChecks.\(UUID().uuidString)"
    let defaults = try require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = HomyakSettings(defaults: defaults)
    check(!settings.layoutTypoFix)
    settings.layoutTypoFix = true
    check(settings.layoutTypoFix)
    settings.layoutTypoFix = false
    check(!settings.layoutTypoFix)
    let neighbors = LayoutTypoFix.neighbors(of: 43, table: table)
    expectEqual(Set(neighbors), Set<UInt16>([46, 47, 40, 37]))
    expectEqual(Set(neighbors.map { table.string([LayoutStroke($0)], in: .russian) }), Set(["ь", "ю", "л", "д"]))
    expectEqual(LayoutLogEvent.typoFix.rawValue, "typo fix")
    expectEqual(LayoutLogEvent.typoAmbiguous.rawValue, "skip typo: ambiguous")
    func strokes(_ word: String, _ language: LayoutLanguage = .russian) throws -> [LayoutStroke] {
        try require(table.strokes(for: word, in: language))
    }
    func result(_ word: String, words: Set<String> = ["меню"], enabled: Bool = true, language: LayoutLanguage = .russian, rule: LayoutRuleAction? = nil, layoutConverted: Bool = false) throws -> (word: String?, rejection: LayoutLogEvent?) {
        let result = LayoutTypoFix.replacement(try strokes(word, language), current: language, table: table, enabled: enabled, layoutConverted: layoutConverted, rule: rule, deadline: 1, now: { 0 }) { text, language in
            check(language == .russian)
            return words.contains(text)
        }
        return (result.strokes.map { table.string($0, in: language) }, result.rejection)
    }
    expectEqual(try result("менб").word, "меню")
    expectEqual(try result("Менб").word, "Меню")
    expectEqual(try result("МЕНБ").word, "МЕНЮ")
    expectEqual(try result("менб", words: ["менб", "меню"]).word, nil)
    expectEqual(try result("менб", words: ["меню", "мень"]).word, nil)
    expectEqual(try result("менб", words: ["меню", "мень"]).rejection, .typoAmbiguous)
    expectEqual(try result("менб", words: []).word, nil)
    expectEqual(try result("панина", words: ["Панина", "папина"]).word, nil)
    expectEqual(try result("Панина", words: ["Панина", "папина"]).word, nil)
    expectEqual(try result("панина", words: ["папина"]).word, "папина")
    expectEqual(try result("меб", words: ["мею"]).word, nil)
    expectEqual(try result("менб", enabled: false).word, nil)
    expectEqual(try result("vty,", language: .english).word, nil)
    expectEqual(try result("менб", rule: .keep).word, nil)
    expectEqual(try result("менб", layoutConverted: true).word, nil)
    for word in ["мЕнб", "МЕнБ", "менб1", "/менб", "менб.ру", String(repeating: "м", count: 65)] {
        expectEqual(try result(word).word, nil)
    }
    let typo = try strokes("менб")
    let unavailable = LayoutTypoFix.replacement(typo, current: .russian, table: table, enabled: true, deadline: 1, now: { 0 }) { _, _ in nil }
    check(unavailable.strokes == nil)
    var calls = 0
    let partial = LayoutTypoFix.replacement(typo, current: .russian, table: table, enabled: true, deadline: 1, now: { 0 }) { word, _ in
        calls += 1
        return calls == 3 ? nil : word == "меню"
    }
    check(partial.strokes == nil)
    var now: TimeInterval = 0
    calls = 0
    let expired = LayoutTypoFix.replacement(typo, current: .russian, table: table, enabled: true, deadline: 0.04, now: { now }) { word, _ in
        calls += 1
        now = 0.04
        return word == "меню"
    }
    check(expired.strokes == nil)
    expectEqual(calls, 1)
    let alreadyExpired = LayoutTypoFix.replacement(typo, current: .russian, table: table, enabled: true, deadline: 0.04, now: { 0.04 }) { _, _ in check(false); return true }
    check(alreadyExpired.strokes == nil)
    let wrongLayout = try strokes("ghbdtn", .english)
    let layout = LayoutDecision.conversion(wrongLayout, current: .english, table: table) { text, language in text == "привет" && language == .russian }
    check(layout.reason != nil)
    let noTypo = LayoutTypoFix.replacement(wrongLayout, current: .english, table: table, enabled: true, layoutConverted: layout.reason != nil, deadline: 1, now: { 0 }) { _, _ in check(false); return true }
    check(noTypo.strokes == nil)
    expectEqual(table.string(wrongLayout, in: .russian), "привет")
    let russianLayout = try strokes("руддщ")
    let russianDecision = LayoutDecision.conversion(russianLayout, current: .russian, table: table) { text, language in text == "hello" && language == .english }
    check(russianDecision.reason != nil)
    let layoutFirst = LayoutTypoFix.replacement(russianLayout, current: .russian, table: table, enabled: true, layoutConverted: russianDecision.reason != nil, deadline: 1, now: { 0 }) { _, _ in check(false); return true }
    check(layoutFirst.strokes == nil)
    let caps = typo.map { LayoutStroke($0.code, capsLock: true) }
    let capsResult = LayoutTypoFix.replacement(caps, current: .russian, table: table, enabled: true, deadline: 1, now: { 0 }) { text, _ in text == "меню" }
    expectEqual(capsResult.strokes.map { table.string($0, in: .russian) }, "МЕНЮ")
    for word in ["менб", "Менб", "МЕНБ"] {
        let original = try strokes(word)
        let fixed = try require(LayoutTypoFix.replacement(original, current: .russian, table: table, enabled: true, deadline: 1, now: { 0 }, known: { text, _ in text == "меню" }).strokes)
        for boundary in [LayoutStroke(49), LayoutStroke(36), LayoutStroke(48), try require(strokes(",").first)] {
            var state = LayoutTypingState(report: { _ in })
            for key in original { state.keyDown(key.code, flags: key.flags, table: table, language: .russian) }
            let learningInput = state.learningInput(current: .russian, table: table)?.ending(with: boundary, language: .russian, table: table)
            check(learningInput != nil, "learning input: \(word), boundary \(boundary.code)")
            guard let input = learningInput else { continue }
            let completed = try require(state.keyDown(boundary.code, flags: boundary.flags, table: table, language: .russian))
            var plan = state.correction(word: completed, boundary: LayoutReplayStroke(boundary, text: table.string([boundary], in: .russian)), now: 0)
            plan.fixTypo(with: fixed)
            var visible = word
            var selections = 0
            check(plan.perform(table: table, target: .russian, select: { selections += 1; return false }, send: { item in
                if item.stroke.code == 51 { visible.removeLast() }
                else { visible += item.text ?? table.string([item.stroke], in: .russian) }
                return true
            }))
            let sign = table.string([boundary], in: .russian)
            visible += sign
            expectEqual(selections, 0)
            expectEqual(visible, table.string(fixed, in: .russian) + sign)
            state.correctionCompleted(plan, from: .russian, table: table)
            if [36, 48].contains(boundary.code) {
                check(state.manualReplacement(current: .russian, table: table) == nil)
                continue
            }
            var option = OptionGesture()
            check(!option.flags(option: true, other: false))
            check(option.flags(option: false, other: false))
            let undo = try require(state.manualReplacement(current: .russian, table: table))
            check(undo.undoesTypo)
            check(undo.perform(table: table, select: { _ in selections += 1; return false }, send: { stroke in
                if stroke.code == 51 { visible.removeLast() }
                else { visible += table.string([stroke], in: .russian) }
                return true
            }, sendText: { _, text in visible += text; return true }))
            expectEqual(visible, word + sign)
            expectEqual(selections, 0)
            for queued in try strokes("хъжб") {
                var replay = LayoutBoundaryReplay()
                var item = LayoutReplayStroke(queued)
                if let language = undo.retypingLanguage {
                    for closing in undo.tail { _ = replay.rendered(closing, table: table, target: language) }
                    item = replay.rendered(item, table: table, target: language)
                }
                expectEqual(item.text ?? table.string([item.stroke], in: .russian), table.string([queued], in: .russian))
            }
            state.manualCompleted(undo, table: table)
            var date = Date(timeIntervalSince1970: 0)
            let vocabulary = LayoutVocabulary(defaults: LayoutTokenDefaults(), now: { date })
            let learning = LayoutLearning(vocabulary: vocabulary, report: { _ in })
            for _ in 0..<2 {
                learning.automatic(word: input.word, language: .russian, tokenLength: input.tokenLength, separated: input.separated, typo: true)
                learning.undoTypo()
                if !input.separated { learning.continued(by: LayoutStroke(49), table: table) }
                learning.continued(by: LayoutStroke(0), table: table)
                date.addTimeInterval(601)
            }
            expectEqual(vocabulary.action(for: word), .keep)
            expectEqual(try result(word, rule: vocabulary.action(for: word)).word, nil)
        }
    }
}
