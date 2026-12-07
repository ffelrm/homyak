import AppKit
import HomyakCore
import LayoutModule

func layoutFrequencyChecks(table: LayoutTable) throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("homyak-frequency-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    func lexicon(_ counts: [String: Int]) throws -> LayoutLexicon {
        let file = folder.appendingPathComponent(UUID().uuidString + ".txt")
        try counts.map { layoutLexiconLine($0.key, frequency: $0.value) }.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        return LayoutLexicon(url: file)
    }
    let empty = LayoutLexicon(url: nil)
    func replacement(_ word: String, counts: [String: Int] = [:], words: Set<String> = [], enabled: Bool = true, rule: LayoutRuleAction? = nil, now: @escaping () -> TimeInterval = { 0 }) throws -> (String?, LayoutLogEvent?) {
        let result = LayoutTypoFix.replacement(try require(table.strokes(for: word, in: .russian)), current: .russian, table: table, enabled: enabled, rule: rule, lexicon: try lexicon(counts), deadline: 0.04, now: now) { text, _ in words.contains(text) }
        return (result.strokes.map { table.string($0, in: .russian) }, result.rejection)
    }
    let alternatives: Set<String> = ["фичу", "фиче", "фиск"]
    expectEqual(try replacement("фичк", counts: ["фичу": 443, "фиче": 185], words: alternatives).0, "фичу")
    expectEqual(try replacement("Фичк", counts: ["фичу": 443, "фиче": 185], words: alternatives).0, "Фичу")
    expectEqual(try replacement("ФИЧК", counts: ["фичу": 443, "фиче": 185], words: alternatives).0, "ФИЧУ")
    for (counts, expected) in [(["фичу": 5], "фичу"), (["фичу": 6, "фиче": 3], "фичу"), (["фичу": 4], nil), (["фичу": 5, "фиче": 3], nil), (["фичу": 10, "фиче": 10], nil), ([:], nil)] {
        let result = try replacement("фичк", counts: counts, words: alternatives)
        expectEqual(result.0, expected)
        expectEqual(result.1, expected == nil ? .typoAmbiguous : nil)
    }
    expectEqual(try replacement("фичк", words: ["фичу"]).0, "фичу")
    expectEqual(try replacement("мержить", counts: ["мерзить": 1000], words: ["мерзить"]).0, nil)
    expectEqual(try replacement("пушить", counts: ["пкшить": 1000], words: ["пкшить"]).0, nil)
    expectEqual(try replacement("нимбус", counts: ["нимбкс": 20]).0, "нимбкс")
    expectEqual(try replacement("мю", counts: ["мб": 164], words: ["мю"]).0, "мб")
    expectEqual(try replacement("Мю", counts: ["мб": 164], words: ["Мю"]).0, "Мб")
    expectEqual(try replacement("МЮ", counts: ["мб": 164], words: ["мю"]).0, "МБ")
    expectEqual(try replacement("мб", counts: ["мю": 20], words: ["мб"]).0, "мю")
    expectEqual(try replacement("мю", counts: ["мб": 19], words: ["мю"]).0, nil)
    expectEqual(try replacement("мю", counts: ["мю": 1, "мб": 164], words: ["мю"]).0, nil)
    expectEqual(try replacement("мю", counts: ["мб": 164]).0, "мб")
    expectEqual(try replacement("мю", words: ["мю", "мб"]).0, nil)
    expectEqual(try replacement("бб", counts: ["юб": 20, "бю": 100], words: ["бб"]).0, nil)
    expectEqual(try replacement("юзер", counts: ["бзер": 100], words: ["юзер"]).0, nil)
    expectEqual(try replacement("либу", counts: ["лиюу": 100], words: ["либу"]).0, nil)
    expectEqual(try replacement("фичю", counts: ["фичб": 20], words: ["фичю"]).0, "фичб")
    expectEqual(try replacement("мю", counts: ["мб": 164], words: ["мю"], enabled: false).0, nil)
    expectEqual(try replacement("мю", counts: ["мб": 164], words: ["мю"], rule: .keep).0, nil)
    expectEqual(try replacement("фичк", counts: ["фичу": 443, "фиче": 185], words: alternatives, rule: .keep).0, nil)
    expectEqual(try replacement("мю", counts: ["мб": 164], words: ["мю"], now: { 0.04 }).0, nil)
    let povtor: Set<String> = ["повторить", "построить"]
    expectEqual(try replacement("посторить", counts: ["повторить": 104, "построить": 88], words: povtor).0, "повторить")
    expectEqual(try replacement("Посторить", counts: ["повторить": 104, "построить": 88], words: povtor).0, "Повторить")
    expectEqual(try replacement("посторить", counts: ["повторить": 20]).0, "повторить")
    expectEqual(try replacement("посторить", counts: ["повторить": 19], words: povtor).0, nil)
    expectEqual(try replacement("посторить", counts: ["меню": 500], words: povtor).0, nil)
    expectEqual(try replacement("посторить", words: povtor).0, nil)
    let ambiguousDiagonal = try replacement("посторить", counts: ["повторить": 104, "поаторить": 100, "построить": 5000])
    expectEqual(ambiguousDiagonal.0, nil)
    expectEqual(ambiguousDiagonal.1, .typoAmbiguous)
    expectEqual(try replacement("посторить", counts: ["повторить": 1000, "поаторить": 100]).0, "повторить")
    expectEqual(try replacement("посторить", counts: ["построить": 88], words: povtor).0, "построить")
    expectEqual(try replacement("получлиось", counts: ["получилось": 183], words: ["получилось"]).0, "получилось")
    expectEqual(try replacement("Получлиось", counts: ["получилось": 183]).0, "Получилось")
    expectEqual(try replacement("ПОЛУЧЛИОСЬ", counts: ["получилось": 183]).0, "ПОЛУЧИЛОСЬ")
    expectEqual(try replacement("вайбокд", counts: ["вайбкод": 7479], words: ["вайбкод"]).0, "вайбкод")
    expectEqual(try replacement("Вайбокд", counts: ["вайбкод": 7479], words: ["вайбкод"]).0, "Вайбкод")
    expectEqual(try replacement("срабатывате", counts: ["срабатывает": 73], words: ["срабатывает"]).0, "срабатывает")
    let ambiguousSwap = try replacement("получлиось", counts: ["получилось": 183, "получлисоь": 150])
    expectEqual(ambiguousSwap.0, nil)
    expectEqual(ambiguousSwap.1, .typoAmbiguous)
    expectEqual(try replacement("приыет", counts: ["привет": 10, "причет": 5000], words: ["привет", "причет"]).0, "привет")
    expectEqual(try replacement("мержтиь", counts: ["мержить": 500]).0, "мержить")
    expectEqual(try replacement("мержтиь", counts: ["мертжиь": 500]).0, nil)
    expectEqual(try replacement("посторить", counts: ["повторить": 104], rule: .keep).0, nil)
    expectEqual(try replacement("посторить", counts: ["повторить": 104], enabled: false).0, nil)
    expectEqual(try replacement("посторить", counts: ["повторить": 104], now: { 0.04 }).0, nil)
    for (word, counts, expected) in [
        ("ла", ["да": 100], "да"), ("поо", ["про": 100], "про"),
        ("ла", ["да": 100, "оа": 10], "да"), ("ла", ["да": 100, "оа": 11], nil),
        ("ла", ["да": 99], nil), ("ла", ["да": 100, "оа": 100], nil),
        ("ла", [:], nil), ("поо", [:], nil), ("а", ["п": 10000], nil)
    ] {
        expectEqual(try replacement(word, counts: counts, words: ["да", "про", "оа", "п"]).0, expected)
    }
    expectEqual(try replacement("Ла", counts: ["да": 100]).0, "Да")
    expectEqual(try replacement("ПОО", counts: ["про": 100]).0, "ПРО")
    for (word, counts, words, expected) in [
        ("эе", ["же": 8459], Set(["эе"]), "же"), ("ла", ["да": 2007], Set(["ла"]), "да"),
        ("ла", ["да": 1000, "оа": 100], Set(["ла"]), "да"),
        ("ла", ["да": 999], Set(["ла"]), nil), ("ла", ["да": 1000, "оа": 101], Set(["ла"]), nil),
        ("ла", ["ла": 1, "да": 2007], Set(["ла"]), nil), ("ла", [:], Set(["ла", "да"]), nil),
        ("низ", ["них": 100000], Set(["низ"]), nil), ("кожа", ["кода": 100000], Set(["кожа"]), nil)
    ] {
        expectEqual(try replacement(word, counts: counts, words: words).0, expected)
    }
    expectEqual(try replacement("Ла", counts: ["да": 2007], words: ["Ла"]).0, "Да")
    for words: Set<String> in [[], ["ла"]] {
        expectEqual(try replacement("ла", counts: ["да": 10000], words: words, enabled: false).0, nil)
        expectEqual(try replacement("ла", counts: ["да": 10000], words: words, rule: .keep).0, nil)
        expectEqual(try replacement("ла", counts: ["да": 10000], words: words, now: { 0.04 }).0, nil)
        let short = try require(table.strokes(for: "kf", in: .english))
        let result = LayoutDecision.conversion(short, current: .english, table: table, typoFix: true, lexicon: try lexicon(["да": 10000]), deadline: 0.04, now: { 0 }) { text, language in
            language == .russian && words.contains(text)
        }
        expectEqual(result.typo.map { table.string($0, in: .russian) }, "да")
    }
    for (input, output) in [("ha", "рф"), ("yt", "не"), ("yf", "на"), ("bp", "из"), ("rg", "кп"), ("vcr", "мск"), ("cv", "см")] {
        let counts = try lexicon(["ha": 3, "рф": 1403, "не": 3000, "на": 3000, "из": 3000, "кп": 1000, "мск": 1000, "см": 1000])
        let strokes = try require(table.strokes(for: input, in: .english))
        let pair = ["ha", "bp", "yt"].contains(input)
        for enabled in [false, true] {
            for context: LayoutWordContext in [.empty, .language(.russian), .language(.english), .unknown] {
                let result = LayoutDecision.conversion(strokes, current: .english, table: table, previousContext: context, typoFix: enabled, lexicon: counts, deadline: 0.04, now: { 0 }) { _, _ in true }
                expectEqual(result.reason != nil, context == .language(.russian) || (pair && context == .empty))
                check(result.typo == nil)
                if result.reason != nil { expectEqual(table.string(strokes, in: .russian), output) }
            }
        }
        let vocabulary = LayoutVocabulary(defaults: LayoutTokenDefaults())
        for word in [input, output] {
            vocabulary.add(word, action: .keep)
            let result = LayoutDecision.conversion(strokes, current: .english, table: table, vocabulary: vocabulary, lexicon: counts) { _, _ in true }
            check(result.reason == nil)
            vocabulary.remove(word)
        }
    }
    let cvWord = try require(table.strokes(for: "cv", in: .english))
    let lexiconOnlyRussian = LayoutDecision.conversion(cvWord, current: .english, table: table, previousContext: .language(.russian), lexicon: try lexicon(["cv": 3, "см": 1403])) { _, language in language == .english }
    expectEqual(lexiconOnlyRussian.reason, .knownWord)
    for (counts, expected) in [(["см": 100], true), (["см": 99], false), (["cv": 5, "см": 100], true), (["cv": 6, "см": 100], false), (["cv": Int.max, "см": Int.max], false), ([:], false)] {
        for context: LayoutWordContext in [.language(.russian), .empty] {
            let result = LayoutDecision.conversion(cvWord, current: .english, table: table, previousContext: context, lexicon: try lexicon(counts)) { _, _ in true }
            expectEqual(result.reason != nil, expected && context == .language(.russian))
        }
    }
    let ha = try require(table.strokes(for: "ha", in: .english))
    let haPair = LayoutDecision.conversion(ha, current: .english, table: table, lexicon: try lexicon(["рф": 1073])) { text, language in language == .english ? text == "ha" : text == "рф" }
    expectEqual(haPair.reason, .pairList)
    let english = try lexicon(["ру": 237, "рук": 107, "руки": 140])
    for input in ["he", "He", "HE", "her", "Her", "herb"] {
        let strokes = try require(table.strokes(for: input, in: .english))
        for enabled in [false, true] {
            for context: LayoutWordContext in [.empty, .language(.english), .unknown] {
                let result = LayoutDecision.conversion(strokes, current: .english, table: table, previousContext: context, typoFix: enabled, lexicon: english, deadline: 0.04, now: { 0 }) { text, language in
                    language == .english ? ["he", "her", "herb"].contains(text) : english.contains(text, language: language)
                }
                check(result.reason == nil)
                check(result.typo == nil)
            }
        }
    }
    let opening = try lexicon(["да": 2024, "lf": 6, "на": 7413, "вы": 1149, "ds": 24, "не": 87033, "ру": 237, "рук": 107, "руки": 140])
    let system: (String, LayoutLanguage) -> Bool = { text, language in
        language == .english ? ["he", "her", "herb"].contains(text) : ["да", "на", "вы", "не", "ру", "рук", "руки"].contains(text)
    }
    let openingKnown: (String, LayoutLanguage) -> Bool = { text, language in
        opening.contains(text, language: language) || system(text, language) || (language == .english && text.count == 2 && text.first?.isUppercase == true)
    }
    for (input, expected) in [("Lf", true), ("lf", true), ("Yf", true), ("Ds", true), ("LF", false), ("DS", false), ("He", false), ("he", false), ("Her", false), ("herb", false)] {
        let strokes = try require(table.strokes(for: input, in: .english))
        for context: LayoutWordContext in [.empty, .language(.english), .unknown] {
            let result = LayoutDecision.conversion(strokes, current: .english, table: table, previousContext: context, lexicon: opening, systemKnown: system, known: openingKnown)
            check((result.reason == .knownWord) == (expected && context == .empty), "\(input) at \(context)")
        }
        check(LayoutDecision.conversion(strokes, current: .english, table: table, previousContext: .empty, lexicon: opening, known: openingKnown).reason == nil, "\(input) without a system dictionary")
    }
    let rare = try lexicon(["да": 99])
    check(LayoutDecision.conversion(try require(table.strokes(for: "Lf", in: .english)), current: .english, table: table, previousContext: .empty, lexicon: rare, systemKnown: system, known: openingKnown).reason == nil)
    for (input, output) in [("Lf yt ", "Да не "), ("Lf, ", "Да, "), ("lf ", "да "), ("He ", "He "), ("DS ", "DS ")] {
        let typed = LayoutTokenFixture(table: table, language: .english)
        typed.lexicon = opening
        typed.systemKnown = system
        typed.known = openingKnown
        try typed.type(input)
        expectEqual(typed.text, output)
    }
    let ru = LayoutDecision.conversion(try require(table.strokes(for: "ru", in: .english)), current: .english, table: table, lexicon: try lexicon(["ru": 1313, "кг": 20])) { _, _ in true }
    check(ru.reason == nil)
    var englishContext = LayoutTypingState()
    for stroke in try require(table.strokes(for: "my cv ", in: .english)) {
        englishContext.keyDown(stroke.code, flags: stroke.flags, table: table, language: .english)
    }
    let cv = try require(table.strokes(for: "cv", in: .english))
    let cvPlan = LayoutCorrection(word: cv, boundary: LayoutReplayStroke(LayoutStroke(49)), now: 0)
    let previous = englishContext.previousWordContext(before: cvPlan)
    expectEqual(previous, .language(.english))
    let afterMy = LayoutDecision.conversion(cv, current: .english, table: table, previousContext: previous, lexicon: try lexicon(["см": 1000])) { _, _ in true }
    check(afterMy.reason == nil)
    let frequencies = try lexicon(["мб": 164, "фичу": 443, "фиче": 185])
    for (input, expected) in [("v.", "мб"), ("abxr", "фичу")] {
        let strokes = try require(table.strokes(for: input, in: .english))
        let known: (String, LayoutLanguage) -> Bool = { text, language in language == .russian && (["мю", "фичу", "фиче", "фиск"].contains(text) || frequencies.contains(text, language: language)) }
        let result = LayoutDecision.conversion(strokes, current: .english, table: table, typoFix: true, lexicon: frequencies, deadline: 1, now: { 0 }, known: known)
        expectEqual(result.typo.map { table.string($0, in: .russian) }, expected)
        var plan = LayoutCorrection(word: strokes, boundary: LayoutReplayStroke(LayoutStroke(49), text: " "), now: 0)
        expectEqual(result.apply(to: &plan, now: 0), .knownWord)
        var state = LayoutTypingState(report: { _ in })
        state.correctionCompleted(plan, from: .english, table: table)
        let undo = try require(state.manualReplacement(current: .russian, table: table))
        check(undo.undoesTypo)
        expectEqual(undo.target, .english)
        expectEqual(undo.renderedWord?.compactMap(\.text).joined(), input)
        for enabled in [true, false] {
            let absent = LayoutDecision.conversion(strokes, current: .english, table: table, typoFix: enabled, lexicon: empty, deadline: 1, now: { 0 }, known: known)
            check(absent.typo == nil)
        }
        let disabled = LayoutDecision.conversion(strokes, current: .english, table: table, typoFix: false, lexicon: frequencies, deadline: 1, now: { 0 }, known: known)
        check(disabled.typo == nil)
        let vocabulary = LayoutVocabulary(defaults: LayoutTokenDefaults())
        for word in [input, table.string(strokes, in: .russian)] {
            vocabulary.add(word, action: .keep)
            let kept = LayoutDecision.conversion(strokes, current: .english, table: table, vocabulary: vocabulary, typoFix: true, lexicon: frequencies, deadline: 1, now: { 0 }, known: known)
            check(kept.typo == nil)
            vocabulary.remove(word)
        }
    }
}

func layoutRussianTypoOverConversionChecks(table: LayoutTable) throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("homyak-russian-typo-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    func lexicon(_ counts: [String: Int]) throws -> LayoutLexicon {
        let file = folder.appendingPathComponent(UUID().uuidString + ".txt")
        try counts.map { layoutLexiconLine($0.key, frequency: $0.value) }.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        return LayoutLexicon(url: file)
    }
    func known(_ text: String, _ language: LayoutLanguage) -> Bool {
        language == .english ? text == "bib" : ["ищи", "иги"].contains(text)
    }
    func decide(_ input: String, counts: [String: Int], typoFix: Bool = true) throws -> LayoutDecision.Result {
        LayoutDecision.conversion(try require(table.strokes(for: input, in: .russian)), current: .russian, table: table, typoFix: typoFix, lexicon: try lexicon(counts), deadline: 1, now: { 0 }, known: known)
    }
    for (input, output) in [("иши", "ищи"), ("Иши", "Ищи")] {
        let strokes = try require(table.strokes(for: input, in: .russian))
        let decision = try decide(input, counts: ["ищи": 18])
        check(decision.reason == .knownWord, input)
        check(decision.typo != nil, input)
        var plan = LayoutCorrection(word: strokes, boundary: LayoutReplayStroke(LayoutStroke(49), text: " "), now: 0)
        check(decision.apply(to: &plan, now: 0) != nil, input)
        expectEqual(plan.target(from: .russian), .russian)
        var visible = input
        var selected = false
        check(plan.perform(table: table, target: plan.target(from: .russian), select: { selected = true; return true }, send: { item in
            if item.stroke.code == 51 { visible.removeLast() } else { visible += item.text ?? table.string([item.stroke], in: .russian) }
            return true
        }), input)
        expectEqual(visible + " ", output + " ")
        check(!selected, input)
    }
    for (counts, typoFix) in [(["ищи": 18], false), (["ищи": 18, "bib": 3], true), (["ищи": 9], true), (["ищи": 18, "иги": 5], true), ([String: Int](), true)] {
        let decision = try decide("иши", counts: counts, typoFix: typoFix)
        check(decision.reason == .knownWord, "\(counts) \(typoFix)")
        check(decision.typo == nil, "\(counts) \(typoFix)")
    }
}

func layoutRussianPunctuationChecks(table: LayoutTable) throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("homyak-russian-punctuation-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("lexicon.txt")
    try [layoutLexiconLine("mr", frequency: 1546), layoutLexiconLine("ch", frequency: 30)].joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
    let lexicon = LayoutLexicon(url: file)
    let english: Set<String> = ["mcp", "hello", "mr", "cg", "ch", "a"]
    func known(_ text: String, _ language: LayoutLanguage) -> Bool {
        language == .english ? english.contains(text) : text == "хлеб"
    }
    for (input, output) in [("ЬСЗб", "MCP,"), ("ЬСЗю", "MCP."), ("руддщб", "hello,"), ("Руддщю", "Hello."), ("руддщюю", "hello.."), ("ЬКю", "MR.")] {
        let strokes = try require(table.strokes(for: input, in: .russian))
        check(LayoutDecision.punctuatedCandidate(strokes, current: .russian, table: table) != nil, input)
        let decision = LayoutDecision.conversion(strokes, current: .russian, table: table, lexicon: lexicon, known: known)
        check(decision.reason == .knownWord, input)
        check(decision.suffix.isEmpty, input)
        var plan = LayoutCorrection(word: strokes, boundary: LayoutReplayStroke(LayoutStroke(49), text: " "), now: 0)
        check(decision.apply(to: &plan, now: 0) != nil, input)
        var visible = input
        var language = LayoutLanguage.russian
        check(plan.perform(table: table, target: plan.target(from: .russian), select: { language = .english; return true }, send: { item in
            if item.stroke.code == 51 { visible.removeLast() } else { visible += item.text ?? table.string([item.stroke], in: language) }
            return true
        }), input)
        expectEqual(visible, output)
        expectEqual(language, .english)
    }
    for input in ["спб", "срб", "фб", "хлеб", "ЬСЗБ", "ыщкенб", "б", "бю"] {
        let strokes = try require(table.strokes(for: input, in: .russian))
        check(LayoutDecision.conversion(strokes, current: .russian, table: table, lexicon: lexicon, known: known).reason == nil, input)
    }
    let mcp = try require(table.strokes(for: "ЬСЗб", in: .russian))
    check(LayoutDecision.conversion(mcp, current: .russian, table: table, rule: .keep, lexicon: lexicon, known: known).reason == nil)
    check(LayoutDecision.conversion(mcp, current: .russian, table: table, lexicon: lexicon) { text, language in language == .russian ? text == "ьсзб" : english.contains(text) }.reason == nil)
    check(LayoutDecision.punctuatedCandidate(try require(table.strokes(for: "vty,", in: .english)), current: .english, table: table) == nil)
}
