import AppKit
import Carbon.HIToolbox
import HomyakCore

public enum LayoutLanguage: String, CaseIterable {
    case russian = "com.apple.keylayout.RussianWin"
    case english = "com.apple.keylayout.ABC"
    public var other: Self { self == .russian ? .english : .russian }
    public var dictionary: String { self == .russian ? "ru" : "en" }
}

public enum LayoutWordContext: Equatable {
    case empty, language(LayoutLanguage), unknown
    var permitsPairConversion: Bool { self == .empty || self == .language(.russian) }
}

public struct LayoutStroke: Equatable {
    public let code: UInt16
    public let shift: Bool
    public let capsLock: Bool
    public private(set) var keepsQuote = false
    public init(_ code: UInt16, shift: Bool = false, capsLock: Bool = false) { self.code = code; self.shift = shift; self.capsLock = capsLock }
    public init(_ code: UInt16, flags: CGEventFlags) {
        self.init(code, shift: flags.contains(.maskShift), capsLock: flags.contains(.maskAlphaShift))
    }
    public var flags: CGEventFlags {
        var result: CGEventFlags = []
        if shift { result.insert(.maskShift) }
        if capsLock { result.insert(.maskAlphaShift) }
        return result
    }
    public func preservingQuote(table: LayoutTable, language: LayoutLanguage, enabled: Bool, literal: String? = nil) -> Self {
        var result = self
        result.keepsQuote = enabled && (literal ?? table.string([self], in: language)) == "\""
        return result
    }
}

public final class LayoutTable {
    private var sources: [LayoutLanguage: TISInputSource] = [:]
    public private(set) var sourceIDs: [LayoutLanguage: String] = [:]
    private var reverse: [LayoutLanguage: [String: LayoutStroke]] = [:]
    private var characters: [LayoutLanguage: [LayoutStrokeKey: String]] = [:]
    private struct LayoutStrokeKey: Hashable { let code: UInt16; let shift: Bool; var capsLock = false }
    public init(russianSourceID: String = LayoutLanguage.russian.rawValue, englishSourceID: String = LayoutLanguage.english.rawValue) throws {
        for language in LayoutLanguage.allCases {
            let sourceID = language == .russian ? russianSourceID : englishSourceID
            guard let source = LayoutKeyboardSources.source(sourceID),
                  let data = LayoutKeyboardData(source) else {
                throw NSError(domain: "LayoutModule", code: 1, userInfo: [NSLocalizedDescriptionKey: "Нет раскладки \(sourceID)"])
            }
            sources[language] = source
            sourceIDs[language] = sourceID
            for code in UInt16(0)..<128 {
                for shift in [false, true] {
                    for capsLock in [false, true] {
                        if let text = data.string(code: code, shift: shift, capsLock: capsLock) {
                            characters[language, default: [:]][LayoutStrokeKey(code: code, shift: shift, capsLock: capsLock)] = text
                        }
                    }
                }
            }
            for code in UInt16(0)..<128 {
                for shift in [false, true] {
                    let key = LayoutStrokeKey(code: code, shift: shift)
                    if let text = characters[language]?[key], reverse[language]?[text] == nil {
                        reverse[language, default: [:]][text] = LayoutStroke(code, shift: shift)
                    }
                }
            }
        }
    }
    public static func enabled() throws -> LayoutTable? {
        guard Thread.isMainThread else { return nil }
        let catalog = LayoutKeyboardSources.shared
        _ = catalog.current(refresh: true)
        guard let russian = catalog.target(.russian), let english = catalog.target(.english) else { return nil }
        return try LayoutTable(russianSourceID: russian, englishSourceID: english)
    }
    public func string(_ strokes: [LayoutStroke], in language: LayoutLanguage) -> String {
        strokes.map { $0.keepsQuote ? "\"" : (characters[language]?[LayoutStrokeKey(code: $0.code, shift: $0.shift, capsLock: $0.capsLock)] ?? "") }.joined()
    }
    public func isLetter(_ stroke: LayoutStroke) -> Bool {
        LayoutLanguage.allCases.contains { language in
            let text = string([stroke], in: language)
            return !text.isEmpty && text.unicodeScalars.allSatisfy { CharacterSet.letters.contains($0) }
        }
    }
    public func isBoundary(_ stroke: LayoutStroke) -> Bool {
        !stroke.keepsQuote && !isLetter(stroke) && isText(stroke) && LayoutLanguage.allCases.allSatisfy { language in
            string([stroke], in: language).unicodeScalars.allSatisfy { CharacterSet.punctuationCharacters.contains($0) || CharacterSet.symbols.contains($0) }
        }
    }
    public func isDigit(_ stroke: LayoutStroke) -> Bool {
        guard !stroke.shift else { return false }
        let text = string([stroke], in: .english)
        return text.utf8.count == 1 && text.utf8.allSatisfy { (48...57).contains($0) } && string([stroke], in: .russian) == text
    }
    public func isText(_ stroke: LayoutStroke) -> Bool {
        LayoutLanguage.allCases.allSatisfy {
            let text = string([stroke], in: $0)
            return text.count == 1 && text.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) }
        }
    }
    public func strokes(for text: String, in language: LayoutLanguage) -> [LayoutStroke]? {
        var result: [LayoutStroke] = []
        for character in text {
            guard let stroke = reverse[language]?[String(character)] else { return nil }
            result.append(stroke)
        }
        return result
    }
    public func convert(_ text: String, from language: LayoutLanguage, keepQuotes: Bool = true) -> String {
        text.map { character in
            if keepQuotes && character == "\"" { return "\"" }
            guard let strokes = strokes(for: String(character), in: language) else { return String(character) }
            let converted = string(strokes, in: language.other)
            return converted.isEmpty ? String(character) : converted
        }.joined()
    }
    public func convertSelection(_ text: String, keepQuotes: Bool = true) -> (text: String, target: LayoutLanguage) {
        let quotesOnly = keepQuotes && !text.isEmpty && text.allSatisfy { $0 == "\"" }
        let language: LayoutLanguage = quotesOnly || text.unicodeScalars.contains { (0x0400...0x04FF).contains($0.value) } ? .russian : .english
        return (convert(text, from: language, keepQuotes: keepQuotes && !quotesOnly), language.other)
    }
    func language(for event: CGEvent) -> LayoutLanguage? {
        guard event.type == .keyDown, !LayoutModule.isOwnEvent(event),
              event.getIntegerValueField(.eventSourceStateID) == Int64(CGEventSourceStateID.hidSystemState.rawValue),
              event.getIntegerValueField(.eventSourceUnixProcessID) == 0,
              event.flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskSecondaryFn]).isEmpty else { return nil }
        var units = [UInt16](repeating: 0, count: 8)
        var count = 0
        event.keyboardGetUnicodeString(maxStringLength: units.count, actualStringLength: &count, unicodeString: &units)
        guard count > 0, count <= units.count else { return nil }
        let text = String(decoding: units.prefix(count), as: UTF16.self)
        guard text.count == 1 else { return nil }
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        guard code >= 0, code < 128 else { return nil }
        let stroke = LayoutStroke(UInt16(code), flags: event.flags)
        guard isLetter(stroke) else { return nil }
        let matches = LayoutLanguage.allCases.filter { string([stroke], in: $0) == text }
        return matches.count == 1 ? matches.first : nil
    }
    public static func current() -> LayoutLanguage? {
        guard Thread.isMainThread else { return LayoutCurrentSource.shared.value }
        return LayoutCurrentSource.shared.read(systemCurrent)
    }
    static func current(for event: CGEvent, table: LayoutTable) -> (language: LayoutLanguage?, origin: LayoutSourceOrigin) {
        _ = current()
        return LayoutCurrentSource.shared.observeTyping(event, table: table)
    }
    static func sourceChanged() -> LayoutLanguage? {
        guard Thread.isMainThread else { return LayoutCurrentSource.shared.value }
        _ = LayoutKeyboardSources.shared.current(refresh: true)
        return LayoutCurrentSource.shared.observe(systemCurrent())
    }
    private static func systemCurrent() -> LayoutLanguage? {
        LayoutKeyboardSources.shared.current()
    }
    public func prepareSelection(_ language: LayoutLanguage) -> (() -> Bool)? {
        guard Thread.isMainThread, let source = sources[language], let id = sourceIDs[language] else { return nil }
        let catalog = LayoutKeyboardSources.shared
        _ = catalog.current(refresh: true)
        guard LayoutLanguage.allCases.allSatisfy({ catalog.target($0) == sourceIDs[$0] }) else { return nil }
        return {
            guard Thread.isMainThread else { return false }
            return LayoutCurrentSource.shared.select(language) {
                guard TISSelectInputSource(source) == noErr else { return false }
                catalog.observe(id)
                return true
            }
        }
    }
    @discardableResult public func select(_ language: LayoutLanguage) -> Bool {
        prepareSelection(language)?() ?? false
    }
}

public struct LayoutSourceState {
    public private(set) var value: LayoutLanguage?
    public private(set) var expected: LayoutLanguage?
    public private(set) var origin: LayoutSourceOrigin = .tisRead
    private var previous: LayoutLanguage?
    private var deadline: TimeInterval = 0
    private let now: () -> TimeInterval
    public init(now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) { self.now = now }
    public mutating func selected(_ language: LayoutLanguage) {
        guard language != value else { return }
        previous = value
        value = language
        expected = language
        origin = .own
        deadline = now() + 0.3
    }
    public mutating func read(_ observed: LayoutLanguage?) -> LayoutLanguage? {
        if expected != nil, observed == previous, now() < deadline { return value }
        if observed != value { origin = .tisRead }
        value = observed
        expected = nil
        previous = nil
        return value
    }
    public mutating func observe(_ observed: LayoutLanguage?, via origin: LayoutSourceOrigin = .tis) -> LayoutLanguage? {
        self.origin = origin
        value = observed
        expected = nil
        previous = nil
        return value
    }
    public mutating func observeTyping(_ event: CGEvent, table: LayoutTable) -> LayoutLanguage? {
        guard value != nil, let language = table.language(for: event), language != value else { return value }
        return observe(language, via: .unicode)
    }
}

public final class LayoutCurrentSource: @unchecked Sendable {
    public static let shared = LayoutCurrentSource()
    private let lock = NSRecursiveLock()
    private var state = LayoutSourceState()
    public var value: LayoutLanguage? { lock.lock(); defer { lock.unlock() }; return state.value }
    var origin: LayoutSourceOrigin { lock.lock(); defer { lock.unlock() }; return state.origin }
    func read(_ query: () -> LayoutLanguage?) -> LayoutLanguage? {
        lock.lock(); defer { lock.unlock() }
        return state.read(query())
    }
    func observe(_ language: LayoutLanguage?) -> LayoutLanguage? {
        lock.lock(); defer { lock.unlock() }
        return state.observe(language)
    }
    func observeTyping(_ event: CGEvent, table: LayoutTable) -> (language: LayoutLanguage?, origin: LayoutSourceOrigin) {
        lock.lock(); defer { lock.unlock() }
        let language = state.observeTyping(event, table: table)
        return (language, state.origin)
    }
    func select(_ language: LayoutLanguage, perform: () -> Bool) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let previous = state
        state.selected(language)
        guard perform() else { state = previous; return false }
        return true
    }
}

public enum LayoutDecision {
    public struct Result {
        public let reason: LayoutCandidate.ConversionReason?
        public let suffix: [LayoutReplayStroke]
        public let rejection: LayoutLogEvent?
        public let typo: [LayoutStroke]?
        public let typoLanguage: LayoutLanguage?
        init(_ reason: LayoutCandidate.ConversionReason? = nil, suffix: [LayoutReplayStroke] = [], rejection: LayoutLogEvent? = nil, typo: [LayoutStroke]? = nil, typoLanguage: LayoutLanguage? = .russian) {
            self.reason = reason; self.suffix = suffix; self.rejection = rejection; self.typo = typo; self.typoLanguage = typoLanguage
        }
        public func apply(to plan: inout LayoutCorrection, now: TimeInterval) -> LayoutCandidate.ConversionReason? {
            if let typo {
                guard now < plan.deadline else { return nil }
                plan.fixTypo(with: typo, language: typoLanguage)
                guard plan.typoWord != nil else { return nil }
            }
            plan.preserveWordSuffix(suffix)
            return reason
        }
    }
    public static func conversion(_ strokes: [LayoutStroke], current: LayoutLanguage, table: LayoutTable, rule: LayoutRuleAction? = nil, vocabulary: LayoutVocabulary? = nil, previousContext: LayoutWordContext = .empty, typoFix: Bool = false, lexicon: LayoutLexicon = LayoutLexicon(url: nil), deadline: TimeInterval = 0, now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }, systemKnown: ((String, LayoutLanguage) -> Bool)? = nil, known: (String, LayoutLanguage) -> Bool) -> Result {
        guard let candidate = candidate(strokes, current: current, table: table, rule: rule) else {
            return punctuatedConversion(strokes, current: current, table: table, rule: rule, vocabulary: vocabulary, previousContext: previousContext, lexicon: lexicon, systemKnown: systemKnown, known: known)
        }
        let decision = candidate.conversion(rule: rule, vocabulary: vocabulary, previousContext: previousContext, lexicon: lexicon, systemKnown: systemKnown, known: known)
        let reason = decision.reason
        if current == .russian, typoFix, reason == .knownWord, rule == nil, vocabulary?.action(for: candidate.original) == nil,
           lexicon.frequency(candidate.alternate, language: .english) == 0,
           let fixed = LayoutTypoFix.frequentNeighbor(strokes, table: table, lexicon: lexicon) {
            return Result(.knownWord, typo: fixed, typoLanguage: nil)
        }
        guard current == .english, rule == nil, vocabulary?.action(for: candidate.original) == nil,
              reason == nil || reason == .letters || (typoFix && reason == .knownWord) else { return Result(reason, rejection: decision.rejection) }
        var typoRejection: LayoutLogEvent?
        if typoFix, !candidate.dictionaryKnown(candidate.original, language: current, known: known) {
            let typo = LayoutTypoFix.replacement(strokes, current: .russian, table: table, enabled: true, allowInsertion: false,
                                                 rule: vocabulary?.action(for: candidate.alternate), lexicon: lexicon, deadline: deadline, now: now, known: known)
            if let fixed = typo.strokes { return Result(.knownWord, typo: fixed) }
            typoRejection = typo.rejection
        }
        guard reason == nil || reason == .letters else { return Result(reason, rejection: decision.rejection) }
        let suffix = Array(strokes.reversed().prefix { [",", "."].contains(table.string([$0], in: current)) }.reversed())
        guard !suffix.isEmpty, suffix.count < strokes.count, !candidate.dictionaryKnown(candidate.original, language: current, known: known),
              let prefix = self.candidate(Array(strokes.dropLast(suffix.count)), current: current, table: table) else { return Result(reason, rejection: typoRejection ?? decision.rejection) }
        let prefixDecision = prefix.conversion(vocabulary: vocabulary, previousContext: previousContext, lexicon: lexicon, systemKnown: systemKnown, known: known)
        guard let prefixReason = prefixDecision.reason, prefixReason != .letters else {
            return Result(reason, rejection: reason == nil ? (typoRejection ?? prefixDecision.rejection ?? decision.rejection) : nil)
        }
        return Result(prefixReason, suffix: suffix.map { LayoutReplayStroke($0, text: table.string([$0], in: current)) })
    }
    public static func punctuatedCandidate(_ strokes: [LayoutStroke], current: LayoutLanguage, table: LayoutTable) -> LayoutCandidate? {
        guard current == .russian else { return nil }
        let word = wordStrokes(strokes, table: table)
        let suffix = word.reversed().prefix { [",", "."].contains(table.string([$0], in: .english)) }.count
        guard suffix > 0, word.count - suffix >= 2 else { return nil }
        return candidate(Array(word.dropLast(suffix)), current: current, table: table)
    }
    private static func punctuatedConversion(_ strokes: [LayoutStroke], current: LayoutLanguage, table: LayoutTable, rule: LayoutRuleAction?, vocabulary: LayoutVocabulary?, previousContext: LayoutWordContext, lexicon: LayoutLexicon, systemKnown: ((String, LayoutLanguage) -> Bool)?, known: (String, LayoutLanguage) -> Bool) -> Result {
        guard rule != .keep, let prefix = punctuatedCandidate(strokes, current: current, table: table) else { return Result() }
        let typed = table.string(wordStrokes(strokes, table: table), in: current)
        let whole = LayoutCandidate(original: typed.lowercased(), alternate: prefix.alternate, language: current, titleCase: LayoutCandidate.isTitleCase(typed))
        guard vocabulary?.action(for: whole.original) == nil, !LayoutTerms.contains(whole.original, language: current),
              !whole.dictionaryKnown(whole.original, language: current, known: known) else { return Result() }
        let decision = prefix.conversion(rule: rule, vocabulary: vocabulary, previousContext: previousContext, lexicon: lexicon, systemKnown: systemKnown, known: known)
        guard decision.reason == .knownWord, prefix.alternate.count >= 3 || lexicon.frequency(prefix.alternate, language: .english) >= 100 else {
            return Result(rejection: decision.rejection)
        }
        return Result(.knownWord)
    }
    public static func wordStrokes(_ strokes: [LayoutStroke], table: LayoutTable) -> [LayoutStroke] {
        Array(strokes.filter { !$0.keepsQuote }.drop(while: { table.isBoundary($0) }))
    }
    public static func rule(for word: String, command: Bool, vocabulary: LayoutVocabulary) -> LayoutRuleAction? {
        command ? nil : vocabulary.action(for: word)
    }
    public static func allowed(auto: Bool, excluded: Bool, secure: Bool) -> Bool { auto && !excluded && !secure }
    public static func shouldConvert(_ strokes: [LayoutStroke], current: LayoutLanguage, table: LayoutTable, known: (String, LayoutLanguage) -> Bool) -> Bool {
        guard let candidate = candidate(strokes, current: current, table: table) else { return false }
        return candidate.shouldConvert(known: known)
    }
    public static func candidate(_ strokes: [LayoutStroke], current: LayoutLanguage, table: LayoutTable, rule: LayoutRuleAction? = nil) -> LayoutCandidate? {
        let word = wordStrokes(strokes, table: table)
        guard !word.isEmpty, word.count <= 64, strokes.count < 512 else { return nil }
        let original = table.string(word, in: current)
        let alternate = table.string(word, in: current.other)
        guard word.contains(where: { table.isLetter($0) }) else { return nil }
        if rule == .convert {
            guard LayoutVocabulary.valid(original), LayoutVocabulary.valid(alternate) else { return nil }
        } else {
            guard eligible(original, strokes: word, language: current, table: table, allowMixedCase: rule != nil),
                  eligible(alternate, strokes: word, language: current.other, table: table, allowMixedCase: rule != nil),
                  alternate.unicodeScalars.allSatisfy({ CharacterSet.letters.contains($0) || (48...57).contains($0.value) }) else { return nil }
        }
        return LayoutCandidate(original: original.lowercased(), alternate: alternate.lowercased(), language: current, titleCase: LayoutCandidate.isTitleCase(original) || LayoutCandidate.capitalName(original, alternate: alternate),
                               uppercase: original != original.lowercased() && original == original.uppercased())
    }
    private static func eligible(_ word: String, strokes: [LayoutStroke], language: LayoutLanguage, table: LayoutTable, allowMixedCase: Bool = false) -> Bool {
        if word.count == 1 { return word.unicodeScalars.allSatisfy { CharacterSet.letters.contains($0) } }
        guard word.count >= 2 else { return false }
        guard strokes.allSatisfy({ stroke in
            let text = table.string([stroke], in: language)
            guard !text.isEmpty else { return false }
            if text.unicodeScalars.allSatisfy({ CharacterSet.letters.contains($0) || (48...57).contains($0.value) }) { return true }
            let alternate = table.string([stroke], in: language.other)
            return text.unicodeScalars.allSatisfy({ CharacterSet.punctuationCharacters.contains($0) || CharacterSet.symbols.contains($0) })
                && !alternate.isEmpty && alternate.unicodeScalars.allSatisfy({ CharacterSet.letters.contains($0) })
        }) else { return false }
        let chars = Array(word)
        if !allowMixedCase && chars.count > 1 && chars.dropFirst().contains(where: { $0.isUppercase }) && word != word.uppercased() { return false }
        return true
    }
    public static func invertedCase(_ text: String) -> String {
        text.map { $0.isUppercase ? String($0).lowercased() : String($0).uppercased() }.joined()
    }
}

public struct LayoutWordState {
    public private(set) var strokes: [LayoutStroke] = []
    public private(set) var blocked = false
    public private(set) var mixedLayout = false
    public private(set) var undo: (strokes: [LayoutStroke], language: LayoutLanguage, space: Bool)?
    public init() {}
    public mutating func append(_ stroke: LayoutStroke, letter: Bool, neutral: Bool = false) {
        undo = nil
        guard !blocked else { return }
        guard letter || neutral, strokes.count < 64 else { strokes.removeAll(); blocked = true; return }
        strokes.append(stroke)
    }
    public mutating func backspace() { undo = nil; if !strokes.isEmpty { strokes.removeLast() } }
    mutating func markMixed() { mixedLayout = true }
    mutating func blockPrefix() { strokes.removeAll(); blocked = true; undo = nil }
    public mutating func reset() { strokes.removeAll(); mixedLayout = false; blocked = false; undo = nil }
    public mutating func corrected(_ word: [LayoutStroke], from language: LayoutLanguage, space: Bool) {
        reset()
        if space { undo = (word, language, space) }
    }
    public mutating func commandCorrected(_ prefix: [LayoutStroke], letter: LayoutStroke, from language: LayoutLanguage) {
        reset()
        append(letter, letter: true)
        undo = (prefix + [letter], language, false)
    }
    public enum ManualAction: Equatable { case undo, word, selection }
    public var manualAction: ManualAction { undo != nil ? .undo : (!strokes.isEmpty ? .word : .selection) }
}

public struct OptionGesture {
    private var heldKeys: Set<UInt16> = []
    private var down = false
    private var clean = false
    public private(set) var rejection: LayoutLogEvent?
    public init() {}
    public mutating func reconcileHeldKeys(isDown: (UInt16) -> Bool) { heldKeys = heldKeys.filter(isDown) }
    public mutating func observe(_ type: CGEventType, code: UInt16) {
        if type == .keyDown { heldKeys.insert(code); cancel() }
        else if type == .keyUp { heldKeys.remove(code) }
    }
    public mutating func cancel() { clean = false; rejection = .notSingle }
    public mutating func reset(clearHeldKeys: Bool = false) {
        down = false; clean = false; rejection = nil
        if clearHeldKeys { heldKeys.removeAll() }
    }
    public mutating func flags(_ flags: CGEventFlags, keyCode: UInt16? = nil, eligible: Bool = true) -> Bool {
        self.flags(option: flags.contains(.maskAlternate), other: keyCode == 57 || !flags.intersection([.maskCommand, .maskControl, .maskShift, .maskSecondaryFn]).isEmpty, eligible: eligible)
    }
    public mutating func flags(option: Bool, other: Bool, eligible: Bool = true) -> Bool {
        if option && !down { clean = !other && heldKeys.isEmpty; rejection = heldKeys.isEmpty ? nil : .notSingle }
        if other { clean = false; rejection = .otherModifier }
        if !eligible { clean = false; rejection = .busy }
        let fire = down && !option && clean && !other
        down = option
        if !option { clean = false }
        return fire
    }
}

public struct LayoutReplacement {
    public let word: [LayoutStroke]
    public let target: LayoutLanguage
    public let trailingSpace: Bool
    public let tail: [LayoutReplayStroke]
    public let replacementText: String?
    public let renderedWord: [LayoutReplayStroke]?
    public let undoesTypo: Bool
    public let typoChangesLayout: Bool
    public let wordDeletionCount: Int
    public var retypingLanguage: LayoutLanguage? { undoesTypo && !typoChangesLayout ? nil : target }
    let translatesQuotes: Bool
    public init(word: [LayoutStroke], target: LayoutLanguage, trailingSpace: Bool, tail: [LayoutReplayStroke] = [], translatesQuotes: Bool = false, replacementText: String? = nil, renderedWord: [LayoutReplayStroke]? = nil, undoesTypo: Bool = false, typoChangesLayout: Bool = false, wordDeletionCount: Int? = nil) {
        self.word = word; self.target = target; self.trailingSpace = trailingSpace; self.tail = tail
        self.translatesQuotes = translatesQuotes
        self.replacementText = replacementText
        self.renderedWord = renderedWord
        self.undoesTypo = undoesTypo
        self.typoChangesLayout = typoChangesLayout
        self.wordDeletionCount = wordDeletionCount ?? word.count
    }
    @discardableResult public func perform(table: LayoutTable, select: (LayoutLanguage) -> Bool, send: (LayoutStroke) -> Bool, sendText: (LayoutStroke, String) -> Bool = { _, _ in false }) -> Bool {
        if let replacementText {
            guard word.count == 1, tail.isEmpty, !trailingSpace, replacementText.count == 1 else { return false }
            return send(LayoutStroke(51)) && sendText(word[0], replacementText)
        }
        guard renderedWord == nil || renderedWord?.map(\.stroke) == word else { return false }
        guard wordDeletionCount == word.count || (undoesTypo && !typoChangesLayout && renderedWord != nil && wordDeletionCount > 0 && wordDeletionCount <= 64 && word.count <= 64 && abs(wordDeletionCount - word.count) == 1) else { return false }
        guard !word.isEmpty, wordDeletionCount + tail.count <= 512, (renderedWord != nil && !typoChangesLayout) || select(target) else { return false }
        for _ in 0..<(wordDeletionCount + tail.count + (trailingSpace ? 1 : 0)) { if !send(LayoutStroke(51)) { return false } }
        for item in renderedWord ?? word.map({ LayoutReplayStroke($0, text: table.string([$0], in: target)) }) {
            if !sendText(item.stroke, item.text ?? table.string([item.stroke], in: target)) { return false }
        }
        if trailingSpace && !send(LayoutStroke(49)) { return false }
        var replay = LayoutBoundaryReplay()
        if trailingSpace { _ = replay.rendered(LayoutReplayStroke(LayoutStroke(49)), table: table, target: target) }
        for item in tail {
            let rendered = replay.rendered(item, table: table, target: target)
            if !sendText(item.stroke, rendered.text ?? table.string([item.stroke], in: target)) { return false }
        }
        return true
    }
}

public extension LayoutWordState {
    func manualReplacement(current: LayoutLanguage) -> LayoutReplacement? {
        if let undo { return LayoutReplacement(word: undo.strokes, target: undo.language, trailingSpace: undo.space) }
        if !strokes.isEmpty { return LayoutReplacement(word: strokes, target: current.other, trailingSpace: false) }
        return nil
    }
}
