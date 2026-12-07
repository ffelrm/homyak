import Foundation
import CoreGraphics
import HomyakCore

public struct LayoutCandidate {
    public enum ConversionReason { case knownWord, letters, pairList }
    public struct Conversion {
        public let reason: ConversionReason?
        public let rejection: LayoutLogEvent?
        init(_ reason: ConversionReason? = nil, rejection: LayoutLogEvent? = nil) {
            self.reason = reason
            self.rejection = rejection
        }
    }
    public let original: String
    public let alternate: String
    public let language: LayoutLanguage
    public var mixed = false
    public var titleCase = false
    public var uppercase = false
    public static func isTitleCase(_ text: String) -> Bool {
        text.first?.isUppercase == true && text.dropFirst().contains(where: { $0.isLowercase }) && text.dropFirst().allSatisfy { !$0.isUppercase }
    }
    public func dictionaryKnown(_ text: String, language: LayoutLanguage, known: (String, LayoutLanguage) -> Bool) -> Bool {
        let lower = text.lowercased()
        return known(lower, language) || (titleCase && known(lower.prefix(1).uppercased() + lower.dropFirst(), language))
    }
    public var sourceLanguage: LayoutLanguage { mixed ? language.other : language }
    public func mixedConversion(auto: Bool = true, excluded: Bool = false, secure: Bool = false, rule: LayoutRuleAction? = nil, vocabulary: LayoutVocabulary? = nil, known: (String, LayoutLanguage) -> Bool?) -> Bool {
        guard mixed, LayoutDecision.allowed(auto: auto, excluded: excluded, secure: secure), (rule ?? vocabulary?.action(for: original)) != .keep else { return false }
        return dictionaryKnown(alternate, language: language.other) { known($0, $1) == true }
    }
    static func gluedCapital(_ text: String) -> Bool {
        guard let first = text.unicodeScalars.first, ">:~".unicodeScalars.contains(first) else { return false }
        return text.unicodeScalars.dropFirst().contains { (0x61...0x7A).contains($0.value) }
    }
    static func capitalName(_ original: String, alternate: String) -> Bool {
        guard let first = original.unicodeScalars.first, ">:~\"".unicodeScalars.contains(first) else { return false }
        return alternate.count >= 3 && isTitleCase(alternate)
    }
    public static let singleLetterWords: [LayoutLanguage: Set<String>] = [.russian: ["а", "в", "и", "к", "о", "с", "у", "я"], .english: ["a", "i"]]
    public func shouldConvert(rule: LayoutRuleAction? = nil, vocabulary: LayoutVocabulary? = nil, previousContext: LayoutWordContext = .empty, known: (String, LayoutLanguage) -> Bool) -> Bool {
        conversionReason(rule: rule, vocabulary: vocabulary, previousContext: previousContext, known: known) != nil
    }
    public func conversionReason(rule: LayoutRuleAction? = nil, vocabulary: LayoutVocabulary? = nil, previousContext: LayoutWordContext = .empty, known: (String, LayoutLanguage) -> Bool) -> ConversionReason? {
        conversion(rule: rule, vocabulary: vocabulary, previousContext: previousContext, known: known).reason
    }
    public func conversion(rule: LayoutRuleAction? = nil, vocabulary: LayoutVocabulary? = nil, previousContext: LayoutWordContext = .empty, lexicon: LayoutLexicon = LayoutLexicon(url: nil), systemKnown: ((String, LayoutLanguage) -> Bool)? = nil, known: (String, LayoutLanguage) -> Bool) -> Conversion {
        if mixed { return Conversion(mixedConversion(rule: rule, vocabulary: vocabulary, known: known) ? .knownWord : nil) }
        if let rule = rule ?? vocabulary?.action(for: original) { return Conversion(rule == .convert ? .knownWord : nil) }
        let digits = (original + alternate).utf8.contains { (48...57).contains($0) }
        func isKnown(_ text: String, _ language: LayoutLanguage) -> Bool {
            if vocabulary?.action(for: text) == .keep || LayoutTerms.contains(text, language: language) { return true }
            if digits { return false }
            if original.count == 1, alternate.count == 1 {
                return Self.singleLetterWords[language]?.contains(text) ?? false
            }
            return dictionaryKnown(text, language: language, known: known)
        }
        let originalKnown = original.unicodeScalars.contains(where: { CharacterSet.letters.contains($0) }) && isKnown(original, language)
        if originalKnown {
            guard language == .english, !digits else { return Conversion() }
            let listedPair = LayoutTerms.englishToRussianPairs[original.lowercased()] == alternate.lowercased()
            let targetRule = vocabulary?.rule(for: alternate)
            guard targetRule == nil || (listedPair && targetRule?.source == .dictionary) else { return Conversion() }
            let pair = (listedPair || Self.gluedCapital(original)) && isKnown(alternate, language.other)
            let frequency = lexicon.frequency(alternate, language: .russian)
            let frequent = frequency >= 100 && max(lexicon.frequency(original, language: .english), 1) <= frequency / 20
            guard pair || frequent else { return Conversion() }
            let opening = !pair && previousContext == .empty && !uppercase && systemKnown.map { !$0(original.lowercased(), language) } == true
            guard pair ? previousContext.permitsPairConversion : (previousContext == .language(.russian) || opening) else {
                return Conversion(rejection: previousContext == .language(.english) ? .pairListPreviousEnglish : .pairListUnknownContext)
            }
            return Conversion(pair ? .pairList : .knownWord)
        }
        if isKnown(alternate, language.other) { return Conversion(.knownWord) }
        guard !digits, vocabulary?.action(for: alternate) == nil else { return Conversion() }
        return Conversion(LayoutLetters.shouldConvert(original: original, alternate: alternate, language: language) ? .letters : nil)
    }
}

public struct LayoutDictionaryCache {
    private struct Key: Hashable { let text: String; let language: LayoutLanguage }
    private var values: [Key: (Bool, UInt64)] = [:]
    private var tick: UInt64 = 0
    private let capacity: Int
    private let lexicon: LayoutLexicon
    public var count: Int { values.count }
    public init(capacity: Int = 2000, lexicon: LayoutLexicon = LayoutLexicon(url: nil)) {
        self.capacity = max(1, capacity)
        self.lexicon = lexicon
    }
    public mutating func known(_ text: String, language: LayoutLanguage, lookup: () -> Bool) -> Bool {
        tick &+= 1
        let key = Key(text: text, language: language)
        if let value = values[key] { values[key] = (value.0, tick); return value.0 }
        let result = lexicon.contains(text, language: language) || lookup()
        if values.count >= capacity, let oldest = values.min(by: { $0.value.1 < $1.value.1 })?.key { values.removeValue(forKey: oldest) }
        values[key] = (result, tick)
        return result
    }
}

public struct LayoutReplayStroke: Equatable {
    public let stroke: LayoutStroke
    public let text: String?
    public init(_ stroke: LayoutStroke, text: String? = nil) { self.stroke = stroke; self.text = text }
    public func rendered(table: LayoutTable, target: LayoutLanguage) -> LayoutReplayStroke {
        LayoutReplayStroke(stroke, text: text ?? (table.isLetter(stroke) ? table.string([stroke], in: target) : nil))
    }
    public func event(keyDown: Bool) -> CGEvent? {
        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: stroke.code, keyDown: keyDown) else { return nil }
        event.flags = stroke.flags
        if let text {
            let characters = Array(text.utf16)
            event.keyboardSetUnicodeString(stringLength: characters.count, unicodeString: characters)
        }
        LayoutModule.markOwnEvent(event)
        return event
    }
}

public struct LayoutBoundaryReplay {
    public private(set) var adjacent = true
    private var history: [Bool] = []
    public init() {}
    public mutating func rendered(_ item: LayoutReplayStroke, table: LayoutTable, target: LayoutLanguage) -> LayoutReplayStroke {
        if item.stroke.code == 51 {
            adjacent = history.popLast() ?? true
            return item
        }
        let text = item.text ?? table.string([item.stroke], in: target.other)
        history.append(adjacent)
        adjacent = adjacent && !text.isEmpty && text.unicodeScalars.allSatisfy { CharacterSet.punctuationCharacters.contains($0) || CharacterSet.symbols.contains($0) }
        if adjacent {
            return LayoutReplayStroke(item.stroke, text: table.isBoundary(item.stroke) ? table.string([item.stroke], in: target) : text)
        }
        return item.rendered(table: table, target: target)
    }
}

public struct LayoutCorrection {
    public let word: [LayoutStroke]
    public let boundary: LayoutReplayStroke
    public let previousContext: LayoutWordContext?
    public let mixedOriginal: String?
    public private(set) var typoWord: [LayoutStroke]?
    public private(set) var typoLanguage: LayoutLanguage?
    public private(set) var wordSuffix: [LayoutReplayStroke] = []
    public private(set) var tail: [LayoutReplayStroke] = []
    public private(set) var released = false
    public private(set) var cancelled = false
    public let deadline: TimeInterval
    public init(word: [LayoutStroke], boundary: LayoutReplayStroke, now: TimeInterval, previousContext: LayoutWordContext? = nil, mixedOriginal: String? = nil) {
        self.word = word; self.boundary = boundary; self.deadline = now + 0.04
        self.previousContext = previousContext
        self.mixedOriginal = mixedOriginal
    }
    public func target(from language: LayoutLanguage) -> LayoutLanguage {
        typoWord == nil ? language.other : (typoLanguage ?? language)
    }
    public var permitsInsertion: Bool {
        !cancelled && mixedOriginal == nil && wordSuffix.isEmpty && tail.isEmpty && ![36, 76, 48].contains(boundary.stroke.code)
    }
    public mutating func fixTypo(with strokes: [LayoutStroke], language: LayoutLanguage? = nil) {
        let lengthChange = abs(strokes.count - word.count) == 1 && !strokes.isEmpty && strokes.count <= 64 && word.count <= 64 && language == nil && permitsInsertion
        guard strokes.count == word.count || lengthChange, (!released || lengthChange), !cancelled else { return }
        typoWord = strokes
        typoLanguage = language
    }
    public mutating func preserveWordSuffix(_ suffix: [LayoutReplayStroke]) {
        guard suffix.count < word.count, Array(word.suffix(suffix.count)) == suffix.map(\.stroke) else { return }
        wordSuffix = suffix
    }
    public mutating func release(now: TimeInterval) -> Bool {
        guard !released, !cancelled, now >= deadline else { return false }
        released = true
        if [36, 76, 48].contains(boundary.stroke.code) { cancelled = true }
        return true
    }
    public mutating func append(_ item: LayoutReplayStroke) {
        guard released, !cancelled else { return }
        if LayoutTypingState.maySubstitute(tail.last?.stroke ?? boundary.stroke, item.stroke) { cancelled = true; return }
        if item.stroke.code == 51 {
            if tail.isEmpty { cancelled = true } else { tail.removeLast() }
        } else if word.count + 1 + tail.count < 512 { tail.append(item) }
        else { cancelled = true }
    }
    public var deletionCount: Int { word.count + (released ? 1 + tail.count : 0) }
    @discardableResult public func perform(table: LayoutTable, target: LayoutLanguage, select: () -> Bool, send: (LayoutReplayStroke) -> Bool) -> Bool {
        guard !cancelled, !word.isEmpty, mixedOriginal != nil || (typoWord != nil && typoLanguage == nil) || select() else { return false }
        for _ in 0..<deletionCount { if !send(LayoutReplayStroke(LayoutStroke(51))) { return false } }
        for stroke in (typoWord ?? word).dropLast(wordSuffix.count) {
            if !send(LayoutReplayStroke(stroke, text: table.string([stroke], in: target))) { return false }
        }
        for item in wordSuffix { if !send(item) { return false } }
        if released {
            var replay = LayoutBoundaryReplay()
            for item in [boundary] + tail {
                let lengthChange = typoWord.map { abs($0.count - word.count) == 1 } ?? false
                let rendered = lengthChange ? LayoutReplayStroke(item.stroke, text: item.text ?? table.string([item.stroke], in: target)) : replay.rendered(item, table: table, target: target)
                if !send(rendered) { return false }
            }
        }
        return true
    }
}

public enum LayoutCorrectionContext {
    public static func cancellation(pid: Int32?, currentPID: Int32?, secure: Bool, stale: Bool,
                                    language: LayoutLanguage?, expected: LayoutLanguage) -> LayoutLogEvent? {
        guard let pid, pid == currentPID else { return .correctionApp }
        if secure { return .correctionSecure }
        if stale { return .correctionStale }
        if language != expected { return .correctionLayout }
        return nil
    }
}
