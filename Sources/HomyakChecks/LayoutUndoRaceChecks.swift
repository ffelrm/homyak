import AppKit
import LayoutModule

private final class UndoRaceFlow {
    struct Input {
        let type: CGEventType
        let code: UInt16
        var flags: CGEventFlags = []
        var literal: String?
        var nativeText: String?
    }
    let table: LayoutTable
    var state = LayoutTypingState()
    var option = OptionGesture()
    var queue = LayoutEventQueue<Input>()
    var retained = LayoutRetainedQueue<Input>()
    let activation = LayoutActivation(pid: 100, epoch: 1)
    let target = LayoutEventTarget(pid: 100, generation: 1)
    var correction: LayoutCorrection?
    var replacement: LayoutReplacement?
    var applying = false
    var language = LayoutLanguage.russian
    var screen = ""
    var undoCount = 0
    var tapCount = 0
    var converted: [String] = []
    var onSend: ((Int) -> Void)?
    var sends = 0
    var contextReady = false
    init(_ table: LayoutTable) { self.table = table }
    func receive(_ input: Input) {
        option.observe(input.type, code: input.code)
        let allowOptionTap = !queue.isPending && !retained.isPending
        if retain(input) { return }
        let action = LayoutInputAdmission.action(type: input.type, code: input.code, flags: input.flags, busy: queue.isPending, selection: false, correction: correction != nil, applying: applying)
        if action == .passRelease { option.cancel(); deliver(input); return }
        if action == .cancelOperation {
            let events = queue.cancel(replay: true, current: target)
            correction = nil
            replacement = nil
            state.reset()
            option.reset()
            _ = retained.begin(events, recipient: activation)
        }
        if retain(input) { return }
        if queue.isPending { check(queue.append(input)); return }
        handle(input, allowOptionTap: allowOptionTap)
    }
    func retain(_ input: Input) -> Bool {
        guard retained.isPending else { return false }
        option.reset()
        return retained.append(input, recipient: activation, state: &state)
    }
    func handle(_ input: Input, allowOptionTap: Bool = true) {
        if !contextReady {
            contextReady = true
            state.reset()
            option.reset()
        }
        if input.type == .flagsChanged {
            state.modifiersChanged(input.flags)
            if option.flags(input.flags, keyCode: input.code, eligible: allowOptionTap) { performOptionTap() }
            return
        }
        guard input.type == .keyDown else { return }
        option.cancel()
        let word = state.keyDown(input.code, flags: input.flags, table: table, language: language, literal: input.literal)
        if let word, let candidate = LayoutDecision.candidate(word, current: language, table: table), candidate.shouldConvert(known: { text, _ in ["task", "ну", "давай", "привет"].contains(text) }) {
            converted.append(candidate.original)
            let plan = LayoutCorrection(word: word, boundary: LayoutReplayStroke(LayoutStroke(input.code, flags: input.flags)), now: 0)
            correction = plan
            queue.begin(target: target, trigger: input)
        } else { deliver(input) }
    }
    func performOptionTap() {
        tapCount += 1
        guard let next = state.manualReplacement(current: language, table: table) else { return }
        if state.word.undo != nil { undoCount += 1 }
        replacement = next
        queue.begin(target: target)
    }
    func deliver(_ input: Input) {
        guard input.type == .keyDown else { return }
        if input.code == 51 {
            if input.flags.contains(.maskCommand) { screen = "" }
            else if input.flags.contains(.maskAlternate) {
                while screen.last == " " { screen.removeLast() }
                while let last = screen.last, last != " " { screen.removeLast() }
            } else if !screen.isEmpty { screen.removeLast() }
        } else { screen += input.literal ?? input.nativeText ?? table.string([LayoutStroke(input.code, flags: input.flags)], in: language) }
    }
    func key(_ code: UInt16, flags: CGEventFlags = []) {
        receive(Input(type: .keyDown, code: code, flags: flags))
        receive(Input(type: .keyUp, code: code, flags: flags))
    }
    func type(_ text: String, from source: LayoutLanguage = .english) throws {
        for stroke in try require(table.strokes(for: text, in: source)) { key(stroke.code, flags: stroke.flags) }
    }
    func tapOption() {
        receive(Input(type: .flagsChanged, code: 58, flags: .maskAlternate))
        receive(Input(type: .flagsChanged, code: 58))
    }
    func flush() throws {
        var iterations = 0
        while queue.isPending || retained.isPending {
            iterations += 1
            guard iterations < 20 else { check(false, "undo replay terminates"); return }
            if retained.isPending {
                let batch = try require(retained.finish(operation: retained.operation, recipient: activation))
                for input in batch.events {
                    if input.type == .flagsChanged {
                        state.modifiersChanged(input.flags)
                        _ = option.flags(input.flags, keyCode: input.code, eligible: false)
                    }
                    if input.type == .keyDown { _ = state.replayedKeyDown(input.code, flags: input.flags, table: table, language: language, literal: input.literal) }
                    deliver(input)
                }
                continue
            }
            let operation = queue.operation
            let source = language
            applying = true
            sends = 0
            let send: (LayoutReplayStroke) -> Bool = { item in
                guard self.queue.isPending, self.queue.operation == operation else { return false }
                self.deliver(Input(type: .keyDown, code: item.stroke.code, flags: item.stroke.flags, literal: item.text))
                self.sends += 1
                self.onSend?(self.sends)
                return true
            }
            if let plan = correction {
                check(plan.perform(table: table, target: source.other, select: { self.language = source.other; return true }, send: send))
                if queue.operation == operation { state.correctionCompleted(plan, from: source, table: table) }
            } else if let next = replacement {
                _ = next.perform(table: table, select: { self.language = $0; return true }, send: { send(LayoutReplayStroke($0)) }, sendText: { send(LayoutReplayStroke($0, text: $1)) })
                if queue.operation == operation { state.manualCompleted(next, table: table) }
            }
            applying = false
            guard queue.operation == operation else { continue }
            correction = nil
            replacement = nil
            let batch = try require(queue.finishProcessed(operation: operation, current: target))
            var replay = LayoutBoundaryReplay()
            if let trigger = batch.trigger {
                let rendered = replay.rendered(LayoutReplayStroke(LayoutStroke(trigger.code, flags: trigger.flags)), table: table, target: language)
                deliver(Input(type: trigger.type, code: trigger.code, flags: trigger.flags, literal: rendered.text))
            }
            for var input in batch.events {
                if (input.type == .keyDown || input.type == .keyUp) && input.flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskSecondaryFn]).isEmpty {
                    var next = replay
                    let stroke = LayoutStroke(input.code, flags: input.flags)
                    let retained = input.literal.flatMap { text in
                        table.isBoundary(stroke) || table.isLetter(stroke) && !text.isEmpty && text.unicodeScalars.allSatisfy { CharacterSet.punctuationCharacters.contains($0) || CharacterSet.symbols.contains($0) } ? text : nil
                    }
                    input.literal = next.rendered(LayoutReplayStroke(stroke, text: retained), table: table, target: language).text
                    if input.type == .keyDown { replay = next }
                }
                if queue.isPending { check(queue.append(input)) }
                else { handle(input, allowOptionTap: false) }
            }
        }
    }
}

func layoutUndoRaceChecks(table: LayoutTable) throws {
    for releaseShiftBeforeFinish in [false, true] {
        let chord = UndoRaceFlow(table)
        try chord.type("ефыл ", from: .russian)
        chord.onSend = { count in
            guard count == 7 else { return }
            chord.onSend = nil
            chord.receive(.init(type: .flagsChanged, code: 58, flags: .maskAlternate))
            chord.receive(.init(type: .flagsChanged, code: 56, flags: [.maskAlternate, .maskShift]))
            if releaseShiftBeforeFinish { chord.receive(.init(type: .flagsChanged, code: 56, flags: .maskAlternate)) }
        }
        try chord.flush()
        if !releaseShiftBeforeFinish { chord.receive(.init(type: .flagsChanged, code: 56, flags: .maskAlternate)) }
        chord.receive(.init(type: .flagsChanged, code: 58))
        try chord.flush()
        expectEqual(chord.undoCount, 0)
        expectEqual(chord.screen, "task ")
    }

    let startup = UndoRaceFlow(table)
    startup.tapOption()
    expectEqual(startup.tapCount, 1)

    for releaseBeforeFinish in [false, true] {
        for followingKey in [false, true] {
            let ignored = UndoRaceFlow(table)
            try ignored.type("ефыл ", from: .russian)
            ignored.onSend = { count in
                guard count == 7 else { return }
                ignored.onSend = nil
                ignored.receive(.init(type: .flagsChanged, code: 58, flags: .maskAlternate))
                if releaseBeforeFinish { ignored.receive(.init(type: .flagsChanged, code: 58)) }
                if followingKey { ignored.key(7, flags: releaseBeforeFinish ? [] : .maskAlternate) }
            }
            try ignored.flush()
            if !releaseBeforeFinish { ignored.receive(.init(type: .flagsChanged, code: 58)) }
            try ignored.flush()
            expectEqual(ignored.tapCount, 0)
            expectEqual(ignored.undoCount, 0)
            ignored.tapOption()
            try ignored.flush()
            expectEqual(ignored.tapCount, 1)
        }
    }

    let preparing = UndoRaceFlow(table)
    preparing.queue.begin(target: preparing.target)
    preparing.tapOption()
    try preparing.flush()
    expectEqual(preparing.tapCount, 0)
    preparing.tapOption()
    expectEqual(preparing.tapCount, 1)

    let beforeFold = String(repeating: "word ", count: 204) + "task "
    var foldingState = LayoutTypingState()
    for stroke in try require(table.strokes(for: String(beforeFold.dropLast()), in: .english)) {
        foldingState.keyDown(stroke.code, flags: stroke.flags, table: table, language: .english)
    }
    expectEqual(foldingState.word.strokes.count, 4)
    expectEqual(foldingState.keyDown(49, flags: [], table: table, language: .english), [])

    for deletion in [538, 1050] {
        for resetCode: UInt16? in [36, nil] {
            let folded = UndoRaceFlow(table)
            folded.language = .english
            let text = String(repeating: "word ", count: 210)
            try folded.type(text)
            for _ in 0..<deletion { folded.key(51) }
            expectEqual(folded.screen, String(text.dropLast(deletion)))
            try folded.type("ghbdtn ghbdtn ")
            try folded.flush()
            expectEqual(folded.screen, String(text.dropLast(deletion)) + "ghbdtn ghbdtn ")
            check(!folded.converted.contains("ghbdtn"))
            if let resetCode { folded.key(resetCode) }
            else { folded.state.reset() }
            try folded.type("ghbdtn ")
            try folded.flush()
            check(folded.screen.hasSuffix("привет "))
        }
    }

    for punctuation in ["-", "?"] {
        let flow = UndoRaceFlow(table)
        flow.language = .english
        try flow.type(punctuation + "x")
        flow.key(51)
        try flow.type("ghbdtn ")
        try flow.flush()
        check(flow.converted.contains("ghbdtn"), "word after punctuation can be corrected")
        expectEqual(flow.screen, (punctuation == "?" ? "," : punctuation) + "привет ")
    }
    var recovered = OptionGesture()
    recovered.observe(.keyDown, code: 51)
    recovered.reset()
    check(!recovered.flags(option: true, other: false))
    check(!recovered.flags(option: false, other: false), "pending reset preserves held keys")
    recovered.reset(clearHeldKeys: true)
    check(!recovered.flags(option: true, other: false))
    check(recovered.flags(option: false, other: false), "lost tap release does not disable Option forever")

    recovered.observe(.keyDown, code: 51)
    recovered.reconcileHeldKeys(isDown: { _ in true })
    check(!recovered.flags(option: true, other: false))
    check(!recovered.flags(option: false, other: false))
    recovered.reconcileHeldKeys(isDown: { _ in false })
    check(!recovered.flags(option: true, other: false))
    check(recovered.flags(option: false, other: false), "suppressed secure keyUp is reconciled")

    var quoted = LayoutTypingState()
    let quote = try require(table.strokes(for: "\"", in: .russian)?.first)
    quoted.keyDown(quote.code, flags: quote.flags, table: table, language: .russian)
    let unquote = try require(quoted.manualReplacement(current: .russian, table: table))
    quoted.manualCompleted(unquote, table: table)
    let x = try require(table.strokes(for: "x", in: .english)?.first)
    quoted.keyDown(x.code, flags: x.flags, table: table, language: .english)
    quoted.keyDown(51, flags: [], table: table, language: .english)
    check(!quoted.word.blocked, "translated quote boundary remains a boundary after Backspace")

    for punctuation in [",", "."] {
        var suffixed = LayoutTypingState()
        let strokes = try require(table.strokes(for: "ghbdtn" + punctuation, in: .english))
        for stroke in strokes { suffixed.keyDown(stroke.code, flags: stroke.flags, table: table, language: .english) }
        let word = try require(suffixed.keyDown(49, flags: [], table: table, language: .english))
        var plan = LayoutCorrection(word: word, boundary: LayoutReplayStroke(LayoutStroke(49)), now: 0)
        plan.preserveWordSuffix([LayoutReplayStroke(try require(strokes.last), text: punctuation)])
        suffixed.correctionCompleted(plan, from: .english, table: table)
        suffixed.keyDown(51, flags: [], table: table, language: .russian)
        check(!suffixed.word.blocked, "literal suffix remains a boundary after Backspace")
        for stroke in try require(table.strokes(for: "ghbdtn", in: .english)) {
            suffixed.keyDown(stroke.code, flags: stroke.flags, table: table, language: .english)
        }
        let next = try require(suffixed.keyDown(49, flags: [], table: table, language: .english))
        expectEqual(table.string(next, in: .english), "ghbdtn")
    }

    let empty = UndoRaceFlow(table)
    empty.language = .english
    empty.key(51)
    try empty.type("ghbdtn ")
    try empty.flush()
    expectEqual(empty.screen, "привет ")

    let modified = UndoRaceFlow(table)
    try modified.type("ефыл ", from: .russian)
    try modified.flush()
    modified.tapOption()
    modified.onSend = { count in
        guard count == 7 else { return }
        modified.receive(.init(type: .flagsChanged, code: 58, flags: .maskAlternate))
        modified.receive(.init(type: .keyDown, code: 0, flags: .maskAlternate, nativeText: "å"))
        modified.receive(.init(type: .keyUp, code: 0, flags: .maskAlternate, nativeText: "å"))
        modified.receive(.init(type: .flagsChanged, code: 58))
    }
    try modified.flush()
    expectEqual(modified.screen, "ефыл å")
    expectEqual(modified.undoCount, 1)

    let quick = UndoRaceFlow(table)
    try quick.type("ефыл ", from: .russian)
    for _ in 0..<5 { quick.receive(.init(type: .keyDown, code: 51)) }
    quick.receive(.init(type: .keyUp, code: 51))
    try quick.type("ye lfdfq ")
    try quick.flush()
    expectEqual(quick.screen, "ну давай ")
    expectEqual(quick.undoCount, 0)

    let pendingTap = UndoRaceFlow(table)
    try pendingTap.type("ефыл ", from: .russian)
    pendingTap.tapOption()
    try pendingTap.flush()
    expectEqual(pendingTap.undoCount, 0)
    expectEqual(pendingTap.tapCount, 0)
    expectEqual(pendingTap.screen, "ефыл ")

    let tail = UndoRaceFlow(table)
    try tail.type("ефыл ", from: .russian)
    tail.key(51)
    tail.key(51)
    try tail.type("ye lfdfq ")
    try tail.flush()
    check(tail.screen == "tasye давай ", "partial deletion screen: \(tail.screen)")
    check(!tail.converted.contains("ye"), "unknown word prefix prevents suffix candidate")

    for deletion in 1...10 {
        let flow = UndoRaceFlow(table)
        try flow.type("ефыл ", from: .russian)
        try flow.flush()
        flow.tapOption()
        flow.onSend = { count in
            if count == deletion {
                flow.receive(.init(type: .keyDown, code: 51))
            }
        }
        try flow.flush()
        flow.onSend = nil
        flow.receive(.init(type: .keyUp, code: 51))
        check(flow.screen == "ефыл", "undo interrupted at send \(deletion): \(flow.screen)")
        expectEqual(flow.undoCount, 1)
        check(flow.state.word.undo == nil)
        for _ in 0..<4 { flow.key(51) }
        flow.language = .english
        try flow.type("ye lfdfq ")
        try flow.flush()
        expectEqual(flow.screen, "ну давай ")
    }

    let held = UndoRaceFlow(table)
    try held.type("ефыл ", from: .russian)
    held.receive(.init(type: .keyDown, code: 51))
    try held.flush()
    held.tapOption()
    check(!held.queue.isPending, "Option while a queued Backspace is held is not a tap")
    held.receive(.init(type: .keyUp, code: 51))
    expectEqual(held.undoCount, 0)

    for flags: CGEventFlags in [.maskAlternate, .maskCommand, []] {
        let flow = UndoRaceFlow(table)
        try flow.type("ефыл ", from: .russian)
        try flow.flush()
        flow.tapOption()
        flow.onSend = { count in
            guard count == 7 else { return }
            if !flags.isEmpty { flow.receive(.init(type: .flagsChanged, code: flags == .maskAlternate ? 58 : 55, flags: flags)) }
            for _ in 0..<(flags.isEmpty ? 5 : 1) { flow.receive(.init(type: .keyDown, code: 51, flags: flags)) }
            flow.receive(.init(type: .keyUp, code: 51, flags: flags))
            if !flags.isEmpty { flow.receive(.init(type: .flagsChanged, code: flags == .maskAlternate ? 58 : 55)) }
        }
        try flow.flush()
        flow.onSend = nil
        expectEqual(flow.undoCount, 1)
        expectEqual(flow.screen, "")
        flow.language = .english
        try flow.type("ye lfdfq ")
        try flow.flush()
        expectEqual(flow.screen, "ну давай ")
    }

    for flags: CGEventFlags in [.maskAlternate, .maskCommand, []] {
        let flow = UndoRaceFlow(table)
        try flow.type("ефыл ", from: .russian)
        if flags == .maskAlternate { flow.receive(.init(type: .flagsChanged, code: 58, flags: flags)) }
        if flags == .maskCommand { flow.receive(.init(type: .flagsChanged, code: 55, flags: flags)) }
        let count = flags.isEmpty ? 5 : 1
        for _ in 0..<count { flow.receive(.init(type: .keyDown, code: 51, flags: flags)) }
        flow.receive(.init(type: .keyUp, code: 51, flags: flags))
        if !flags.isEmpty { flow.receive(.init(type: .flagsChanged, code: flags == .maskAlternate ? 58 : 55)) }
        try flow.flush()
        expectEqual(flow.undoCount, 0)
        expectEqual(flow.screen, "")
        flow.language = .english
        try flow.type("ye lfdfq ")
        try flow.flush()
        expectEqual(flow.screen, "ну давай ")
    }
}
