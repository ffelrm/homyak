import Carbon.HIToolbox
import Foundation
import LayoutModule

private func installedSource(_ id: String) -> TISInputSource? {
    let list = TISCreateInputSourceList([kTISPropertyInputSourceID as String: id] as CFDictionary, true).takeRetainedValue() as! [TISInputSource]
    return list.first
}

private func installedText(_ source: TISInputSource, _ stroke: LayoutStroke) throws -> String {
    let pointer = try require(TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData))
    let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue()
    let layout = UnsafeRawPointer(CFDataGetBytePtr(data)).assumingMemoryBound(to: UCKeyboardLayout.self)
    var dead: UInt32 = 0
    var length = 0
    var chars = [UniChar](repeating: 0, count: 8)
    let modifiers = (stroke.shift ? UInt32(shiftKey) : 0) | (stroke.capsLock ? UInt32(alphaLock) : 0)
    let status = UCKeyTranslate(layout, stroke.code, UInt16(kUCKeyActionDown), modifiers >> 8, UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, chars.count, &length, &chars)
    guard status == noErr else { throw CheckFailure() }
    return String(utf16CodeUnits: chars, count: length)
}

func layoutInstalledChecks() throws {
    let catalog = LayoutKeyboardSources()
    for (name, expected): (String, LayoutLanguage?) in [
        ("ABC", .english), ("US", .english), ("ABC-India", .english), ("British", .english),
        ("Russian", .russian), ("RussianWin", .russian), ("Russian-Phonetic", nil), ("Ukrainian", nil)
    ] {
        let id = "com.apple.keylayout.\(name)"
        guard let source = installedSource(id) else { print("Пропуск: нет раскладки \(id)"); continue }
        let actual = catalog.language(forSourceID: id)
        check(actual == expected, "\(id): \(String(describing: actual)), ожидалось \(String(describing: expected))")
        expectEqual(catalog.language(forSourceID: id), actual)
        if actual != expected, let expected, let reference = installedSource(expected.rawValue) {
            let alphabet = Set((expected == .english ? "abcdefghijklmnopqrstuvwxyz" : "абвгдежзийклмнопрстуфхцчшщъыьэюя").map(String.init))
            for code in UInt16(0)..<128 {
                let expectedText = try installedText(reference, LayoutStroke(code))
                let actualText = try installedText(source, LayoutStroke(code))
                if alphabet.contains(expectedText), actualText != expectedText {
                    print("Несовпадение \(id): код \(code), «\(actualText)», эталон «\(expectedText)»")
                }
                if actualText == "ё" { print("\(id): ё на коде \(code)") }
            }
        }
    }
    try installedRussianYoChecks(catalog: catalog)
    try installedAutoCorrectionChecks()
    try installedTableChecks()
    installedPreferenceChecks()
    try installedEnabledChecks(catalog: catalog)
}

private func installedRussianYoChecks(catalog: LayoutKeyboardSources) throws {
    let russianID = "com.apple.keylayout.Russian"
    let englishID = "com.apple.keylayout.ABC"
    guard let russian = installedSource(russianID) else { print("Пропуск: нет раскладки \(russianID)"); return }
    guard installedSource(englishID) != nil else { print("Пропуск: нет раскладки \(englishID)"); return }
    expectEqual(catalog.language(forSourceID: russianID), .russian)
    let table = try LayoutTable(russianSourceID: russianID, englishSourceID: englishID)
    let yo = LayoutStroke(42)
    expectEqual(try installedText(russian, yo), "ё")
    expectEqual(table.strokes(for: "ё", in: .russian), [yo])
    expectEqual(table.string([yo], in: .russian), "ё")
    expectEqual(table.string([LayoutStroke(50)], in: .russian), "]")
    expectEqual(table.convert("ёжик", from: .russian), "\\;br")
    expectEqual(table.convert("\\;br", from: .english), "ёжик")
    expectEqual(table.convert("Ёжик", from: .russian), "|;br")
    expectEqual(table.convert("|;br", from: .english), "Ёжик")
}

private func installedAutoCorrectionChecks() throws {
    for (russianName, cases) in [
        ("Russian", [("\\;br", "ёжик"), ("|;br", "Ёжик")]),
        ("RussianWin", [("`;br", "ёжик"), ("Ghbdtn", "Привет")])
    ] {
        let russianID = "com.apple.keylayout.\(russianName)"
        guard installedSource(russianID) != nil else { print("Пропуск: нет раскладки \(russianID)"); continue }
        for englishName in ["ABC", "US", "British"] {
            let englishID = "com.apple.keylayout.\(englishName)"
            guard installedSource(englishID) != nil else { print("Пропуск: нет раскладки \(englishID)"); continue }
            let table = try LayoutTable(russianSourceID: russianID, englishSourceID: englishID)
            for (original, expected) in cases {
                let fixture = LayoutTokenFixture(table: table, language: .english)
                fixture.known = { $0 == expected.lowercased() && $1 == .russian }
                try fixture.type(original + " ")
                check(fixture.text == expected + " ", "\(englishName)/\(russianName): «\(original)» → «\(fixture.text)»")
                expectEqual(fixture.language, .russian)
                check(fixture.reason != nil)
                guard fixture.reason != nil else { continue }
                try fixture.option()
                expectEqual(fixture.text, original + " ")
                expectEqual(fixture.language, .english)
            }
            for text in ["ghb@dtn", "ghb_dtn", "ghb/dtn"] {
                let strokes = try require(table.strokes(for: text, in: .english))
                check(LayoutDecision.candidate(strokes, current: .english, table: table) == nil)
            }
        }
    }
}

private func installedEnabledChecks(catalog: LayoutKeyboardSources) throws {
    let filter = [kTISPropertyInputSourceType as String: kTISTypeKeyboardLayout as String,
                  kTISPropertyInputSourceIsEnabled as String: true] as CFDictionary
    let list = TISCreateInputSourceList(filter, false).takeRetainedValue() as! [TISInputSource]
    let candidates = list.compactMap { source -> LayoutSourceCandidate? in
        guard let pointer = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return nil }
        let id = Unmanaged<CFString>.fromOpaque(pointer).takeUnretainedValue() as String
        return LayoutSourceCandidate(id: id, language: catalog.language(forSourceID: id), enabled: true)
    }
    var preference = LayoutSourcePreference()
    var currentID: String?
    if let current = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
       let pointer = TISGetInputSourceProperty(current, kTISPropertyInputSourceID) {
        let id = Unmanaged<CFString>.fromOpaque(pointer).takeUnretainedValue() as String
        currentID = id
        preference.observe(id, among: candidates)
    }
    let table = try LayoutTable.enabled()
    let english = preference.target(.english, among: candidates)
    let russian = preference.target(.russian, among: candidates)
    if let english, let russian {
        expectEqual(table?.sourceIDs, [.english: english, .russian: russian])
        expectEqual(LayoutTable.current(), candidates.first(where: { $0.id == currentID })?.language)
        check(table?.prepareSelection(.english) != nil)
        check(table?.prepareSelection(.russian) != nil)
        if let different = ["ABC", "US", "British", "ABC-India"].map({ "com.apple.keylayout.\($0)" }).first(where: { $0 != english && installedSource($0) != nil }) {
            let stale = try LayoutTable(russianSourceID: russian, englishSourceID: different)
            check(stale.prepareSelection(.english) == nil)
            check(stale.prepareSelection(.russian) == nil)
        } else { print("Пропуск: нет второй английской раскладки для проверки смены источника") }
    } else {
        check(table == nil)
        check(LayoutTable.current() == nil)
    }
}

private func installedTableChecks() throws {
    let russianID = "com.apple.keylayout.RussianWin"
    guard let russian = installedSource(russianID) else { print("Пропуск: нет раскладки \(russianID)"); return }
    for name in ["US", "British", "ABC-India"] {
        let id = "com.apple.keylayout.\(name)"
        guard let source = installedSource(id) else { print("Пропуск: нет раскладки \(id)"); continue }
        let table = try LayoutTable(russianSourceID: russianID, englishSourceID: id)
        expectEqual(table.sourceIDs[.english], id)
        for code in UInt16(0)..<128 {
            for shift in [false, true] {
                for capsLock in [false, true] {
                    let stroke = LayoutStroke(code, shift: shift, capsLock: capsLock)
                    expectEqual(table.string([stroke], in: .english), try installedText(source, stroke))
                    let english = try installedText(source, stroke)
                    let russian = try installedText(russian, stroke)
                    if english.count == 1, russian.count == 1,
                       !(english + russian).unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
                        let boundary = (english + russian).unicodeScalars.allSatisfy {
                            CharacterSet.punctuationCharacters.contains($0) || CharacterSet.symbols.contains($0)
                        }
                        expectEqual(table.isBoundary(stroke), boundary)
                    }
                }
            }
        }
        for text in ["\"", "@"] {
            let keys = try require(table.strokes(for: text, in: .english))
            expectEqual(table.string(keys, in: .english), text)
            expectEqual(table.convert(text, from: .english, keepQuotes: false), try keys.map { try installedText(russian, $0) }.joined())
            print("\(name) «\(text)»: \(keys.map { "\($0.code)/\($0.shift)" }.joined(separator: ","))")
        }
        let quote = try require(table.strokes(for: "\"", in: .russian))
        expectEqual(table.convertSelection("\"").text, try quote.map { try installedText(source, $0) }.joined())
        expectEqual(table.convert("ghbdtn", from: .english), "привет")
        expectEqual(table.convert("руддщ", from: .russian), "hello")
        let word = try require(table.strokes(for: "ghbdtn", in: .english))
        check(LayoutDecision.shouldConvert(word, current: .english, table: table, known: { $0 == "привет" && $1 == .russian }))
        let early = LayoutTokenFixture(table: table, language: .english)
        early.earlyEnabled = true
        try early.type("ghbdtn")
        expectEqual(early.text, "привет")
        expectEqual(early.earlyLengths, [4])
        try early.option()
        expectEqual(early.text, "ghbdtn")
        try layoutPairChecks(table: table)
    }
}

private func installedPreferenceChecks() {
    let abc = LayoutSourceCandidate(id: "com.apple.keylayout.ABC", language: .english, enabled: true)
    let us = LayoutSourceCandidate(id: "com.apple.keylayout.US", language: .english, enabled: true)
    let british = LayoutSourceCandidate(id: "com.apple.keylayout.British", language: .english, enabled: true)
    let india = LayoutSourceCandidate(id: "com.apple.keylayout.ABC-India", language: .english, enabled: true)
    let russian = LayoutSourceCandidate(id: "com.apple.keylayout.RussianWin", language: .russian, enabled: true)
    let mac = LayoutSourceCandidate(id: "com.apple.keylayout.Russian", language: .russian, enabled: true)
    let disabled = LayoutSourceCandidate(id: abc.id, language: .english, enabled: false)
    let unknown = LayoutSourceCandidate(id: "unknown", language: nil, enabled: true)
    var preference = LayoutSourcePreference()
    expectEqual(preference.target(.english, among: [british, us, abc]), abc.id)
    expectEqual(preference.target(.english, among: [british, us]), us.id)
    expectEqual(preference.target(.english, among: [india, british, disabled]), india.id)
    expectEqual(preference.target(.russian, among: [mac, russian]), mac.id)
    expectEqual(preference.target(.russian, among: [abc, unknown]), nil)
    expectEqual(preference.target(.english, among: [disabled, unknown]), nil)
    expectEqual(preference.target(.english, among: []), nil)
    preference.observe(british.id, among: [british, abc, us])
    expectEqual(preference.target(.english, among: [us, abc, british]), british.id)
    preference.observe(mac.id, among: [mac, russian, british])
    expectEqual(preference.target(.russian, among: [russian, mac]), mac.id)
    expectEqual(preference.target(.english, among: [us, abc, british]), british.id)
    preference.observe(unknown.id, among: [unknown, abc])
    preference.observe(abc.id, among: [disabled, british])
    expectEqual(preference.target(.english, among: [abc, british]), british.id)
    expectEqual(preference.target(.english, among: [abc, us]), abc.id)
    expectEqual(preference.target(.russian, among: [russian]), russian.id)
}
