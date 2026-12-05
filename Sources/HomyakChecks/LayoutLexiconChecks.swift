import AppKit
import CryptoKit
import HomyakCore
import LayoutModule

func layoutLexiconChecks(table: LayoutTable) throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("homyak-lexicon-" + UUID().uuidString)
    let bundleURL = folder.appendingPathComponent("Fixture.bundle")
    let resources = bundleURL.appendingPathComponent("Contents/Resources")
    try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let plist = ["CFBundleIdentifier": "local.pult.lexicon-fixture", "CFBundlePackageType": "BNDL"]
    try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: bundleURL.appendingPathComponent("Contents/Info.plist"))
    let file = resources.appendingPathComponent("layout-lexicon-personal.txt")
    try [layoutLexiconLine("Коворк", frequency: 4), layoutLexiconLine("запушу", frequency: 3), layoutLexiconLine("менб", frequency: 3)].joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
    try [layoutLexiconLine("коворк", frequency: 3), layoutLexiconLine("vibecode", frequency: 5), layoutLexiconLine("aбв", frequency: 3), layoutLexiconLine("foo-bar", frequency: 3), "plaintext\t7", "0000000000000000\t-1", "0000000000000000\t0"].joined(separator: "\n").write(to: resources.appendingPathComponent("layout-lexicon-shared.txt"), atomically: true, encoding: .utf8)
    let lexicon = LayoutLexicon(bundle: try require(Bundle(url: bundleURL)))
    expectEqual(lexicon.frequency("КОВОРК", language: .russian), 7)
    expectEqual(lexicon.frequency("vibecode", language: .english), 5)
    expectEqual(lexicon.frequency("vibecode", language: .russian), 0)
    check(!lexicon.isEmpty)
    expectEqual(String(LayoutLexicon.fingerprint("Коворк"), radix: 16), String(LayoutLexicon.fingerprint("коворк"), radix: 16))
    expectEqual(String(LayoutLexicon.fingerprint("коворк"), radix: 16), "e44bb28e2cc7fb68")
    check(lexicon.contains("КОВОРК", language: .russian))
    check(lexicon.contains("Vibecode", language: .english))
    check(!lexicon.contains("коворк", language: .english))
    check(!lexicon.contains("vibecode", language: .russian))
    for language in LayoutLanguage.allCases {
        check(!lexicon.contains("aбв", language: language))
        check(!lexicon.contains("foo-bar", language: language))
    }
    var cache = LayoutDictionaryCache(lexicon: lexicon)
    func known(_ text: String, _ language: LayoutLanguage) -> Bool {
        cache.known(text, language: language) { false }
    }
    for (input, language, output) in [("rjdjhr", LayoutLanguage.english, "коворк"), ("мшиусщву", .russian, "vibecode")] {
        let strokes = try require(table.strokes(for: input, in: language))
        let decision = LayoutDecision.conversion(strokes, current: language, table: table, known: known)
        expectEqual(decision.reason, .knownWord)
        let plan = LayoutCorrection(word: strokes, boundary: LayoutReplayStroke(LayoutStroke(49)), now: 0)
        var visible = input
        check(plan.perform(table: table, target: language.other, select: { true }, send: { item in
            if item.stroke.code == 51 { visible.removeLast() } else { visible += item.text ?? "" }
            return true
        }))
        expectEqual(visible + " ", output + " ")
    }
    for word in ["запушу", "менб"] {
        let result = LayoutTypoFix.replacement(try require(table.strokes(for: word, in: .russian)), current: .russian, table: table, enabled: true, deadline: 1, now: { 0 }) { text, language in
            known(text, language) || text == "меню" || text == "запкшу"
        }
        check(result.strokes == nil)
    }
    var mixed = LayoutTypingState(report: { _ in })
    for stroke in try require(table.strokes(for: "rj", in: .english)) { mixed.keyDown(stroke.code, flags: stroke.flags, table: table, language: .english) }
    mixed.resetForLayoutSwitch(via: .unicode)
    for stroke in try require(table.strokes(for: "ворк", in: .russian)) { mixed.keyDown(stroke.code, flags: stroke.flags, table: table, language: .russian) }
    check(try require(mixed.mixedWord(current: .russian, table: table)).candidate.mixedConversion(known: known))
    for missing in [LayoutLexicon(url: nil), LayoutLexicon(url: folder.appendingPathComponent("missing.txt"))] {
        var absent = LayoutDictionaryCache(lexicon: missing)
        var plain = LayoutDictionaryCache()
        for language in LayoutLanguage.allCases {
            for text in ["коворк", "vibecode", "привет", "hello", "менб"] {
                let expected = text == "hello" || text == "привет"
                expectEqual(absent.known(text, language: language) { expected }, plain.known(text, language: language) { expected })
                expectEqual(absent.known(text, language: language) { !expected }, expected)
            }
        }
        for input in ["rjdjhr", "ghbdtn,", "Cfif", "VAN", "vty,"] {
            let strokes = try require(table.strokes(for: input, in: .english))
            let first = LayoutDecision.conversion(strokes, current: .english, table: table) { text, language in
                absent.known(text, language: language) { text == "привет" }
            }
            let second = LayoutDecision.conversion(strokes, current: .english, table: table) { text, _ in text == "привет" }
            expectEqual(first.reason, second.reason)
            expectEqual(first.suffix, second.suffix)
            check(first.typo == nil)
        }
    }
    var calls = 0
    check(cache.known("коворк", language: .russian) { calls += 1; return false })
    check(cache.known("коворк", language: .russian) { calls += 1; return false })
    expectEqual(calls, 0)
    let malformed = folder.appendingPathComponent("malformed.txt")
    let entry = layoutLexiconLine("проверка", frequency: 1).split(separator: "\t")[0]
    let invalid = ["проверка", String(entry) + "\t-1", String(entry) + "\t0", String(entry) + "\t+1", String(entry) + "\t", String(entry) + "\t1\textra", String(entry.dropFirst()) + "\t2", "gggggggggggggggg\t3"]
    try invalid.joined(separator: "\n").write(to: malformed, atomically: true, encoding: .utf8)
    check(LayoutLexicon(url: malformed).isEmpty)
    try [String(entry).uppercased() + "\t" + String(Int.max), String(entry) + "\t3"].joined(separator: "\n").write(to: malformed, atomically: true, encoding: .utf8)
    expectEqual(LayoutLexicon(url: malformed).frequency("проверка", language: .russian), Int.max)
}

func layoutLexiconLine(_ word: String, frequency: Int) -> String {
    let digest = SHA256.hash(data: Data(("homyak-lexicon:" + word.lowercased()).utf8))
    return digest.prefix(8).map { String(format: "%02x", $0) }.joined() + "\t" + String(frequency)
}
