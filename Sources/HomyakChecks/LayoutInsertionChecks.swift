import Foundation
import LayoutModule

func layoutInsertionChecks(table: LayoutTable) throws {
    let samples = [("конкрето", "конкретно"), ("Олжно", "Должно"),
                   (String(repeating: "м", count: 63), String(repeating: "м", count: 64))]
    for (original, corrected) in samples {
        let word = try require(table.strokes(for: original, in: .russian))
        for boundary in [LayoutStroke(49), try require(table.strokes(for: ",", in: .russian)?.first)] {
            let sign = table.string([boundary], in: .russian)
            let closing = LayoutReplayStroke(boundary, text: sign)
            var plan = LayoutCorrection(word: word, boundary: closing, now: 0)
            var released = false
            var time: TimeInterval = 0
            let result = LayoutTypoFix.replacement(word, current: .russian, table: table, enabled: true, prepareInsertion: {
                check(plan.permitsInsertion)
                check(plan.release(now: 0.04))
                released = true
                time = 0.04
                return time + LayoutTypoFix.insertionInterval
            }, deadline: 0.04, now: { time }) { text, _ in
                if text.count == word.count + 1 { check(released, "release precedes every insertion lookup") }
                return text == corrected.lowercased()
            }
            let fixed = try require(result.strokes)
            check(released)
            plan.fixTypo(with: fixed)
            check(plan.typoWord != nil)
            expectEqual(plan.deletionCount, word.count + 1)
            var visible = "раньше " + original + sign
            check(plan.perform(table: table, target: .russian, select: { check(false); return false }, send: { item in
                if item.stroke.code == 51 { visible.removeLast() }
                else { visible += item.text ?? table.string([item.stroke], in: .russian) }
                return true
            }))
            expectEqual(visible, "раньше " + corrected + sign)
            var state = LayoutTypingState(report: { _ in })
            for stroke in try require(table.strokes(for: "раньше " + original + sign, in: .russian)) {
                state.keyDown(stroke.code, flags: stroke.flags, table: table, language: .russian)
            }
            state.correctionCompleted(plan, from: .russian, table: table)
            let undo = try require(state.manualReplacement(current: .russian, table: table))
            expectEqual(undo.wordDeletionCount, fixed.count)
            check(undo.perform(table: table, select: { _ in check(false); return false }, send: { stroke in
                if stroke.code == 51 { visible.removeLast() }
                return true
            }, sendText: { _, text in visible += text; return true }))
            expectEqual(visible, "раньше " + original + sign)
        }
    }
    let word = try require(table.strokes(for: "конкрето", in: .russian))
    let fixed = try require(table.strokes(for: "конкретно", in: .russian))
    let space = LayoutReplayStroke(LayoutStroke(49))
    var refused = LayoutCorrection(word: word, boundary: space, now: 0)
    let notPrepared = LayoutTypoFix.replacement(word, current: .russian, table: table, enabled: true, prepareInsertion: { nil }, deadline: 1, now: { 0 }) { text, _ in
        check(text.count == word.count, "refused stage must not start insertion lookups")
        return false
    }
    check(notPrepared.strokes == nil)
    for boundary in [LayoutStroke(36), LayoutStroke(76), LayoutStroke(48)] {
        var plan = LayoutCorrection(word: word, boundary: LayoutReplayStroke(boundary), now: 0)
        check(!plan.permitsInsertion)
        plan.fixTypo(with: fixed)
        check(plan.typoWord == nil)
    }
    refused.preserveWordSuffix([LayoutReplayStroke(try require(word.last))])
    check(!refused.permitsInsertion)
    refused.fixTypo(with: fixed)
    check(refused.typoWord == nil)
    var mixed = LayoutCorrection(word: word, boundary: space, now: 0, mixedOriginal: "конкрето")
    mixed.fixTypo(with: fixed)
    check(mixed.typoWord == nil)
    var foreign = LayoutCorrection(word: word, boundary: space, now: 0)
    foreign.fixTypo(with: fixed, language: .russian)
    check(foreign.typoWord == nil)
    var continued = LayoutCorrection(word: word, boundary: space, now: 0)
    check(continued.release(now: 0.04))
    continued.append(LayoutReplayStroke(LayoutStroke(0)))
    check(!continued.permitsInsertion)
    continued.fixTypo(with: fixed)
    check(continued.typoWord == nil)
}
