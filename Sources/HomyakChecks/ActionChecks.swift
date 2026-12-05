import Foundation
import ClipboardModule
import HomyakCore
import SQLite3

func actionChecks() throws {
    expectEqual(correctedLayout("Ghbdtn? vbh!"), "Привет, мир!")
    expectEqual(correctedLayout("Руддщ цщкдв!"), "Hello world!")
    expectEqual(correctedLayout("ghbdtn мир"), "привет мир")
    expectEqual(correctedLayout("[]{};:'\"<>?"), "хъХЪжЖэЭБЮ,")
    expectEqual(correctedLayout("123"), "123")
    expectEqual(correctedLayout("@#$^&"), "\"№;:?")
    expectEqual(correctedLayout("жизнь?"), ";bpym&")
    expectEqual(cleanedLinks("https://e.test/#part?utm_source=x"), "https://e.test/#part?utm_source=x")
    for name in ["utm_source", "utm_medium", "utm_campaign", "utm_custom", "fbclid", "gclid", "yclid", "_openstat", "mc_cid", "mc_eid", "igshid", "si", "ysclid", "spm"] {
        expectEqual(cleanedLinks("https://example.com/p?\(name)=x&keep=a%20b#part"), "https://example.com/p?keep=a%20b#part")
    }
    expectEqual(cleanedLinks("https://e.test/?q=1&q=2&UTM_SOURCE=x#fragment"), "https://e.test/?q=1&q=2#fragment")
    expectEqual(cleanedLinks("А https://a.test/?utm_source=x и https://b.test/?si=z&x=1."), "А https://a.test/ и https://b.test/?x=1.")
    expectEqual(cleanedLinks("обычный текст token=1"), "обычный текст token=1")
    expectEqual(cleanedLinks("https://e.test/?token=abc&x=2#utm_source"), "https://e.test/?token=abc&x=2#utm_source")
    expectEqual(joinedTexts(["верх", "", "низ"]), "верх\n\nниз")
    expectEqual(joinedTexts([]), "")
    for ending in ["!", ".", ")", ";", "]", "}"] {
        expectEqual(cleanedLinks("https://e.test/?utm_source=x" + ending), "https://e.test/")
        expectEqual(cleanedLinks("https://e.test/?keep=x" + ending + "&utm_source=y#f" + ending), "https://e.test/?keep=x" + ending + "#f" + ending)
    }
    expectEqual(secretPreview(text: "sk-secret-value", expires: 160, now: 100), "Ключ доступа скрыт — вставится целиком\nУдалится из истории через 1 мин")
    expectEqual(secretPreview(text: "abc", expires: 161, now: 100), "Ключ доступа скрыт — вставится целиком\nУдалится из истории через 2 мин")
    expectEqual(secretPreview(text: "secret", expires: 90, now: 100), "Ключ доступа скрыт — вставится целиком\nУдалится из истории через 0 мин")
    expectEqual(secretPreview(text: "glpat-" + String(repeating: "a", count: 20), expires: 1540, now: 100), "Ключ доступа скрыт — вставится целиком\nУдалится из истории через 24 мин")
}

func snippetChecks() throws {
    let store = try makeStore()
    let combo = KeyCombo(keyCode: 12, carbonModifiers: 256)
    let id = try store.saveSnippet(title: "Название", text: "секретный текст", hotkey: combo, now: 10)
    var rows = try store.snippets()
    expectEqual(rows.count, 1)
    expectEqual(rows[0].text, "секретный текст")
    expectEqual(rows[0].hotkey, combo)
    expectEqual(rows[0].created, 10)
    check(snippetHotkeyConflicts(combo, excluding: nil, snippets: rows, historyHotkey: nil))
    check(!snippetHotkeyConflicts(combo, excluding: id, snippets: rows, historyHotkey: nil))
    check(snippetHotkeyConflicts(combo, excluding: id, snippets: rows, historyHotkey: combo))
    check(!snippetHotkeyConflicts(nil, excluding: nil, snippets: rows, historyHotkey: combo))
    do { _ = try store.saveSnippet(title: "Дубль", text: "x", hotkey: combo); check(false) }
    catch { check(true) }
    _ = try store.saveSnippet(id: id, title: "Другое", text: "'); DROP TABLE snippets;--", hotkey: nil, now: 20)
    rows = try store.snippets()
    expectEqual(rows[0].title, "Другое")
    expectEqual(rows[0].text, "'); DROP TABLE snippets;--")
    expectEqual(rows[0].created, 10)
    expectEqual(rows[0].hotkey, nil)
    try store.deleteSnippet(id: id)
    expectEqual(try store.snippets().count, 0)
    let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
    defer { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) } }
    let cipher = try HistoryCipher(key: Data(repeating: 8, count: 32))
    do {
        let disk = try ClipStore(path: path, cipher: cipher)
        _ = try disk.saveSnippet(title: "тест", text: "UNIQUE_SNIPPET_PLAINTEXT_82461", hotkey: combo)
    }
    let raw = try Data(contentsOf: URL(fileURLWithPath: path))
    check(raw.range(of: Data("UNIQUE_SNIPPET_PLAINTEXT_82461".utf8)) == nil)
    let reopened = try ClipStore(path: path, cipher: cipher)
    expectEqual(try reopened.snippets().first?.text, "UNIQUE_SNIPPET_PLAINTEXT_82461")
}

@MainActor func snippetSearchChecks() throws {
    let store = try makeStore()
    _ = try store.saveSnippet(title: "Приветствие", text: "Hello WORLD", hotkey: nil)
    let model = HistoryModel(store: store)
    model.snippets = try store.snippets()
    expectEqual(model.filteredSnippets.count, 0)
    model.query = "привет WORLD"
    expectEqual(model.filteredSnippets.count, 1)
    model.query = "hello missing"
    expectEqual(model.filteredSnippets.count, 0)
}
