import AppKit
import LayoutModule
import HomyakCore

func layoutLetterChecks(table: LayoutTable) throws {
    let fixture = LayoutTokenFixture(table: table, language: .english)
    let vocabulary = LayoutVocabulary(defaults: LayoutTokenDefaults())
    fixture.learning = LayoutLearning(vocabulary: vocabulary, report: { _ in })
    try fixture.type("pfafqkb ")
    expectEqual(fixture.text, "зафайли ")
    expectEqual(fixture.language, .russian)
    check(fixture.reason == .letters)
    try fixture.option()
    expectEqual(fixture.text, "pfafqkb ")
    expectEqual(fixture.language, .english)
    try fixture.type("x")
    expectEqual(vocabulary.candidate(for: "pfafqkb", action: .keep)?.confirmations, 1)
    for word in ["kubectl", "nginx", "grep", "brew", "deinit", "pfafQkb", "abc", "pfafqkb2"] {
        let unchanged = LayoutTokenFixture(table: table, language: .english)
        try unchanged.type(word + " ")
        expectEqual(unchanged.text, word + " ")
        expectEqual(unchanged.language, .english)
    }
    let word = try require(table.strokes(for: "pfafqkb", in: .english))
    let candidate = try require(LayoutDecision.candidate(word, current: .english, table: table))
    check(candidate.conversionReason(known: { _, _ in false }) == .letters)
    check(candidate.conversionReason(known: { _, language in language == .english }) == nil)
    check(candidate.conversionReason(known: { _, language in language == .russian }) == .knownWord)
    vocabulary.add("pfafqkb", action: .keep)
    check(candidate.conversionReason(vocabulary: vocabulary, known: { _, _ in false }) == nil)
    vocabulary.remove("pfafqkb")
    vocabulary.add("зафайли", action: .convert)
    check(candidate.conversionReason(vocabulary: vocabulary, known: { _, _ in false }) == nil)
    vocabulary.remove("зафайли")
    vocabulary.add("зафайли", action: .keep)
    check(candidate.conversionReason(vocabulary: vocabulary, known: { _, _ in false }) == .knownWord)
    let english = LayoutTokenFixture(table: table, language: .russian)
    let original = table.convert("deployment", from: .english)
    try english.type(original + " ")
    expectEqual(english.text, "deployment ")
    expectEqual(english.language, .english)
    check(english.reason == .letters)
    check(!LayoutLetters.shouldConvert(original: "pfafQkb", alternate: "зафАйли", language: .english))
    let punctuation = try require(table.strokes(for: "`;", in: .english))
    let previous = try require(LayoutDecision.candidate(punctuation, current: .english, table: table))
    check(previous.shouldConvert { text, language in text == "ёж" && language == .russian })
    let explicit = try require(LayoutDecision.candidate(punctuation, current: .english, table: table, rule: .convert))
    check(explicit.shouldConvert(rule: .convert) { _, _ in false })
    expectEqual(LayoutLogEvent.convertByLetters.rawValue, "convert by letters")
}

func layoutLetterBenchmark(_ path: String) throws {
    let data = try Data(contentsOf: URL(fileURLWithPath: path))
    let samples = try JSONDecoder().decode([String: [String]].self, from: data)
    let table = try LayoutTable()
    var report: [String: Any] = ["mode": "both forms unknown; negative samples outside /usr/share/dict/words"]
    for name in ["negative", "russian", "slang", "english"] {
        let words = samples[name] ?? []
        let source: LayoutLanguage = name == "english" ? .russian : .english
        var evaluated = 0
        var letters = 0
        var conversions = 0
        for word in words {
            let text = name == "negative" ? word : table.convert(word, from: source.other)
            guard let strokes = table.strokes(for: text, in: source), let candidate = LayoutDecision.candidate(strokes, current: source, table: table) else { continue }
            evaluated += 1
            let reason = candidate.conversionReason(known: { _, _ in false })
            if reason != nil { conversions += 1 }
            if reason == .letters { letters += 1 }
        }
        report[name] = ["total": words.count, "eligible": evaluated, "by_letters": letters, "conversions": conversions, "letters_percent_total": Double(letters) * 100 / Double(max(1, words.count))]
    }
    let output = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
    print(String(decoding: output, as: UTF8.self))
}
