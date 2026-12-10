import Foundation
import HomyakCore
import LayoutModule

func layoutDeletionChecks(table: LayoutTable) throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("homyak-length-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    func lexicon(_ counts: [String: Int]) throws -> LayoutLexicon {
        let file = folder.appendingPathComponent(UUID().uuidString + ".txt")
        try counts.filter { $0.value > 0 }.map { layoutLexiconLine($0.key, frequency: $0.value) }.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        return LayoutLexicon(url: file)
    }
    func result(_ input: String, counts: [String: Int] = [:], words: Set<String>, allow: Bool = true,
                enabled: Bool = true, rule: LayoutRuleAction? = nil) throws -> (String?, LayoutLogEvent?) {
        let answer = LayoutTypoFix.replacement(try require(table.strokes(for: input, in: .russian)), current: .russian,
            table: table, enabled: enabled, allowInsertion: allow, rule: rule, lexicon: try lexicon(counts), deadline: 1, now: { 0 }) { text, _ in words.contains(text) }
        return (answer.strokes.map { table.string($0, in: .russian) }, answer.rejection)
    }
    let compound: Set<String> = ["компоновка", "компоновцска"]
    expectEqual(try result("компоновска", counts: ["компоновка": 4], words: compound).0, "компоновка")
    expectEqual(try result("компоновска", words: compound).1, .typoAmbiguous)
    for (input, word) in [("автозапуску", "автозапуск"), ("вдолгую", "долгую"), ("инвойса", "инвойсам"), ("пробация", "апробация")] {
        expectEqual(try result(input, counts: [word: 50], words: [word]).0, nil)
    }
    expectEqual(try result("приветт", words: ["привет"]).0, "привет")
    let competing: Set<String> = ["должны", "доложены"]
    // These are synthetic fixture counts for the reported words, not imported data.
    for (input, expected) in [("доложны", "должны"), ("Доложны", "Должны"), ("ДОЛОЖНЫ", "ДОЛЖНЫ")] {
        expectEqual(try result(input, counts: ["должны": 1000], words: competing).0, expected)
    }
    expectEqual(try result("доложны", words: competing).0, nil)
    expectEqual(try result("доложны", words: competing).1, .typoAmbiguous)
    for (counts, expected) in [(["должны": 20, "доложены": 2], "должны"),
                               (["должны": 19, "доложены": 1], nil),
                               (["должны": 20, "доложены": 3], nil),
                               (["должны": 2, "доложены": 20], "доложены"),
                               (["должны": Int.max, "доложены": 1], "должны")] {
        let answer = try result("доложны", counts: counts, words: competing)
        expectEqual(answer.0, expected)
        expectEqual(answer.1, expected == nil ? .typoAmbiguous : nil)
    }
    // Neither two insertions nor a later stronger competitor may be ignored.
    let severalInsertions: Set<String> = ["должны", "адоложны", "доложены"]
    expectEqual(try result("доложны", counts: ["должны": 1000], words: severalInsertions).0, "должны")
    let lateCompetitor = try result("доложны", counts: ["должны": 1000, "адоложны": 1, "доложены": 2000], words: severalInsertions)
    expectEqual(lateCompetitor.0, nil)
    expectEqual(lateCompetitor.1, .typoAmbiguous)
    // The chosen class must itself be unique, even with a huge frequency lead.
    let severalDeletions: Set<String> = ["должны", "дложны"]
    expectEqual(try result("доложны", counts: ["должны": 1000, "дложны": 1], words: severalDeletions).0, nil)
    expectEqual(try result("доложны", counts: ["должны": 1000, "дложны": 1], words: severalDeletions.union(["доложены"])).0, nil)
    expectEqual(try result("доложны", counts: ["доложены": 100], words: severalDeletions.union(["доложены"])).0, "доложены")
    expectEqual(try result("проверть", counts: ["проверить": 1000, "проверять": 1], words: ["проверить", "проверять"]).0, nil)
    // Repeated identical letters produce one candidate string, not ambiguity.
    expectEqual(try result("классс", words: ["класс"]).0, "класс")
    expectEqual(try result("Адолжны", words: ["должны"]).0, nil)
    expectEqual(try result("доложны", words: competing.union(["доложны"])).0, nil)
    expectEqual(try result("доложны", counts: ["должны": 1000], words: competing, allow: false).0, nil)
    expectEqual(try result("доложны", counts: ["должны": 1000], words: competing, enabled: false).0, nil)
    expectEqual(try result("доложны", counts: ["должны": 1000], words: competing, rule: .keep).0, nil)
    expectEqual(try result("запушуу", words: ["запушу"]).0, "запушу")
    expectEqual(try result("мержать", words: ["ержать"]).0, nil)
    expectEqual(try result("прощел", counts: ["прощл": 1000], words: ["прошел", "прощл"]).0, "прошел")
    expectEqual(try result("абгв", words: ["абв"]).0, "абв")
    expectEqual(try result("абв", words: ["аб"]).0, nil)
    expectEqual(try result(String(repeating: "м", count: 64), words: [String(repeating: "м", count: 63)]).0, nil)

    let original = try require(table.strokes(for: "доложны", in: .russian))
    let knownTargets = try lexicon(["должны": 1000])
    let undecided = try lexicon(["должны": 1000, "доложены": 1])
    var preparations = 0
    var time: TimeInterval = 0
    var deletionLookups = 0
    let partial = LayoutTypoFix.replacement(original, current: .russian, table: table, enabled: true,
        prepareInsertion: { preparations += 1; return time + 0.5 }, lexicon: undecided, deadline: 0.04, now: { time }) { text, _ in
            if text.count == original.count - 1 { deletionLookups += 1; time += 0.2 }
            return text == "доложены"
        }
    check(deletionLookups > 0)
    check(partial.strokes == nil, "partial cross-class search must not accept an insertion already found")
    expectEqual(preparations, 1)
    var cancelled = false
    let cancellation = LayoutTypoFix.replacement(original, current: .russian, table: table, enabled: true,
        prepareInsertion: { 0.5 }, lexicon: undecided, deadline: 0.04, now: { cancelled ? .infinity : 0 }) { text, _ in
            if text.count == original.count - 1 { cancelled = true }
            return text == "доложены"
        }
    check(cancelled && cancellation.strokes == nil)
    let unavailable = LayoutTypoFix.replacement(original, current: .russian, table: table, enabled: true,
        deadline: 1, now: { 0 }) { text, _ in text.count == original.count - 1 ? nil : false }
    check(unavailable.strokes == nil)
    let foreign = LayoutDecision.conversion(original, current: .english, table: table, typoFix: true,
        lexicon: knownTargets, deadline: 1, now: { 0 }) { text, language in language == .russian && text == "должны" }
    check(foreign.typo == nil, "foreign path must not use a length-changing correction")

    // Late shrink replaces the original length, replays punctuation literally,
    // and undo removes the shorter visible result without touching the prefix.
    for (input, corrected) in [("доложны", "должны"), ("Доложны", "Должны"), ("ДОЛОЖНЫ", "ДОЛЖНЫ"), ("Адолжны", "Должны"), (String(repeating: "м", count: 63), String(repeating: "м", count: 62))] {
        let word = try require(table.strokes(for: input, in: .russian))
        let fixed = try require(table.strokes(for: corrected, in: .russian))
        for boundary in [LayoutStroke(49), try require(table.strokes(for: ",", in: .russian)?.first), try require(table.strokes(for: ".", in: .russian)?.first)] {
            let sign = table.string([boundary], in: .russian)
            let closing = LayoutReplayStroke(boundary, text: sign)
            for released in [false, true] {
                var plan = LayoutCorrection(word: word, boundary: closing, now: 0)
                if released { check(plan.release(now: 0.04)) }
                plan.fixTypo(with: fixed)
                check(plan.typoWord != nil)
                expectEqual(plan.deletionCount, word.count + (released ? 1 : 0))
                var visible = "раньше " + input + (released ? sign : "")
                check(plan.perform(table: table, target: .russian, select: { check(false); return false }, send: { item in
                    if item.stroke.code == 51 { visible.removeLast() }
                    else { visible += item.text ?? table.string([item.stroke], in: .russian) }
                    return true
                }))
                if !released { visible += sign }
                expectEqual(visible, "раньше " + corrected + sign)
                var state = LayoutTypingState(report: { _ in })
                for stroke in try require(table.strokes(for: "раньше " + input + sign, in: .russian)) {
                    state.keyDown(stroke.code, flags: stroke.flags, table: table, language: .russian)
                }
                state.correctionCompleted(plan, from: .russian, table: table)
                let undo = try require(state.manualReplacement(current: .russian, table: table))
                expectEqual(undo.wordDeletionCount, fixed.count)
                check(undo.perform(table: table, select: { _ in check(false); return false }, send: { stroke in
                    if stroke.code == 51 { visible.removeLast() }
                    return true
                }, sendText: { _, text in visible += text; return true }))
                expectEqual(visible, "раньше " + input + sign)
            }
        }
    }
    let fixed = try require(table.strokes(for: "должны", in: .russian))
    let space = LayoutReplayStroke(LayoutStroke(49))
    for boundary in [LayoutStroke(36), LayoutStroke(76), LayoutStroke(48)] {
        var plan = LayoutCorrection(word: original, boundary: LayoutReplayStroke(boundary), now: 0)
        plan.fixTypo(with: fixed)
        check(plan.typoWord == nil)
    }
    var suffix = LayoutCorrection(word: original, boundary: space, now: 0)
    suffix.preserveWordSuffix([LayoutReplayStroke(try require(original.last))])
    suffix.fixTypo(with: fixed)
    check(suffix.typoWord == nil)
    var mixed = LayoutCorrection(word: original, boundary: space, now: 0, mixedOriginal: "доложны")
    mixed.fixTypo(with: fixed)
    check(mixed.typoWord == nil)
    var foreignPlan = LayoutCorrection(word: original, boundary: space, now: 0)
    foreignPlan.fixTypo(with: fixed, language: .russian)
    check(foreignPlan.typoWord == nil)
    var continued = LayoutCorrection(word: original, boundary: space, now: 0)
    check(continued.release(now: 0.04))
    continued.append(LayoutReplayStroke(LayoutStroke(0)))
    continued.fixTypo(with: fixed)
    check(continued.typoWord == nil)
    var tooLong = LayoutCorrection(word: Array(repeating: original[0], count: 65), boundary: space, now: 0)
    tooLong.fixTypo(with: Array(repeating: fixed[0], count: 64))
    check(tooLong.typoWord == nil)
    let oversized = Array(repeating: original[0], count: 65)
    let oversizedUndo = LayoutReplacement(word: oversized, target: .russian, trailingSpace: false,
        renderedWord: oversized.map { LayoutReplayStroke($0, text: "д") }, undoesTypo: true, wordDeletionCount: 64)
    check(!oversizedUndo.perform(table: table, select: { _ in check(false); return false }, send: { _ in check(false); return false }))
    let rendered = original.map { LayoutReplayStroke($0, text: table.string([$0], in: .russian)) }
    for count in [0, original.count - 3, 65, Int.min] {
        let invalid = LayoutReplacement(word: original, target: .russian, trailingSpace: false, renderedWord: rendered, undoesTypo: true, wordDeletionCount: count)
        check(!invalid.perform(table: table, select: { _ in check(false); return false }, send: { _ in check(false); return false }))
    }
}
