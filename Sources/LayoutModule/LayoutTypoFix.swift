import Foundation
import HomyakCore

public enum LayoutTypoFix {
    // Cold exact lookups can exceed 150 ms. One shared budget covers the
    // remaining search only after keyboard release; the next key cancels it.
    public static let insertionInterval: TimeInterval = 0.5
    private static let rows: [[UInt16]] = [
        [12, 13, 14, 15, 17, 16, 32, 34, 31, 35, 33, 30],
        [0, 1, 2, 3, 5, 4, 38, 40, 37, 41, 39],
        [6, 7, 8, 9, 11, 45, 46, 43, 47, 44]
    ]
    public static func frequentNeighbor(_ strokes: [LayoutStroke], table: LayoutTable, lexicon: LayoutLexicon) -> [LayoutStroke]? {
        guard let candidate = candidate(strokes, current: .russian, table: table, enabled: true) else { return nil }
        var found: [(strokes: [LayoutStroke], frequency: Int)] = []
        var checked = Set<String>()
        for (index, stroke) in strokes.enumerated() {
            for code in neighbors(of: stroke.code, table: table) {
                var variant = strokes
                variant[index] = LayoutStroke(code, shift: stroke.shift, capsLock: stroke.capsLock)
                let text = table.string(variant, in: .russian).lowercased()
                guard checked.insert(text).inserted, !LayoutTypoTerms.blocks(candidate.original, replacement: text) else { continue }
                let frequency = lexicon.frequency(text, language: .russian)
                if frequency > 0 { found.append((variant, frequency)) }
            }
        }
        found.sort { $0.frequency > $1.frequency }
        guard let best = found.first, best.frequency >= 10,
              found.dropFirst().first.map({ $0.frequency <= best.frequency / 10 }) ?? true else { return nil }
        return best.strokes
    }
    public static func neighbors(of code: UInt16, table: LayoutTable) -> [UInt16] {
        keys(near: code, table: table) { row, index in [(row, index - 1), (row, index + 1)] }
    }
    public static func diagonals(of code: UInt16, table: LayoutTable) -> [UInt16] {
        keys(near: code, table: table) { row, index in [(row - 1, index), (row - 1, index + 1), (row + 1, index - 1), (row + 1, index)] }
    }
    private static func keys(near code: UInt16, table: LayoutTable, positions: (Int, Int) -> [(Int, Int)]) -> [UInt16] {
        guard table.sourceIDs[.russian] == LayoutLanguage.russian.rawValue,
              let row = rows.firstIndex(where: { $0.contains(code) }), let index = rows[row].firstIndex(of: code) else { return [] }
        return positions(row, index).compactMap { row, index in
            guard rows.indices.contains(row), rows[row].indices.contains(index) else { return nil }
            let code = rows[row][index]
            return russianLetter(table.string([LayoutStroke(code)], in: .russian)) ? code : nil
        }
    }
    static let twoEditMinimum = 300
    private static let alphabet = Array("абвгдеёжзийклмнопрстуфхцчшщъыьэюя")
    public static func twoEdits(_ word: [Character], table: LayoutTable, lexicon: LayoutLexicon, deadline: TimeInterval, now: () -> TimeInterval) -> String? {
        var index: [Character: UInt8] = [:]
        for (position, letter) in alphabet.enumerated() { index[letter] = UInt8(position) }
        let encoded: [[UInt8]] = alphabet.map { Array(String($0).utf8) }
        var adjacent = [[UInt8]](repeating: [], count: alphabet.count)
        for code in rows.joined() {
            guard let letter = table.string([LayoutStroke(code)], in: .russian).first, let position = index[letter] else { continue }
            adjacent[Int(position)] = neighbors(of: code, table: table).compactMap { table.string([LayoutStroke($0)], in: .russian).first.flatMap { index[$0] } }
        }
        var typed: [UInt8] = []
        for letter in word {
            guard let position = index[letter] else { return nil }
            typed.append(position)
        }
        let letterCount = UInt8(alphabet.count)
        func edits(_ letters: [UInt8], into visit: ([UInt8]) -> Bool) -> Bool {
            let count = letters.count
            guard count >= 2 else { return true }
            var variant = letters
            for position in 0..<(count - 1) where letters[position] != letters[position + 1] {
                variant.swapAt(position, position + 1)
                guard visit(variant) else { return false }
                variant.swapAt(position, position + 1)
            }
            for position in 1..<(count - 1) {
                var shorter = letters
                shorter.remove(at: position)
                guard visit(shorter) else { return false }
            }
            for position in 1..<count {
                var longer = letters
                longer.insert(0, at: position)
                for letter in 0..<letterCount {
                    longer[position] = letter
                    guard visit(longer) else { return false }
                }
            }
            for position in 0..<count {
                let original = letters[position]
                for letter in adjacent[Int(original)] {
                    variant[position] = letter
                    guard visit(variant) else { return false }
                }
                variant[position] = original
            }
            return true
        }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(160)
        func fingerprint(_ letters: [UInt8]) -> UInt64 {
            bytes.removeAll(keepingCapacity: true)
            for letter in letters { bytes.append(contentsOf: encoded[Int(letter)]) }
            return bytes.withUnsafeBytes { LayoutLexicon.fingerprint(lowercaseUTF8: $0) }
        }
        var firstSeen = Set<[UInt8]>()
        var firstEdits: [[UInt8]] = []
        _ = edits(typed) { variant in
            if firstSeen.insert(variant).inserted { firstEdits.append(variant) }
            return true
        }
        var seen = Set<UInt64>([fingerprint(typed)])
        seen.reserveCapacity(firstEdits.count * 200)
        var best: (letters: [UInt8], frequency: Int)?
        var runnerUp = 0
        var lookups = 0
        for variant in firstEdits {
            let complete = edits(variant) { second in
                let key = fingerprint(second)
                guard seen.insert(key).inserted else { return true }
                lookups += 1
                if lookups % 4096 == 0, !(now() < deadline) { return false }
                let frequency = lexicon.frequency(fingerprint: key)
                guard frequency > 0 else { return true }
                if let current = best, current.frequency >= frequency {
                    runnerUp = max(runnerUp, frequency)
                } else {
                    runnerUp = max(runnerUp, best?.frequency ?? 0)
                    best = (second, frequency)
                }
                return true
            }
            guard complete, now() < deadline else { return nil }
        }
        guard let best, best.frequency >= twoEditMinimum, max(1, runnerUp) <= best.frequency / 10 else { return nil }
        return String(best.letters.map { alphabet[Int($0)] })
    }
    private static func russianLetter(_ text: String) -> Bool {
        text.unicodeScalars.count == 1 && text.unicodeScalars.allSatisfy { (0x0430...0x044F).contains($0.value) || $0.value == 0x0451 }
    }
    public static func candidate(_ strokes: [LayoutStroke], current: LayoutLanguage, table: LayoutTable, enabled: Bool, rule: LayoutRuleAction? = nil) -> LayoutCandidate? {
        guard enabled, current == .russian, table.sourceIDs[.russian] == LayoutLanguage.russian.rawValue, rule != .keep,
              (2...64).contains(strokes.count), strokes.allSatisfy({ !$0.keepsQuote }) else { return nil }
        let text = table.string(strokes, in: current)
        let letters = hyphenated(strokes, table: table) == nil ? text : text.replacingOccurrences(of: "0", with: "")
        guard !LayoutTypoTerms.exactMatch(text), text.count == strokes.count, letters.unicodeScalars.allSatisfy({ russianLetter(String($0).lowercased()) }),
              letters == letters.lowercased() || letters == letters.uppercased() || letters.dropFirst() == letters.dropFirst().lowercased() || initialCapitals(letters) else { return nil }
        return LayoutCandidate(original: text.lowercased(), alternate: table.string(strokes, in: current.other).lowercased(), language: current)
    }
    public static func hyphenated(_ strokes: [LayoutStroke], table: LayoutTable) -> [LayoutStroke]? {
        guard let hyphen = table.strokes(for: "-", in: .russian)?.first, !hyphen.shift else { return nil }
        var result = strokes
        for index in strokes.indices where table.string([strokes[index]], in: .russian) == "0" {
            guard index > 0, index < strokes.count - 1,
                  russianLetter(table.string([strokes[index - 1]], in: .russian).lowercased()),
                  russianLetter(table.string([strokes[index + 1]], in: .russian).lowercased()) else { return nil }
            result[index] = LayoutStroke(hyphen.code, capsLock: strokes[index].capsLock)
        }
        return result == strokes ? nil : result
    }
    public static func initialCapitals(_ text: String) -> Bool {
        let letters = Array(text)
        return letters.count >= 3 && letters[0].isUppercase && letters[1].isUppercase && letters.dropFirst(2).allSatisfy { $0.isLowercase }
    }
    public static func reflexiveStem(_ word: String) -> String? {
        guard word.count >= 5, word.hasSuffix("ся") || word.hasSuffix("сь") else { return nil }
        let stem = String(word.dropLast(2))
        guard let last = stem.last, "аеёиоуыэюя".contains(last) == word.hasSuffix("сь") else { return nil }
        return stem
    }
    public static func replacement(_ strokes: [LayoutStroke], current: LayoutLanguage, table: LayoutTable, enabled: Bool,
                                   layoutConverted: Bool = false, allowInsertion: Bool = true, hyphen: Bool = true, prepareInsertion: (() -> TimeInterval?)? = nil, rule: LayoutRuleAction? = nil, lexicon: LayoutLexicon = LayoutLexicon(url: nil), deadline: TimeInterval,
                                   now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                                   known: (String, LayoutLanguage) -> Bool?) -> (strokes: [LayoutStroke]?, rejection: LayoutLogEvent?) {
        guard !layoutConverted, let candidate = candidate(strokes, current: current, table: table, enabled: enabled, rule: rule) else { return (nil, nil) }
        var releaseAttempted = false
        var releasedDeadline: TimeInterval?
        func prepareReleasedSearch() -> Bool {
            let time = now()
            guard time.isFinite else { return false }
            if let releasedDeadline { return time < releasedDeadline }
            guard !releaseAttempted, allowInsertion, (4..<64).contains(strokes.count), let prepareInsertion else { return false }
            releaseAttempted = true
            guard let prepared = prepareInsertion(), prepared.isFinite else { return false }
            releasedDeadline = prepared
            // Replaying queued input in prepareInsertion may cancel this job.
            let afterRelease = now()
            return afterRelease.isFinite && afterRelease < prepared
        }
        func withinDeadline() -> Bool {
            let time = now()
            guard time.isFinite else { return false }
            if let releasedDeadline { return time < releasedDeadline }
            return time < deadline || prepareReleasedSearch()
        }
        guard withinDeadline() else { return (nil, nil) }
        func isKnown(_ text: String) -> Bool? {
            lexicon.contains(text, language: .russian) ? true : known(text, .russian)
        }
        let typed = table.string(strokes, in: current)
        if let fixed = hyphenated(strokes, table: table) {
            guard hyphen, !initialCapitals(typed.replacingOccurrences(of: "0", with: "")) else { return (nil, nil) }
            for part in candidate.original.split(separator: "0").map(String.init) {
                let partKnown = part.count == 1 ? LayoutCandidate.singleLetterWords[.russian]?.contains(part) : isKnown(part)
                guard partKnown == true, withinDeadline() else { return (nil, nil) }
            }
            return (fixed, nil)
        }
        if initialCapitals(typed) {
            guard !LayoutTypoTerms.keepsCapitals(typed), known(String(typed.prefix(1)) + typed.dropFirst().lowercased(), .russian) == true, withinDeadline() else { return (nil, nil) }
            var fixed = strokes
            fixed[1] = LayoutStroke(strokes[1].code)
            return (fixed, nil)
        }
        guard let lowerKnown = isKnown(candidate.original), withinDeadline() else { return (nil, nil) }
        var originalKnown = lowerKnown
        if !originalKnown {
            guard let capitalizedKnown = isKnown(candidate.original.prefix(1).uppercased() + candidate.original.dropFirst()), withinDeadline() else { return (nil, nil) }
            originalKnown = capitalizedKnown
        }
        if !originalKnown, let stem = reflexiveStem(candidate.original) {
            guard let stemKnown = isKnown(stem), withinDeadline() else { return (nil, nil) }
            if stemKnown { return (nil, nil) }
        }
        let confusion = originalKnown && !lexicon.isEmpty && lexicon.frequency(candidate.original, language: .russian) == 0
        let shortUnknown = !originalKnown && strokes.count < 4 && !lexicon.isEmpty
        let shortKnown = confusion && (strokes.count == 2 || (!lowerKnown && typed == typed.lowercased()))
        guard !originalKnown || confusion, confusion || strokes.count >= 4 || shortUnknown, withinDeadline() else { return (nil, nil) }
        var matches: [(strokes: [LayoutStroke], frequency: Int)] = []
        var confusionMatches: [(strokes: [LayoutStroke], frequency: Int)] = []
        var checked = Set<String>()
        for (index, stroke) in strokes.enumerated() {
            for code in neighbors(of: stroke.code, table: table) {
                guard withinDeadline() else { return (nil, nil) }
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
                guard withinDeadline() else { return (nil, nil) }
                if confusion {
                    if swapsConfusion && frequency >= 20 { confusionMatches.append((variant, frequency)) }
                    if shortKnown && frequency > 0 { matches.append((variant, frequency)) }
                } else if shortUnknown {
                    if frequency > 0 { matches.append((variant, frequency)) }
                } else {
                    guard let variantKnown = isKnown(text), withinDeadline() else { return (nil, nil) }
                    if variantKnown {
                        matches.append((variant, frequency))
                        if lexicon.isEmpty, matches.count > 1 { return (nil, .typoAmbiguous) }
                    }
                }
            }
        }
        guard withinDeadline() else { return (nil, nil) }
        if !confusion && !shortUnknown && matches.isEmpty {
            let diagonal = strokes.indices.flatMap { index in
                diagonals(of: strokes[index].code, table: table).map { code in
                    var variant = strokes
                    variant[index] = LayoutStroke(code, shift: strokes[index].shift, capsLock: strokes[index].capsLock)
                    return variant
                }
            }
            let swapped = strokes.indices.dropLast().compactMap { index -> [LayoutStroke]? in
                guard strokes[index].code != strokes[index + 1].code else { return nil }
                var variant = strokes
                variant[index] = LayoutStroke(strokes[index + 1].code, shift: strokes[index].shift, capsLock: strokes[index].capsLock)
                variant[index + 1] = LayoutStroke(strokes[index].code, shift: strokes[index + 1].shift, capsLock: strokes[index + 1].capsLock)
                return variant
            }
            for variants in [diagonal, swapped] {
                var found: [(strokes: [LayoutStroke], frequency: Int)] = []
                for variant in variants {
                    guard withinDeadline() else { return (nil, nil) }
                    let text = table.string(variant, in: .russian).lowercased()
                    guard checked.insert(text).inserted, !LayoutTypoTerms.blocks(candidate.original, replacement: text) else { continue }
                    let frequency = lexicon.frequency(text, language: .russian)
                    if frequency > 0 { found.append((variant, frequency)) }
                }
                found.sort { $0.frequency > $1.frequency }
                guard let best = found.first, best.frequency >= 20 else { continue }
                guard found.dropFirst().first.map({ $0.frequency <= best.frequency / 10 }) ?? true else { return (nil, .typoAmbiguous) }
                return withinDeadline() ? (best.strokes, nil) : (nil, nil)
            }
        }
        if allowInsertion && !originalKnown && strokes.count >= 4 && strokes.count < 64 && matches.isEmpty {
            let insertionDeadline: TimeInterval
            if prepareInsertion != nil {
                guard prepareReleasedSearch(), let prepared = releasedDeadline else { return (nil, nil) }
                insertionDeadline = prepared
            } else { insertionDeadline = deadline }
            let original = table.string(strokes, in: .russian)
            let titled = original.first?.isUppercase == true && original.dropFirst() == original.dropFirst().lowercased()
            let letters = Array(candidate.original)
            var seen = Set<String>()
            var groups: [[(text: String, frequency: Int)]] = [[], [], []]
            func add(_ text: String, to group: Int) {
                guard group == 2 || !checked.contains(text), seen.insert(text).inserted,
                      !LayoutTypoTerms.blocks(candidate.original, replacement: text) else { return }
                groups[group].append((text, lexicon.frequency(text, language: .russian)))
            }
            for index in 1..<letters.count {
                for letter in "абвгдеёжзийклмнопрстуфхцчшщъыьэюя" {
                    var variant = letters
                    variant.insert(letter, at: index)
                    add(String(variant), to: 0)
                }
            }
            for index in 1..<(letters.count - 1) {
                var variant = letters
                variant.remove(at: index)
                add(String(variant), to: 1)
            }
            for index in letters.indices.dropLast() where letters[index] != letters[index + 1] {
                var variant = letters
                variant.swapAt(index, index + 1)
                add(String(variant), to: 2)
            }
            func diagonalKnown() -> Bool? {
                for index in strokes.indices {
                    for code in diagonals(of: strokes[index].code, table: table) {
                        var variant = strokes
                        variant[index] = LayoutStroke(code)
                        let text = table.string(variant, in: .russian).lowercased()
                        guard !LayoutTypoTerms.blocks(candidate.original, replacement: text) else { continue }
                        guard let known = isKnown(text), now() < insertionDeadline else { return nil }
                        if known { return true }
                    }
                }
                return false
            }
            var swapsBlocked: Bool?
            func blocksSwaps() -> Bool? {
                if swapsBlocked == nil { swapsBlocked = diagonalKnown() }
                return swapsBlocked
            }
            var known: [[(text: String, frequency: Int)]] = [[], [], []]
            let frequent = groups.enumerated().flatMap { index, group in group.filter { $0.frequency > 0 }.map { (group: index, item: $0) } }
            var decided = false
            if frequent.count == 1 {
                if frequent[0].group == 2 {
                    guard let blocked = blocksSwaps() else { return (nil, nil) }
                    decided = !blocked
                } else { decided = true }
                if decided { known[frequent[0].group] = [frequent[0].item] }
            }
            if !decided {
                for (index, group) in groups.enumerated() {
                    for item in group {
                        guard now() < insertionDeadline else { return (nil, nil) }
                        guard let isWord = item.frequency > 0 ? true : isKnown(item.text), now() < insertionDeadline else { return (nil, nil) }
                        if isWord { known[index].append(item) }
                    }
                }
                if !known[2].isEmpty {
                    guard let blocked = blocksSwaps() else { return (nil, nil) }
                    if blocked { known[2] = [] }
                }
            }
            guard now() < insertionDeadline else { return (nil, nil) }
            let found = known.flatMap { $0 }
            let count = found.count
            var unique: String?
            if count == 1 { unique = found[0].text }
            else if known.filter({ !$0.isEmpty }).count > 1 {
                // Frequency may choose between edit classes, but never between
                // multiple candidates within the winning class. Inspect every
                // known competitor before accepting the tenfold advantage.
                for (index, group) in known.enumerated() where group.count == 1 {
                    let best = group[0]
                    let otherFrequency = max(1, known.enumerated().filter { $0.offset != index }.flatMap { $0.element }.map(\.frequency).max() ?? 0)
                    if best.frequency >= 20, otherFrequency <= best.frequency / 10 {
                        unique = best.text
                        break
                    }
                }
            }
            if unique == nil, count > 1 {
                let used = found.filter { $0.frequency > 0 }
                if used.count == 1 { unique = used[0].text }
            }
            if let unique {
                guard !titled || lexicon.frequency(unique, language: .russian) >= 20 else { return (nil, nil) }
                let result = original == original.uppercased() ? unique.uppercased() :
                    (original.first?.isUppercase == true ? unique.prefix(1).uppercased() + unique.dropFirst() : unique)
                guard now() < insertionDeadline else { return (nil, nil) }
                return (table.strokes(for: result, in: .russian), nil)
            }
            if count > 1 { return (nil, .typoAmbiguous) }
            if letters.count >= 5, original == original.lowercased(), !lexicon.isEmpty {
                guard let blocked = blocksSwaps() else { return (nil, nil) }
                if !blocked {
                    guard let fixed = twoEdits(letters, table: table, lexicon: lexicon, deadline: insertionDeadline, now: now),
                          !LayoutTypoTerms.blocks(candidate.original, replacement: fixed), now() < insertionDeadline else { return (nil, nil) }
                    return (table.strokes(for: fixed, in: .russian), nil)
                }
            }
        }
        if shortUnknown || shortKnown {
            matches.sort { $0.frequency > $1.frequency }
            if let best = matches.first, best.frequency >= (shortKnown ? 1000 : 100),
               matches.dropFirst().first.map({ $0.frequency <= best.frequency / 10 }) ?? true {
                return withinDeadline() ? (best.strokes, nil) : (nil, nil)
            }
            if shortUnknown { return (nil, matches.count > 1 ? .typoAmbiguous : nil) }
        }
        if confusion { matches = confusionMatches }
        if matches.count <= 1 { return (matches.first?.strokes, nil) }
        if !confusion {
            matches.sort { $0.frequency > $1.frequency }
            if matches[0].frequency >= 5, matches[1].frequency <= matches[0].frequency / 2 {
                return withinDeadline() ? (matches[0].strokes, nil) : (nil, nil)
            }
        }
        return (nil, .typoAmbiguous)
    }
}
