import AppKit
import Carbon.HIToolbox
import LayoutModule
import HomyakCore

func layoutChecks() throws {
    let table: LayoutTable
    do { table = try LayoutTable() }
    catch { check(false, "Нужны установленные RussianWin и ABC: \(error.localizedDescription)"); return }
    try layoutRunChecks(table: table)
    try layoutUndoRaceChecks(table: table)
    try layoutQuoteChecks(table: table)
    try layoutManualTailChecks(table: table)
    try layoutTermChecks(table: table)
    try layoutLetterChecks(table: table)
    try layoutEarlySwitchChecks(table: table)
    try layoutScrollChecks(table: table)
    try layoutPairChecks(table: table)
    try layoutCapsChecks(table: table)
    try layoutCaseCycleChecks(table: table)
    try layoutCorrectionChecks(table: table)
    try layoutBoundaryChecks(table: table)
    try layoutSpaceChecks(table: table)
    try layoutSourceChecks(table: table)
    try layoutMixedPrefixChecks(table: table)
    try layoutUnicodeChecks(table: table)
    layoutDiagnosticsChecks()
    try layoutResetChecks(table: table)
    try layoutAppResumeChecks(table: table)
    layoutTapLatencyChecks()
    try layoutSafetyChecks(table: table)
    let russianWords: Set<String> = ["привет", "как", "будет", "люблю"]
    let englishWords: Set<String> = ["hello", "how", "are", "you"]
    func known(_ word: String, _ language: LayoutLanguage) -> Bool {
        (language == .russian ? russianWords : englishWords).contains(word.lowercased())
    }
    for (text, language, expected) in [
        ("ghbdtn", LayoutLanguage.english, "привет"), ("Ghbdtn", .english, "Привет"),
        ("руддщ", .russian, "hello"), ("рщц", .russian, "how"), ("фку", .russian, "are"), ("нщг", .russian, "you"),
        (",eltn", .english, "будет"), ("k.,k.", .english, "люблю")
    ] {
        let strokes = try require(table.strokes(for: text, in: language))
        expectEqual(table.string(strokes, in: language), text)
        expectEqual(table.string(strokes, in: language.other), expected)
        check(LayoutDecision.shouldConvert(strokes, current: language, table: table, known: known), text)
        expectEqual(table.convert(text, from: language), expected)
        expectEqual(table.convert(expected, from: language.other), text)
    }
    for (text, language) in [("привет", LayoutLanguage.russian), ("hello", .english), ("iPhone", .english), ("API", .english), ("user@mail.ru", .english), ("abc123", .english), ("https://", .english), ("camelCase", .english), ("snake_case", .english), ("a", .english)] {
        let strokes = try require(table.strokes(for: text, in: language))
        check(!LayoutDecision.shouldConvert(strokes, current: language, table: table, known: known), text)
    }
    let address = try require(table.strokes(for: "руддщюцщкдв", in: .russian))
    check(!LayoutDecision.shouldConvert(address, current: .russian, table: table, known: { _, language in language == .english }), "never convert to address-like candidate")
    let word = try require(table.strokes(for: "ghbdtn", in: .english))
    check(!LayoutDecision.shouldConvert(word, current: .english, table: table, known: { _, _ in true }), "both known")
    check(!LayoutDecision.shouldConvert(word, current: .english, table: table, known: { _, _ in false }), "neither known, insufficient letter evidence")
    check(table.isLetter(LayoutStroke(43)), "comma is Russian letter")
    check(table.isLetter(LayoutStroke(47)), "period is Russian letter")
    expectEqual(LayoutDecision.invertedCase("пРИВЕТ Hello 123!"), "Привет hELLO 123!")
    expectEqual(table.convert("Привет, мир!\n🙂", from: .russian), "Ghbdtn? vbh!\n🙂")
    var state = LayoutWordState()
    var gesture = OptionGesture()
    check(!gesture.flags(option: true, other: false))
    check(gesture.flags(option: false, other: false))
    check(!gesture.flags(option: true, other: false))
    gesture.cancel()
    check(!gesture.flags(option: false, other: false), "key/mouse cancels Option")
    check(!gesture.flags(option: true, other: true))
    check(!gesture.flags(option: false, other: false), "modifier combination is not Option tap")
    expectEqual(state.manualAction, .selection)
    for stroke in word { state.append(stroke, letter: table.isLetter(stroke)) }
    expectEqual(state.manualAction, .word)
    var sent: [LayoutStroke] = []
    var selected: LayoutLanguage?
    var unicode: [String] = []
    let replacement = try require(state.manualReplacement(current: .english))
    check(replacement.perform(table: table, select: { selected = $0; return true }, send: { sent.append($0); return true }, sendText: { _, text in unicode.append(text); return true }))
    expectEqual(selected, .russian)
    expectEqual(sent, Array(repeating: LayoutStroke(51), count: 6))
    expectEqual(unicode, Array("привет").map(String.init))
    state.corrected(word, from: .english, space: true)
    expectEqual(state.manualAction, .undo)
    sent.removeAll()
    let undo = try require(state.manualReplacement(current: .russian))
    check(undo.perform(table: table, select: { selected = $0; return true }, send: { sent.append($0); return true }, sendText: { _, text in unicode.append(text); return true }))
    expectEqual(selected, .english)
    expectEqual(sent, Array(repeating: LayoutStroke(51), count: 7) + [LayoutStroke(49)])
    expectEqual(unicode, Array("приветghbdtn").map(String.init))
    sent.removeAll()
    check(!undo.perform(table: table, select: { _ in false }, send: { sent.append($0); return true }, sendText: { _, text in unicode.append(text); return true }))
    check(sent.isEmpty, "failed TIS selection never deletes text")
    var attempts = 0
    check(!undo.perform(table: table, select: { _ in true }, send: { _ in attempts += 1; return false }))
    expectEqual(attempts, 1)

    state.corrected(word, from: .english, space: false)
    expectEqual(state.manualAction, .selection)
    state.corrected(word, from: .english, space: true)
    state.append(word[0], letter: true)
    expectEqual(state.manualAction, .word)
    state.backspace()
    expectEqual(state.manualAction, .selection)
    for _ in 0..<65 { state.append(word[0], letter: true) }
    check(state.blocked && state.strokes.isEmpty, "word length bounded, never convert suffix")
    state.reset()
    state.append(LayoutStroke(18), letter: false)
    state.append(word[0], letter: true)
    check(state.blocked && state.strokes.isEmpty, "number/path/code contaminates entire token")
    state.reset()
    check(!state.blocked)
    check(LayoutDecision.allowed(auto: true, excluded: false, secure: false))
    check(!LayoutDecision.allowed(auto: false, excluded: false, secure: false))
    check(!LayoutDecision.allowed(auto: true, excluded: true, secure: false))
    check(!LayoutDecision.allowed(auto: true, excluded: false, secure: true))
    let suite = "HomyakChecks.layout.\(UUID().uuidString)"
    let defaults = try require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = HomyakSettings(defaults: defaults)
    check(settings.layoutAutoSwitch)
    expectEqual(settings.layoutExcludedBundleIDs.count, 5)
    expectEqual(settings.layoutCaseHotkey, KeyCombo(keyCode: 6, carbonModifiers: UInt32(controlKey | optionKey)))
    settings.layoutAutoSwitch = false
    settings.layoutCaseHotkey = KeyCombo(keyCode: 7, carbonModifiers: UInt32(cmdKey | optionKey))
    expectEqual(HomyakSettings(defaults: defaults).layoutCaseHotkey, settings.layoutCaseHotkey)
    check(!HomyakSettings(defaults: defaults).layoutAutoSwitch)
}

private func layoutEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String = "", file: StaticString = #fileID, line: UInt = #line) {
    check(actual == expected, message, file: file, line: line)
}

private final class FakeLayoutPasteboard: LayoutPasteboard {
    var count = 1
    var items: [[String: Data]] = [["public.utf8-plain-text": Data("original".utf8), "public.rtf": Data([1, 2])]]
    var reads = 0
    var writes = 0
    var onRead: (() -> Void)?
    var onWrite: (() -> Void)?
    var text: String? { items.first?["public.utf8-plain-text"].flatMap { String(data: $0, encoding: .utf8) } }
    func selection() -> [[String: Data]]? { reads += 1; onRead?(); return items }
    func copy(_ items: [[String: Data]]) { self.items = items; count += 1 }
    func writeText(_ text: String) -> Bool {
        onWrite?()
        writes += 1
        copy([["public.utf8-plain-text": Data(text.utf8), "org.nspasteboard.TransientType": Data()]])
        return true
    }
}

private final class LayoutTestClock {
    var time = 0.0
    var jobs: [(Double, Int, () -> Void)] = []
    var sequence = 0
    func later(_ delay: Double, _ body: @escaping () -> Void) { sequence += 1; jobs.append((time + delay, sequence, body)) }
    func next() {
        jobs.sort { $0.0 == $1.0 ? $0.1 < $1.1 : $0.0 < $1.0 }
        guard !jobs.isEmpty else { return }
        let job = jobs.removeFirst(); time = job.0; job.2()
    }
    func drain() { for _ in 0..<100 { next() }; check(jobs.isEmpty) }
}

func layoutSelectionChecks() throws {
    let table = try LayoutTable()
    let scenarios = ["convert", "case", "no selection", "cancel", "secure", "no text", "line", "CRLF", "vscode empty", "vscode selection", "slow read", "external", "transform cancel", "send failure", "late copy", "modifier release", "modifier press", "app changed"] + sensitivePasteboardTypes
    for scenario in scenarios {
        let board = FakeLayoutPasteboard()
        let original = board.items
        let quiet = QuietPasteboard()
        let clock = LayoutTestClock()
        var delayed: (() -> Void)?
        var logged: [LayoutLogEvent] = []
        let transaction = LayoutSelection(board: board, quiet: quiet, later: clock.later, now: { clock.time }, read: { work, done in
            if scenario == "slow read" { delayed = { done(work()) } }
            else { done(work()) }
        }, report: { logged.append($0) })
        var sent: [UInt16] = []
        var completed = 0
        var completedAt = 0.0
        var valid = scenario != "secure"
        var frontmost: Int32 = 100
        transaction.run(valid: { valid && LayoutFrontmost.authorize(100, actual: { frontmost }, report: { logged.append($0) }) }, send: { code in
            if scenario == "send failure" { return false }
            sent.append(code)
            if code == 8 {
                layoutEqual(board.items, original, "copy starts without reading or clearing previous clipboard")
                layoutEqual(board.reads, 0)
                if !["no selection", "late copy"].contains(scenario) {
                    var item = ["public.utf8-plain-text": Data("ghbdtn".utf8)]
                    if scenario == "no text" { item = ["public.png": Data([3])] }
                    if sensitivePasteboardTypes.contains(scenario) { item[scenario] = Data() }
                    if scenario == "line" { item["public.utf8-plain-text"] = Data("ghbdtn\n".utf8) }
                    if scenario == "CRLF" { item["public.utf8-plain-text"] = Data("ghbdtn\r\n".utf8) }
                    if scenario == "vscode empty" { item["vscode-editor-data"] = Data("{\"isFromEmptySelection\":true}".utf8) }
                    if scenario == "vscode selection" { item["vscode-editor-data"] = Data("{\"isFromEmptySelection\":false}".utf8) }
                    board.copy([item])
                }
                if scenario == "modifier release" {
                    for (code, flags): (UInt16, CGEventFlags) in [(59, .maskAlternate), (58, [])] {
                        let action = LayoutInputAdmission.action(type: .flagsChanged, code: code, flags: flags, busy: true, selection: true)
                        expectEqual(action, .passRelease)
                        if action == .cancelOperation || action == .cancelSelection { valid = false }
                    }
                }
                if scenario == "modifier press" {
                    let action = LayoutInputAdmission.action(type: .flagsChanged, code: 59, flags: .maskControl, busy: true, selection: true)
                    expectEqual(action, .cancelOperation)
                    if action == .cancelOperation { valid = false }
                }
                if scenario == "app changed" { frontmost = 200 }
                if scenario == "cancel" { valid = false }
                if scenario == "external" { board.copy([["public.utf8-plain-text": Data("external".utf8)]]) }
                if scenario == "late copy" { clock.later(0.3) { board.copy([["public.utf8-plain-text": Data("late".utf8)]]) } }
            }
            return true
        }, transform: {
            if scenario == "transform cancel" { valid = false }
            return scenario == "case" ? LayoutDecision.invertedCase($0) : table.convert($0, from: .english)
        }, pasted: {}, completion: { completed += 1; completedAt = clock.time })
        clock.drain()
        delayed?()
        layoutEqual(completed, 1, scenario)
        if scenario == "no selection" { expectEqual(logged, [.noChange, .empty]) }
        if scenario == "convert" { expectEqual(logged, [.converted]) }
        if scenario == "cancel" { expectEqual(logged, [.selectionContext]) }
        if scenario == "app changed" { check(logged.contains(.appChanged)) }
        if scenario == "slow read" { expectEqual(logged, [.selectionTimeout]) }
        check(completedAt <= 0.25, scenario)
        if ["convert", "case", "vscode selection", "modifier release"].contains(scenario) {
            layoutEqual(sent, [8, 9], scenario)
            layoutEqual(board.text, scenario == "case" ? "GHBDTN" : "привет")
            check(board.items.first?["org.nspasteboard.TransientType"] != nil)
            layoutEqual(board.writes, 1)
        } else {
            check(!sent.contains(9), scenario)
            layoutEqual(board.writes, 0, "rejected copy never restores or overwrites clipboard")
        }
        if ["no selection", "secure", "send failure"].contains(scenario) {
            layoutEqual(board.items, original)
            layoutEqual(board.reads, 0)
        }
        if scenario == "late copy" { layoutEqual(board.text, "late"); check(!quiet.shouldSkip(board.count)) }
        if scenario == "external" { layoutEqual(board.text, "external"); check(!quiet.shouldSkip(board.count)) }
        board.copy([["public.utf8-plain-text": Data("next".utf8)]])
        check(!quiet.shouldSkip(board.count))
    }
    layoutSelectionCommitChecks()
    let board = FakeLayoutPasteboard()
    let entered = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    let exited = DispatchSemaphore(value: 0)
    var offMain = false
    board.onRead = {
        offMain = !Thread.isMainThread
        entered.signal()
        _ = release.wait(timeout: .now() + 2)
        exited.signal()
    }
    let transaction = LayoutSelection(board: board, quiet: QuietPasteboard())
    var completed = 0
    transaction.run(valid: { true }, send: { code in
        check(code == 8)
        board.copy([["public.utf8-plain-text": Data("ghbdtn".utf8)]])
        return true
    }, transform: { $0 }, pasted: {}, completion: { completed += 1 })
    let deadline = Date().addingTimeInterval(1)
    while completed == 0 && Date() < deadline { _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01)) }
    check(entered.wait(timeout: .now() + 0.1) == .success)
    check(offMain)
    layoutEqual(completed, 1)
    layoutEqual(board.writes, 0)
    release.signal()
    check(exited.wait(timeout: .now() + 1) == .success)
    _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.03))
    layoutEqual(completed, 1)
    layoutEqual(board.writes, 0)
}

private func layoutSelectionCommitChecks() {
    for scenario in ["commit", "cancel", "clipboard changed"] {
        let board = FakeLayoutPasteboard()
        let clock = LayoutTestClock()
        var depth = 0
        var valid = true
        var sent: [UInt16] = []
        var logged: [LayoutLogEvent] = []
        var completed = 0
        var transformed = false
        let lock = LayoutTapLock(acquire: { depth += 1 }, release: { depth -= 1 })
        board.onWrite = { tapCommitEqual(depth, 1, "clipboard write shares validation lock") }
        let transaction = LayoutSelection(board: board, quiet: QuietPasteboard(), historyHook: ClipboardHistoryHook(), later: clock.later, now: { clock.time }, read: { work, done in done(work()) }, report: { logged.append($0) }, synchronize: { work in
            tapCommitEqual(depth, 0)
            check(transformed, "commit happens after text preparation")
            lock.lock()
            if scenario == "cancel" { valid = false }
            if scenario == "clipboard changed" { board.copy([["public.utf8-plain-text": Data("external".utf8)]]) }
            work()
            lock.unlock()
        })
        transaction.run(valid: { valid }, send: { code in
            if code == 9 { tapCommitEqual(depth, 1, "paste follows validation under lock") }
            sent.append(code)
            if code == 8 { board.copy([["public.utf8-plain-text": Data("original".utf8)]]) }
            return true
        }, transform: { text in
            tapCommitEqual(depth, 0, "text transformation remains outside lock")
            transformed = true
            return text.uppercased()
        }, pasted: {}, completion: { completed += 1 })
        clock.drain()
        tapCommitEqual(depth, 0)
        tapCommitEqual(completed, 1)
        tapCommitEqual(board.writes, scenario == "commit" ? 1 : 0)
        tapCommitEqual(sent, scenario == "commit" ? [8, 9] : [8])
        tapCommitEqual(logged, scenario == "commit" ? [.converted] : scenario == "cancel" ? [.selectionContext] : [.selectionClipboard])
    }
}

private func tapCommitEqual<Value: Equatable>(_ actual: Value, _ expected: Value, _ message: String = "") {
    check(actual == expected, "\(message): \(actual) != \(expected)")
}

func layoutQueueChecks() {
    let app = LayoutEventTarget(pid: 100, generation: 1)
    var active = app
    var queue = LayoutEventQueue<String>(limit: 3)
    let first = queue.begin(target: app, trigger: "space down")
    check(queue.append("space up"))
    check(queue.append("next down"))
    check(queue.append("next up"))
    check(!queue.append("overflow"))
    layoutEqual(queue.cancel(replay: true, current: active), ["space down", "space up", "next down", "next up"])
    check(queue.finish(operation: first, current: active) == nil, "late dictionary result cannot release cancelled trigger")
    for trigger in ["enter", "tab"] {
        for changed in [LayoutEventTarget(pid: 200, generation: 1), LayoutEventTarget(pid: 100, generation: 2)] {
            let op = queue.begin(target: app, trigger: trigger)
            check(queue.append("typed during wait"))
            active = changed
            check(queue.takeTrigger(operation: op, current: active) == nil, "stale operations cannot consume held input")
            check(queue.finish(operation: op, current: active) == nil)
            layoutEqual(queue.isPending, changed.pid == app.pid)
            layoutEqual(queue.cancel(replay: true, current: active), changed.pid == app.pid ? [trigger, "typed during wait"] : [])
            _ = queue.begin(target: app, trigger: trigger)
            layoutEqual(queue.cancel(replay: true, current: active), changed.pid == app.pid ? [trigger] : [], "cancellation preserves held input across generation changes only in the same app")
        }
    }
    active = app
    let second = queue.begin(target: app, trigger: "tab down")
    check(queue.append("tab up"))
    check(queue.finish(operation: first, current: active) == nil)
    layoutEqual(queue.takeTrigger(operation: second, current: active), "tab down")
    layoutEqual(queue.finish(operation: second, current: active), ["tab up"])
    let secure = queue.begin(target: app, trigger: "held input")
    check(queue.cancel(replay: false, current: active).isEmpty)
    check(queue.finish(operation: secure, current: active) == nil)
    var sent: [String] = []
    var destinations: [Int32] = []
    check(!LayoutEventDelivery.deliver(["first", "enter", "tab"], target: app, current: { active }) { event, pid in
        sent.append(event); destinations.append(pid); active = LayoutEventTarget(pid: 200, generation: 1)
    })
    layoutEqual(sent, ["first"], "focus change during replay drops remaining events")
    layoutEqual(destinations, [100])
    for (down, drag, up) in [(CGEventType.leftMouseDown, CGEventType.leftMouseDragged, CGEventType.leftMouseUp), (.rightMouseDown, .rightMouseDragged, .rightMouseUp), (.otherMouseDown, .otherMouseDragged, .otherMouseUp)] {
        for start in [down, drag] {
            active = app
            let op = queue.begin(target: app, trigger: "space")
            check(queue.append("key up"))
            check(LayoutMouseGesture.types.contains(drag), "drag included in tap mask")
            check(LayoutMouseGesture.cancelsPending(start))
            let released = queue.cancel(replay: true, current: active) + ["gesture start", "drag", "up"]
            sent = []
            LayoutEventDelivery.deliver(released, target: app, current: { active }) { event, _ in sent.append(event) }
            layoutEqual(sent, ["space", "key up", "gesture start", "drag", "up"], "mouse gesture follows released queue")
            check(queue.finish(operation: op, current: active) == nil, "mouse cancels late replacement")
            check(LayoutMouseGesture.types.contains(up))
            for eventType in [down, drag, up] { layoutEqual(LayoutEventRoute.route(eventType, pid: 100), .session, "mouse uses normal hit testing, including click on another app") }
            layoutEqual(LayoutEventRoute.route(.keyDown, pid: 100), .application(100), "held keyboard remains addressed to original app")
        }
    }
    var permission = true
    var enabled = false
    var retired = false
    var port: Int? = 1
    check(!LayoutTapRecovery.recover(permitted: { permission }, enable: {}, enabled: { enabled }, retire: { retired = true; port = nil }))
    check(retired && port == nil, "failed re-enable retires tap for minute recreation")
    if port == nil { port = 2 }
    retired = false
    check(LayoutTapRecovery.recover(permitted: { permission }, enable: { enabled = true }, enabled: { enabled }, retire: { retired = true; port = nil }))
    layoutEqual(port, 2)
    check(!retired)
    check(!LayoutTapRecovery.recover(permitted: { permission }, enable: { permission = false }, enabled: { enabled }, retire: { retired = true; port = nil }))
    check(retired && port == nil, "permission rechecked after enabling")
    var enableCalled = false
    check(!LayoutTapRecovery.recover(permitted: { false }, enable: { enableCalled = true }, enabled: { true }, retire: {}))
    check(!enableCalled, "revoked permission never enables tap")
}
