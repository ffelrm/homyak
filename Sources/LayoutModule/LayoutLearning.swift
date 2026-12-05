import Foundation
import CoreGraphics
import HomyakCore

public final class LayoutLearning {
    private struct Outcome {
        var word: String
        var tokenLength: Int
        let language: LayoutLanguage
        let automatic: Bool
        var known: ((String) -> Bool)?
        var converted: Bool
        var closed: Bool
        var separated: Bool
        var prefix: String? = nil
        var typo = false
    }
    private var outcome: Outcome?
    private let vocabulary: LayoutVocabulary
    private let report: (LayoutLearningEvent) -> Void
    private let settle: (@escaping () -> Void) -> Void
    public init(vocabulary: LayoutVocabulary, report: @escaping (LayoutLearningEvent) -> Void = { LayoutDiagnostics.emitLearning($0) }, settle: @escaping (@escaping () -> Void) -> Void = { $0() }) {
        self.vocabulary = vocabulary
        self.report = report
        self.settle = settle
    }
    private static func eligible(_ word: String) -> Bool {
        guard LayoutVocabulary.learnable(word) else { return false }
        var sign = false
        for scalar in word.unicodeScalars {
            if (48...57).contains(scalar.value) { continue }
            if CharacterSet.letters.contains(scalar) {
                if sign { return false }
            } else { sign = true }
        }
        return true
    }
    public func cancel() { outcome = nil }
    @discardableResult public func continued(by stroke: LayoutStroke, table: LayoutTable, flags: CGEventFlags = []) -> Bool {
        guard flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskSecondaryFn]).isEmpty else { cancel(); return false }
        if stroke.keepsQuote {
            guard var outcome, !outcome.separated else { return false }
            outcome.tokenLength += 1
            guard outcome.tokenLength <= 30 else { cancel(); return false }
            self.outcome = outcome
            return false
        }
        let text = outcome.map { table.string([stroke], in: $0.converted && !$0.typo ? $0.language.other : $0.language) } ?? ""
        let punctuation = !text.isEmpty && text.unicodeScalars.allSatisfy { CharacterSet.punctuationCharacters.contains($0) || CharacterSet.symbols.contains($0) }
        if table.isBoundary(stroke) || punctuation || [49, 36, 48].contains(stroke.code) {
            guard var outcome else { return false }
            if [49, 36, 48].contains(stroke.code) {
                outcome.separated = true
            } else {
                outcome.tokenLength += table.string([stroke], in: outcome.language).count
            }
            guard outcome.tokenLength <= 30 else { cancel(); return false }
            outcome.closed = true
            self.outcome = outcome
            return true
        }
        guard table.isLetter(stroke) || table.isDigit(stroke), var outcome else { cancel(); return false }
        if outcome.separated && table.isDigit(stroke) { return false }
        if outcome.separated { continued(); return false }
        if outcome.closed { cancel(); return false }
        outcome.word += table.string([stroke], in: outcome.language)
        outcome.tokenLength += table.string([stroke], in: outcome.language).count
        guard outcome.tokenLength <= 30, Self.eligible(outcome.word) else { cancel(); return false }
        self.outcome = outcome
        return false
    }
    public func automatic(word: String, language: LayoutLanguage, tokenLength: Int? = nil, separated: Bool = true, early: Bool = false, typo: Bool = false) {
        let length = tokenLength ?? word.count
        let eligible = typo ? LayoutVocabulary.valid(word) && length <= 64 : Self.eligible(word) && length <= 30
        outcome = eligible ? Outcome(word: word, tokenLength: length, language: language, automatic: true, converted: true, closed: !early, separated: separated, prefix: early ? word : nil, typo: typo) : nil
    }
    public func undoTypo() {
        guard let outcome, outcome.automatic, outcome.typo else { return }
        self.outcome = nil
        if let event = vocabulary.keepAfterTypoUndo(outcome.word) { report(event) }
    }
    public func manual(word: String, source: LayoutLanguage, target: LayoutLanguage, excluded: Bool = false, closed: Bool = false, tokenLength: Int? = nil, separated: Bool = false, known: @escaping (String) -> Bool) {
        let length = tokenLength ?? word.count
        guard !excluded, length <= 30, LayoutVocabulary.learnable(word) else { cancel(); return }
        if var previous = outcome {
            let expected = previous.converted && !previous.typo ? previous.language.other : previous.language
            if expected == source {
                if !previous.automatic && previous.known == nil { previous.known = known }
                previous.converted = target != previous.language
                previous.closed = previous.closed || closed
                previous.separated = previous.separated || separated
                previous.tokenLength = max(previous.tokenLength, length)
                outcome = previous
                return
            }
        }
        guard Self.eligible(word) else { cancel(); return }
        outcome = Outcome(word: word, tokenLength: length, language: source, automatic: false, known: known, converted: target != source, closed: closed, separated: separated)
    }
    private func continued() {
        guard let outcome else { return }
        self.outcome = nil
        settle { [vocabulary, report] in
            let event: LayoutLearningEvent?
            if outcome.automatic {
                event = outcome.converted ? vocabulary.leftUnchanged(outcome.prefix ?? outcome.word, action: .keep) : vocabulary.signal(outcome.prefix ?? outcome.word, action: .keep)
            } else if outcome.converted, let known = outcome.known, !known(outcome.word) {
                event = vocabulary.signal(outcome.word, action: .convert)
            } else if !outcome.converted {
                event = vocabulary.leftUnchanged(outcome.word, action: .convert)
            } else { event = nil }
            if let event { report(event) }
        }
    }
    public func typed(_ word: String, language: LayoutLanguage, tokenLength: Int? = nil, separated: Bool = true) {
        let length = tokenLength ?? word.count
        outcome = Self.eligible(word) && length <= 30 ? Outcome(word: word, tokenLength: length, language: language, automatic: false, converted: false, closed: true, separated: separated) : nil
    }
}
