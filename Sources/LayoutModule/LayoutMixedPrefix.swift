import Foundation

public struct LayoutMixedWord {
    public let strokes: [LayoutStroke]
    public let candidate: LayoutCandidate
    public func correction(boundary: LayoutReplayStroke, now: TimeInterval) -> LayoutCorrection {
        LayoutCorrection(word: strokes, boundary: boundary, now: now, mixedOriginal: candidate.original)
    }
}

public extension LayoutTypingState {
    func mixedWord(current: LayoutLanguage, table: LayoutTable) -> LayoutMixedWord? {
        guard mixedLayout, let prefix = mixedPrefix, prefix.language == current.other,
              !word.blocked, !overflowed, let ending = printedWord(word.strokes) else { return nil }
        let strokes = prefix.strokes + word.strokes
        let beginning = prefix.original
        let alternate = table.string(strokes, in: current)
        func letters(_ text: String) -> Bool {
            !text.isEmpty && text.unicodeScalars.allSatisfy { CharacterSet.letters.contains($0) }
        }
        guard strokes.count <= 64, letters(beginning), letters(ending), letters(alternate),
              !beginning.dropFirst().contains(where: { $0.isUppercase }),
              !alternate.dropFirst().contains(where: { $0.isUppercase }) else { return nil }
        return LayoutMixedWord(strokes: strokes, candidate: LayoutCandidate(original: beginning + ending, alternate: alternate, language: current.other, mixed: true, titleCase: LayoutCandidate.isTitleCase(beginning + ending)))
    }
}
