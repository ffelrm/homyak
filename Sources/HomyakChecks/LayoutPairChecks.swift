import AppKit
import LayoutModule
import HomyakCore

func layoutPairChecks(table: LayoutTable) throws {
    try layoutPairContextChecks(table: table)
    func known(_ text: String, _ language: LayoutLanguage) -> Bool {
        (language == .english ? ["vs", "python", "here", "hello"] : ["мы", "а", "руку", "привет"]).contains(text.lowercased())
    }
    for (input, output) in [("vs", "мы"), ("Vs", "Мы"), ("VS", "МЫ")] {
        let empty = LayoutTokenFixture(table: table, language: .english)
        empty.known = known
        try empty.type(input + " ")
        expectEqual(empty.text, output + " ")
        check(empty.reason == .pairList)
    }
    let russian = LayoutTokenFixture(table: table, language: .russian)
    russian.known = known
    try russian.type("а ")
    russian.language = .english
    try russian.type("vs ")
    expectEqual(russian.text, "а мы ")
    let english = LayoutTokenFixture(table: table, language: .english)
    english.known = known
    try english.type("Python vs ")
    expectEqual(english.text, "Python vs ")
    check(english.reason == nil)
    let paragraph = LayoutTokenFixture(table: table, language: .english)
    paragraph.known = { _, _ in true }
    let introduction = String(repeating: "the english paragraph continues ", count: 20)
    try paragraph.type(introduction + "Python vs ")
    check(paragraph.state.overflowed)
    expectEqual(paragraph.text, introduction + "Python vs ")
    check(paragraph.reason == nil)
    let longRussian = LayoutTokenFixture(table: table, language: .russian)
    longRussian.known = { _, _ in true }
    let russianIntroduction = String(repeating: "русский абзац продолжается ", count: 30)
    try longRussian.type(russianIntroduction)
    check(longRussian.state.overflowed)
    longRussian.language = .english
    try longRussian.type("vs ")
    expectEqual(longRussian.text, russianIntroduction + "мы ")
    check(longRussian.reason == .pairList)
    for undo in [false, true] {
        let corrected = LayoutTokenFixture(table: table, language: .english)
        corrected.known = known
        try corrected.type(introduction + "ghbdtn ")
        expectEqual(corrected.text, introduction + "привет ")
        if undo { try corrected.option() }
        corrected.language = .english
        try corrected.type("vs ")
        expectEqual(corrected.text, introduction + (undo ? "ghbdtn vs " : "привет мы "))
    }
    let protectedWords: [(LayoutLanguage, [String])] = [
        (.english, ["ru", "cv", "df", "r,", "v,", "vv", "re,", "e[f", "[ti", "here", "cbc", "dfu", "jdf", "nd", "ve"]),
        (.russian, ["шт", "ин", "руку", "ща", "ку", "пи", "ль", "иге", "туче", "лун"])
    ]
    for (language, words) in protectedWords {
        for word in words {
            for context in [false, true] {
                let protected = LayoutTokenFixture(table: table, language: context ? .russian : language)
                protected.known = { _, _ in true }
                if context { try protected.type("а "); protected.language = language }
                try protected.type(word + " ")
                expectEqual(protected.text, (context ? "а " : "") + word + " ")
                check(protected.reason == nil)
            }
        }
    }
    let pairs = [("vs", "мы"), (",s", "бы"), ("pf", "за"), ("bp", "из"), ("b[", "их"), (";t", "же"), ("tot", "еще"), ("j,", "об"), ("dc.", "всю"), (",fu", "баг"), ("ye", "ну"), ("ofc", "щас"), ("ha", "рф"), ("yt", "не")]
    expectEqual(LayoutTerms.englishToRussianPairs, Dictionary(uniqueKeysWithValues: pairs))
    for (original, alternate) in pairs {
        let pair = LayoutTokenFixture(table: table, language: .english)
        pair.known = { _, _ in true }
        try pair.type(original + " ")
        expectEqual(pair.text, alternate + " ")
        check(pair.reason == .pairList)
        let reverse = LayoutTokenFixture(table: table, language: .russian)
        reverse.known = { _, _ in true }
        try reverse.type(alternate + " ")
        expectEqual(reverse.text, alternate + " ")
        check(reverse.reason == nil)
        let candidate = try require(LayoutDecision.candidate(try require(table.strokes(for: original, in: .english)), current: .english, table: table))
        check(candidate.conversionReason(previousContext: .language(.english), known: { _, _ in true }) == nil)
        check(candidate.conversionReason(previousContext: .language(.russian), known: { _, _ in true }) == .pairList)
        check(candidate.conversionReason(previousContext: .unknown, known: { _, _ in true }) == nil)
        check(candidate.conversionReason(rule: .convert, previousContext: .unknown, known: { _, _ in false }) == .knownWord)
        check(candidate.conversionReason(known: { _, language in language == .english }) == nil)
        check(candidate.conversionReason(known: { _, language in language == .russian }) == .knownWord)
    }
    for (original, alternate) in [(">km", "Юль"), (">k.", "Юлю"), (":t", "Же")] {
        let glued = LayoutTokenFixture(table: table, language: .english)
        glued.known = { text, language in language == .english || text == alternate.lowercased() }
        try glued.type(original + " ")
        expectEqual(glued.text, alternate + " ")
        check(glued.reason == .pairList, original)
        let strokes = try require(table.strokes(for: original, in: .english))
        func reason(_ context: LayoutWordContext, known: (String, LayoutLanguage) -> Bool = { _, _ in true }) -> LayoutCandidate.ConversionReason? {
            LayoutDecision.conversion(strokes, current: .english, table: table, previousContext: context, known: known).reason
        }
        check(reason(.empty) == .pairList, original)
        check(reason(.language(.russian)) == .pairList, original)
        check(reason(.language(.english)) == nil, original)
        check(reason(.unknown) == nil, original)
        check(reason(.empty) { _, language in language == .english } == nil, original)
    }
    for (original, capitalized) in [(">km", "Юль"), (":tyz", "Женя")] {
        let name = LayoutTokenFixture(table: table, language: .english)
        name.known = { text, language in language == .english || text == capitalized }
        try name.type(original + " ")
        expectEqual(name.text, capitalized + " ")
        check(name.reason == .pairList, original)
    }
    for (original, capitalized) in [("\"lbr", "Эдик"), ("\"vvf", "Эмма")] {
        let strokes = try require(table.strokes(for: original, in: .english))
        check(LayoutDecision.conversion(strokes, current: .english, table: table) { text, language in language == .russian && text == capitalized }.reason == .knownWord, original)
        expectEqual(table.convert(original, from: .english, keepQuotes: false), capitalized)
    }
    for (original, capitalized) in [("<a", "Бф"), ("{n", "Хт"), (">n", "Ют"), ("<th", "Бер"), ("}fdb", "Ъави")] {
        let strokes = try require(table.strokes(for: original, in: .english))
        check(LayoutDecision.conversion(strokes, current: .english, table: table) { text, _ in text == capitalized }.reason == nil, original)
    }
    for word in ["[the", "'the", ".km", ",in", "km", ">", ">1", "<s", "<br", "{p", "{b"] {
        guard let strokes = try? table.strokes(for: word, in: .english) else { continue }
        check(LayoutDecision.conversion(strokes, current: .english, table: table) { _, _ in true }.reason == nil, word)
    }
    let vocabulary = LayoutVocabulary(defaults: LayoutTokenDefaults())
    let seedFolder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: seedFolder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: seedFolder) }
    let seed = seedFolder.appendingPathComponent("seed.txt")
    try "не\n".write(to: seed, atomically: true, encoding: .utf8)
    var seedNow = Date(timeIntervalSince1970: 0)
    let seeded = LayoutVocabulary(defaults: LayoutTokenDefaults(), now: { seedNow })
    seeded.importSeed(url: seed)
    expectEqual(seeded.rule(for: "не")?.source, .dictionary)
    let yt = try require(table.strokes(for: "yt", in: .english))
    func ytReason(_ context: LayoutWordContext = .empty) -> LayoutCandidate.ConversionReason? {
        LayoutDecision.conversion(yt, current: .english, table: table, vocabulary: seeded, previousContext: context) { _, _ in true }.reason
    }
    check(ytReason() == .pairList)
    check(ytReason(.language(.russian)) == .pairList)
    check(ytReason(.language(.english)) == nil)
    check(ytReason(.unknown) == nil)
    seeded.add("не", action: .keep)
    check(ytReason() == nil, "manual target keep still blocks a pair")
    seeded.remove("не")
    _ = seeded.signal("не", action: .keep)
    seedNow += 601
    _ = seeded.signal("не", action: .keep)
    expectEqual(seeded.rule(for: "не")?.source, .learned)
    check(ytReason() == nil, "learned target keep still blocks a pair")
    seeded.remove("не")
    seeded.add("yt", action: .keep)
    check(ytReason() == nil, "source keep always blocks a pair")
    vocabulary.add("vs", action: .keep)
    let kept = LayoutTokenFixture(table: table, language: .english)
    kept.vocabulary = vocabulary
    kept.known = { _, _ in check(false, "keep bypasses pair list and dictionaries"); return true }
    try kept.type("vs ")
    expectEqual(kept.text, "vs ")
    vocabulary.remove("vs")
    vocabulary.add("vs", action: .convert)
    let forced = LayoutTokenFixture(table: table, language: .english)
    forced.vocabulary = vocabulary
    forced.known = known
    try forced.type("Python vs ")
    expectEqual(forced.text, "Python мы ")
    for (input, expected) in [("руддщ ", "hello vs "), ("ghbdtn ", "привет мы ")] {
        let corrected = LayoutTokenFixture(table: table, language: input == "руддщ " ? .russian : .english)
        corrected.known = known
        try corrected.type(input)
        corrected.language = .english
        try corrected.type("vs ")
        expectEqual(corrected.text, expected)
    }
    for separator in [" ", ", "] {
        let context = LayoutTokenFixture(table: table, language: .english)
        context.known = known
        try context.type("Python" + separator)
        context.state.reset()
        try context.type("vs ")
        expectEqual(context.text, "Python" + separator + "мы ")
    }
    for boundary: UInt16 in [49, 36, 48] {
        var state = LayoutTypingState()
        for stroke in try require(table.strokes(for: "Python vs", in: .english)) {
            state.keyDown(stroke.code, flags: stroke.flags, table: table, language: .english)
        }
        let word = try require(state.keyDown(boundary, flags: [], table: table, language: .english))
        var plan = LayoutCorrection(word: word, boundary: LayoutReplayStroke(LayoutStroke(boundary)), now: 0)
        expectEqual(state.previousWordContext(before: plan), .language(.english))
        if boundary == 49 {
            check(plan.release(now: 0.04))
            for stroke in try require(table.strokes(for: "а ", in: .russian)) {
                state.keyDown(stroke.code, flags: stroke.flags, table: table, language: .russian)
                plan.append(LayoutReplayStroke(stroke))
            }
            expectEqual(state.previousWordContext(before: plan), .language(.english))
        }
        state.reset()
        expectEqual(state.previousWordContext(before: plan), .unknown)
    }
    let vs = try require(table.strokes(for: "vs", in: .english))
    let space = LayoutStroke(49)
    let emptyPlan = LayoutCorrection(word: vs, boundary: LayoutReplayStroke(space), now: 0)
    var missing = LayoutTypingState()
    for stroke in try require(table.strokes(for: "Python ", in: .english)) {
        missing.keyDown(stroke, letter: table.isLetter(stroke))
    }
    for stroke in vs + [space] { missing.keyDown(stroke.code, flags: stroke.flags, table: table, language: .english) }
    expectEqual(missing.previousWordContext(before: emptyPlan), .unknown)
    let candidate = try require(LayoutDecision.candidate(vs, current: .english, table: table))
    check(!candidate.shouldConvert(previousContext: missing.previousWordContext(before: emptyPlan), known: { _, _ in true }))
    missing.reset()
    for stroke in vs + [space] { missing.keyDown(stroke.code, flags: stroke.flags, table: table, language: .english) }
    expectEqual(missing.previousWordContext(before: emptyPlan), .empty)
    check(candidate.shouldConvert(previousContext: missing.previousWordContext(before: emptyPlan), known: { _, _ in true }))
    for language: LayoutLanguage in [.english, .russian] {
        var state = LayoutTypingState()
        let word = language == .english ? "Python" : "Питон"
        for stroke in try require(table.strokes(for: word + String(repeating: "?", count: 1500), in: language)) {
            state.keyDown(stroke.code, flags: stroke.flags, table: table, language: language)
        }
        for stroke in vs + [space] { state.keyDown(stroke.code, flags: stroke.flags, table: table, language: .english) }
        expectEqual(state.previousWordContext(before: emptyPlan), .language(language))
    }
    var edited = LayoutTypingState()
    for stroke in try require(table.strokes(for: introduction + introduction, in: .english)) {
        edited.keyDown(stroke.code, flags: stroke.flags, table: table, language: .english)
    }
    let tail = try require(table.strokes(for: "русский ", in: .russian))
    for stroke in tail { edited.keyDown(stroke.code, flags: stroke.flags, table: table, language: .russian) }
    for _ in tail { edited.keyDown(51, flags: [], table: table, language: .russian) }
    for stroke in vs + [space] { edited.keyDown(stroke.code, flags: stroke.flags, table: table, language: .english) }
    expectEqual(edited.previousWordContext(before: emptyPlan), .language(.english))
    for _ in 0..<3000 { edited.keyDown(51, flags: [], table: table, language: .english) }
    for stroke in vs + [space] { edited.keyDown(stroke.code, flags: stroke.flags, table: table, language: .english) }
    expectEqual(edited.previousWordContext(before: emptyPlan), .unknown)
    check(!candidate.shouldConvert(previousContext: edited.previousWordContext(before: emptyPlan), known: { _, _ in true }))
    for _ in 0..<3000 { edited.keyDown(51, flags: [], table: table, language: .english) }
    for stroke in try require(table.strokes(for: "а ", in: .russian)) {
        edited.keyDown(stroke.code, flags: stroke.flags, table: table, language: .russian)
    }
    for stroke in vs + [space] { edited.keyDown(stroke.code, flags: stroke.flags, table: table, language: .english) }
    expectEqual(edited.previousWordContext(before: emptyPlan), .unknown)
    check(!candidate.shouldConvert(previousContext: edited.previousWordContext(before: emptyPlan), known: { _, _ in true }))
    for stroke in try require(table.strokes(for: "а ", in: .russian)) {
        edited.keyDown(stroke.code, flags: stroke.flags, table: table, language: .russian)
    }
    for stroke in vs + [space] { edited.keyDown(stroke.code, flags: stroke.flags, table: table, language: .english) }
    expectEqual(edited.previousWordContext(before: emptyPlan), .language(.russian))
    check(candidate.shouldConvert(previousContext: edited.previousWordContext(before: emptyPlan), known: { _, _ in true }))
    for language: LayoutLanguage in [.english, .russian] {
        for boundary: UInt16 in [49, 36, 48] {
            var state = LayoutTypingState()
            let prefix = String(repeating: language == .english ? "long english text " : "длинный русский текст ", count: 40)
            for stroke in try require(table.strokes(for: prefix, in: language)) {
                state.keyDown(stroke.code, flags: stroke.flags, table: table, language: language)
            }
            check(state.overflowed)
            for stroke in vs { state.keyDown(stroke.code, flags: stroke.flags, table: table, language: .english) }
            let completed = try require(state.keyDown(boundary, flags: [], table: table, language: .english))
            var plan = LayoutCorrection(word: completed, boundary: LayoutReplayStroke(LayoutStroke(boundary)), now: 0)
            expectEqual(state.previousWordContext(before: plan), .language(language))
            if boundary == 49 {
                check(plan.release(now: 0.04))
                for stroke in try require(table.strokes(for: "а ", in: .russian)) {
                    state.keyDown(stroke.code, flags: stroke.flags, table: table, language: .russian)
                    plan.append(LayoutReplayStroke(stroke))
                }
                expectEqual(state.previousWordContext(before: plan), .language(language))
            }
        }
    }
    var now = Date(timeIntervalSince1970: 1_000_000)
    let learnedBook = LayoutVocabulary(defaults: LayoutTokenDefaults(), now: { now })
    let learning = LayoutLearning(vocabulary: learnedBook, report: { _ in })
    for confirmation in 1...2 {
        let undo = LayoutTokenFixture(table: table, language: .english)
        undo.vocabulary = learnedBook
        undo.learning = learning
        undo.known = known
        try undo.type("vs ")
        expectEqual(undo.text, "мы ")
        try undo.option()
        expectEqual(undo.text, "vs ")
        try undo.type("x")
        if confirmation == 1 { now.addTimeInterval(601) }
    }
    expectEqual(learnedBook.action(for: "vs"), .keep)
    let learnedKeep = LayoutTokenFixture(table: table, language: .english)
    learnedKeep.vocabulary = learnedBook
    learnedKeep.known = known
    try learnedKeep.type("vs ")
    expectEqual(learnedKeep.text, "vs ")
    expectEqual(LayoutLogEvent.convertByPairList.rawValue, "convert by pair list")
}

private func layoutPairContextChecks(table: LayoutTable) throws {
    func known(_ text: String, _ language: LayoutLanguage) -> Bool {
        (language == .english ? ["tot", "vs", "python"] : ["еще", "мы", "привет"]).contains(text.lowercased())
    }
    let paused = LayoutTokenFixture(table: table, language: .english)
    paused.known = known
    try paused.type("ghbdtn ")
    expectEqual(paused.text, "привет ")
    paused.language = .english
    try paused.type("tot ")
    expectEqual(paused.text, "привет еще ")
    check(paused.reason == .pairList)

    for separated in [false, true] {
        let manual = LayoutTokenFixture(table: table, language: .english)
        manual.known = { _, _ in true }
        try manual.type("ghbdtn" + (separated ? " " : ""))
        try manual.option()
        if !separated { try manual.type(" ") }
        manual.known = known
        manual.language = .english
        try manual.type("tot ")
        expectEqual(manual.text, "привет еще ")
        check(manual.reason == .pairList)
    }
    let russian = LayoutTokenFixture(table: table, language: .russian)
    russian.known = known
    try russian.type("привет ")
    russian.language = .english
    try russian.type("tot ")
    expectEqual(russian.text, "привет еще ")
    check(russian.reason == .pairList)

    for reset in [LayoutLogEvent.appSwitch, .click, .enter] {
        let fresh = LayoutTokenFixture(table: table, language: .english)
        fresh.known = known
        try fresh.type("Python ")
        if reset == .enter { fresh.type(LayoutStroke(36)) }
        else { fresh.state.reset(); fresh.text = "" }
        let before = fresh.text
        try fresh.type("tot ")
        expectEqual(fresh.text, before + "еще ")
        check(fresh.reason == .pairList)
    }

    for late in [false, true] {
        var state = LayoutTypingState()
        let first = try require(table.strokes(for: "ghbdtn", in: .english))
        let boundary = LayoutReplayStroke(LayoutStroke(49), text: " ")
        for stroke in first + [boundary.stroke] {
            state.keyDown(stroke.code, flags: stroke.flags, table: table, language: .english)
        }
        var plan = state.correction(word: first, boundary: boundary, now: 0)
        let queued = try require(table.strokes(for: "tot", in: .english))
        if late {
            check(plan.release(now: 0.04))
            for stroke in queued {
                state.keyDown(stroke.code, flags: stroke.flags, table: table, language: .english)
                plan.append(LayoutReplayStroke(stroke))
            }
        }
        var visible = late ? "ghbdtn tot" : "ghbdtn"
        check(plan.perform(table: table, target: .russian, select: { true }, send: { item in
            if item.stroke.code == 51 { visible.removeLast() }
            else { visible += item.text ?? table.string([item.stroke], in: .russian) }
            return true
        }))
        state.correctionCompleted(plan, from: .english, table: table)
        if !late {
            var replay = LayoutBoundaryReplay()
            for item in [boundary] + queued.map({ LayoutReplayStroke($0) }) {
                let rendered = replay.rendered(item, table: table, target: .russian)
                visible += rendered.text ?? table.string([item.stroke], in: .russian)
                if item != boundary {
                    state.keyDown(item.stroke.code, flags: item.stroke.flags, table: table, language: .russian, literal: rendered.text)
                }
            }
        }
        let completed = try require(state.keyDown(49, flags: [], table: table, language: .russian))
        let next = state.correction(word: completed, boundary: boundary, now: 1)
        expectEqual(state.previousWordContext(before: next), .language(.russian))
        expectEqual(visible + " ", "привет еще ")
    }

    for context in [LayoutWordContext.empty, .language(.russian), .language(.english), .unknown] {
        for ending: UInt16 in [36, 48] {
            var state = LayoutTypingState()
            let prefix = context == .empty ? "" : (context == .language(.russian) ? "привет " : "Python ")
            for stroke in try require(table.strokes(for: prefix, in: context == .language(.russian) ? .russian : .english)) {
                if context == .unknown { state.keyDown(stroke, letter: table.isLetter(stroke)) }
                else { state.keyDown(stroke.code, flags: stroke.flags, table: table, language: context == .language(.russian) ? .russian : .english) }
            }
            var word: [LayoutStroke]?
            for stroke in try require(table.strokes(for: "tot ", in: .english)) {
                word = state.keyDown(stroke.code, flags: stroke.flags, table: table, language: .english)
            }
            let plan = state.correction(word: try require(word), boundary: LayoutReplayStroke(LayoutStroke(49)), now: 0)
            expectEqual(state.previousWordContext(before: plan), context)
            state.keyDown(ending, flags: [], table: table, language: .english)
            expectEqual(state.previousWordContext(before: plan), context)
            let decision = LayoutDecision.conversion(plan.word, current: .english, table: table, previousContext: state.previousWordContext(before: plan), known: known)
            if context == .empty || context == .language(.russian) {
                check(decision.reason == .pairList)
                check(decision.rejection == nil)
            } else {
                check(decision.reason == nil)
                expectEqual(decision.rejection, context == .language(.english) ? .pairListPreviousEnglish : .pairListUnknownContext)
            }
            let fresh = LayoutTokenFixture(table: table, language: .english)
            fresh.state = state
            fresh.known = known
            try fresh.type("tot ")
            expectEqual(fresh.text, "еще ")
        }
    }
    let tot = try require(table.strokes(for: "tot", in: .english))
    for context in [LayoutWordContext.language(.english), .unknown] {
        for suffix in ["", ",", "."] {
            let strokes = try require(table.strokes(for: "tot" + suffix, in: .english))
            let decision = LayoutDecision.conversion(strokes, current: .english, table: table, previousContext: context, known: known)
            check(decision.reason == (suffix == "," ? .letters : nil), "pair decision suffix \(suffix.debugDescription)")
            expectEqual(decision.rejection, suffix == "," ? nil : (context == .language(.english) ? .pairListPreviousEnglish : .pairListUnknownContext))
        }
        let vocabulary = LayoutVocabulary(defaults: LayoutTokenDefaults())
        for action in [LayoutRuleAction.keep, .convert] {
            vocabulary.add("tot", action: action)
            let decision = LayoutDecision.conversion(tot, current: .english, table: table, vocabulary: vocabulary, previousContext: context, known: { _, _ in check(false); return true })
            check(decision.reason == (action == .convert ? .knownWord : nil))
            check(decision.rejection == nil)
        }
        let unknownAlternate = LayoutDecision.conversion(tot, current: .english, table: table, previousContext: context, known: { _, language in language == .english })
        check(unknownAlternate.reason == nil)
        check(unknownAlternate.rejection == nil)
    }
    expectEqual(LayoutLogEvent.pairListPreviousEnglish.rawValue, "skip pair list: previous english")
    expectEqual(LayoutLogEvent.pairListUnknownContext.rawValue, "skip pair list: unknown context")
}
