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
        let positions = [(row, index - 1), (row, index + 1), (row - 1, index), (row - 1, index + 1), (row + 1, index - 1), (row + 1, index)]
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
              (4...64).contains(strokes.count), strokes.allSatisfy({ !$0.keepsQuote }) else { return nil }
        let text = table.string(strokes, in: current)
        guard text.count == strokes.count, text.unicodeScalars.allSatisfy({ russianLetter(String($0).lowercased()) }),
              text == text.lowercased() || text == text.uppercased() || text.dropFirst() == text.dropFirst().lowercased() else { return nil }
        return LayoutCandidate(original: text.lowercased(), alternate: table.string(strokes, in: current.other).lowercased(), language: current)
    }
    public static func replacement(_ strokes: [LayoutStroke], current: LayoutLanguage, table: LayoutTable, enabled: Bool,
                                   layoutConverted: Bool = false, rule: LayoutRuleAction? = nil, deadline: TimeInterval,
                                   now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                                   known: (String, LayoutLanguage) -> Bool?) -> (strokes: [LayoutStroke]?, rejection: LayoutLogEvent?) {
        guard !layoutConverted, let candidate = candidate(strokes, current: current, table: table, enabled: enabled, rule: rule), now() < deadline,
              let originalKnown = known(candidate.original, .russian), now() < deadline, !originalKnown,
              let capitalizedKnown = known(candidate.original.prefix(1).uppercased() + candidate.original.dropFirst(), .russian),
              now() < deadline, !capitalizedKnown else { return (nil, nil) }
        var match: [LayoutStroke]?
        var checked = Set<String>()
        for (index, stroke) in strokes.enumerated() {
            for code in neighbors(of: stroke.code, table: table) {
                guard now() < deadline else { return (nil, nil) }
                var variant = strokes
                variant[index] = LayoutStroke(code, shift: stroke.shift, capsLock: stroke.capsLock)
                let text = table.string(variant, in: .russian).lowercased()
                guard checked.insert(text).inserted else { continue }
                guard let isKnown = known(text, .russian), now() < deadline else { return (nil, nil) }
                if isKnown {
                    if match != nil { return (nil, .typoAmbiguous) }
                    match = variant
                }
            }
        }
        return now() < deadline ? (match, nil) : (nil, nil)
    }
}
