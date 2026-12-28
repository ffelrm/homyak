import Foundation
import LayoutModule

func layoutInsertionChecks(table: LayoutTable) throws {
    try layoutDeletionChecks(table: table)
    try layoutRetypedLetterChecks(table: table)
    try layoutPressAndHoldChecks(table: table)
    layoutRepeatDiagnosticChecks()
    try releasedTypoSearchChecks(table: table)
    let samples = [("конкрето", "конкретно"), ("Длжно", "Должно"),
                   (String(repeating: "м", count: 63), String(repeating: "м", count: 64))]
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("homyak-insertion-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    for (original, corrected) in samples {
        let word = try require(table.strokes(for: original, in: .russian))
        let lexiconFile = folder.appendingPathComponent(UUID().uuidString + ".txt")
        try layoutLexiconLine(corrected.lowercased(), frequency: 20).write(to: lexiconFile, atomically: true, encoding: .utf8)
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
            }, lexicon: LayoutLexicon(url: lexiconFile), deadline: 0.04, now: { time }) { text, _ in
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


private func releasedTypoSearchChecks(table: LayoutTable) throws {
    let input = try require(table.strokes(for: "соображет", in: .russian))
    let corrected = "соображает"
    // Cold original/ordinary checks can consume the initial 40 ms before insertion.
    for initiallyExpired in [false, true] {
        var time: TimeInterval = initiallyExpired ? 0.06 : 0
        var preparations = 0
        var lookups = 0
        var plan = LayoutCorrection(word: input, boundary: LayoutReplayStroke(LayoutStroke(49)), now: 0)
        let answer = LayoutTypoFix.replacement(input, current: .russian, table: table, enabled: true, prepareInsertion: {
            preparations += 1
            check(plan.release(now: time))
            return time + LayoutTypoFix.insertionInterval
        }, deadline: 0.04, now: { time }) { text, _ in
            lookups += 1
            if !initiallyExpired && lookups == 1 { time = 0.05 }
            else { time += 0.0003 }
            if text.count == input.count + 1 { check(plan.released, "insertion never holds the keyboard") }
            return text == corrected
        }
        expectEqual(preparations, 1)
        let fixed = try require(answer.strokes)
        expectEqual(table.string(fixed, in: .russian), corrected)
        plan.fixTypo(with: fixed)
        check(plan.typoWord != nil)
    }
    // Ordinary checks and insertion share one released budget, not 500 ms each.
    var time: TimeInterval = 0
    var preparations = 0
    var inserted = false
    let timedOut = LayoutTypoFix.replacement(input, current: .russian, table: table, enabled: true, prepareInsertion: {
        preparations += 1
        return time + LayoutTypoFix.insertionInterval
    }, deadline: 0.04, now: { time }) { text, _ in
        if time == 0 { time = 0.05 }
        else { time += text.count == input.count + 1 ? 0.002 : 0.02 }
        inserted = inserted || text.count == input.count + 1
        return text == corrected
    }
    check(inserted)
    check(timedOut.strokes == nil, "partial enumeration cannot assert uniqueness")
    expectEqual(preparations, 1)
    check(time >= 0.55 && time < 0.58, "insertion did not restart the released budget")

    for staleTime in [TimeInterval.infinity, .nan] {
        var called = false
        let stale = LayoutTypoFix.replacement(input, current: .russian, table: table, enabled: true, prepareInsertion: {
            called = true; return 1
        }, deadline: 0.04, now: { staleTime }) { _, _ in check(false); return false }
        check(!called && stale.strokes == nil)
    }
    // Replayed queued input can invalidate the job during preparation itself.
    time = 0.05
    var calls = 0
    let cancelled = LayoutTypoFix.replacement(input, current: .russian, table: table, enabled: true, prepareInsertion: {
        calls += 1; time = .infinity; return 1
    }, deadline: 0.04, now: { time }) { _, _ in check(false); return false }
    check(cancelled.strokes == nil)
    expectEqual(calls, 1)
    for allowInsertion in [false, true] {
        calls = 0
        let refused = LayoutTypoFix.replacement(input, current: .russian, table: table, enabled: true,
            allowInsertion: allowInsertion, prepareInsertion: { calls += 1; return nil }, deadline: 0.04, now: { 0.05 }) { _, _ in
                check(false, "refused or foreign search cannot perform a lookup"); return false
            }
        check(refused.strokes == nil)
        expectEqual(calls, allowInsertion ? 1 : 0)
    }
    for word in ["абв", String(repeating: "м", count: 64)] {
        let strokes = try require(table.strokes(for: word, in: .russian))
        let skipped = LayoutTypoFix.replacement(strokes, current: .russian, table: table, enabled: true,
            prepareInsertion: { check(false); return 1 }, deadline: 0.04, now: { 0.05 }) { _, _ in check(false); return false }
        check(skipped.strokes == nil)
    }
    let ambiguous = try require(table.strokes(for: "проверть", in: .russian))
    let ambiguity = LayoutTypoFix.replacement(ambiguous, current: .russian, table: table, enabled: true,
        prepareInsertion: { 1 }, deadline: 0.04, now: { 0.05 }) { text, _ in ["проверить", "проверять"].contains(text) }
    check(ambiguity.strokes == nil && ambiguity.rejection == .typoAmbiguous)

    let sameLength = try require(table.strokes(for: "прощел", in: .russian))
    var plan = LayoutCorrection(word: sameLength, boundary: LayoutReplayStroke(LayoutStroke(49)), now: 0)
    let late = LayoutTypoFix.replacement(sameLength, current: .russian, table: table, enabled: true,
        prepareInsertion: { check(plan.release(now: 0.05)); return 1 }, deadline: 0.04, now: { 0.05 }) { text, _ in text == "прошел" }
    plan.fixTypo(with: try require(late.strokes))
    check(plan.typoWord != nil, "released same-length correction is replayed")
    var visible = "прощел "
    check(plan.perform(table: table, target: plan.target(from: .russian), select: { check(false); return false }, send: { item in
        if item.stroke.code == 51 { visible.removeLast() } else { visible += item.text ?? table.string([item.stroke], in: .russian) }
        return true
    }))
    expectEqual(visible, "прошел ")
    var pending = LayoutCorrection(word: sameLength, boundary: LayoutReplayStroke(LayoutStroke(49)), now: 0)
    check(pending.release(now: 0.05))
    pending.append(LayoutReplayStroke(try require(table.strokes(for: "а", in: .russian)?.first)))
    pending.fixTypo(with: try require(late.strokes))
    check(pending.typoWord == nil, "typed tail keeps released same-length correction forbidden")
    try layoutReportedTypoChecks(table: table)
}
