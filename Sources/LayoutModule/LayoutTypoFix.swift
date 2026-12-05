import Foundation
import HomyakCore

public enum LayoutTypoFix {
    private static let rows: [[UInt16]] = [
        [12, 13, 14, 15, 17, 16, 32, 34, 31, 35, 33, 30],
        [0, 1, 2, 3, 5, 4, 38, 40, 37, 41, 39],
        [6, 7, 8, 9, 11, 45, 46, 43, 47, 44]
    ]
    public static func neighbors(of code: UInt16, table: LayoutTable) -> [UInt16] {
        guard table.sourceIDs[.russian] == LayoutLanguage.russian.rawValue,
              let row = rows.firstIndex(where: { $0.contains(code) }), let index = rows[row].firstIndex(of: code) else { return [] }
        let positions = [(row, index - 1), (row, index + 1)]
        return positions.compactMap { row, index in
            guard rows.indices.contains(row), rows[row].indices.contains(index) else { return nil }
            let code = rows[row][index]
            return russianLetter(table.string([LayoutStroke(code)], in: .russian)) ? code : nil
        }
    }
    private static func russianLetter(_ text: String) -> Bool {
        text.unicodeScalars.count == 1 && text.unicodeScalars.allSatisfy { (0x0430...0x044F).contains($0.value) || $0.value == 0x0451 }
    }
    public static func candidate(_ strokes: [LayoutStroke], current: LayoutLanguage, table: LayoutTable, enabled: Bool, rule: LayoutRuleAction? = nil) -> LayoutCandidate? {
        guard enabled, current == .russian, table.sourceIDs[.russian] == LayoutLanguage.russian.rawValue, rule != .keep,
              (2...64).contains(strokes.count), strokes.allSatisfy({ !$0.keepsQuote }) else { return nil }
        let text = table.string(strokes, in: current)
        guard !LayoutTypoTerms.exactMatch(text), text.count == strokes.count, text.unicodeScalars.allSatisfy({ russianLetter(String($0).lowercased()) }),
              text == text.lowercased() || text == text.uppercased() || text.dropFirst() == text.dropFirst().lowercased() else { return nil }
        return LayoutCandidate(original: text.lowercased(), alternate: table.string(strokes, in: current.other).lowercased(), language: current)
    }
    public static func replacement(_ strokes: [LayoutStroke], current: LayoutLanguage, table: LayoutTable, enabled: Bool,
                                   layoutConverted: Bool = false, rule: LayoutRuleAction? = nil, lexicon: LayoutLexicon = LayoutLexicon(url: nil), deadline: TimeInterval,
                                   now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                                   known: (String, LayoutLanguage) -> Bool?) -> (strokes: [LayoutStroke]?, rejection: LayoutLogEvent?) {
        guard !layoutConverted, let candidate = candidate(strokes, current: current, table: table, enabled: enabled, rule: rule), now() < deadline else { return (nil, nil) }
        func isKnown(_ text: String) -> Bool? {
            lexicon.contains(text, language: .russian) ? true : known(text, .russian)
        }
        guard let lowerKnown = isKnown(candidate.original), now() < deadline else { return (nil, nil) }
        var originalKnown = lowerKnown
        if !originalKnown {
            guard let capitalizedKnown = isKnown(candidate.original.prefix(1).uppercased() + candidate.original.dropFirst()), now() < deadline else { return (nil, nil) }
            originalKnown = capitalizedKnown
        }
        let confusion = originalKnown && !lexicon.isEmpty && lexicon.frequency(candidate.original, language: .russian) == 0
        let shortUnknown = !originalKnown && strokes.count < 4 && !lexicon.isEmpty
        let shortKnown = confusion && strokes.count == 2
        guard !originalKnown || confusion, confusion || strokes.count >= 4 || shortUnknown, now() < deadline else { return (nil, nil) }
        var matches: [(strokes: [LayoutStroke], frequency: Int)] = []
        var confusionMatches: [(strokes: [LayoutStroke], frequency: Int)] = []
        var checked = Set<String>()
        for (index, stroke) in strokes.enumerated() {
            for code in neighbors(of: stroke.code, table: table) {
                guard now() < deadline else { return (nil, nil) }
                var swapsConfusion = false
                if confusion {
                    let source = table.string([stroke], in: .russian).lowercased()
                    let target = table.string([LayoutStroke(code)], in: .russian)
                    swapsConfusion = (source == "б" && target == "ю") || (source == "ю" && target == "б")
                    guard shortKnown || swapsConfusion else { continue }
                }
                var variant = strokes
                variant[index] = LayoutStroke(code, shift: stroke.shift, capsLock: stroke.capsLock)
                let text = table.string(variant, in: .russian).lowercased()
                guard checked.insert(text).inserted, !LayoutTypoTerms.blocks(candidate.original, replacement: text) else { continue }
                let frequency = lexicon.frequency(text, language: .russian)
                guard now() < deadline else { return (nil, nil) }
                if confusion {
                    if swapsConfusion && frequency >= 20 { confusionMatches.append((variant, frequency)) }
                    if shortKnown && frequency > 0 { matches.append((variant, frequency)) }
                } else if shortUnknown {
                    if frequency > 0 { matches.append((variant, frequency)) }
                } else {
                    guard let variantKnown = isKnown(text), now() < deadline else { return (nil, nil) }
                    if variantKnown {
                        matches.append((variant, frequency))
                        if lexicon.isEmpty, matches.count > 1 { return (nil, .typoAmbiguous) }
                    }
                }
            }
        }
        guard now() < deadline else { return (nil, nil) }
        if shortUnknown || shortKnown {
            matches.sort { $0.frequency > $1.frequency }
            if let best = matches.first, best.frequency >= (shortKnown ? 1000 : 100),
               matches.dropFirst().first.map({ $0.frequency <= best.frequency / 10 }) ?? true {
                return now() < deadline ? (best.strokes, nil) : (nil, nil)
            }
            if shortUnknown { return (nil, matches.count > 1 ? .typoAmbiguous : nil) }
        }
        if confusion { matches = confusionMatches }
        if matches.count <= 1 { return (matches.first?.strokes, nil) }
        if !confusion {
            matches.sort { $0.frequency > $1.frequency }
            if matches[0].frequency >= 5, matches[1].frequency <= matches[0].frequency / 2 {
                return now() < deadline ? (matches[0].strokes, nil) : (nil, nil)
            }
        }
        return (nil, .typoAmbiguous)
    }
}
