import AppKit
import Foundation
import CryptoKit
import LayoutModule
import HomyakCore

private final class LearningDefaults: UserDefaults {
    private let guardLock = NSRecursiveLock()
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

private final class LearningClock {
    var date = Date(timeIntervalSince1970: 1_000_000)
    func advance(_ seconds: TimeInterval) { date.addTimeInterval(seconds) }
}

func layoutLearningChecks() throws {
    try layoutVocabularyRecognitionChecks()
    try layoutLearningFourthReviewChecks()
    try layoutLearningThirdReviewChecks()
    try layoutLearningReviewChecks()
    let table = try LayoutTable()
    let clock = LearningClock()
    let defaults = LearningDefaults()
    let book = LayoutVocabulary(defaults: defaults, now: { clock.date })
    var events: [LayoutLearningEvent] = []
    let learning = LayoutLearning(vocabulary: book, report: { events.append($0) })
    func automaticUndo() {
        learning.automatic(word: "ОЛ", language: .russian)
        learning.manual(word: "JK", source: .english, target: .russian, known: { _ in false })
        learning.continued(by: LayoutStroke(49), table: table)
        learning.continued(by: LayoutStroke(0), table: table)
    }
    automaticUndo()
    expectEqual(book.candidates.first?.confirmations, 1)
    check(book.candidate(for: "ОЛ", action: .keep) != nil)
    check(book.action(for: "ол") == nil)
    clock.advance(300)
    automaticUndo()
    check(book.action(for: "ОЛ") == nil, "five minutes is insufficient")
    expectEqual(book.candidates.count, 1)
    clock.advance(301)
    automaticUndo()
    expectEqual(book.action(for: "ол"), .keep)
    expectEqual(book.rules.first?.confirmations, 2)
    expectEqual(book.rules.first?.source, .learned)
    let strokes = try require(table.strokes(for: "ОЛ", in: .russian))
    let candidate = try require(LayoutDecision.candidate(strokes, current: .russian, table: table))
    check(!candidate.shouldConvert(rule: book.action(for: "ОЛ"), known: { _, _ in check(false, "keep rule skips dictionary"); return true }))
    var typing = LayoutTypingState()
    for stroke in strokes { typing.keyDown(stroke.code, flags: stroke.flags, table: table, language: .russian) }
    let manual = try require(typing.manualReplacement(current: .russian, table: table))
    var output = ""
    check(manual.perform(table: table, select: { _ in true }, send: { _ in true }, sendText: { _, text in output += text; return true }))
    expectEqual(output, "JK")
    book.remove("ол")
    check(book.action(for: "ОЛ") == nil)
    automaticUndo()
    expectEqual(book.candidates.first?.confirmations, 1)
    check(book.rules.isEmpty, "deleting learned rule requires two new confirmations")
    learning.automatic(word: "ОЛ", language: .russian)
    learning.continued(by: LayoutStroke(49), table: table)
    learning.continued(by: LayoutStroke(0), table: table)
    check(book.candidates.isEmpty, "accepted auto correction resets keep candidate")
    automaticUndo()
    learning.automatic(word: "ОЛ", language: .russian)
    learning.continued(by: LayoutStroke(18), table: table)
    check(book.candidates.count == 1, "digit tail does not settle automatic correction")
    learning.automatic(word: "ОЛ", language: .russian)
    learning.continued(by: LayoutStroke(0), table: table)
    check(book.candidates.isEmpty, "first letter of next word settles automatic correction")
    learning.continued(by: LayoutStroke(49), table: table)
    check(book.candidates.isEmpty, "later boundary does not recreate a completed outcome")
    learning.manual(word: "нюзфа", source: .russian, target: .english, known: { _ in false })
    learning.continued(by: LayoutStroke(8, flags: .maskCommand), table: table, flags: .maskCommand)
    check(book.candidates.isEmpty, "command letter cancels pending learning")
    learning.automatic(word: "рюфа", language: .russian)
    for index in 0..<4 {
        learning.manual(word: index % 2 == 0 ? "h.af" : "рюфа", source: index % 2 == 0 ? .english : .russian, target: index % 2 == 0 ? .russian : .english, known: { _ in false })
    }
    learning.continued(by: LayoutStroke(49), table: table)
    learning.continued(by: LayoutStroke(0), table: table)
    check(book.candidates.isEmpty, "four toggles after auto correction create no signal")
    for index in 0..<4 {
        learning.manual(word: index % 2 == 0 ? "соь" : "cjm", source: index % 2 == 0 ? .russian : .english, target: index % 2 == 0 ? .english : .russian, known: { _ in false })
    }
    learning.continued(by: LayoutStroke(49), table: table)
    learning.continued(by: LayoutStroke(0), table: table)
    check(book.candidates.isEmpty, "four toggles returning to original teach nothing")
    for index in 0..<9 {
        learning.manual(word: index % 2 == 0 ? "соь" : "cjm", source: index % 2 == 0 ? .russian : .english, target: index % 2 == 0 ? .english : .russian, known: { _ in false })
    }
    check(book.candidates.isEmpty, "no signal before continued typing")
    learning.continued(by: LayoutStroke(49), table: table)
    learning.continued(by: LayoutStroke(0), table: table)
    expectEqual(book.candidates.count, 1)
    check(book.candidate(for: "соь", action: .convert) != nil)
    clock.advance(601)
    learning.typed("соь", language: .russian)
    learning.manual(word: "соь", source: .russian, target: .english, known: { _ in false })
    learning.continued(by: LayoutStroke(49), table: table)
    learning.continued(by: LayoutStroke(0), table: table)
    expectEqual(book.action(for: "СОЬ"), .convert)
    let forced = try require(LayoutDecision.candidate(try require(table.strokes(for: "соь", in: .russian)), current: .russian, table: table))
    check(!forced.shouldConvert(known: { _, _ in false }))
    check(forced.shouldConvert(rule: book.action(for: "соь"), known: { _, _ in check(false, "convert rule skips dictionary"); return false }))
    let mixed = try require(table.strokes(for: "сОь", in: .russian))
    let mixedCandidate = LayoutDecision.candidate(mixed, current: .russian, table: table, rule: book.action(for: "сОь"))
    check(mixedCandidate != nil, "explicit rule applies regardless of case")
    let punctuation = try require(table.strokes(for: "рюфа", in: .russian))
    check(LayoutDecision.candidate(punctuation, current: .russian, table: table) == nil)
    let punctuationCandidate = try require(LayoutDecision.candidate(punctuation, current: .russian, table: table, rule: .convert))
    expectEqual(punctuationCandidate.alternate, "h.af")
    check(punctuationCandidate.shouldConvert(rule: .convert, known: { _, _ in false }), "convert rule accepts punctuation in the result")
    learning.manual(word: "фи", source: .russian, target: .english, known: { _ in true })
    learning.continued(by: LayoutStroke(49), table: table)
    learning.continued(by: LayoutStroke(0), table: table)
    check(book.candidates.isEmpty, "own-language word never teaches convert")
    for word in [String(repeating: "ж", count: 31), ".", "/", ""] {
        learning.manual(word: word, source: .russian, target: .english, known: { _ in false })
        learning.continued(by: LayoutStroke(49), table: table)
        learning.continued(by: LayoutStroke(0), table: table)
    }
    check(book.candidates.isEmpty, "long words and standalone signs never teach")
    learning.manual(word: "нюзфа", source: .russian, target: .english, known: { _ in false })
    learning.cancel()
    learning.continued(by: LayoutStroke(49), table: table)
    learning.continued(by: LayoutStroke(0), table: table)
    check(book.candidates.isEmpty, "cancelled, secure, busy and failed operations discard pending learning")
    learning.manual(word: "нюзфа", source: .russian, target: .english, known: { _ in false })
    learning.continued(by: LayoutStroke(49), table: table)
    learning.continued(by: LayoutStroke(0), table: table)
    learning.typed("нюзфа", language: .russian)
    check(!book.candidates.isEmpty, "a trailing boundary still allows manual conversion")
    learning.continued(by: LayoutStroke(49), table: table)
    learning.continued(by: LayoutStroke(0), table: table)
    check(book.candidates.isEmpty, "leaving typed word resets convert candidate")
    learning.manual(word: "нюзфа", source: .russian, target: .english, known: { _ in false })
    learning.continued(by: LayoutStroke(49), table: table)
    learning.continued(by: LayoutStroke(0), table: table)
    clock.advance(30 * 86400 + 1)
    check(book.candidates.isEmpty, "candidate expires after thirty days")
    learning.manual(word: "нюзфа", source: .russian, target: .english, known: { _ in false })
    learning.continued(by: LayoutStroke(49), table: table)
    learning.continued(by: LayoutStroke(0), table: table)
    expectEqual(book.candidates.first?.confirmations, 1)
    check(book.action(for: "нюзфа") == nil)
    check(events.contains(.candidate) && events.contains(.rule) && events.contains(.reset))
    let log = events.map(\.rawValue).joined(separator: "\n")
    for word in ["ОЛ", "ол", "соь", "cjm", "нюзфа", "JK"] { check(!log.contains(word), "learning log has no typed text") }
    book.flush()
    let restored = LayoutVocabulary(defaults: defaults, now: { clock.date })
    expectEqual(restored.rules, book.rules)
    expectEqual(restored.candidates, book.candidates)
    try layoutSeedChecks(clock: clock)
    layoutLearningLimitChecks(clock: clock)
}

private func layoutVocabularyRecognitionChecks() throws {
    let table = try LayoutTable()
    let seed = FileManager.default.temporaryDirectory.appendingPathComponent("homyak-known-seed-" + UUID().uuidString + ".txt")
    try "ОЛ\nAPI\n".write(to: seed, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: seed) }
    func rendered(_ text: String, language: LayoutLanguage, vocabulary: LayoutVocabulary, known: (String, LayoutLanguage) -> Bool = { _, _ in false }) throws -> String {
        var state = LayoutTypingState()
        for stroke in try require(table.strokes(for: text, in: language)) {
            check(state.keyDown(stroke.code, flags: stroke.flags, table: table, language: language) == nil)
        }
        let word = try require(state.keyDown(49, flags: [], table: table, language: language))
        let rule = LayoutDecision.rule(for: table.string(LayoutDecision.wordStrokes(word, table: table), in: language), command: false, vocabulary: vocabulary)
        guard let candidate = LayoutDecision.candidate(word, current: language, table: table, rule: rule),
              candidate.shouldConvert(rule: rule, vocabulary: vocabulary, known: known) else { return text + " " }
        var output = text
        let correction = LayoutCorrection(word: word, boundary: LayoutReplayStroke(LayoutStroke(49), text: " "), now: 0)
        check(correction.perform(table: table, target: language.other, select: { true }, send: { item in
            if item.stroke.code == 51 { output.removeLast() }
            else { output += item.text ?? table.string([item.stroke], in: language.other) }
            return true
        }))
        return output + " "
    }
    for source: LayoutRuleSource in [.dictionary, .manual, .learned] {
        let defaults = LearningDefaults()
        let clock = LearningClock()
        let vocabulary = LayoutVocabulary(defaults: defaults, now: { clock.date })
        for text in ["ОЛ", "API"] {
            if source == .manual { vocabulary.add(text, action: .keep) }
            else if source == .learned {
                expectEqual(vocabulary.signal(text, action: .keep), .candidate)
                let mistyped = text == "ОЛ" ? "JK" : "ФЗШ"
                let language: LayoutLanguage = text == "ОЛ" ? .english : .russian
                expectEqual(try rendered(mistyped, language: language, vocabulary: vocabulary), mistyped + " ")
                clock.advance(601)
                expectEqual(vocabulary.signal(text, action: .keep), .rule)
            }
        }
        if source == .dictionary { vocabulary.importSeed(url: seed) }
        check(vocabulary.rules.allSatisfy { $0.source == source })
        for (text, language, expected) in [
            ("JK", LayoutLanguage.english, "ОЛ "), ("jk", .english, "ол "), ("Jk", .english, "Ол "),
            ("ФЗШ", .russian, "API "), ("фзш", .russian, "api "), ("Фзш", .russian, "Api ")
        ] {
            expectEqual(try rendered(text, language: language, vocabulary: vocabulary), expected)
        }
        expectEqual(try rendered("jK", language: .english, vocabulary: vocabulary), "jK ")
        expectEqual(try rendered("ОЛ", language: .russian, vocabulary: vocabulary, known: { _, _ in true }), "ОЛ ")
        expectEqual(try rendered("API", language: .english, vocabulary: vocabulary, known: { _, _ in true }), "API ")
        expectEqual(try rendered("JK", language: .english, vocabulary: vocabulary, known: { _, language in language == .english }), "JK ")
        vocabulary.add("JK", action: .keep)
        expectEqual(try rendered("JK", language: .english, vocabulary: vocabulary), "JK ")
        vocabulary.add("JK", action: .convert)
        expectEqual(try rendered("JK", language: .english, vocabulary: vocabulary, known: { _, _ in
            check(false, "convert rule takes priority over word recognition")
            return true
        }), "ОЛ ")
        vocabulary.remove("JK")
        vocabulary.remove("ол")
        vocabulary.remove("api")
        expectEqual(try rendered("JK", language: .english, vocabulary: vocabulary), "JK ")
        expectEqual(try rendered("ФЗШ", language: .russian, vocabulary: vocabulary), "ФЗШ ")
        vocabulary.flush()
        let reloaded = LayoutVocabulary(defaults: defaults, now: { clock.date })
        if source == .dictionary { reloaded.importSeed(url: seed) }
        check(reloaded.action(for: "ОЛ") == nil)
        check(reloaded.action(for: "API") == nil)
        expectEqual(try rendered("JK", language: .english, vocabulary: reloaded), "JK ")
        expectEqual(try rendered("ФЗШ", language: .russian, vocabulary: reloaded), "ФЗШ ")
    }
    let vocabulary = LayoutVocabulary(defaults: LearningDefaults())
    vocabulary.add("ОЛ", action: .convert)
    expectEqual(try rendered("JK", language: .english, vocabulary: vocabulary), "JK ")
    vocabulary.add("я", action: .keep)
    expectEqual(try rendered("z", language: .english, vocabulary: vocabulary), "я ")
    vocabulary.add("ч", action: .keep)
    expectEqual(try rendered("x", language: .english, vocabulary: vocabulary), "ч ")
    expectEqual(try rendered("a", language: .english, vocabulary: vocabulary), "a ")
}

private func layoutLearningFourthReviewChecks() throws {
    let table = try LayoutTable()
    let boundary = try require(table.strokes(for: ".", in: .russian)?.first)
    for suffix in ["de", String(repeating: "d", count: 30)] {
        let book = LayoutVocabulary(defaults: LearningDefaults())
        let learning = LayoutLearning(vocabulary: book, report: { _ in })
        learning.manual(word: "abc", source: .english, target: .russian, known: { _ in false })
        learning.continued(by: boundary, table: table)
        for stroke in try require(table.strokes(for: suffix, in: .english)) {
            learning.continued(by: stroke, table: table)
        }
        check(book.candidates.isEmpty, "round 4: a suffix after punctuation must not settle a token prefix")
        learning.continued(by: LayoutStroke(49), table: table)
        learning.continued(by: LayoutStroke(0), table: table)
        check(book.candidates.isEmpty, "round 4: learning is cancelled for a token continued after punctuation")
    }
    for separator in [LayoutStroke(49), LayoutStroke(36), LayoutStroke(48)] {
        let book = LayoutVocabulary(defaults: LearningDefaults())
        let learning = LayoutLearning(vocabulary: book, report: { _ in })
        var state = LayoutTypingState()
        for stroke in try require(table.strokes(for: "ол", in: .russian)) {
            state.keyDown(stroke.code, flags: stroke.flags, table: table, language: .russian)
        }
        let input = try require(state.learningInput(current: .russian, table: table)?.ending(with: boundary, language: .russian, table: table))
        check(input.closed && !input.separated, "round 4: a printable sign is not a whitespace boundary")
        learning.automatic(word: input.word, language: .russian, tokenLength: input.tokenLength, separated: input.separated)
        learning.manual(word: "jk", source: .english, target: .russian, known: { _ in false })
        learning.continued(by: LayoutStroke(0), table: table)
        learning.continued(by: separator, table: table)
        learning.continued(by: LayoutStroke(0), table: table)
        check(book.candidates.isEmpty, "round 4: an automatic outcome created at punctuation cannot teach a prefix")
        learning.automatic(word: input.word, language: .russian, tokenLength: input.tokenLength, separated: input.separated)
        learning.manual(word: "jk", source: .english, target: .russian, known: { _ in false })
        learning.continued(by: separator, table: table)
        check(book.candidates.isEmpty, "round 4: whitespace alone leaves the outcome open")
        learning.continued(by: LayoutStroke(0), table: table)
        check(book.candidate(for: "ол", action: .keep) != nil, "round 4: punctuation followed by whitespace and the next letter settles normally")
        book.remove("ол")
        _ = book.signal("соь", action: .convert)
        learning.typed("соь", language: .russian, tokenLength: 4, separated: false)
        learning.continued(by: LayoutStroke(0), table: table)
        learning.continued(by: separator, table: table)
        learning.continued(by: LayoutStroke(0), table: table)
        check(book.candidate(for: "соь", action: .convert) != nil, "round 4: an unchanged compound token cannot reset its prefix candidate")
    }
    for token in ["abc.de", "abc." + String(repeating: "d", count: 30)] {
        let book = LayoutVocabulary(defaults: LearningDefaults())
        let learning = LayoutLearning(vocabulary: book, report: { _ in })
        var state = LayoutTypingState()
        for stroke in try require(table.strokes(for: token, in: .english)) {
            state.keyDown(stroke.code, flags: stroke.flags, table: table, language: .english)
        }
        if let input = state.learningInput(current: .english, table: table) {
            learning.manual(word: input.word, source: .english, target: .russian, closed: input.closed, tokenLength: input.tokenLength, separated: input.separated, known: { _ in false })
        }
        learning.continued(by: LayoutStroke(49), table: table)
        learning.continued(by: LayoutStroke(0), table: table)
        check(book.candidates.isEmpty, "round 4: a real ABC compound token cannot be learned after Option")
        learning.manual(word: "фис", source: .russian, target: .english, known: { _ in false })
        for stroke in try require(table.strokes(for: String(token.dropFirst(3)), in: .english)) {
            learning.continued(by: stroke, table: table)
        }
        learning.continued(by: LayoutStroke(49), table: table)
        learning.continued(by: LayoutStroke(0), table: table)
        check(book.candidates.isEmpty, "round 4: ABC punctuation after Option cancels learning when the same token continues")
    }
    let book = LayoutVocabulary(defaults: LearningDefaults())
    let learning = LayoutLearning(vocabulary: book, report: { _ in })
    learning.manual(word: String(repeating: "a", count: 29), source: .english, target: .russian, known: { _ in false })
    learning.continued(by: boundary, table: table)
    learning.continued(by: LayoutStroke(0), table: table)
    learning.continued(by: LayoutStroke(49), table: table)
    learning.continued(by: LayoutStroke(0), table: table)
    check(book.candidates.isEmpty, "round 4: twenty-nine letters plus punctuation plus a letter cannot teach a prefix")
}

private func layoutLearningThirdReviewChecks() throws {
    let table = try LayoutTable()
    let clock = LearningClock()
    let defaults = LearningDefaults()
    let book = LayoutVocabulary(defaults: defaults, now: { clock.date })
    let learning = LayoutLearning(vocabulary: book, report: { _ in })
    learning.automatic(word: "ол", language: .russian)
    learning.manual(word: "jk", source: .english, target: .russian, known: { _ in false })
    learning.continued(by: LayoutStroke(49), table: table)
    check(book.candidates.isEmpty, "round 3: a boundary leaves the last word open for another Option")
    learning.manual(word: "ол", source: .russian, target: .english, closed: true, known: { _ in false })
    learning.continued(by: LayoutStroke(0), table: table)
    check(book.candidates.isEmpty, "round 3: undo then space then Option back teaches no keep rule")
    book.remove("ол")
    learning.automatic(word: "ол", language: .russian)
    learning.manual(word: "jk", source: .english, target: .russian, known: { _ in false })
    learning.continued(by: LayoutStroke(49), table: table)
    learning.continued(by: LayoutStroke(0), table: table)
    expectEqual(book.candidates.count, 1)
    book.remove("ол")
    let punctuation = try require(table.strokes(for: ".", in: .russian)?.first)
    learning.manual(word: String(repeating: "ф", count: 30), source: .russian, target: .english, known: { _ in false })
    learning.continued(by: punctuation, table: table)
    learning.continued(by: LayoutStroke(0), table: table)
    check(book.candidates.isEmpty, "round 3: printable trailing punctuation counts towards the thirty-character limit")
    learning.manual(word: "zyqoravex", source: .english, target: .russian, known: { _ in false })
    learning.continued(by: LayoutStroke(49), table: table)
    learning.continued(by: LayoutStroke(0), table: table)
    book.flush()
    let data = try require(defaults.data(forKey: "layoutVocabulary"))
    check(!String(decoding: data, as: UTF8.self).contains("zyqoravex"), "round 3: a single confirmation persists no plaintext candidate")
    check(book.rules.isEmpty, "round 3: candidates are absent from the settings rules table")
    let json = try require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let hashes = try require(json["candidateFingerprints"] as? [String: Any])
    let expected = SHA256.hash(data: Data("zyqoravex\u{0}convert".utf8)).map { String(format: "%02x", $0) }.joined()
    expectEqual(Array(hashes.keys), [expected])
    check(json["candidates"] == nil)
    let restored = LayoutVocabulary(defaults: defaults, now: { clock.date })
    check(restored.candidate(for: "ZYQORAVEX", action: .convert) != nil)
    check(restored.candidate(for: "zyqoravex", action: .keep) == nil)
    clock.advance(601)
    expectEqual(restored.signal("Zyqoravex", action: .convert), .rule)
    expectEqual(restored.rules.first?.word, "Zyqoravex")
    check(restored.candidates.isEmpty)
    restored.remove("zyqoravex")
    restored.flush()
    check(!String(decoding: try require(defaults.data(forKey: "layoutVocabulary")), as: UTF8.self).lowercased().contains("zyqoravex"))
    _ = book.signal("соь", action: .convert)
    clock.advance(601)
    learning.manual(word: "соь", source: .russian, target: .english, known: { _ in false })
    learning.continued(by: LayoutStroke(49), table: table)
    check(book.action(for: "соь") == nil, "round 3: crossing a boundary cannot promote an existing candidate")
    learning.manual(word: "cjm", source: .english, target: .russian, closed: true, known: { _ in false })
    learning.continued(by: LayoutStroke(0), table: table)
    check(book.candidate(for: "соь", action: .convert) == nil, "round 3: Option after space resets the original convert candidate")
    check(book.action(for: "соь") == nil)
    check(book.candidate(for: "cjm", action: .convert) == nil)
    for boundary in [LayoutStroke(49), punctuation] {
        _ = book.signal("соь", action: .convert)
        clock.advance(601)
        var state = LayoutTypingState()
        for stroke in try require(table.strokes(for: "соь", in: .russian)) {
            state.keyDown(stroke.code, flags: stroke.flags, table: table, language: .russian)
        }
        let input = try require(state.learningInput(current: .russian, table: table))
        let replacement = try require(state.manualReplacement(current: .russian, table: table))
        learning.manual(word: input.word, source: .russian, target: replacement.target, closed: input.closed, tokenLength: input.tokenLength, separated: input.separated, known: { _ in false })
        state.manualCompleted(replacement, table: table)
        learning.continued(by: boundary, table: table)
        state.keyDown(boundary.code, flags: boundary.flags, table: table, language: .english)
        check(book.action(for: "соь") == nil)
        let undoInput = try require(state.learningInput(current: .english, table: table))
        let undo = try require(state.manualReplacement(current: .english, table: table))
        expectEqual(undoInput.word, "cjm")
        check(undoInput.closed)
        learning.manual(word: undoInput.word, source: .english, target: undo.target, closed: undoInput.closed, tokenLength: undoInput.tokenLength, separated: undoInput.separated, known: { _ in false })
        state.manualCompleted(undo, table: table)
        if boundary == punctuation {
            learning.continued(by: LayoutStroke(49), table: table)
            state.keyDown(49, flags: [], table: table, language: .russian)
        }
        learning.continued(by: LayoutStroke(0), table: table)
        state.keyDown(0, flags: [], table: table, language: .russian)
        check(book.candidate(for: "соь", action: .convert) == nil, "round 3: real typing state preserves the original outcome across space or punctuation and Option")
        check(book.action(for: "соь") == nil)
        check(book.candidate(for: "cjm", action: .convert) == nil)
    }
    for boundary in [LayoutStroke(49), LayoutStroke(36), LayoutStroke(48), punctuation] {
        learning.automatic(word: "ол", language: .russian)
        learning.manual(word: "jk", source: .english, target: .russian, known: { _ in false })
        learning.continued(by: boundary, table: table)
        check(book.candidate(for: "ол", action: .keep) == nil)
        if boundary == punctuation { learning.continued(by: LayoutStroke(49), table: table) }
        learning.continued(by: LayoutStroke(0), table: table)
        check(book.candidate(for: "ол", action: .keep) != nil)
        book.remove("ол")
    }
    for _ in 0..<3 {
        learning.automatic(word: "ол", language: .russian)
        learning.manual(word: "jk", source: .english, target: .russian, known: { _ in false })
        learning.continued(by: LayoutStroke(49), table: table)
        learning.cancel()
        learning.continued(by: LayoutStroke(0), table: table)
        check(book.candidate(for: "ол", action: .keep) == nil, "round 3: a context reset after the boundary discards learning")
    }
    var state = LayoutTypingState()
    for stroke in try require(table.strokes(for: String(repeating: "ф", count: 30), in: .russian)) {
        state.keyDown(stroke.code, flags: stroke.flags, table: table, language: .russian)
    }
    let input = try require(state.learningInput(current: .russian, table: table))
    check(input.ending(with: punctuation, language: .russian, table: table) == nil, "round 3: an initial automatic or unchanged outcome includes its triggering sign")
    for boundary in [LayoutStroke(49), LayoutStroke(36), LayoutStroke(48)] {
        expectEqual(input.ending(with: boundary, language: .russian, table: table)?.tokenLength, 30)
    }
    learning.manual(word: String(repeating: "ф", count: 29), source: .russian, target: .english, known: { _ in false })
    learning.continued(by: punctuation, table: table)
    learning.continued(by: LayoutStroke(49), table: table)
    learning.continued(by: LayoutStroke(0), table: table)
    check(book.candidate(for: String(repeating: "ф", count: 29), action: .convert) != nil, "round 3: thirty characters including punctuation remain eligible")
    let legacyDefaults = LearningDefaults()
    let legacyRule = LayoutRuleFixture(word: "vyqorazen", date: clock.date)
    let legacy = try JSONSerialization.jsonObject(with: JSONEncoder().encode(legacyRule))
    legacyDefaults.set(try JSONSerialization.data(withJSONObject: ["rules": [:], "candidates": ["vyqorazen": legacy]]), forKey: "layoutVocabulary")
    let migrated = LayoutVocabulary(defaults: legacyDefaults, now: { clock.date })
    migrated.flush()
    check(!String(decoding: try require(legacyDefaults.data(forKey: "layoutVocabulary")), as: UTF8.self).contains("vyqorazen"), "round 3: loading an older plaintext candidate immediately rewrites it as a fingerprint")
    check(migrated.candidate(for: "VYQORAZEN", action: .convert) != nil)
    clock.advance(601)
    expectEqual(migrated.signal("Vyqorazen", action: .convert), .rule)
    expectEqual(migrated.rules.first?.word, "Vyqorazen")
}

private struct LayoutRuleFixture: Encodable {
    let word: String
    let date: Date
    let action = LayoutRuleAction.convert
    let source = LayoutRuleSource.learned
    let confirmations = 1
}

private func layoutLearningReviewChecks() throws {
    let table = try LayoutTable()
    let defaults = LearningDefaults()
    let book = LayoutVocabulary(defaults: defaults)
    let learning = LayoutLearning(vocabulary: book, report: { _ in })
    learning.manual(word: "соь", source: .russian, target: .english, known: { _ in false })
    learning.continued(by: LayoutStroke(0), table: table)
    check(book.candidates.isEmpty, "review 1: a letter inside a word must not persist its prefix")
    learning.manual(word: "cjma", source: .english, target: .russian, known: { _ in false })
    learning.continued(by: LayoutStroke(49), table: table)
    check(book.candidates.isEmpty, "review 1: toggling an extended word back teaches nothing")
    learning.cancel()
    let punctuationBoundary = try require(table.strokes(for: ".", in: .russian)?.first)
    check(table.isBoundary(punctuationBoundary))
    for boundary in [LayoutStroke(49), LayoutStroke(36), LayoutStroke(48), punctuationBoundary] {
        learning.manual(word: "соь", source: .russian, target: .english, known: { _ in false })
        learning.continued(by: LayoutStroke(0), table: table)
        check(book.candidates.isEmpty, "review 1: a letter inside the word only extends the outcome")
        learning.continued(by: boundary, table: table)
        check(book.candidates.isEmpty, "round 3: each boundary keeps the outcome pending")
        if boundary == punctuationBoundary { learning.continued(by: LayoutStroke(49), table: table) }
        learning.continued(by: LayoutStroke(0), table: table)
        check(book.candidate(for: "соьф", action: .convert) != nil)
        book.remove("соьф")
    }
    for _ in 0..<3 {
        learning.manual(word: "соь", source: .russian, target: .english, known: { _ in false })
        learning.continued(by: LayoutStroke(0), table: table)
        learning.cancel()
        learning.continued(by: LayoutStroke(49), table: table)
        check(book.candidates.isEmpty, "review 1: context reset discards the whole unfinished outcome")
    }
    learning.manual(word: "соь", source: .russian, target: .english, known: { $0 == "соьф" })
    learning.continued(by: LayoutStroke(0), table: table)
    learning.continued(by: LayoutStroke(49), table: table)
    learning.continued(by: LayoutStroke(0), table: table)
    check(book.candidates.isEmpty, "review 1: dictionary eligibility is rechecked for the completed word")
    learning.cancel()
    book.remove("соь")
    learning.manual(word: String(repeating: "ф", count: 30), source: .russian, target: .english, known: { _ in false })
    learning.continued(by: LayoutStroke(0), table: table)
    learning.continued(by: LayoutStroke(49), table: table)
    check(book.candidates.isEmpty, "review 1: an overlong completed token must not retain its prefix")
    learning.cancel()
    for word in ["ОЛ", "соь", "соьф", "qzx", "нюзфа"] { book.remove(word) }
    _ = book.signal("соь", action: .convert)
    learning.manual(word: "соь", source: .russian, target: .english, known: { _ in false })
    learning.manual(word: "cjm", source: .english, target: .russian, known: { _ in false })
    learning.continued(by: LayoutStroke(49), table: table)
    learning.continued(by: LayoutStroke(0), table: table)
    check(book.candidates.isEmpty, "review 2: final return to original resets an existing convert candidate")
    _ = book.signal("ОЛ", action: .keep)
    learning.automatic(word: "ОЛ", language: .russian)
    learning.continued(by: LayoutStroke(0), table: table)
    learning.manual(word: "qzx", source: .english, target: .russian, known: { _ in false })
    check(book.candidate(for: "ОЛ", action: .keep) == nil, "round 3: first letter of next word settles the previous accepted outcome")
    learning.continued(by: LayoutStroke(49), table: table)
    check(!(book.candidate(for: "ОЛ", action: .keep) != nil), "review 1: manually converting the next word must not lose the previous accepted outcome")
    book.remove("qzx")
    book.remove("ОЛ")
    _ = book.signal("соь", action: .convert)
    learning.typed("соь", language: .russian)
    learning.continued(by: LayoutStroke(0), table: table)
    learning.manual(word: "нюзфа", source: .russian, target: .english, known: { _ in false })
    learning.continued(by: LayoutStroke(49), table: table)
    check(!(book.candidate(for: "соь", action: .convert) != nil), "review 2: converting the next token still resets the previous unchanged token")
    book.remove("соь")
    book.remove("нюзфа")
    _ = book.signal("ОЛ", action: .keep)
    learning.automatic(word: "ОЛ", language: .russian)
    learning.continued(by: LayoutStroke(49), table: table)
    learning.manual(word: "JK", source: .english, target: .russian, closed: true, known: { _ in false })
    learning.cancel()
    learning.continued(by: LayoutStroke(49), table: table)
    check(book.candidate(for: "ОЛ", action: .keep) != nil)
    expectEqual(book.candidates.count, 1)
    book.remove("ОЛ")
    book.add("ф", action: .keep)
    var command = LayoutTypingState()
    let dot = try require(table.strokes(for: ".", in: .russian)?.first)
    command.keyDown(dot.code, flags: dot.flags, table: table, language: .russian, literal: ".")
    let a = try require(table.strokes(for: "ф", in: .russian)?.first)
    check(command.commandPrefix(a.code, flags: a.flags, table: table, language: .russian, auto: true, excluded: false, secure: false) != nil)
    check(LayoutDecision.rule(for: "ф", command: true, vocabulary: book) == nil, "review 3: a command prefix ignores single-letter rules")
    expectEqual(LayoutDecision.rule(for: "ф", command: false, vocabulary: book), .keep)
    let commandRule = LayoutDecision.rule(for: "ф", command: true, vocabulary: book)
    check(commandRule != .keep)
    expectEqual(table.string([dot], in: .english) + table.string([a], in: .english), "/a")
    for token in ["7qzx_vark9", "7qzx-vark", "qzx/vark9", String(repeating: "a", count: 31) + "7zq", String(repeating: ".", count: 31) + "zq"] {
        var state = LayoutTypingState()
        for stroke in try require(table.strokes(for: token, in: .english)) {
            state.keyDown(stroke.code, flags: stroke.flags, table: table, language: .english)
        }
        check(state.manualReplacement(current: .english, table: table) != nil)
        let full = state.learningToken(current: .english, table: table)
        expectEqual(full, token)
        check(full == nil || !LayoutVocabulary.learnable(full!), "review 4: full token rejects a password fragment or overlong token")
        check(state.learningInput(current: .english, table: table) == nil, "review 4: rejected full tokens cannot supply a learning input")
    }
    for word in ["ОЛ", "соь", "соьф", "qzx", "нюзфа"] { book.remove(word) }
    learning.manual(word: "нюзфа", source: .russian, target: .english, excluded: true, known: { _ in false })
    learning.continued(by: LayoutStroke(49), table: table)
    check(book.candidates.isEmpty, "review 4: excluded applications never teach")
    book.add("zyqavo", action: .keep)
    book.remove("zyqavo")
    _ = book.signal("vyqaro", action: .keep)
    book.remove("vyqaro")
    let clock = LearningClock()
    let learnedDefaults = LearningDefaults()
    let learned = LayoutVocabulary(defaults: learnedDefaults, now: { clock.date })
    _ = learned.signal("zyqavo", action: .keep)
    clock.advance(601)
    _ = learned.signal("zyqavo", action: .keep)
    expectEqual(learned.rules.first?.source, .learned)
    learned.remove("zyqavo")
    learned.flush()
    let removedLearned = try require(learnedDefaults.data(forKey: "layoutVocabulary"))
    check(!(String(data: removedLearned, encoding: .utf8) ?? "").contains("zyqavo"), "review 5: deleting learned rules erases their text")
    let learnedJSON = try require(JSONSerialization.jsonObject(with: removedLearned) as? [String: Any])
    check((learnedJSON["removedDictionaryHashes"] as? [String])?.isEmpty == true, "review 5: learned deletions do not create dictionary tombstones")
    book.flush()
    let json = String(data: try require(defaults.data(forKey: "layoutVocabulary")), encoding: .utf8) ?? ""
    check(!json.contains("zyqavo") && !json.contains("vyqaro"), "review 5: removal erases manual and candidate text from persisted collections")
    let removedJSON = try require(JSONSerialization.jsonObject(with: try require(defaults.data(forKey: "layoutVocabulary"))) as? [String: Any])
    check((removedJSON["removedDictionaryHashes"] as? [String])?.isEmpty == true, "review 5: manual and candidate deletions do not create tombstones")
    try layoutLearningTokenChecks(table: table)
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let ignore = try String(contentsOf: root.appendingPathComponent(".gitignore"), encoding: .utf8)
    check(ignore.split(whereSeparator: \.isNewline).contains("local/"), "review 6: private seed directory is ignored")
}

private func layoutLearningTokenChecks(table: LayoutTable) throws {
    let clock = LearningClock()
    let vocabulary = LayoutVocabulary(defaults: LearningDefaults(), now: { clock.date })
    let learning = LayoutLearning(vocabulary: vocabulary, report: { _ in })
    func typed(_ token: String) throws -> LayoutTypingState {
        var state = LayoutTypingState()
        for stroke in try require(table.strokes(for: token, in: .russian)) {
            state.keyDown(stroke.code, flags: stroke.flags, table: table, language: .russian)
        }
        return state
    }
    let prefixed = "\"соь"
    for _ in 0..<2 {
        let state = try typed(prefixed)
        let input = try require(state.learningInput(current: .russian, table: table))
        expectEqual(input.word, "соь")
        expectEqual(input.tokenLength, 4)
        learning.manual(word: input.word, source: .russian, target: .english, closed: input.closed, tokenLength: input.tokenLength, separated: input.separated, known: { _ in false })
        learning.continued(by: LayoutStroke(49), table: table)
        learning.continued(by: LayoutStroke(0), table: table)
        clock.advance(601)
    }
    let strokes = try require(table.strokes(for: prefixed, in: .russian))
    let candidate = try require(LayoutDecision.candidate(strokes, current: .russian, table: table))
    let rule = LayoutDecision.rule(for: candidate.original, command: false, vocabulary: vocabulary)
    expectEqual(rule, .convert)
    check(candidate.shouldConvert(rule: rule, known: { _, _ in false }), "review 4: learning and automatic correction use the same word key with a leading sign")
    vocabulary.remove("соь")
    let afterPunctuation = try typed("соь.")
    let punctuationInput = try require(afterPunctuation.learningInput(current: .russian, table: table))
    expectEqual(punctuationInput.word, "соь")
    expectEqual(punctuationInput.tokenLength, 4)
    check(punctuationInput.closed)
    learning.manual(word: punctuationInput.word, source: .russian, target: .english, closed: punctuationInput.closed, tokenLength: punctuationInput.tokenLength, separated: punctuationInput.separated, known: { _ in false })
    check(vocabulary.candidates.isEmpty)
    learning.continued(by: LayoutStroke(49), table: table)
    learning.continued(by: LayoutStroke(0), table: table)
    check(vocabulary.candidate(for: "соь", action: .convert) != nil)
    vocabulary.remove("соь")
    var autoState = try typed("\"ОЛ ")
    let originalInput = try require(autoState.learningInput(current: .russian, table: table))
    let wordStrokes = Array(autoState.strokes.dropLast())
    let plan = LayoutCorrection(word: wordStrokes, boundary: LayoutReplayStroke(LayoutStroke(49)), now: 0)
    autoState.correctionCompleted(plan, from: .russian, table: table)
    let undoInput = try require(autoState.learningInput(current: .english, table: table))
    expectEqual(undoInput.word, "JK")
    learning.automatic(word: originalInput.word, language: .russian, tokenLength: originalInput.tokenLength, separated: originalInput.separated)
    learning.manual(word: undoInput.word, source: .english, target: .russian, closed: undoInput.closed, tokenLength: undoInput.tokenLength, separated: undoInput.separated, known: { _ in false })
    learning.continued(by: LayoutStroke(49), table: table)
    learning.continued(by: LayoutStroke(0), table: table)
    check(vocabulary.candidate(for: "ОЛ", action: .keep) != nil)
    expectEqual(vocabulary.candidates.first?.action, .keep)
    vocabulary.remove("ОЛ")
    let nearlyLong = try typed(String(repeating: "\"", count: 28) + "со")
    let longInput = try require(nearlyLong.learningInput(current: .russian, table: table))
    expectEqual(longInput.tokenLength, 30)
    learning.manual(word: longInput.word, source: .russian, target: .english, tokenLength: longInput.tokenLength, known: { _ in false })
    learning.continued(by: LayoutStroke(0), table: table)
    learning.continued(by: LayoutStroke(49), table: table)
    check(vocabulary.candidates.isEmpty, "review 1 and 4: leading signs remain included in length after extending the word")
    var extended = try typed("соь")
    extended.manualCompleted(try require(extended.manualReplacement(current: .russian, table: table)), table: table)
    extended.keyDown(0, flags: [], table: table, language: .english)
    let fullInput = try require(extended.learningInput(current: .english, table: table))
    let suffix = try require(extended.keyDown(49, flags: [], table: table, language: .english))
    let suffixCandidate = try require(LayoutDecision.candidate(suffix, current: .english, table: table))
    check(fullInput.matching(suffixCandidate) == nil, "review 4: a correction of a suffix cannot teach a whole-token automatic outcome")
}

private func layoutSeedChecks(clock: LearningClock) throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("homyak-seed-" + UUID().uuidString).appendingPathComponent("Fixture.bundle")
    let resources = folder.appendingPathComponent("Contents/Resources")
    try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
    let plist: [String: Any] = ["CFBundleIdentifier": "local.pult.seed-fixture", "CFBundlePackageType": "BNDL"]
    try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: folder.appendingPathComponent("Contents/Info.plist"))
    try "Зюф\nZyqora\nзЮф\n".write(to: resources.appendingPathComponent("layout-seed.txt"), atomically: true, encoding: .utf8)
    let bundle = try require(Bundle(url: folder))
    let defaults = LearningDefaults()
    var vocabulary = LayoutVocabulary(defaults: defaults, now: { clock.date })
    vocabulary.importSeed(from: bundle)
    expectEqual(vocabulary.rules.count, 2)
    expectEqual(vocabulary.action(for: "зюф"), .keep)
    let table = try LayoutTable()
    let seeded = try require(LayoutDecision.candidate(try require(table.strokes(for: "Zyqora", in: .english)), current: .english, table: table))
    check(!seeded.shouldConvert(rule: vocabulary.action(for: "zyqora"), known: { _, _ in true }))
    check(vocabulary.rules.allSatisfy { $0.source == .dictionary && $0.confirmations == 0 })
    vocabulary.remove("ЗЮФ")
    vocabulary.flush()
    let deleted = try require(defaults.data(forKey: "layoutVocabulary"))
    let persisted = String(data: deleted, encoding: .utf8) ?? ""
    check(!persisted.lowercased().contains("зюф"), "review 5: dictionary deletion keeps no plaintext word")
    let deletedJSON = try require(JSONSerialization.jsonObject(with: deleted) as? [String: Any])
    let expectedHash = SHA256.hash(data: Data("зюф".utf8)).map { String(format: "%02x", $0) }.joined()
    expectEqual(deletedJSON["removedDictionaryHashes"] as? [String], [expectedHash])
    check(deletedJSON["removedDictionaryWords"] == nil)
    vocabulary = LayoutVocabulary(defaults: defaults, now: { clock.date })
    vocabulary.importSeed(from: bundle)
    check(vocabulary.action(for: "зюф") == nil, "deleted seed never returns after restart")
    expectEqual(vocabulary.rules.count, 1)
    let empty = LayoutVocabulary(defaults: LearningDefaults(), now: { clock.date })
    empty.importSeed(url: nil)
    check(empty.rules.isEmpty, "missing seed preserves fresh defaults")
    vocabulary.importSeed(url: nil)
    vocabulary.importSeed(url: folder.appendingPathComponent("missing.txt"))
    expectEqual(vocabulary.rules.count, 1)
    vocabulary.add("Zyqora", action: .convert)
    vocabulary.importSeed(from: bundle)
    expectEqual(vocabulary.action(for: "zyqora"), .convert)
    expectEqual(vocabulary.rules.first?.source, .manual)
    vocabulary.flush()
    vocabulary.remove("zyqora")
    vocabulary.flush()
    vocabulary = LayoutVocabulary(defaults: defaults, now: { clock.date })
    vocabulary.importSeed(from: bundle)
    check(vocabulary.rules.isEmpty, "review 5: deleting a manual override of a bundle word also suppresses reimport")
    let legacyDefaults = LearningDefaults()
    legacyDefaults.set(try JSONSerialization.data(withJSONObject: ["rules": [:], "candidates": [:], "removedDictionaryWords": ["ЗЮФ", "vyqaro"]]), forKey: "layoutVocabulary")
    let migrated = LayoutVocabulary(defaults: legacyDefaults, now: { clock.date })
    migrated.importSeed(from: bundle)
    migrated.flush()
    check(migrated.action(for: "зюф") == nil)
    let migratedJSON = try require(JSONSerialization.jsonObject(with: try require(legacyDefaults.data(forKey: "layoutVocabulary"))) as? [String: Any])
    expectEqual(migratedJSON["removedDictionaryHashes"] as? [String], [expectedHash])
    check(migratedJSON["removedDictionaryWords"] == nil)
}

private func layoutLearningLimitChecks(clock: LearningClock) {
    let vocabulary = LayoutVocabulary(defaults: LearningDefaults(), now: { clock.date })
    func word(_ index: Int) -> String {
        "zq" + [index / 676, (index / 26) % 26, index % 26].map { String(UnicodeScalar(97 + $0)!) }.joined()
    }
    for index in 0..<501 {
        _ = vocabulary.signal(word(index), action: .keep)
        clock.advance(1)
    }
    expectEqual(vocabulary.candidates.count, 500)
    check(vocabulary.candidate(for: word(0), action: .keep) == nil, "oldest candidate evicted")
    for index in 0..<2001 {
        _ = vocabulary.signal(word(index), action: .keep)
        clock.advance(601)
        _ = vocabulary.signal(word(index), action: .keep)
    }
    expectEqual(vocabulary.rules.filter { $0.source == .learned }.count, 2000)
    check(vocabulary.action(for: word(0)) == nil, "oldest learned rule evicted")
    vocabulary.flush()
}
