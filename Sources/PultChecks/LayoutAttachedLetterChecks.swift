import LayoutModule

func layoutAttachedLetterChecks() throws {
    let table = try LayoutTable()
    let english: Set<String> = ["test"]
    func typed(_ text: String, in language: LayoutLanguage) throws -> String {
        let fixture = LayoutTokenFixture(table: table, language: language)
        fixture.known = { word, wordLanguage in wordLanguage == .english && english.contains(word) }
        try fixture.type(text)
        return fixture.text
    }
    for text in ["a/b ", "A/B ", "a-b ", "a/b test ", "x/b,", "2/b ", "v2/b "] {
        expectEqual(try typed(text, in: .english), text)
    }
    expectEqual(try typed("b ", in: .english), "и ")
    expectEqual(try typed("a b ", in: .english), "a и ")
    expectEqual(try typed("a/ b ", in: .english), "a/ и ")
    expectEqual(try typed("ш ", in: .russian), "i ")
}
