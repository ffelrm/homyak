import AppKit
import LayoutModule
import HomyakCore

func layoutEarlySwitchChecks(table: LayoutTable) throws {
    for russianID in [LayoutLanguage.russian.rawValue, "com.apple.keylayout.Russian"] {
        let table = try LayoutTable(russianSourceID: russianID)
        for (original, expected) in [("ырусыещзфдщм", "shecstopalov"), (table.convert("Shestopalov", from: .english), "Shestopalov")] {
            let fixture = LayoutTokenFixture(table: table, language: .russian)
            fixture.earlyEnabled = true
            try fixture.type(original)
            expectEqual(fixture.earlyLengths, [4])
            expectEqual(fixture.text, expected)
            expectEqual(fixture.language, .english)
            fixture.known = { _, _ in check(false, "early word must skip boundary dictionary"); return false }
            try fixture.type(" ")
            expectEqual(fixture.text, expected + " ")
            try fixture.option()
            expectEqual(fixture.text, original + " ")
            expectEqual(fixture.language, .russian)
        }
        let reverse = LayoutTokenFixture(table: table, language: .english)
        reverse.earlyEnabled = true
        try reverse.type("ghbdtn")
        expectEqual(reverse.earlyLengths, [4])
        expectEqual(reverse.text, "привет")
        try reverse.option()
        expectEqual(reverse.text, "ghbdtn")
        expectEqual(reverse.language, .english)
    }
    let candidate = try require(LayoutEarlySwitch.candidate(try require(table.strokes(for: "ырус", in: .russian)), current: .russian, table: table))
    check(LayoutEarlySwitch.permits(candidate, veto: .unavailable))
    check(LayoutEarlySwitch.permits(candidate, veto: .clear))
    check(!LayoutEarlySwitch.permits(candidate, veto: .word))
    check(LayoutEarlySwitch.veto(nil) == .unavailable)
    check(LayoutEarlySwitch.veto([]) == .clear)
    check(LayoutEarlySwitch.veto(["completion"]) == .word)
    for language in LayoutLanguage.allCases {
        let words = language == .english ? ["hello", "world", "correct", "application", "password", "Python", "dictionary"] : ["привет", "правильно", "словарь", "пароль", "приложение", "русский", "хорошо"]
        for word in words {
            let fixture = LayoutTokenFixture(table: table, language: language)
            fixture.earlyEnabled = true
            try fixture.type(word)
            expectEqual(fixture.text, word)
            check(fixture.earlyLengths.isEmpty)
        }
    }
    for flag in 0..<4 {
        let fixture = LayoutTokenFixture(table: table, language: .russian)
        fixture.earlyEnabled = true
        fixture.secure = flag == 0
        fixture.excluded = flag == 1
        fixture.auto = flag != 2
        fixture.earlyVeto = flag == 3 ? .word : .unavailable
        try fixture.type("ырусыещзфдщм")
        expectEqual(fixture.text, "ырусыещзфдщм")
        check(fixture.earlyLengths.isEmpty)
    }
    for word in ["1ырус", "!ырус", "\"ырус", "ы1рус", "ырус1"] {
        let strokes = try require(table.strokes(for: word, in: .russian))
        check(LayoutEarlySwitch.candidate(strokes, current: .russian, table: table) == nil)
    }
    for original in ["1ырусыещзфдщм", "!ырусыещзфдщм", ".ырусыещзфдщм", "\"ырусыещзфдщм"] {
        let fixture = LayoutTokenFixture(table: table, language: .russian)
        fixture.earlyEnabled = true
        try fixture.type(original)
        check(fixture.earlyLengths.isEmpty)
        expectEqual(fixture.text, original)
    }
    let book = LayoutVocabulary(defaults: LayoutTokenDefaults())
    book.add("ырус", action: .keep)
    for word in ["ырус", "ырусыещзфдщм"] {
        check(LayoutEarlySwitch.candidate(try require(table.strokes(for: word, in: .russian)), current: .russian, table: table, vocabulary: book) == nil)
    }
    let fullRule = LayoutVocabulary(defaults: LayoutTokenDefaults())
    fullRule.add("ырусыещзфдщм", action: .keep)
    let fullKept = LayoutTokenFixture(table: table, language: .russian)
    fullKept.earlyEnabled = true
    fullKept.vocabulary = fullRule
    try fullKept.type("ырусыещзфдщм")
    check(fullKept.earlyLengths.isEmpty)
    expectEqual(fullKept.text, "ырусыещзфдщм")
    var date = Date(timeIntervalSince1970: 1_000_000)
    let learned = LayoutVocabulary(defaults: LayoutTokenDefaults(), now: { date })
    for _ in 0..<2 {
        let fixture = LayoutTokenFixture(table: table, language: .russian)
        fixture.earlyEnabled = true
        fixture.vocabulary = learned
        fixture.learning = LayoutLearning(vocabulary: learned, report: { _ in })
        try fixture.type("ырусыещзфдщм")
        expectEqual(fixture.state.earlyPrefix, "ырус")
        try fixture.option()
        expectEqual(fixture.text, "ырусыещзфдщм")
        try fixture.type(" а")
        date.addTimeInterval(601)
    }
    expectEqual(learned.action(for: "ырус"), .keep)
    check(learned.action(for: "ырусыещзфдщм") == nil)
    let suppressed = LayoutTokenFixture(table: table, language: .russian)
    suppressed.earlyEnabled = true
    suppressed.vocabulary = learned
    try suppressed.type("ырусыещзфдщм")
    check(suppressed.earlyLengths.isEmpty)
    let immediate = LayoutTokenFixture(table: table, language: .russian)
    immediate.earlyEnabled = true
    try immediate.type("ырус")
    try immediate.option()
    expectEqual(immediate.text, "ырус")
    let context = LayoutTokenFixture(table: table, language: .english)
    context.earlyEnabled = true
    try context.type("ghbdtn ")
    context.language = .english
    context.known = { text, language in text == "tot" && language == .english || text == "еще" && language == .russian }
    try context.type("tot ")
    expectEqual(context.text, "привет еще ")
    try layoutEarlyQueueChecks(table: table)
    expectEqual(LayoutLogEvent.earlySwitch.rawValue, "early switch")
}

private func layoutEarlyQueueChecks(table: LayoutTable) throws {
    let target = LayoutEventTarget(pid: 100, generation: 1)
    for (language, prefix, tails) in [(LayoutLanguage.english, "ghbd", [",tn ", ".tn ", ";tn ", "'nj ", "[tn ", "]tn ", "`tn ", "/ ", "\" "]), (.russian, "ырус", ["ыещзфдщм ", "ыещзфдщм, "])] {
        let strokes = try require(table.strokes(for: prefix, in: language))
        for tail in tails {
            let fixture = LayoutTokenFixture(table: table, language: language)
            try fixture.type(String(prefix.dropLast()))
            let trigger = try require(strokes.last)
            fixture.state.keyDown(trigger.code, flags: trigger.flags, table: table, language: language)
            var queue = LayoutEventQueue<CGEvent>()
            let operation = queue.begin(target: target, trigger: try require(LayoutReplayStroke(trigger).event(keyDown: true)))
            for stroke in try require(table.strokes(for: tail, in: language)) {
                for down in [true, false] {
                    check(queue.append(try require(LayoutReplayStroke(stroke).event(keyDown: down))))
                }
            }
            let plan = LayoutCorrection(word: Array(strokes.dropLast()), boundary: LayoutReplayStroke(trigger), now: 0)
            check(plan.perform(table: table, target: language.other, select: { fixture.language = language.other; return true }, send: { item in
                if item.stroke.code == 51 { fixture.text.removeLast() }
                else { fixture.text += item.text ?? table.string([item.stroke], in: language.other) }
                return true
            }))
            check(queue.takeTrigger(operation: operation, current: target) != nil)
            fixture.text += table.string([trigger], in: language.other)
            fixture.state.earlyCompleted(prefix, from: language, table: table)
            fixture.earlyEnabled = true
            let batch = try require(queue.finishProcessed(operation: operation, current: target))
            check(batch.trigger == nil)
            for event in batch.events {
                let stroke = LayoutStroke(UInt16(event.getIntegerValueField(.keyboardEventKeycode)), flags: event.flags).preservingQuote(table: table, language: language, enabled: true)
                let literal = table.isBoundary(stroke) || stroke.keepsQuote ? table.string([stroke], in: language) : nil
                let rendered = LayoutEarlySwitch.rendered(LayoutReplayStroke(stroke, text: literal), table: table, target: language.other)
                expectEqual(rendered.text, table.string([stroke], in: language.other))
                if event.type == .keyDown { fixture.type(stroke) }
            }
            expectEqual(fixture.text, table.convert(prefix + tail, from: language))
            try fixture.option()
            expectEqual(fixture.text, prefix + tail)
            expectEqual(fixture.language, language)
        }
        var plan = LayoutCorrection(word: Array(strokes.dropLast()), boundary: LayoutReplayStroke(try require(strokes.last)), now: 0)
        var queue = LayoutEventQueue<LayoutStroke>()
        let operation = queue.begin(target: target, trigger: try require(strokes.last))
        let tail = try require(table.strokes(for: tails[0], in: language))
        for stroke in tail { check(queue.append(stroke)) }
        check(plan.release(now: 0.04))
        let batch = try require(queue.finishProcessed(operation: operation, current: target))
        let replayed = Array(strokes.dropLast()) + [try require(batch.trigger)] + batch.events
        expectEqual(table.string(replayed, in: language), prefix + tails[0])
        check(queue.finish(operation: operation, current: target) == nil)
    }
}

func layoutEarlySwitchBenchmark(live: Bool) throws {
    let samplesURL = URL(fileURLWithPath: ".build/early-switch-samples.json")
    let samples = try JSONDecoder().decode([String: [String]].self, from: Data(contentsOf: samplesURL))
    let table = try LayoutTable()
    let alphabets: [LayoutLanguage: String] = [.english: "abcdefghijklmnopqrstuvwxyz", .russian: "абвгдеёжзийклмнопрстуфхцчшщъыьэюя"]
    var report: [String: Any] = ["live_requested": live, "dictionary_veto": live ? "NSSpellChecker; nil uses stricter thresholds" : "not queried; no-veto audit of both thresholds"]
    var lookups = 0, unavailable = 0, vetoed = 0
    for available in live ? [true] : [false, true] {
        var groups: [String: Any] = [:]
        for name in ["english", "russian", "frequent_english", "frequent_russian", "heldout_english", "heldout_russian"] {
            let language: LayoutLanguage = name.hasSuffix("english") ? .english : .russian
            let map = Dictionary(uniqueKeysWithValues: alphabets[language]!.map { ($0, table.convert(String($0), from: language)) })
            let words = samples[name] ?? []
            var hits: [String] = [], prefixes = 0
            for word in words {
                let letters = Array(word)
                guard letters.count >= 4 else { continue }
                var hit = false
                for length in 4...min(64, letters.count) {
                    prefixes += 1
                    let prefix = String(letters.prefix(length))
                    let alternate = letters.prefix(length).map { map[$0] ?? String($0) }.joined()
                    guard LayoutLetters.shouldSwitchEarly(original: prefix, alternate: alternate, language: language, dictionaryAvailable: available) else { continue }
                    if live {
                        lookups += 1
                        let partial = prefix.lowercased()
                        let completions = NSSpellChecker.shared.completions(forPartialWordRange: NSRange(location: 0, length: partial.utf16.count), in: partial, language: language.dictionary, inSpellDocumentWithTag: 0)
                        let veto = LayoutEarlySwitch.veto(completions)
                        if veto == .unavailable { unavailable += 1 }
                        if veto == .word { vetoed += 1 }
                        let strokes = try require(table.strokes(for: prefix, in: language))
                        guard let candidate = LayoutEarlySwitch.candidate(strokes, current: language, table: table), LayoutEarlySwitch.permits(candidate, veto: veto) else { continue }
                    }
                    hit = true
                }
                if hit { hits.append(word) }
            }
            groups[name] = ["words": words.count, "prefixes": prefixes, "false_switches": hits.count, "percent": Double(hits.count) * 100 / Double(max(1, words.count)), "hits": hits]
        }
        report[live ? "production_with_veto" : (available ? "raw_clear_threshold" : "raw_unavailable_threshold")] = groups
    }
    var examples: [[String: Any]] = []
    for original in ["ырусыещзфдщм", table.convert("Shestopalov", from: .english), "ghbdtn"] {
        let language: LayoutLanguage = original == "ghbdtn" ? .english : .russian
        var first: Int? = nil
        for length in 4...original.count {
            let prefix = String(original.prefix(length))
            let strokes = try require(table.strokes(for: prefix, in: language))
            guard let candidate = LayoutEarlySwitch.candidate(strokes, current: language, table: table) else { continue }
            var veto: LayoutEarlySwitch.Veto = .unavailable
            if live {
                lookups += 1
                let partial = prefix.lowercased()
                let completions = NSSpellChecker.shared.completions(forPartialWordRange: NSRange(location: 0, length: partial.utf16.count), in: partial, language: language.dictionary, inSpellDocumentWithTag: 0)
                veto = LayoutEarlySwitch.veto(completions)
                if veto == .unavailable { unavailable += 1 }
                if veto == .word { vetoed += 1 }
            }
            if LayoutEarlySwitch.permits(candidate, veto: veto) { first = length; break }
        }
        examples.append(["input": original, "converted": table.convert(original, from: language), "first_switch": first.map { $0 as Any } ?? NSNull()])
    }
    report["examples"] = examples
    report["dictionary_calls"] = lookups
    report["dictionary_unavailable"] = unavailable
    report["dictionary_vetoed"] = vetoed
    report["thresholds"] = ["minimum_prefix": 4, "maximum_prefix": 64, "source_start_trigram_count": 0, "clear": ["target_start": 5, "target_bigram": 2, "target_mean": -7.0, "margin": 1.0], "unavailable": ["target_start": 10, "target_bigram": 5, "target_mean": -6.5, "margin": 1.25]] as [String: Any]
    print(String(decoding: try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]), as: UTF8.self))
}
