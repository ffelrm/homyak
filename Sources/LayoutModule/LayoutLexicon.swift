import Foundation
import CryptoKit

public struct LayoutLexicon {
    private let frequencies: [UInt64: Int]
    public var isEmpty: Bool { frequencies.isEmpty }
    public init(bundle: Bundle = .main) {
        self.init(urls: ["layout-lexicon-shared", "layout-lexicon-personal"].compactMap { bundle.url(forResource: $0, withExtension: "txt") })
    }
    public init(url: URL?) {
        self.init(urls: url.map { [$0] } ?? [])
    }
    public init(urls: [URL]) {
        var counts: [UInt64: Int] = [:]
        for url in urls {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            for line in text.split(whereSeparator: \.isNewline) {
                let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
                guard fields.count == 2, fields[0].utf8.count == 16,
                      fields[0].utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }),
                      let fingerprint = UInt64(fields[0], radix: 16),
                      fields[1].utf8.allSatisfy({ (48...57).contains($0) }), let count = Int(fields[1]), count > 0 else { continue }
                let sum = counts[fingerprint, default: 0].addingReportingOverflow(count)
                counts[fingerprint] = sum.overflow ? Int.max : sum.partialValue
            }
        }
        frequencies = counts
    }
    public static func fingerprint(_ word: String) -> UInt64 {
        SHA256.hash(data: Data(("homyak-lexicon:" + word.lowercased()).utf8)).prefix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
    }
    private static let seed: SHA256 = {
        var hasher = SHA256()
        hasher.update(data: Data("homyak-lexicon:".utf8))
        return hasher
    }()
    public static func fingerprint(lowercaseUTF8 bytes: UnsafeRawBufferPointer) -> UInt64 {
        var hasher = seed
        hasher.update(bufferPointer: bytes)
        return hasher.finalize().withUnsafeBytes { digest in digest.prefix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) } }
    }
    public func frequency(fingerprint: UInt64) -> Int { frequencies[fingerprint, default: 0] }
    public func contains(_ text: String, language: LayoutLanguage) -> Bool {
        frequency(text, language: language) > 0
    }
    public func frequency(_ text: String, language: LayoutLanguage) -> Int {
        let lower = text.lowercased()
        guard !frequencies.isEmpty, !lower.isEmpty, lower.unicodeScalars.allSatisfy({
            language == .russian ? (0x0430...0x044F).contains($0.value) || $0.value == 0x0451 : (0x61...0x7A).contains($0.value)
        }) else { return 0 }
        return frequencies[Self.fingerprint(lower), default: 0]
    }
}
