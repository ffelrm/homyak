import AppKit
import LayoutModule

func layoutScrollChecks(table: LayoutTable) throws {
    func mouse(_ type: CGEventType, typing: LayoutTokenFixture, diagnostics: inout LayoutDiagnostics) {
        if LayoutMouseGesture.preservesTyping(type) { return }
        typing.state.reset(reason: .click)
        diagnostics.reset(.click)
    }
    var diagnostics = LayoutDiagnostics()
    let word = LayoutTokenFixture(table: table, language: .english)
    word.text = "existing: "
    word.known = { text, language in ["так", "ак"].contains(text) && language == .russian }
    try word.type("n")
    mouse(.scrollWheel, typing: word, diagnostics: &diagnostics)
    expectEqual(diagnostics.boundary(word.state.word).reason, .initial)
    try word.type("fr")
    let candidate = LayoutDecision.candidate(word.state.word.strokes, current: .english, table: table)
    check(candidate?.original == "nfr", "scroll must preserve the whole word candidate")
    check(candidate?.alternate == "так")
    try word.type(" ")
    expectEqual(word.text, "existing: так ")

    diagnostics = LayoutDiagnostics()
    let early = LayoutTokenFixture(table: table, language: .english)
    early.text = "existing: "
    early.earlyEnabled = true
    let strokes = try require(table.strokes(for: "ghbdtn", in: .english))
    early.type(strokes[0])
    mouse(.scrollWheel, typing: early, diagnostics: &diagnostics)
    for stroke in strokes.dropFirst() { early.type(stroke) }
    expectEqual(early.earlyLengths, [4])
    expectEqual(early.text, "existing: привет")
    expectEqual(early.state.earlyPrefix, "ghbd")
    expectEqual(diagnostics.boundary(early.state.word).reason, .initial)

    diagnostics = LayoutDiagnostics()
    let clicked = LayoutTokenFixture(table: table, language: .english)
    clicked.known = word.known
    try clicked.type("n")
    mouse(.leftMouseDown, typing: clicked, diagnostics: &diagnostics)
    check(clicked.state.word.strokes.isEmpty)
    expectEqual(diagnostics.boundary(clicked.state.word).reason, .click)
    try clicked.type("fr ")
    expectEqual(clicked.text, "nак ")

    let target = LayoutEventTarget(pid: 100, generation: 1)
    var pending = LayoutEventQueue<CGEventType>()
    let operation = pending.begin(target: target, trigger: .keyDown)
    check(pending.append(.keyUp))
    check(LayoutMouseGesture.cancelsPending(.scrollWheel))
    if LayoutMouseGesture.cancelsPending(.scrollWheel) {
        expectEqual(pending.cancel(replay: true, current: target), [.keyDown, .keyUp])
    }
    check(!pending.isPending)
    check(pending.finish(operation: operation, current: target) == nil)
}
