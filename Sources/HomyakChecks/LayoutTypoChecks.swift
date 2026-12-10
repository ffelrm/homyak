import AppKit
import HomyakCore
import LayoutModule

func layoutTypoChecks(table: LayoutTable) throws {
    try layoutLexiconChecks(table: table)
    try layoutFrequencyChecks(table: table)
    try layoutRussianTypoOverConversionChecks(table: table)
    try layoutRussianPunctuationChecks(table: table)
    try layoutInsertionChecks(table: table)
    try layoutForeignTypoChecks(table: table)
    try layoutDurableTypoUndoChecks(table: table)
    let suite = "HomyakTypoChecks.\(UUID().uuidString)"
    let defaults = try require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = HomyakSettings(defaults: defaults)
    check(!settings.layoutTypoFix)
    settings.layoutTypoFix = true
    check(settings.layoutTypoFix)
    settings.layoutTypoFix = false
    check(!settings.layoutTypoFix)
    let neighbors = LayoutTypoFix.neighbors(of: 43, table: table)
    expectEqual(Set(neighbors), Set<UInt16>([46, 47]))
    expectEqual(Set(neighbors.map { table.string([LayoutStroke($0)], in: .russian) }), Set(["ь", "ю"]))
    expectEqual(LayoutLogEvent.typoFix.rawValue, "typo fix")
    expectEqual(LayoutLogEvent.typoAmbiguous.rawValue, "skip typo: ambiguous")
    func strokes(_ word: String, _ language: LayoutLanguage = .russian) throws -> [LayoutStroke] {
        try require(table.strokes(for: word, in: language))
    }
    func result(_ word: String, words: Set<String> = ["меню"], enabled: Bool = true, language: LayoutLanguage = .russian, rule: LayoutRuleAction? = nil, layoutConverted: Bool = false) throws -> (word: String?, rejection: LayoutLogEvent?) {
        let result = LayoutTypoFix.replacement(try strokes(word, language), current: language, table: table, enabled: enabled, layoutConverted: layoutConverted, rule: rule, deadline: 1, now: { 0 }) { text, language in
            check(language == .russian)
            return words.contains(text)
        }
        return (result.strokes.map { table.string($0, in: language) }, result.rejection)
    }
    expectEqual(try result("мержить", words: ["мерзить"]).word, nil)
    expectEqual(try result("встройся", words: ["выстройся"]).word, "выстройся")
    expectEqual(try result("встройся", words: ["выстройся", "встрой"]).word, nil)
    expectEqual(try result("Встройся", words: ["выстройся", "встрой"]).word, nil)
    expectEqual(try result("встроюсь", words: ["выстроюсь", "встрою"]).word, nil)
    expectEqual(try result("встроился", words: ["выстроился", "встроил"]).word, nil)
    expectEqual(try result("встройтесь", words: ["выстройтесь", "встройте"]).word, nil)
    expectEqual(try result("вернулсь", words: ["вернулась", "вернул"]).word, "вернулась")
    expectEqual(try result("вернулася", words: ["вернулся", "вернула"]).word, "вернулся")
    expectEqual(LayoutTypoFix.reflexiveStem("встройся"), "встрой")
    expectEqual(LayoutTypoFix.reflexiveStem("встроюсь"), "встрою")
    expectEqual(LayoutTypoFix.reflexiveStem("вернулсь"), nil)
    expectEqual(LayoutTypoFix.reflexiveStem("вернулася"), nil)
    expectEqual(LayoutTypoFix.reflexiveStem("мойся"), "мой")
    expectEqual(LayoutTypoFix.reflexiveStem("вься"), nil)
    expectEqual(try result("приыет", words: ["привет", "причет"]).word, "привет")
    expectEqual(try result("мкню", words: ["меню", "маню"]).word, "меню")
    expectEqual(try result("работаб", words: ["работаю", "работал"]).word, "работаю")
    expectEqual(try result("запушу", words: ["запкшу"]).word, nil)
    expectEqual(try result("пушить", words: ["пкшить"]).word, nil)
    expectEqual(try result("бажный", words: ["бражный"]).word, nil)
    expectEqual(try result("забажил", words: ["забадил"]).word, nil)
    expectEqual(try result("бажнй", words: ["бажный"]).word, "бажный")
    expectEqual(try result("регает", words: ["решает"]).word, nil)
    expectEqual(try result("Регает", words: ["решает"]).word, nil)
    expectEqual(try result("зарегаю", words: ["зарегю"]).word, nil)
    expectEqual(try result("перерегал", words: ["перерешал"]).word, nil)
    expectEqual(try result("регамент", words: ["регламент"]).word, "регламент")
    expectEqual(try result("решаеь", words: ["решает"]).word, "решает")
    expectEqual(try result("фичк", words: ["фичу"]).word, "фичу")
    expectEqual(try result("нимбус", words: ["нимбкс"]).word, "нимбкс")
    let parts: Set<String> = ["что", "то", "кое", "третьих"]
    expectEqual(try result("что0то", words: parts).word, "что-то")
    expectEqual(try result("Что0то", words: parts).word, "Что-то")
    expectEqual(try result("ЧТО0ТО", words: parts).word, "ЧТО-ТО")
    expectEqual(try result("кое0что", words: parts).word, "кое-что")
    expectEqual(try result("в0третьих", words: parts).word, "в-третьих")
    expectEqual(try result("ж0то", words: parts.union(["ж"])).word, nil)
    expectEqual(try result("что0тто", words: parts).word, nil)
    expectEqual(try result("Что0То", words: parts).word, nil)
    expectEqual(try result("ЧТо0то", words: parts).word, nil)
    expectEqual(try result("0что", words: parts).word, nil)
    expectEqual(try result("что0", words: parts).word, nil)
    expectEqual(try result("что00то", words: parts).word, nil)
    expectEqual(try result("что1то", words: parts).word, nil)
    expectEqual(try result("что0то", words: parts, enabled: false).word, nil)
    expectEqual(try result("что0то", words: parts, rule: .keep).word, nil)
    check(LayoutTypoFix.candidate(try strokes("что0то"), current: .russian, table: table, enabled: true) != nil)
    check(LayoutTypoFix.candidate(try strokes("что1то"), current: .russian, table: table, enabled: true) == nil)
    expectEqual(LayoutTypoFix.replacement(try strokes("что0то"), current: .russian, table: table, enabled: true, hyphen: false, deadline: 1, now: { 0 }) { text, _ in parts.contains(text) }.strokes, nil)
    let latinHyphen = LayoutDecision.conversion(try strokes("xnj0nj", .english), current: .english, table: table, typoFix: true, deadline: 1, now: { 0 }) { text, language in
        language == .russian && parts.contains(text)
    }
    check(latinHyphen.reason == nil && latinHyphen.typo == nil)
    do {
        var state = LayoutTypingState(report: { _ in })
        for stroke in try strokes("что0то") { state.keyDown(stroke.code, flags: stroke.flags, table: table, language: .russian) }
        let boundary = LayoutStroke(49)
        let completed = try require(state.keyDown(boundary.code, flags: [], table: table, language: .russian))
        let fixed = try require(LayoutTypoFix.replacement(completed, current: .russian, table: table, enabled: true, deadline: 1, now: { 0 }) { text, _ in parts.contains(text) }.strokes)
        var plan = LayoutCorrection(word: completed, boundary: LayoutReplayStroke(boundary, text: " "), now: 0)
        plan.fixTypo(with: fixed)
        var visible = "что0то"
        check(plan.perform(table: table, target: plan.target(from: .russian), select: { true }, send: { item in
            if item.stroke.code == 51 { visible.removeLast() } else { visible += item.text ?? table.string([item.stroke], in: .russian) }
            return true
        }))
        expectEqual(visible, "что-то")
    }
    let sasha = LayoutDecision.conversion(try strokes("Cfif", .english), current: .english, table: table) { text, language in
        language == .russian && text == "Саша"
    }
    expectEqual(sasha.reason, .knownWord)
    let ivan = LayoutDecision.conversion(try strokes("Ivan", .english), current: .english, table: table) { text, language in
        language == .english && text == "Ivan" || language == .russian && text == "шмфт"
    }
    expectEqual(ivan.reason, nil)
    expectEqual(try result("менб").word, "меню")
    expectEqual(try result("Менб").word, "Меню")
    expectEqual(try result("МЕНБ").word, "МЕНЮ")
    expectEqual(try result("менб", words: ["менб", "меню"]).word, nil)
    expectEqual(try result("менб", words: ["меню", "мень"]).word, nil)
    expectEqual(try result("менб", words: ["меню", "мень"]).rejection, .typoAmbiguous)
    expectEqual(try result("менб", words: []).word, nil)
    expectEqual(try result("панина", words: ["Панина", "папина"]).word, nil)
    expectEqual(try result("Панина", words: ["Панина", "папина"]).word, nil)
    expectEqual(try result("панина", words: ["папина"]).word, nil)
    expectEqual(try result("меб", words: ["мею"]).word, nil)
    expectEqual(try result("менб", enabled: false).word, nil)
    expectEqual(try result("vty,", language: .english).word, nil)
    expectEqual(try result("менб", rule: .keep).word, nil)
    expectEqual(try result("менб", layoutConverted: true).word, nil)
    for (input, expected) in [("конкрето", "конкретно"), ("КОНКРЕТО", "КОНКРЕТНО"), ("ваная", "ванная")] {
        expectEqual(try result(input, words: [expected.lowercased()]).word, expected)
    }
    let titledFolder = FileManager.default.temporaryDirectory.appendingPathComponent("homyak-titled-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: titledFolder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: titledFolder) }
    func lexicon(_ counts: [String: Int]) throws -> LayoutLexicon {
        let file = titledFolder.appendingPathComponent(UUID().uuidString + ".txt")
        try counts.map { layoutLexiconLine($0.key, frequency: $0.value) }.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        return LayoutLexicon(url: file)
    }
    func titled(_ input: String, counts: [String: Int], words: Set<String>) throws -> String? {
        LayoutTypoFix.replacement(try strokes(input), current: .russian, table: table, enabled: true, lexicon: try lexicon(counts), deadline: 1, now: { 0 }) { text, _ in
            words.contains(text)
        }.strokes.map { table.string($0, in: .russian) }
    }
    for (input, expected) in [("Конкрето", "Конкретно"), ("Длжно", "Должно"), ("Приветт", "Привет")] {
        let word = expected.lowercased()
        expectEqual(try titled(input, counts: [word: 20], words: [word]), expected)
        expectEqual(try titled(input, counts: [word: 19], words: [word]), nil)
        expectEqual(try titled(input.lowercased(), counts: [word: 19], words: [word]), word)
        expectEqual(try titled(input.uppercased(), counts: [word: 19], words: [word]), expected.uppercased())
    }
    for (input, word) in [("Мальвна", "мальвина"), ("Бармлей", "бармалей"), ("Чиполлино", "чиполино"), ("Буратиино", "буратино")] {
        expectEqual(try titled(input, counts: ["коворк": 100], words: [word]), nil)
        expectEqual(try titled(input, counts: [word: 19], words: [word]), nil)
    }
    expectEqual(try titled("Прощел", counts: ["коворк": 100], words: ["прошел"]), "Прошел")
    for (input, word) in [("Олжно", "должно"), ("Завтр", "завтра")] {
        expectEqual(try result(input, words: [word]).word, nil)
    }
    for (input, expected) in [("СНачала", "Сначала"), ("НЕт", "Нет"), ("МОсква", "Москва"), ("ЮТуб", "Ютуб")] {
        expectEqual(try result(input, words: [expected]).word, expected)
    }
    for input in ["ВКонтакте", "МВт", "РУз"] {
        check(try result(input, words: [String(input.prefix(1)) + input.dropFirst().lowercased()]).word == nil, input)
    }
    expectEqual(try result("СНачала", words: ["сначала"]).word, nil)
    expectEqual(try result("ПДн", words: []).word, nil)
    expectEqual(try result("СНачала", words: ["Сначала"], enabled: false).word, nil)
    expectEqual(try result("СНачала", words: ["Сначала"], rule: .keep).word, nil)
    expectEqual(try result("СНачала", words: ["Сначала"], layoutConverted: true).word, nil)
    expectEqual(try result("СНАЧАЛА", words: ["сначала"]).word, nil)
    expectEqual(try result("СНачалб", words: ["сначала", "Сначала"]).word, nil)
    expectEqual(LayoutTypoFix.replacement(try strokes("СНачала"), current: .russian, table: table, enabled: true, deadline: 1, now: { 0 }) { _, _ in nil }.strokes, nil)
    var capitalsClock: TimeInterval = 0
    expectEqual(LayoutTypoFix.replacement(try strokes("СНачала"), current: .russian, table: table, enabled: true, deadline: 1, now: { capitalsClock }) { _, _ in
        capitalsClock = 2
        return true
    }.strokes, nil)
    let capitals = try strokes("СНачала")
    var capitalsPlan = LayoutCorrection(word: capitals, boundary: LayoutReplayStroke(LayoutStroke(49)), now: 0)
    capitalsPlan.fixTypo(with: try require(LayoutTypoFix.replacement(capitals, current: .russian, table: table, enabled: true, deadline: 1, now: { 0 }) { text, _ in text == "Сначала" }.strokes))
    var capitalsText = "СНачала "
    check(capitalsPlan.release(now: 0.04))
    check(capitalsPlan.perform(table: table, target: .russian, select: { false }, send: { item in
        if item.stroke.code == 51 { capitalsText.removeLast() } else { capitalsText += item.text ?? table.string([item.stroke], in: .russian) }
        return true
    }))
    expectEqual(capitalsText, "Сначала ")
    expectEqual(try result("проверть", words: ["проверить", "проверять"]).word, nil)
    expectEqual(try result("проверть", words: ["проверить", "проверять"]).rejection, .typoAmbiguous)
    expectEqual(try result("словарб", words: ["словарь", "словарю"]).word, nil)
    expectEqual(try result("прощел", words: ["прошел"]).word, "прошел")
    expectEqual(try result("Прощел", words: ["прошел"]).word, "Прошел")
    expectEqual(try result("конкрето", words: ["конкрето", "конкретно"]).word, nil)
    expectEqual(try result("конкрето", words: ["конкретно"], rule: .keep).word, nil)
    expectEqual(try result("конкрето", words: ["конкретно"], enabled: false).word, nil)
    expectEqual(try result("сдел", words: ["сделал"]).word, nil)
    expectEqual(try result(String(repeating: "м", count: 63), words: [String(repeating: "м", count: 64)]).word, String(repeating: "м", count: 64))
    expectEqual(try result(String(repeating: "м", count: 64), words: [String(repeating: "м", count: 65)]).word, nil)
    var foundInsertion = false
    let concrete = try strokes("конкрето")
    let unavailableInsertion = LayoutTypoFix.replacement(concrete, current: .russian, table: table, enabled: true, deadline: 1, now: { 0 }) { text, _ in
        if foundInsertion { return nil }
        if text == "каонкрето" { foundInsertion = true; return true }
        return false
    }
    check(foundInsertion && unavailableInsertion.strokes == nil)
    var insertionTime: TimeInterval = 0
    let expiredInsertion = LayoutTypoFix.replacement(concrete, current: .russian, table: table, enabled: true, deadline: 0.04, now: { insertionTime }) { text, _ in
        if text == "каонкрето" { insertionTime = 0.04; return true }
        return false
    }
    check(insertionTime == 0.04 && expiredInsertion.strokes == nil)
    let disabledInsertion = LayoutTypoFix.replacement(concrete, current: .russian, table: table, enabled: true, allowInsertion: false, deadline: 1, now: { 0 }) { text, _ in text == "конкретно" }
    check(disabledInsertion.strokes == nil)
    for word in ["мЕнб", "МЕнБ", "менб1", "/менб", "менб.ру", String(repeating: "м", count: 65)] {
        expectEqual(try result(word).word, nil)
    }
    let typo = try strokes("менб")
    let unavailable = LayoutTypoFix.replacement(typo, current: .russian, table: table, enabled: true, deadline: 1, now: { 0 }) { _, _ in nil }
    check(unavailable.strokes == nil)
    var calls = 0
    let partial = LayoutTypoFix.replacement(typo, current: .russian, table: table, enabled: true, deadline: 1, now: { 0 }) { word, _ in
        calls += 1
        return calls == 3 ? nil : word == "меню"
    }
    check(partial.strokes == nil)
    var now: TimeInterval = 0
    calls = 0
    let expired = LayoutTypoFix.replacement(typo, current: .russian, table: table, enabled: true, deadline: 0.04, now: { now }) { word, _ in
        calls += 1
        now = 0.04
        return word == "меню"
    }
    check(expired.strokes == nil)
    expectEqual(calls, 1)
    let alreadyExpired = LayoutTypoFix.replacement(typo, current: .russian, table: table, enabled: true, deadline: 0.04, now: { 0.04 }) { _, _ in check(false); return true }
    check(alreadyExpired.strokes == nil)
    let wrongLayout = try strokes("ghbdtn", .english)
    let layout = LayoutDecision.conversion(wrongLayout, current: .english, table: table) { text, language in text == "привет" && language == .russian }
    check(layout.reason != nil)
    let noTypo = LayoutTypoFix.replacement(wrongLayout, current: .english, table: table, enabled: true, layoutConverted: layout.reason != nil, deadline: 1, now: { 0 }) { _, _ in check(false); return true }
    check(noTypo.strokes == nil)
    expectEqual(table.string(wrongLayout, in: .russian), "привет")
    let russianLayout = try strokes("руддщ")
    let russianDecision = LayoutDecision.conversion(russianLayout, current: .russian, table: table) { text, language in text == "hello" && language == .english }
    check(russianDecision.reason != nil)
    let layoutFirst = LayoutTypoFix.replacement(russianLayout, current: .russian, table: table, enabled: true, layoutConverted: russianDecision.reason != nil, deadline: 1, now: { 0 }) { _, _ in check(false); return true }
    check(layoutFirst.strokes == nil)
    let caps = typo.map { LayoutStroke($0.code, capsLock: true) }
    let capsResult = LayoutTypoFix.replacement(caps, current: .russian, table: table, enabled: true, deadline: 1, now: { 0 }) { text, _ in text == "меню" }
    expectEqual(capsResult.strokes.map { table.string($0, in: .russian) }, "МЕНЮ")
    for (word, expected) in [("менб", "меню"), ("Менб", "Меню"), ("МЕНБ", "МЕНЮ"), ("конкрето", "конкретно"), ("Конкрето", "Конкретно"), ("КОНКРЕТО", "КОНКРЕТНО"), ("Длжно", "Должно")] {
        let original = try strokes(word)
        let fixed = try require(LayoutTypoFix.replacement(original, current: .russian, table: table, enabled: true, lexicon: try lexicon([expected.lowercased(): 20]), deadline: 1, now: { 0 }, known: { text, _ in text == expected.lowercased() }).strokes)
        for boundary in [LayoutStroke(49), LayoutStroke(36), LayoutStroke(48), try require(strokes(",").first)] {
            var state = LayoutTypingState(report: { _ in })
            for key in original { state.keyDown(key.code, flags: key.flags, table: table, language: .russian) }
            let learningInput = state.learningInput(current: .russian, table: table)?.ending(with: boundary, language: .russian, table: table)
            check(learningInput != nil, "learning input: \(word), boundary \(boundary.code)")
            guard let input = learningInput else { continue }
            let completed = try require(state.keyDown(boundary.code, flags: boundary.flags, table: table, language: .russian))
            var plan = state.correction(word: completed, boundary: LayoutReplayStroke(boundary, text: table.string([boundary], in: .russian)), now: 0)
            plan.fixTypo(with: fixed)
            if fixed.count != original.count, [36, 48].contains(boundary.code) {
                check(plan.typoWord == nil, "missing-letter correction does not change submitted input")
                continue
            }
            var visible = word
            var selections = 0
            check(plan.perform(table: table, target: .russian, select: { selections += 1; return false }, send: { item in
                if item.stroke.code == 51 { visible.removeLast() }
                else { visible += item.text ?? table.string([item.stroke], in: .russian) }
                return true
            }))
            let sign = table.string([boundary], in: .russian)
            visible += sign
            expectEqual(selections, 0)
            expectEqual(visible, table.string(fixed, in: .russian) + sign)
            state.correctionCompleted(plan, from: .russian, table: table)
            if [36, 48].contains(boundary.code) {
                check(state.manualReplacement(current: .russian, table: table) == nil)
                continue
            }
            var option = OptionGesture()
            check(!option.flags(option: true, other: false))
            check(option.flags(option: false, other: false))
            let undo = try require(state.manualReplacement(current: .russian, table: table))
            check(undo.undoesTypo)
            check(undo.perform(table: table, select: { _ in selections += 1; return false }, send: { stroke in
                if stroke.code == 51 { visible.removeLast() }
                else { visible += table.string([stroke], in: .russian) }
                return true
            }, sendText: { _, text in visible += text; return true }))
            expectEqual(visible, word + sign)
            expectEqual(selections, 0)
            for queued in try strokes("хъжб") {
                var replay = LayoutBoundaryReplay()
                var item = LayoutReplayStroke(queued)
                if let language = undo.retypingLanguage {
                    for closing in undo.tail { _ = replay.rendered(closing, table: table, target: language) }
                    item = replay.rendered(item, table: table, target: language)
                }
                expectEqual(item.text ?? table.string([item.stroke], in: .russian), table.string([queued], in: .russian))
            }
            state.manualCompleted(undo, table: table)
            let date = Date(timeIntervalSince1970: 0)
            let vocabularyDefaults = LayoutTokenDefaults()
            let vocabulary = LayoutVocabulary(defaults: vocabularyDefaults, now: { date })
            let learning = LayoutLearning(vocabulary: vocabulary, report: { _ in })
            learning.automatic(word: input.word, language: .russian, tokenLength: input.tokenLength, separated: input.separated, typo: true)
            learning.undoTypo()
            expectEqual(vocabulary.action(for: word), .keep)
            vocabulary.flush()
            let restarted = LayoutVocabulary(defaults: vocabularyDefaults, now: { date.addingTimeInterval(31 * 86400) })
            expectEqual(restarted.action(for: word), .keep)
            expectEqual(vocabulary.action(for: word), .keep)
            expectEqual(try result(word, rule: vocabulary.action(for: word)).word, nil)
        }
    }
}

private func layoutDurableTypoUndoChecks(table: LayoutTable) throws {
    let original = String(repeating: "м", count: 60) + "менб"
    let fixed = String(repeating: "м", count: 60) + "меню"
    for language in [LayoutLanguage.russian, .english] {
        let word = try require(table.strokes(for: original, in: .russian))
        let replacement = try require(LayoutTypoFix.replacement(word, current: .russian, table: table, enabled: true, deadline: 1, now: { 0 }, known: { text, _ in text == fixed }).strokes)
        var state = LayoutTypingState(report: { _ in })
        for stroke in word { state.keyDown(stroke.code, flags: stroke.flags, table: table, language: language) }
        let boundary = LayoutStroke(49)
        _ = state.keyDown(boundary.code, flags: [], table: table, language: language)
        var plan = LayoutCorrection(word: word, boundary: LayoutReplayStroke(boundary), now: 0)
        plan.fixTypo(with: replacement, language: language == .english ? .russian : nil)
        state.correctionCompleted(plan, from: language, table: table)
        check(try require(state.manualReplacement(current: .russian, table: table)).undoesTypo)
        let defaults = LayoutTokenDefaults()
        let vocabulary = LayoutVocabulary(defaults: defaults)
        let learning = LayoutLearning(vocabulary: vocabulary, report: { _ in })
        let source = table.string(plan.word, in: language)
        learning.automatic(word: source, language: language, typo: true)
        learning.undoTypo()
        expectEqual(vocabulary.action(for: source), .keep)
        expectEqual(vocabulary.rules.first?.source, .manual)
        vocabulary.flush()
        struct Saved: Encodable { let rules: [String: LayoutRule] }
        var rules = Dictionary(uniqueKeysWithValues: vocabulary.rules.map { (LayoutVocabulary.key($0.word), $0) })
        for index in 0...2000 {
            let word = "давление\(index)"
            let data = try JSONSerialization.data(withJSONObject: ["word": word, "action": "keep", "source": "learned", "confirmations": 2, "date": Date.distantFuture.timeIntervalSinceReferenceDate])
            rules[word] = try JSONDecoder().decode(LayoutRule.self, from: data)
        }
        defaults.set(try JSONEncoder().encode(Saved(rules: rules)), forKey: "layoutVocabulary")
        let restarted = LayoutVocabulary(defaults: defaults)
        expectEqual(restarted.action(for: source), .keep)
        expectEqual(restarted.rules.filter { $0.source == .learned }.count, 2000)
    }
}
