import AppKit
import LayoutModule
import HomyakCore

func layoutMixedPrefixChecks(table: LayoutTable) throws {
    func typed(_ prefix: String, _ tail: String, from: LayoutLanguage = .english, via: LayoutSourceOrigin = .unicode) throws -> LayoutTypingState {
        var state = LayoutTypingState(report: { _ in })
        for stroke in try require(table.strokes(for: prefix, in: from)) {
            state.keyDown(stroke.code, flags: stroke.flags, table: table, language: from)
        }
        state.resetForLayoutSwitch(via: via)
        for stroke in try require(table.strokes(for: tail, in: from.other)) {
            state.keyDown(stroke.code, flags: stroke.flags, table: table, language: from.other)
        }
        return state
    }
    expectEqual(LayoutLogEvent.convertMixedPrefix.rawValue, "convert mixed prefix")
    for origin: LayoutSourceOrigin in [.unicode, .tis, .tisRead] {
        for (prefix, tail, language, original, alternate) in [
            ("d", "ошел", LayoutLanguage.english, "dошел", "вошел"),
            ("ы", "elect", .russian, "ыelect", "select"),
            ("D", "ошел", .english, "Dошел", "Вошел"),
            ("Ы", "elect", .russian, "Ыelect", "Select")
        ] {
            var state = try typed(prefix, tail, from: language, via: origin)
            let mixed = try require(state.mixedWord(current: language.other, table: table))
            expectEqual(mixed.candidate.original, original)
            expectEqual(mixed.candidate.alternate, alternate)
            expectEqual(mixed.candidate.sourceLanguage, language.other)
            check(state.learningInput(current: language.other, table: table) == nil)
            check(mixed.candidate.shouldConvert { text, target in text == alternate.lowercased() && target == language.other })
            check(!mixed.candidate.shouldConvert { _, _ in false })
            check(!mixed.candidate.shouldConvert(rule: .keep) { _, _ in true })
            check(!mixed.candidate.shouldConvert(rule: .convert) { _, _ in false })
            check(!mixed.candidate.mixedConversion { _, _ in nil })
            for (auto, excluded, secure) in [(false, false, false), (true, true, false), (true, false, true)] {
                check(!mixed.candidate.mixedConversion(auto: auto, excluded: excluded, secure: secure, known: { _, _ in true }))
            }
            for released in [false, true] {
                var completed = state
                let boundary = LayoutReplayStroke(LayoutStroke(49), text: " ")
                let plan = mixed.correction(boundary: boundary, now: 0)
                var correction = plan
                expectEqual(completed.keyDown(49, flags: [], table: table, language: language.other), [])
                var visible = original
                if released { check(correction.release(now: 0.05)); visible += " " }
                var selections = 0
                var deletes = 0
                check(correction.perform(table: table, target: language.other, select: { selections += 1; return false }, send: { item in
                    if item.stroke.code == 51 { deletes += 1; visible.removeLast() }
                    else { visible += item.text ?? table.string([item.stroke], in: language.other) }
                    return true
                }))
                if !released { visible += " " }
                expectEqual(deletes, original.count + (released ? 1 : 0))
                expectEqual(selections, 0)
                expectEqual(visible, alternate + " ")
                completed.correctionCompleted(correction, from: language, table: table)
                check(completed.learningInput(current: language.other, table: table) == nil)
                var option = OptionGesture()
                check(!option.flags(option: true, other: false))
                check(option.flags(option: false, other: false))
                let undo = try require(completed.manualReplacement(current: language.other, table: table))
                check(undo.perform(table: table, select: { _ in selections += 1; return false }, send: { stroke in
                    if stroke.code == 51 { visible.removeLast() }
                    else { visible += table.string([stroke], in: language.other) }
                    return true
                }, sendText: { _, text in visible += text; return true }))
                expectEqual(visible, original + " ")
                expectEqual(selections, 0)
                completed.manualCompleted(undo, table: table)
                check(completed.learningInput(current: language.other, table: table) == nil)
            }
            var now = Date()
            let vocabulary = LayoutVocabulary(defaults: LayoutTokenDefaults(), now: { now })
            vocabulary.add(original, action: .keep)
            check(!mixed.candidate.mixedConversion(vocabulary: vocabulary) { _, _ in true })
            vocabulary.remove(original)
            expectEqual(vocabulary.signal(original, action: .keep), .candidate)
            now.addTimeInterval(601)
            expectEqual(vocabulary.signal(original, action: .keep), .rule)
            expectEqual(vocabulary.action(for: original), .keep)
            check(!mixed.candidate.mixedConversion(vocabulary: vocabulary) { _, _ in true })
            vocabulary.remove(original)
            vocabulary.add(original, action: .convert)
            check(mixed.candidate.mixedConversion(vocabulary: vocabulary) { _, _ in true })
            check(!mixed.candidate.mixedConversion(vocabulary: vocabulary) { _, _ in nil })
            state.resetForLayoutSwitch(via: origin)
            check(state.mixedWord(current: language, table: table) == nil)
        }
    }
    for prefix in ["SMS", "sMs", "1d", ",d", "\"d"] {
        let state = try typed(prefix, "ошел")
        check(state.mixedWord(current: .russian, table: table) == nil, prefix)
    }
    for origin: LayoutSourceOrigin in [.own, .activationReplay] {
        let state = try typed("d", "ошел", via: origin)
        check(state.mixedWord(current: .russian, table: table) == nil)
    }
    let boundaries = [LayoutStroke(49), LayoutStroke(36), LayoutStroke(76), LayoutStroke(48), try require(table.strokes(for: ",", in: .russian)?.first)]
    for boundary in boundaries {
        var state = try typed("d", "ошел")
        let mixed = try require(state.mixedWord(current: .russian, table: table))
        let closing = table.string([boundary], in: .russian)
        let plan = mixed.correction(boundary: LayoutReplayStroke(boundary, text: closing), now: 0)
        expectEqual(state.keyDown(boundary.code, flags: boundary.flags, table: table, language: .russian), [])
        var visible = mixed.candidate.original
        check(plan.perform(table: table, target: .russian, select: { check(false); return false }, send: { item in
            if item.stroke.code == 51 { visible.removeLast() }
            else { visible += item.text ?? table.string([item.stroke], in: .russian) }
            return true
        }))
        visible += closing
        expectEqual(visible, "вошел" + closing)
        state.correctionCompleted(plan, from: .english, table: table)
        check(state.learningInput(current: .russian, table: table) == nil)
        if [36, 76, 48].contains(boundary.code) {
            var option = OptionGesture()
            check(!option.flags(option: true, other: false))
            check(option.flags(option: false, other: false))
            let undo = state.manualReplacement(current: .russian, table: table)
            check(undo == nil)
            var nextField = "соседнее поле"
            var deletes = 0
            if let undo {
                _ = undo.perform(table: table, select: { _ in true }, send: { stroke in
                    if stroke.code == 51 { deletes += 1; nextField.removeLast() }
                    return true
                }, sendText: { _, text in nextField += text; return true })
            }
            expectEqual(deletes, 0)
            expectEqual(nextField, "соседнее поле")
            var late = plan
            check(late.release(now: 0.05))
            check(late.cancelled)
            check(!late.perform(table: table, target: .russian, select: { check(false); return false }, send: { _ in check(false); return true }))
        } else {
            var late = plan
            check(late.release(now: 0.05))
            let tail = try require(table.strokes(for: "давай", in: .russian))
            for stroke in tail { late.append(LayoutReplayStroke(stroke)) }
            visible = mixed.candidate.original + closing + "давай"
            var deletes = 0
            check(late.perform(table: table, target: .russian, select: { check(false); return false }, send: { item in
                if item.stroke.code == 51 { deletes += 1; visible.removeLast() }
                else { visible += item.text ?? table.string([item.stroke], in: .russian) }
                return true
            }))
            expectEqual(deletes, 11)
            expectEqual(visible, "вошел" + closing + "давай")
            state.correctionCompleted(late, from: .english, table: table)
            expectEqual(state.word.strokes, tail)
            check(state.mixedWord(current: .russian, table: table) == nil)
        }
    }
    for ending in ["шел", "шёл"] {
        var state = LayoutTypingState(report: { _ in })
        let keys = try require(table.strokes(for: "djitk", in: .english))
        for (stroke, literal) in zip(keys.prefix(2), ["d", "о"]) {
            state.keyDown(stroke.code, flags: stroke.flags, table: table, language: .english, literal: literal)
        }
        state.resetForLayoutSwitch(via: .unicode)
        for (stroke, literal) in zip(keys.suffix(3), ending.map(String.init)) {
            state.keyDown(stroke.code, flags: stroke.flags, table: table, language: .russian, literal: literal)
        }
        let original = "dо" + ending
        let mixed = try require(state.mixedWord(current: .russian, table: table))
        expectEqual(mixed.candidate.original, original)
        expectEqual(mixed.candidate.alternate, "вошел")
        check(mixed.candidate.shouldConvert { text, target in text == "вошел" && target == .russian })
        let plan = mixed.correction(boundary: LayoutReplayStroke(LayoutStroke(49), text: " "), now: 0)
        expectEqual(plan.mixedOriginal, original)
        var visible = original
        check(plan.perform(table: table, target: .russian, select: { check(false); return false }, send: { item in
            if item.stroke.code == 51 { visible.removeLast() }
            else { visible += item.text ?? table.string([item.stroke], in: .russian) }
            return true
        }))
        visible += " "
        expectEqual(visible, "вошел ")
        state.correctionCompleted(plan, from: .english, table: table)
        let undo = try require(state.manualReplacement(current: .russian, table: table))
        check(undo.perform(table: table, select: { _ in check(false); return false }, send: { stroke in
            if stroke.code == 51 { visible.removeLast() }
            return true
        }, sendText: { _, text in visible += text; return true }))
        expectEqual(visible, original + " ")
    }
    var erased = try typed("d", "о")
    erased.keyDown(51, flags: [], table: table, language: .russian)
    erased.keyDown(51, flags: [], table: table, language: .russian)
    for stroke in try require(table.strokes(for: "шел", in: .russian)) {
        erased.keyDown(stroke.code, flags: stroke.flags, table: table, language: .russian)
    }
    check(erased.mixedWord(current: .russian, table: table) == nil)
    let word = try require(erased.keyDown(49, flags: [], table: table, language: .russian))
    check(LayoutDecision.candidate(word, current: .russian, table: table) == nil)
}
