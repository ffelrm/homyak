import Foundation
import HomyakCore

public enum LayoutEarlySwitch {
    public enum Veto { case unavailable, clear, word }
    public static func candidate(_ word: [LayoutStroke], current: LayoutLanguage, table: LayoutTable, vocabulary: LayoutVocabulary? = nil, auto: Bool = true, excluded: Bool = false, secure: Bool = false) -> LayoutCandidate? {
        guard LayoutDecision.allowed(auto: auto, excluded: excluded, secure: secure), (4...64).contains(word.count),
              !word.contains(where: { $0.keepsQuote }) else { return nil }
        let original = table.string(word, in: current)
        let alternate = table.string(word, in: current.other)
        guard LayoutLetters.shouldSwitchEarly(original: original, alternate: alternate, language: current, dictionaryAvailable: true) else { return nil }
        guard vocabulary?.keepsPrefix(original) != true else { return nil }
        return LayoutCandidate(original: original, alternate: alternate, language: current)
    }
    public static func permits(_ candidate: LayoutCandidate, veto: Veto) -> Bool {
        guard veto != .word else { return false }
        return LayoutLetters.shouldSwitchEarly(original: candidate.original, alternate: candidate.alternate, language: candidate.language, dictionaryAvailable: veto == .clear)
    }
    public static func rendered(_ item: LayoutReplayStroke, table: LayoutTable, target: LayoutLanguage) -> LayoutReplayStroke {
        LayoutReplayStroke(item.stroke, text: table.isText(item.stroke) ? table.string([item.stroke], in: target) : nil)
    }
    public static func veto(_ completions: [String]?) -> Veto {
        completions.map { $0.isEmpty ? .clear : .word } ?? .unavailable
    }
}
