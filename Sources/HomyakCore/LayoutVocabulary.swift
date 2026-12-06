import Foundation
import CryptoKit

public enum LayoutRuleAction: String, Codable, CaseIterable {
    case keep, convert
    public var title: String { self == .keep ? "Не переключать" : "Переключать" }
}

public enum LayoutRuleSource: String, Codable {
    case dictionary, learned, manual
    public var title: String {
        switch self {
        case .dictionary: return "Словарь"
        case .learned: return "Выучено"
        case .manual: return "Вручную"
        }
    }
}

public struct LayoutRule: Codable, Equatable {
    public let word: String
    public let action: LayoutRuleAction
    public let source: LayoutRuleSource
    public let confirmations: Int
    public let date: Date
}

public struct LayoutLearningCandidate: Codable, Equatable {
    public let action: LayoutRuleAction
    public let confirmations: Int
    public let date: Date
}

public enum LayoutLearningEvent: String {
    case candidate = "learning: candidate"
    case rule = "learning: rule"
    case reset = "learning: reset"
}

public final class LayoutVocabulary {
    private struct Storage: Codable {
        var rules: [String: LayoutRule] = [:]
        var candidates: [String: LayoutLearningCandidate] = [:]
        var removedDictionaryHashes: Set<String> = []
        var legacyHashes: Set<String> = []
        var migratedCandidates = false
        private enum CodingKeys: String, CodingKey { case rules, candidates, candidateFingerprints, removedDictionaryHashes, removedDictionaryWords }
        init() {}
        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            rules = try values.decodeIfPresent([String: LayoutRule].self, forKey: .rules) ?? [:]
            candidates = try values.decodeIfPresent([String: LayoutLearningCandidate].self, forKey: .candidateFingerprints) ?? [:]
            let legacy = try values.decodeIfPresent([String: LayoutRule].self, forKey: .candidates) ?? [:]
            for candidate in legacy.values {
                candidates[LayoutVocabulary.candidateFingerprint(candidate.word, action: candidate.action)] = LayoutLearningCandidate(action: candidate.action, confirmations: candidate.confirmations, date: candidate.date)
            }
            migratedCandidates = values.contains(.candidates)
            removedDictionaryHashes = try values.decodeIfPresent(Set<String>.self, forKey: .removedDictionaryHashes) ?? []
            legacyHashes = Set((try values.decodeIfPresent(Set<String>.self, forKey: .removedDictionaryWords) ?? []).map(LayoutVocabulary.fingerprint))
        }
        func encode(to encoder: Encoder) throws {
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encode(rules, forKey: .rules)
            try values.encode(candidates, forKey: .candidateFingerprints)
            try values.encode(removedDictionaryHashes, forKey: .removedDictionaryHashes)
        }
    }
    private static let persistence = DispatchQueue(label: "Homyak layout vocabulary persistence", qos: .utility)
    private let lock = NSRecursiveLock()
    private let defaults: UserDefaults
    private let now: () -> Date
    private var revision = 0
    private var saving = false
    private var storage: Storage
    private var dictionaryHashes: Set<String> = []
    public var onChange: (() -> Void)?
    public init(defaults: UserDefaults, now: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.now = now
        storage = Self.persistence.sync { defaults.data(forKey: "layoutVocabulary").flatMap { try? JSONDecoder().decode(Storage.self, from: $0) } ?? Storage() }
        lock.lock(); defer { lock.unlock() }
        dictionaryHashes = Set(storage.rules.values.filter { $0.source == .dictionary }.map { Self.fingerprint($0.word) })
        if !storage.legacyHashes.isEmpty || storage.migratedCandidates { save() }
        prune()
    }
    public static func key(_ word: String) -> String { word.precomposedStringWithCanonicalMapping.lowercased() }
    private static func fingerprint(_ word: String) -> String {
        SHA256.hash(data: Data(key(word).utf8)).map { String(format: "%02x", $0) }.joined()
    }
    private static func candidateFingerprint(_ word: String, action: LayoutRuleAction) -> String {
        fingerprint(key(word) + "\u{0}" + action.rawValue)
    }
    private func removeCandidates(for word: String) {
        for action in LayoutRuleAction.allCases { storage.candidates.removeValue(forKey: Self.candidateFingerprint(word, action: action)) }
    }
    public static func valid(_ word: String) -> Bool {
        !word.isEmpty && word.count <= 64 && word.unicodeScalars.allSatisfy { CharacterSet.letters.contains($0) || (48...57).contains($0.value) || ",.;'[]`<>:\"{}~".unicodeScalars.contains($0) }
    }
    public static func learnable(_ word: String) -> Bool {
        valid(word) && word.count <= 30 && word.unicodeScalars.contains { CharacterSet.letters.contains($0) }
    }
    public func flush() { Self.persistence.sync {} }
    public var rules: [LayoutRule] {
        lock.lock(); defer { lock.unlock() }
        prune()
        return storage.rules.values.sorted { Self.key($0.word) < Self.key($1.word) }
    }
    public var candidates: [LayoutLearningCandidate] {
        lock.lock(); defer { lock.unlock() }
        prune()
        return storage.candidates.sorted { $0.key < $1.key }.map(\.value)
    }
    public func candidate(for word: String, action: LayoutRuleAction) -> LayoutLearningCandidate? {
        lock.lock(); defer { lock.unlock() }
        prune()
        return storage.candidates[Self.candidateFingerprint(word, action: action)]
    }
    public func action(for word: String) -> LayoutRuleAction? {
        lock.lock(); defer { lock.unlock() }
        return storage.rules[Self.key(word)]?.action
    }
    public func rule(for word: String) -> LayoutRule? {
        lock.lock(); defer { lock.unlock() }
        return storage.rules[Self.key(word)]
    }
    public func keepsPrefix(_ prefix: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let prefix = Self.key(prefix)
        return storage.rules.contains { key, rule in
            rule.action == .keep && (key.hasPrefix(prefix) || prefix.hasPrefix(key))
        }
    }
    public func add(_ word: String, action: LayoutRuleAction) {
        lock.lock(); defer { lock.unlock() }
        guard Self.valid(word) else { return }
        let key = Self.key(word)
        storage.rules[key] = LayoutRule(word: word, action: action, source: .manual, confirmations: 0, date: now())
        removeCandidates(for: word)
        save()
    }
    public func remove(_ word: String) {
        lock.lock(); defer { lock.unlock() }
        let key = Self.key(word)
        let hash = Self.fingerprint(word)
        if dictionaryHashes.contains(hash) { storage.removedDictionaryHashes.insert(hash) }
        storage.rules.removeValue(forKey: key)
        removeCandidates(for: word)
        save()
    }
    public func importSeed(from bundle: Bundle = .main) {
        importSeed(url: bundle.url(forResource: "layout-seed", withExtension: "txt"))
    }
    public func importSeed(url: URL?) {
        lock.lock(); defer { lock.unlock() }
        guard let url, let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        var changed = false
        for line in text.split(whereSeparator: \.isNewline) {
            let word = line.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = Self.key(word)
            guard Self.valid(word) else { continue }
            let hash = Self.fingerprint(word)
            dictionaryHashes.insert(hash)
            if storage.legacyHashes.contains(hash) { changed = storage.removedDictionaryHashes.insert(hash).inserted || changed }
            guard !storage.removedDictionaryHashes.contains(hash), storage.rules[key] == nil else { continue }
            storage.rules[key] = LayoutRule(word: word, action: .keep, source: .dictionary, confirmations: 0, date: now())
            removeCandidates(for: word)
            changed = true
        }
        if changed { save() }
    }
    @discardableResult public func keepAfterTypoUndo(_ word: String) -> LayoutLearningEvent? {
        lock.lock(); defer { lock.unlock() }
        guard Self.valid(word), word.unicodeScalars.contains(where: { CharacterSet.letters.contains($0) }) else { return nil }
        let key = Self.key(word)
        guard storage.rules[key]?.action != .keep else { return nil }
        storage.rules[key] = LayoutRule(word: word, action: .keep, source: .manual, confirmations: 1, date: now())
        removeCandidates(for: word)
        save()
        return .rule
    }
    @discardableResult public func signal(_ word: String, action: LayoutRuleAction) -> LayoutLearningEvent? {
        lock.lock(); defer { lock.unlock() }
        prune()
        guard Self.learnable(word) else { return nil }
        let key = Self.key(word)
        guard storage.rules[key] == nil else { return nil }
        let hash = Self.candidateFingerprint(word, action: action)
        let date = now()
        if let candidate = storage.candidates[hash] {
            guard date.timeIntervalSince(candidate.date) >= 600 else { return nil }
            storage.rules[key] = LayoutRule(word: word, action: action, source: .learned, confirmations: 2, date: date)
            removeCandidates(for: word)
            prune()
            save()
            return .rule
        }
        removeCandidates(for: word)
        storage.candidates[hash] = LayoutLearningCandidate(action: action, confirmations: 1, date: date)
        prune()
        save()
        return .candidate
    }
    @discardableResult public func leftUnchanged(_ word: String, action: LayoutRuleAction) -> LayoutLearningEvent? {
        lock.lock(); defer { lock.unlock() }
        prune()
        let hash = Self.candidateFingerprint(word, action: action)
        guard storage.candidates.removeValue(forKey: hash) != nil else { return nil }
        save()
        return .reset
    }
    private func prune() {
        let before = storage.candidates.count + storage.rules.count
        storage.candidates = storage.candidates.filter { now().timeIntervalSince($0.value.date) <= 30 * 86400 }
        if storage.candidates.count > 500 {
            let candidates = storage.candidates.sorted { $0.value.date == $1.value.date ? $0.key < $1.key : $0.value.date < $1.value.date }
            for entry in candidates.prefix(candidates.count - 500) { storage.candidates.removeValue(forKey: entry.key) }
        }
        if storage.rules.count > 2000 {
            let learned = storage.rules.filter { $0.value.source == .learned }
            if learned.count > 2000 {
                let oldest = learned.sorted { $0.value.date == $1.value.date ? $0.key < $1.key : $0.value.date < $1.value.date }
                for entry in oldest.prefix(learned.count - 2000) { storage.rules.removeValue(forKey: entry.key) }
            }
        }
        if storage.candidates.count + storage.rules.count != before { save() }
    }
    private func save() {
        revision += 1
        if !saving {
            saving = true
            Self.persistence.async { [self] in
                while true {
                    lock.lock()
                    let snapshot = storage
                    let version = revision
                    lock.unlock()
                    if let data = try? JSONEncoder().encode(snapshot) { defaults.set(data, forKey: "layoutVocabulary") }
                    lock.lock()
                    if revision == version {
                        saving = false
                        lock.unlock()
                        return
                    }
                    lock.unlock()
                }
            }
        }
        onChange?()
    }
}
