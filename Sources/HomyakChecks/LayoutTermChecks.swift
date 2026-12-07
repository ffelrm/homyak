import AppKit
import LayoutModule
import HomyakCore

final class LayoutTokenDefaults: UserDefaults {
    private let guardLock = NSLock()
    private var values: [String: Any] = [:]
    override func data(forKey key: String) -> Data? {
        guardLock.lock(); defer { guardLock.unlock() }
        return values[key] as? Data
    }
    override func set(_ value: Any?, forKey key: String) {
        guardLock.lock(); defer { guardLock.unlock() }
        values[key] = value
    }
}

final class LayoutTokenFixture {
    let table: LayoutTable
    var state = LayoutTypingState()
    var language: LayoutLanguage
    var text = ""
    var vocabulary: LayoutVocabulary?
    var learning: LayoutLearning?
    var known: (String, LayoutLanguage) -> Bool = { _, _ in false }
    var systemKnown: ((String, LayoutLanguage) -> Bool)?
    var lexicon = LayoutLexicon(url: nil)
    var reason: LayoutCandidate.ConversionReason?
    var earlyEnabled = false
    var earlyVeto: LayoutEarlySwitch.Veto = .unavailable
    var auto = true
    var excluded = false
    var secure = false
    var earlyLengths: [Int] = []
    init(table: LayoutTable, language: LayoutLanguage) { self.table = table; self.language = language }
    func type(_ text: String) throws {
        for stroke in try require(table.strokes(for: text, in: language)) {
            type(stroke)
        }
    }
    func type(_ stroke: LayoutStroke) {
        let source = language
        let wasEarly = state.earlyPrefix != nil
        learning?.continued(by: stroke, table: table)
        let input = state.learningInput(current: source, table: table)?.ending(with: stroke, language: source, table: table)
        let word = state.keyDown(stroke.code, flags: stroke.flags, table: table, language: source)
        self.text += table.string([stroke], in: source)
        if earlyEnabled, word == nil,
           let candidate = LayoutEarlySwitch.candidate(state.earlyWord, current: source, table: table, vocabulary: vocabulary, auto: auto, excluded: excluded, secure: secure), LayoutEarlySwitch.permits(candidate, veto: earlyVeto) {
            let prefix = state.word.strokes
            self.text.removeLast()
            let plan = LayoutCorrection(word: Array(prefix.dropLast()), boundary: LayoutReplayStroke(stroke), now: 0)
            check(plan.perform(table: table, target: source.other, select: { self.language = source.other; return true }, send: { item in
                if item.stroke.code == 51 { self.text.removeLast() }
                else { self.text += item.text ?? self.table.string([item.stroke], in: self.language) }
                return true
            }))
            self.text += table.string([stroke], in: source.other)
            state.earlyCompleted(candidate.original, from: source, table: table)
            learning?.automatic(word: candidate.original, language: source, separated: false, early: true)
            earlyLengths.append(prefix.count)
        }
        guard let word else { return }
        if earlyEnabled, wasEarly { return }
        let key = table.string(LayoutDecision.wordStrokes(word, table: table), in: source)
        let rule = vocabulary?.action(for: key)
        guard let candidate = LayoutDecision.candidate(word, current: source, table: table, rule: rule) ?? LayoutDecision.punctuatedCandidate(word, current: source, table: table) else { return }
        var plan = state.correction(word: word, boundary: LayoutReplayStroke(stroke, text: table.string([stroke], in: source)), now: 0)
        let decision = LayoutDecision.conversion(word, current: source, table: table, rule: rule, vocabulary: vocabulary, previousContext: state.previousWordContext(before: plan), lexicon: lexicon, systemKnown: systemKnown, known: known)
        reason = decision.reason
        plan.preserveWordSuffix(decision.suffix)
        guard reason != nil else { return }
        check(plan.release(now: 0.04))
        check(plan.perform(table: table, target: source.other, select: { self.language = source.other; return true }, send: { item in
            if item.stroke.code == 51 { self.text.removeLast() }
            else { self.text += item.text ?? self.table.string([item.stroke], in: self.language) }
            return true
        }))
        state.correctionCompleted(plan, from: source, table: table)
        if decision.suffix.isEmpty, let input = input?.matching(candidate) {
            learning?.automatic(word: input.word, language: source, tokenLength: input.tokenLength, separated: input.separated)
        }
    }
    func option() throws {
        let source = language
        let input = state.learningInput(current: source, table: table)
        let replacement = try require(state.manualReplacement(current: source, table: table))
        check(replacement.perform(table: table, select: { self.language = $0; return true }, send: { stroke in
            if stroke.code == 51 { self.text.removeLast() }
            else { self.text += self.table.string([stroke], in: self.language) }
            return true
        }, sendText: { _, text in self.text += text; return true }))
        if let input {
            learning?.manual(word: input.word, source: source, target: replacement.target, closed: input.closed, tokenLength: input.tokenLength, separated: input.separated, known: { [self] word in known(word, source) })
        }
        state.manualCompleted(replacement, table: table)
    }
}

func layoutTermChecks(table: LayoutTable) throws {
    try layoutAbbreviationChecks(table: table)
    for (original, expected) in [("2аф", "2fa"), ("2АФ", "2FA"), ("и2и", "b2b"), ("р264", "h264")] {
        let fixture = LayoutTokenFixture(table: table, language: .russian)
        fixture.known = { _, _ in check(false, "digit terms skip system dictionary"); return true }
        try fixture.type(original + " ")
        expectEqual(fixture.text, expected + " ")
        expectEqual(fixture.language, .english)
        try fixture.option()
        expectEqual(fixture.text, original + " ")
        expectEqual(fixture.language, .russian)
    }
    for term in LayoutTerms.words {
        let fixture = LayoutTokenFixture(table: table, language: .russian)
        let original = table.convert(term, from: .english)
        try fixture.type(original + " ")
        expectEqual(fixture.text, term + " ")
        expectEqual(fixture.language, .english)
    }
    for (word, language): (String, LayoutLanguage) in [("ф12ы", .russian), ("2fa", .english), ("2024", .russian), ("10", .english), ("abc123", .english)] {
        let fixture = LayoutTokenFixture(table: table, language: language)
        fixture.known = { _, _ in check(false, "unknown digit words skip dictionary"); return true }
        try fixture.type(word + " ")
        expectEqual(fixture.text, word + " ")
        expectEqual(fixture.language, language)
    }
    let manual = LayoutTokenFixture(table: table, language: .russian)
    try manual.type("2аф")
    expectEqual(manual.state.learningInput(current: .russian, table: table)?.word, "2аф")
    for expected in ["2fa", "2аф", "2fa"] {
        try manual.option()
        expectEqual(manual.text, expected)
        expectEqual(manual.language, expected == "2fa" ? .english : .russian)
    }
    for digit in "0123456789" {
        let stroke = try require(table.strokes(for: String(digit), in: .russian)?.first)
        check(table.isDigit(stroke))
        check(!table.isLetter(stroke))
        check(!table.isDigit(LayoutStroke(stroke.code, shift: true)))
    }
    var now = Date(timeIntervalSince1970: 1_000_000)
    let vocabulary = LayoutVocabulary(defaults: LayoutTokenDefaults(), now: { now })
    let learning = LayoutLearning(vocabulary: vocabulary, report: { _ in })
    for confirmation in 1...2 {
        let fixture = LayoutTokenFixture(table: table, language: .russian)
        fixture.learning = learning
        try fixture.type("ф12ы")
        try fixture.option()
        expectEqual(fixture.text, "a12s")
        try fixture.type(" ")
        try fixture.type("a")
        if confirmation == 1 {
            expectEqual(vocabulary.candidate(for: "ф12ы", action: .convert)?.confirmations, 1)
            check(vocabulary.action(for: "ф12ы") == nil)
            now.addTimeInterval(601)
        }
    }
    expectEqual(vocabulary.action(for: "ф12ы"), .convert)
    expectEqual(vocabulary.rules.first?.source, .learned)
    expectEqual(vocabulary.rules.first?.confirmations, 2)
    let learned = LayoutTokenFixture(table: table, language: .russian)
    learned.vocabulary = vocabulary
    try learned.type("ф12ы ")
    expectEqual(learned.text, "a12s ")
    vocabulary.add("ZX91", action: .keep)
    for language: LayoutLanguage in [.english, .russian] {
        let fixture = LayoutTokenFixture(table: table, language: language)
        fixture.vocabulary = vocabulary
        let input = language == .english ? "ZX91" : table.convert("ZX91", from: .english)
        try fixture.type(input + " ")
        expectEqual(fixture.text, "ZX91 ")
        expectEqual(fixture.language, .english)
    }
    vocabulary.add("2аф", action: .keep)
    let kept = LayoutTokenFixture(table: table, language: .russian)
    kept.vocabulary = vocabulary
    try kept.type("2аф ")
    expectEqual(kept.text, "2аф ")
    expectEqual(kept.language, .russian)
    let undoBook = LayoutVocabulary(defaults: LayoutTokenDefaults(), now: { now })
    let undoLearning = LayoutLearning(vocabulary: undoBook, report: { _ in })
    for confirmation in 1...2 {
        let fixture = LayoutTokenFixture(table: table, language: .russian)
        fixture.vocabulary = undoBook
        fixture.learning = undoLearning
        try fixture.type("2аф ")
        expectEqual(fixture.text, "2fa ")
        try fixture.option()
        try fixture.type("ф")
        if confirmation == 1 {
            expectEqual(undoBook.candidate(for: "2аф", action: .keep)?.confirmations, 1)
            now.addTimeInterval(601)
        }
    }
    expectEqual(undoBook.action(for: "2аф"), .keep)
    let learnedKeep = LayoutTokenFixture(table: table, language: .russian)
    learnedKeep.vocabulary = undoBook
    try learnedKeep.type("2аф ")
    expectEqual(learnedKeep.text, "2аф ")
    expectEqual(table.convert("2фа", from: .russian), "2af")
    expectEqual(table.convert("2ФФ", from: .russian), "2AA")
}

private func layoutAbbreviationChecks(table: LayoutTable) throws {
    for (original, expected, alternate) in [
        ("мд", "мд", "vl"), ("МД", "МД", "VL"),
        ("ии", "ии", "bb"), ("ИИ", "ИИ", "BB"),
        ("ьв", "md", "md"), ("ЬВ", "MD", "MD"),
        ("фш", "ai", "ai"), ("ФШ", "AI", "AI")
    ] {
        for alternateKnown in [false, true] {
            let fixture = LayoutTokenFixture(table: table, language: .russian)
            fixture.known = { text, language in
                alternateKnown && language == .english && ["vl", "bb"].contains(text)
            }
            try fixture.type(original)
            check(fixture.text == original && fixture.language == .russian, "\(original): wait for boundary")
            try fixture.type(" ")
            check(fixture.text == expected + " ", "\(original) -> \(fixture.text), expected \(expected); alternate known: \(alternateKnown); reason: \(String(describing: fixture.reason))")
            expectEqual(fixture.language, expected == original ? .russian : .english)
            check(fixture.reason == (expected == original ? nil : .knownWord))
            try fixture.option()
            expectEqual(fixture.text, (expected == original ? alternate : original) + " ")
            expectEqual(fixture.language, expected == original ? .english : .russian)
            try fixture.option()
            expectEqual(fixture.text, expected + " ")
            expectEqual(fixture.language, expected == original ? .russian : .english)
        }
        let manual = LayoutTokenFixture(table: table, language: .russian)
        try manual.type(original)
        try manual.option()
        expectEqual(manual.text, alternate)
        expectEqual(manual.language, .english)
        try manual.option()
        expectEqual(manual.text, original)
        expectEqual(manual.language, .russian)
    }
}
