import AppKit
import LayoutModule

func layoutBoundaryChecks(table: LayoutTable) throws {
    let pairs: [(LayoutStroke, String, String)] = [
        (LayoutStroke(44, shift: true), ",", "?"),
        (LayoutStroke(44), ".", "/"),
        (LayoutStroke(26, shift: true), "?", "&"),
        (LayoutStroke(22, shift: true), ":", "^"),
        (LayoutStroke(21, shift: true), ";", "$")
    ]
    for (stroke, russian, english) in pairs {
        expectEqual(table.string([stroke], in: .russian), russian)
        expectEqual(table.string([stroke], in: .english), english)
        check(table.isBoundary(stroke))
        for source in LayoutLanguage.allCases {
            let original = source == .russian ? "инзфыы" : "ghbdtn"
            let converted = source == .russian ? "bypass" : "привет"
            let originalSign = source == .russian ? russian : english
            let convertedSign = source == .russian ? english : russian
            for automatic in [false, true] {
                let fixture = LayoutTokenFixture(table: table, language: source)
                fixture.known = { text, language in
                    !automatic || text == (language == .english ? "bypass" : "привет")
                }
                try fixture.type(original)
                fixture.type(stroke)
                if !automatic {
                    expectEqual(fixture.text, original + originalSign)
                    try fixture.option()
                }
                expectEqual(fixture.text, converted + convertedSign)
                expectEqual(fixture.state.learningToken(current: source.other, table: table), converted + convertedSign)
                expectEqual(fixture.state.learningInput(current: source.other, table: table)?.word, converted)
                for expected in [original + originalSign, converted + convertedSign, original + originalSign] {
                    try fixture.option()
                    expectEqual(fixture.text, expected)
                }
            }
        }
    }
    for symbol in [",", "."] {
        let fixture = LayoutTokenFixture(table: table, language: .english)
        fixture.known = { text, language in text == "привет" && language == .russian }
        try fixture.type("ghbdtn" + symbol + " ")
        expectEqual(fixture.text, "привет" + symbol + " ")
        try fixture.option()
        expectEqual(fixture.text, "ghbdtn" + symbol + " ")
        try fixture.option()
        expectEqual(fixture.text, "привет" + symbol + " ")
    }
    for (input, output) in [("ЬСЗб", "MCP,"), ("руддщю", "hello.")] {
        let fixture = LayoutTokenFixture(table: table, language: .russian)
        fixture.known = { text, language in language == .english && ["mcp", "hello"].contains(text) }
        try fixture.type(input + " ")
        expectEqual(fixture.text, output + " ")
        expectEqual(fixture.language, .english)
        try fixture.option()
        expectEqual(fixture.text, input + " ")
    }
    for source in LayoutLanguage.allCases {
        let quoted = LayoutTokenFixture(table: table, language: source)
        quoted.known = { text, language in text == (language == .english ? "bypass" : "привет") }
        try quoted.type((source == .russian ? "инзфыы" : "ghbdtn") + "\" ")
        expectEqual(quoted.text, (source == .russian ? "bypass" : "привет") + "\" ")
        try quoted.option()
        expectEqual(quoted.text, (source == .russian ? "инзфыы" : "ghbdtn") + "\" ")
        for suffix in ["\"", " "] {
            let fixture = LayoutTokenFixture(table: table, language: source)
            fixture.known = { text, language in text == (language == .english ? "bypass" : "привет") }
            let original = source == .russian ? "инзфыы" : "ghbdtn"
            let converted = source == .russian ? "bypass" : "привет"
            try fixture.type(original + suffix)
            if suffix == "\"" {
                try fixture.option()
                expectEqual(fixture.text, converted + suffix)
                try fixture.option()
                expectEqual(fixture.text, original + suffix)
            } else {
                expectEqual(fixture.text, converted + suffix)
            }
        }
        for code: UInt16 in [49, 36, 48] {
            var replay = LayoutBoundaryReplay()
            let item = LayoutReplayStroke(LayoutStroke(code), text: table.string([LayoutStroke(code)], in: source))
            expectEqual(replay.rendered(item, table: table, target: source.other), item)
            check(!replay.adjacent)
        }
    }
    for late in [false, true] {
        let source = LayoutLanguage.russian
        let word = try require(table.strokes(for: "инзфыы", in: source))
        let signs = pairs.map(\.0)
        let tail = Array(signs.dropFirst()) + [LayoutStroke(49)]
        let boundary = LayoutReplayStroke(signs[0], text: ",")
        var plan = LayoutCorrection(word: word, boundary: boundary, now: 0)
        var state = LayoutTypingState()
        for stroke in word + [signs[0]] { state.keyDown(stroke.code, flags: stroke.flags, table: table, language: source) }
        var visible = "инзфыы"
        if late {
            check(plan.release(now: 0.04))
            visible += table.string(signs, in: source) + " "
            for stroke in tail {
                state.keyDown(stroke.code, flags: stroke.flags, table: table, language: source)
                plan.append(LayoutReplayStroke(stroke, text: table.string([stroke], in: source)))
            }
        }
        check(plan.perform(table: table, target: .english, select: { true }, send: { item in
            if item.stroke.code == 51 { visible.removeLast() }
            else { visible += item.text ?? table.string([item.stroke], in: .english) }
            return true
        }))
        state.correctionCompleted(plan, from: source, table: table)
        if !late {
            var replay = LayoutBoundaryReplay()
            visible += replay.rendered(boundary, table: table, target: .english).text!
            for stroke in tail {
                let item = replay.rendered(LayoutReplayStroke(stroke, text: table.string([stroke], in: source)), table: table, target: .english)
                visible += item.text ?? table.string([stroke], in: .english)
                state.keyDown(stroke.code, flags: stroke.flags, table: table, language: .english, literal: item.text)
            }
        }
        expectEqual(visible, "bypass?/&^$ ")
        let replacement = try require(state.manualReplacement(current: .english, table: table))
        check(replacement.perform(table: table, select: { _ in true }, send: { stroke in
            if stroke.code == 51 { visible.removeLast() }
            return true
        }, sendText: { _, text in visible += text; return true }))
        expectEqual(visible, "инзфыы,.?:; ")
    }
    var replay = LayoutBoundaryReplay()
    let separated = [LayoutStroke(44, shift: true), LayoutStroke(49), LayoutStroke(44, shift: true)]
    expectEqual(separated.map { stroke in
        replay.rendered(LayoutReplayStroke(stroke, text: table.string([stroke], in: .russian)), table: table, target: .english).text ?? ""
    }.joined(), "? ,")
    for code: UInt16 in [43, 47] {
        let word = try require(table.strokes(for: "ghbdtn", in: .english))
        let punctuation = LayoutStroke(code)
        let boundary = LayoutReplayStroke(LayoutStroke(44), text: "/")
        var plan = LayoutCorrection(word: word, boundary: boundary, now: 0)
        var state = LayoutTypingState()
        for stroke in word + [boundary.stroke, punctuation] {
            state.keyDown(stroke.code, flags: stroke.flags, table: table, language: .english)
        }
        check(plan.release(now: 0.04))
        plan.append(LayoutReplayStroke(punctuation))
        let original = "ghbdtn/" + table.string([punctuation], in: .english)
        var visible = original
        check(plan.perform(table: table, target: .russian, select: { true }, send: { item in
            if item.stroke.code == 51 { visible.removeLast() }
            else { visible += item.text ?? table.string([item.stroke], in: .russian) }
            return true
        }))
        expectEqual(visible, "привет." + table.string([punctuation], in: .english))
        state.correctionCompleted(plan, from: .english, table: table)
        check(state.word.strokes.isEmpty)
        let continuation = LayoutTokenFixture(table: table, language: .russian)
        continuation.state = state
        continuation.text = visible
        continuation.known = { text, language in text == "hello" && language == .english }
        try continuation.type("руддщ")
        expectEqual(table.string(continuation.state.word.strokes, in: .russian), "руддщ")
        expectEqual(continuation.text, visible + "руддщ")
        try continuation.type(" ")
        expectEqual(continuation.text, visible + "hello ")
        let replacement = try require(state.manualReplacement(current: .russian, table: table))
        check(replacement.perform(table: table, select: { _ in true }, send: { stroke in
            if stroke.code == 51 { visible.removeLast() }
            return true
        }, sendText: { _, text in visible += text; return true }))
        expectEqual(visible, original)
        var queuedState = LayoutTypingState()
        for stroke in word + [boundary.stroke] {
            queuedState.keyDown(stroke.code, flags: stroke.flags, table: table, language: .english)
        }
        let queuedPlan = LayoutCorrection(word: word, boundary: boundary, now: 0)
        queuedState.correctionCompleted(queuedPlan, from: .english, table: table)
        var queuedVisible = "привет."
        var queued = LayoutBoundaryReplay()
        _ = queued.rendered(boundary, table: table, target: .russian)
        for (stroke, down, expected) in [(word.last!, false, "т"), (punctuation, true, table.string([punctuation], in: .english)), (punctuation, false, table.string([punctuation], in: .english))] {
            var next = queued
            let item = next.rendered(LayoutReplayStroke(stroke), table: table, target: .russian)
            if down {
                queued = next
                queuedVisible += item.text ?? table.string([stroke], in: .russian)
                queuedState.keyDown(stroke.code, flags: stroke.flags, table: table, language: .russian, literal: item.text)
            }
            expectEqual(item.text, expected)
        }
        expectEqual(queuedVisible, "привет." + table.string([punctuation], in: .english))
        let queuedUndo = try require(queuedState.manualReplacement(current: .russian, table: table))
        expectEqual(queuedUndo.word, word)
        check(queuedUndo.perform(table: table, select: { _ in true }, send: { stroke in
            if stroke.code == 51 { queuedVisible.removeLast() }
            return true
        }, sendText: { _, text in queuedVisible += text; return true }))
        expectEqual(queuedVisible, original)
    }
    for middle in [LayoutStroke(44, shift: true), LayoutStroke(49), LayoutStroke(0)] {
        let fixture = LayoutTokenFixture(table: table, language: .russian)
        fixture.known = { _, _ in true }
        try fixture.type("инзфыы")
        var queue = LayoutEventQueue<(LayoutReplayStroke, Bool)>()
        let target = LayoutEventTarget(pid: 1, generation: 0)
        let operation = queue.begin(target: target)
        for stroke in [middle, LayoutStroke(51), LayoutStroke(44, shift: true)] {
            let item = LayoutReplayStroke(stroke, text: table.isBoundary(stroke) ? table.string([stroke], in: .russian) : nil)
            check(queue.append((item, true)))
            check(queue.append((item, false)))
        }
        try fixture.option()
        expectEqual(fixture.text, "bypass")
        var replay = LayoutBoundaryReplay()
        for (item, down) in try require(queue.finish(operation: operation, current: target)) {
            var next = replay
            let rendered = next.rendered(item, table: table, target: .english)
            guard down else { continue }
            replay = next
            fixture.state.keyDown(item.stroke.code, flags: item.stroke.flags, table: table, language: .english, literal: rendered.text)
            if item.stroke.code == 51 { fixture.text.removeLast() }
            else { fixture.text += rendered.text ?? table.string([item.stroke], in: .english) }
        }
        expectEqual(fixture.text, "bypass?")
        try fixture.option()
        expectEqual(fixture.text, "инзфыы,")
    }
}
