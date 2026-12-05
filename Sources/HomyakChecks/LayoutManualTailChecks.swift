import AppKit
import LayoutModule
import HomyakCore

private final class ManualTailDefaults: UserDefaults {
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

func layoutManualTailChecks(table: LayoutTable) throws {
    func known(_ text: String, _ language: LayoutLanguage) -> Bool {
        language == .russian && ["привет", "хлеб"].contains(text.lowercased())
    }
    for (original, expected, source, dictionary): (String, String, LayoutLanguage, Bool) in [
        ("приветб", "привет,", .russian, true),
        ("приветю", "привет.", .russian, true),
        ("Приветб", "Привет,", .russian, true),
        ("ghbdtn,", "привет,", .english, true),
        ("хлеб", "[kt,", .russian, true),
        ("\"", "@", .russian, true),
        ("приветб", "ghbdtn,", .russian, false),
        ("ошибкаб", "jib,rf,", .russian, true),
        ("приветф", "ghbdtna", .russian, true),
        ("123приветб", "123ghbdtn,", .russian, true)
    ] {
        var state = LayoutTypingState()
        for stroke in try require(table.strokes(for: original, in: source)) {
            state.keyDown(stroke.code, flags: stroke.flags, table: table, language: source)
        }
        var language = source
        var visible = original
        let tailOnly = dictionary && original.lowercased().hasPrefix("привет") && ["б", "ю"].contains(String(original.suffix(1)))
        for text in [expected, original, expected, original] {
            let replacement = try require(state.manualReplacement(current: language, table: table, known: dictionary ? known : nil))
            var selections = 0
            var deletions = 0
            check(replacement.perform(table: table, select: { language = $0; selections += 1; return true }, send: { stroke in
                if stroke.code == 51 { visible.removeLast(); deletions += 1 }
                else { visible += table.string([stroke], in: language) }
                return true
            }, sendText: { _, text in visible += text; return true }))
            state.manualCompleted(replacement, table: table)
            check(visible == text, "manual \(original): expected \(text), got \(visible)")
            if tailOnly {
                expectEqual(language, source)
                expectEqual(selections, 0)
                expectEqual(deletions, 1)
                check(state.learningInput(current: language, table: table) == nil)
            }
        }
    }
    for (initial, source): (String, LayoutLanguage) in [("ghbdtn", .english), ("\"привет", .russian)] {
        var state = LayoutTypingState()
        var visible = initial
        var language = source
        func type(_ text: String) throws {
            for stroke in try require(table.strokes(for: text, in: language)) {
                state.keyDown(stroke.code, flags: stroke.flags, table: table, language: language)
            }
        }
        func toggle() throws {
            let replacement = try require(state.manualReplacement(current: language, table: table, known: known))
            check(replacement.perform(table: table, select: { language = $0; return true }, send: { stroke in
                if stroke.code == 51 { visible.removeLast() }
                return true
            }, sendText: { _, text in visible += text; return true }))
            state.manualCompleted(replacement, table: table)
        }
        try type(initial)
        if source == .english { try toggle() }
        try type("б")
        visible += "б"
        try toggle()
        expectEqual(visible, source == .english ? "привет," : "\"привет,")
        expectEqual(language, .russian)
        try toggle()
        expectEqual(visible, source == .english ? "приветб" : "\"приветб")
        try type("ф")
        check(state.manualReplacement(current: language, table: table, known: known)?.replacementText == nil)
        state.reset()
        check(state.manualReplacement(current: language, table: table, known: known) == nil)
    }
    for (original, word, action, dictionaryKnowsPrefix, expected): (String, String, LayoutRuleAction, Bool, String?) in [
        ("приветб", "приветб", .keep, true, nil), ("приветб", "приветб", .convert, true, nil),
        ("приветб", "привет", .keep, false, ","), ("приветб", "привет", .convert, true, nil),
        ("а1б", "а1", .keep, false, ",")
    ] {
        let vocabulary = LayoutVocabulary(defaults: ManualTailDefaults())
        vocabulary.add(word, action: action)
        var state = LayoutTypingState()
        for stroke in try require(table.strokes(for: original, in: .russian)) {
            state.keyDown(stroke.code, flags: stroke.flags, table: table, language: .russian)
        }
        let replacement = try require(state.manualReplacement(current: .russian, table: table, vocabulary: vocabulary, known: { dictionaryKnowsPrefix && known($0, $1) }))
        expectEqual(replacement.replacementText, expected)
        check(state.manualReplacement(current: .russian, table: table, vocabulary: vocabulary)?.replacementText == nil)
    }
}
