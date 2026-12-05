import AppKit
import LayoutModule

func layoutCorrectionChecks(table: LayoutTable) throws {
    let word = try require(table.strokes(for: "Hjv", in: .english))
    let question = try require(table.strokes(for: "?", in: .english)).first!
    check(table.isBoundary(question))
    var state = LayoutTypingState()
    for stroke in word { state.keyDown(stroke.code, flags: stroke.flags, table: table, language: .english) }
    expectEqual(state.keyDown(question.code, flags: question.flags, table: table, language: .english), word)
    check(state.word.strokes.isEmpty)
    expectEqual(state.strokes, word + [question])
    check(state.keyDown(49, flags: [], table: table, language: .english)?.isEmpty == true)
    for symbol in ["!", "?", ")"] {
        let stroke = try require(table.strokes(for: symbol, in: .english)).first!
        check(table.isBoundary(stroke))
    }
    for symbol in [",", ".", ";", "'", "[", "]", "`"] {
        let stroke = try require(table.strokes(for: symbol, in: .english)).first!
        check(!table.isBoundary(stroke))
        check(table.isLetter(stroke))
    }
    let single = try require(LayoutDecision.candidate(try require(table.strokes(for: "a", in: .english)), current: .english, table: table))
    check(!single.shouldConvert { _, _ in false })
    let preposition = try require(LayoutDecision.candidate(try require(table.strokes(for: "e", in: .english)), current: .english, table: table))
    check(preposition.alternate == "у" && preposition.shouldConvert { _, _ in false })
    for text in ["iPhone", "McDonald", "https://"] {
        let strokes = try require(table.strokes(for: text, in: .english))
        check(LayoutDecision.candidate(strokes, current: .english, table: table) == nil)
    }
    let candidate = try require(LayoutDecision.candidate(word, current: .english, table: table))
    check(candidate.shouldConvert { text, language in text == "ром" && language == .russian })
    for late in [false, true] {
        var plan = LayoutCorrection(word: word, boundary: LayoutReplayStroke(question, text: "?"), now: 1)
        var text = "existing: Hjv"
        let language = LayoutLanguage.english
        if late {
            check(!plan.release(now: 1.039))
            check(plan.release(now: 1.04))
            check(!plan.release(now: 1.05))
            text += "? vbh!"
            for stroke in try require(table.strokes(for: " vbh!", in: .english)) {
                plan.append(LayoutReplayStroke(stroke, text: table.isBoundary(stroke) ? table.string([stroke], in: .english) : nil))
            }
        }
        var deletions = 0
        check(plan.perform(table: table, target: .russian, select: { true }, send: { item in
            if item.stroke.code == 51 { deletions += 1; text.removeLast() }
            else { text += item.text ?? table.string([item.stroke], in: language) }
            return true
        }))
        if !late {
            var replay = LayoutBoundaryReplay()
            text += replay.rendered(plan.boundary, table: table, target: .russian).text!
        }
        expectEqual(text, late ? "existing: Ром, мир!" : "existing: Ром,")
        expectEqual(deletions, late ? 9 : 3)
    }
    for keycodeOnly in [false, true] {
        var text = "existing: Hjv"
        let plan = LayoutCorrection(word: word, boundary: LayoutReplayStroke(question, text: "?"), now: 0)
        var queue = LayoutEventQueue<LayoutReplayStroke>()
        let target = LayoutEventTarget(pid: 100, generation: 1)
        let operation = queue.begin(target: target, trigger: plan.boundary)
        let tail = try require(table.strokes(for: " vbh!", in: .english))
        for stroke in tail {
            check(queue.append(LayoutReplayStroke(stroke, text: table.isBoundary(stroke) ? table.string([stroke], in: .english) : nil)))
        }
        let send = { (item: LayoutReplayStroke) -> Bool in
            if item.stroke.code == 51 { text.removeLast() }
            else { text += keycodeOnly ? table.string([item.stroke], in: .english) : (item.text ?? table.string([item.stroke], in: .english)) }
            return true
        }
        check(!plan.released)
        check(plan.perform(table: table, target: .russian, select: { true }, send: send))
        let batch = try require(queue.finishProcessed(operation: operation, current: target))
        if let trigger = batch.trigger {
            var replay = LayoutBoundaryReplay()
            check(send(replay.rendered(trigger, table: table, target: .russian)))
        }
        for item in batch.events { check(send(item.rendered(table: table, target: .russian))) }
        expectEqual(text, keycodeOnly ? "existing: Hjv? vbh!" : "existing: Ром, мир!")
        expectEqual(batch.events.map(\.stroke), tail)
    }
    for keycodeOnly in [false, true] {
        var first = LayoutEventQueue<CGEvent>()
        var second = LayoutEventQueue<CGEvent>()
        let target = LayoutEventTarget(pid: 100, generation: 1)
        let firstOperation = first.begin(target: target)
        let tail = try require(table.strokes(for: " vbh! nfr", in: .english))
        for stroke in tail {
            let item = LayoutReplayStroke(stroke, text: table.isBoundary(stroke) ? table.string([stroke], in: .english) : nil)
            check(first.append(try require(item.rendered(table: table, target: .russian).event(keyDown: true))))
        }
        let batch = try require(first.finishProcessed(operation: firstOperation, current: target))
        var visible = "Ром?"
        var physical: [LayoutStroke] = []
        func receive(_ event: CGEvent) {
            let stroke = LayoutStroke(UInt16(event.getIntegerValueField(.keyboardEventKeycode)), flags: event.flags)
            physical.append(stroke)
            var units = [UniChar](repeating: 0, count: 8)
            var count = 0
            event.keyboardGetUnicodeString(maxStringLength: units.count, actualStringLength: &count, unicodeString: &units)
            visible += keycodeOnly ? table.string([stroke], in: .english) : String(decoding: units.prefix(count), as: UTF16.self)
        }
        for (index, event) in batch.events.enumerated() {
            if index < 5 { receive(event) }
            else {
                if !second.isPending { second.begin(target: target) }
                check(second.append(try require(event.copy())))
            }
        }
        let forwarded = try require(second.finishProcessed(operation: second.operation, current: target))
        for event in forwarded.events { receive(event) }
        expectEqual(visible, keycodeOnly ? "Ром? vbh! nfr" : "Ром? мир! так")
        expectEqual(physical, tail)
    }
    var edited = LayoutCorrection(word: word, boundary: LayoutReplayStroke(LayoutStroke(49)), now: 0)
    check(edited.release(now: 0.04))
    edited.append(LayoutReplayStroke(LayoutStroke(0)))
    edited.append(LayoutReplayStroke(LayoutStroke(51)))
    check(edited.tail.isEmpty && !edited.cancelled)
    edited.append(LayoutReplayStroke(LayoutStroke(51)))
    check(edited.cancelled)
    check(!edited.perform(table: table, target: .russian, select: { check(false); return true }, send: { _ in check(false); return true }))
    for code: UInt16 in [36, 48] {
        var plan = LayoutCorrection(word: word, boundary: LayoutReplayStroke(LayoutStroke(code)), now: 0)
        check(plan.release(now: 0.04) && plan.cancelled)
    }
    var capped = LayoutCorrection(word: word, boundary: LayoutReplayStroke(LayoutStroke(49)), now: 0)
    check(capped.release(now: 0.04))
    for _ in 0..<508 { capped.append(LayoutReplayStroke(LayoutStroke(0))) }
    expectEqual(capped.deletionCount, 512)
    capped.append(LayoutReplayStroke(LayoutStroke(0)))
    check(capped.cancelled)
    var unchanged = LayoutTypingState()
    var visible = "existing: "
    let hello = try require(table.strokes(for: "hello", in: .english))
    for key in hello { unchanged.keyDown(key.code, flags: key.flags, table: table, language: .english); visible += table.string([key], in: .english) }
    let pendingWord = try require(unchanged.keyDown(49, flags: [], table: table, language: .english))
    check(!LayoutDecision.shouldConvert(pendingWord, current: .english, table: table) { text, language in text == "hello" && language == .english })
    var queue = LayoutEventQueue<LayoutStroke>()
    let target = LayoutEventTarget(pid: 100, generation: 1)
    let operation = queue.begin(target: target, trigger: LayoutStroke(49))
    let batch = try require(queue.finishProcessed(operation: operation, current: target))
    if let trigger = batch.trigger { visible += table.string([trigger], in: .english) }
    check(batch.events.isEmpty)
    expectEqual(unchanged.strokes.count, 6)
    let replacement = try require(unchanged.manualReplacement(current: .english, table: table))
    check(replacement.perform(table: table, select: { _ in true }, send: { stroke in
        if stroke.code == 51 { visible.removeLast() } else { visible += table.string([stroke], in: .russian) }
        return true
    }, sendText: { _, value in visible += value; return true }))
    expectEqual(visible, "existing: руддщ ")
    for selection in [false, true] {
        var held = LayoutEventQueue<UInt16>()
        if !selection { held.begin(target: target) }
        for code: UInt16 in [58, 58, 61, 61, 58, 58] {
            let action = LayoutInputAdmission.action(type: .flagsChanged, code: code, busy: true, selection: selection)
            if action != .passRelease { held.append(code) }
            expectEqual(action, selection ? .passRelease : .normal)
        }
        expectEqual(held.count, selection ? 0 : 6)
        expectEqual(LayoutInputAdmission.action(type: .keyDown, code: 0, busy: true, selection: selection), selection ? .cancelSelection : .cancelOperation)
    }
    expectEqual(LayoutInputAdmission.action(type: .flagsChanged, code: 58, busy: false, selection: false), .normal)
    var selectionGate = LayoutSelectionGate()
    var generation = 0
    var afterSelection = LayoutTypingState()
    check(selectionGate.begin(generation: generation))
    check(!selectionGate.begin(generation: generation))
    for key in try require(table.strokes(for: "xyz", in: .english)) {
        if selectionGate.cancel(generation: generation) { generation += 1; afterSelection.reset() }
        afterSelection.keyDown(key.code, flags: key.flags, table: table, language: .english)
    }
    expectEqual(generation, 1)
    expectEqual(table.string(afterSelection.strokes, in: .english), "xyz")
    check(selectionGate.pending)
    check(!selectionGate.begin(generation: generation))
    selectionGate.finish()
    check(selectionGate.begin(generation: generation))
    var cache = LayoutDictionaryCache(capacity: 2)
    var lookups = 0
    func lookup(_ value: Bool) -> Bool { lookups += 1; return value }
    check(cache.known("ром", language: .russian) { lookup(true) })
    check(!cache.known("hjv", language: .english) { lookup(false) })
    check(cache.known("ром", language: .russian) { lookup(false) })
    expectEqual(lookups, 2)
    check(!cache.known("ром", language: .english) { lookup(false) })
    check(!cache.known("hjv", language: .english) { lookup(false) })
    expectEqual(lookups, 4)
    expectEqual(cache.count, 2)
}
