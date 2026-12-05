import Foundation
import ClipboardModule
import HomyakCore
import SQLite3

func round4Guards() {
    check(shouldPaste(expectedChangeCount: 7, actualChangeCount: 7, expectedPID: 42, actualPID: 42, expires: 101, now: 100))
    check(!shouldPaste(expectedChangeCount: 7, actualChangeCount: 8, expectedPID: 42, actualPID: 42, expires: 101, now: 100))
    check(!shouldPaste(expectedChangeCount: 7, actualChangeCount: 7, expectedPID: 42, actualPID: 43, expires: 101, now: 100))
    check(!shouldPaste(expectedChangeCount: 7, actualChangeCount: 7, expectedPID: 42, actualPID: 42, expires: 101, now: 101))
    check(!shouldPaste(expectedChangeCount: 7, actualChangeCount: 7, expectedPID: 42, actualPID: 42, expires: 101, now: 102))
    check(earliestExpiry([nil, 500, 100]) == 100)
    check(earliestExpiry([nil, nil]) == nil)
    let excluded: Set<String> = ["secret.app"]
    for current in ["secret.app", "safe.app"] {
        check(copySourceSkipReason(current: current, previous: "secret.app", switchedAt: 100, now: 100.5, excluded: excluded) == .excludedSource)
    }
    check(copySourceSkipReason(current: "safe.app", previous: "secret.app", switchedAt: 100, now: 101.499, excluded: excluded) == .excludedSource)
    check(copySourceSkipReason(current: "safe.app", previous: "secret.app", switchedAt: 100, now: 101.5, excluded: excluded) == nil)
    check(copySourceSkipReason(current: "safe.app", previous: nil, switchedAt: nil, now: 100, excluded: excluded) == nil)
    check(copySourceSkipReason(current: "secret.app", previous: nil, switchedAt: nil, now: 100, excluded: excluded) == .excludedSource)
    let secret = "ghp_" + String(repeating: "x", count: 36)
    check(snippetDisplayText(secret) == "ghp_•••")
    check(snippetDisplayText(secret, revealed: true) == secret)
    check(snippetDisplayText("ordinary") == "ordinary")
    check(snippetDisplayText("-----BEGIN PRIVATE KEY-----\nkey") == "----•••")
}

func round4Snapshots() throws {
    check(classify(textSnapshot("first\nsecond"))?.hash != classify(textSnapshot("first\nchanged"))?.hash)
    let url = "https://example.org/a?q=1"
    var calls: [String] = []
    let snapshot = try readSnapshot(types: [["public.url", "public.html", "dyn.fake"]], sourceBundleID: nil, maxBytes: 1024) { _, type in
        calls.append(type)
        return Data((type == "public.url" ? url : "<a>example</a>").utf8)
    }
    check(calls.first == "public.url")
    check(!calls.contains("dyn.fake"))
    let clip = try require(classify(snapshot))
    check(clip.kind == .url && clip.text == url)
    let store = try makeStore()
    let id = try store.upsert(clip, source: nil)
    check(try store.representations(id: id).first?.contains(Representation(type: "public.url", data: Data(url.utf8))) == true)
    for invalid in ["ftp://example.org", "https://example.org/with space", ""] {
        check(classify(Snapshot(items: [SnapshotItem(reps: [Representation(type: "public.url", data: Data(invalid.utf8))])], sourceBundleID: nil)) == nil)
    }
    var oversizedReads = 0
    expectThrows(SkipReason.tooLarge) {
        _ = try readSnapshot(types: [["public.url", "public.html"]], sourceBundleID: nil, maxBytes: 1) { _, _ in oversizedReads += 1; return Data(url.utf8) }
    }
    check(oversizedReads == 1)
}

func round4Duplicates() throws {
    let store = try makeStore()
    func formatted(_ suffix: String) throws -> Classified {
        try require(classify(Snapshot(items: [SnapshotItem(reps: [Representation(type: "public.utf8-plain-text", data: Data("same text".utf8)), Representation(type: "public.html", data: Data(suffix.utf8))]), SnapshotItem(reps: [Representation(type: "public.rtf", data: Data(suffix.utf8))])], sourceBundleID: nil)))
    }
    let first = try formatted("old")
    let next = try formatted("new and longer")
    let id = try store.upsert(first, source: "first.app", now: 1)
    try store.setPinned(id: id, true)
    check(try store.upsert(next, source: "next.app", now: 2) == id)
    let row = try require(store.list().first)
    check(row.bytes == next.bytes && row.used == 2 && row.created == 1 && row.pinned && row.source == "next.app")
    check(try store.representations(id: id)[0].contains(Representation(type: "public.html", data: Data("new and longer".utf8))))
    check(try store.representations(id: id)[1][0].data == Data("new and longer".utf8))
    let plain = try require(classify(textSnapshot("same text")))
    try store.upsert(plain, source: nil, now: 3)
    check(try store.representations(id: id).count == 1)
    check(try store.representations(id: id)[0].count == 1)
    let secret = "ghp_" + String(repeating: "s", count: 36)
    let token = try require(classify(textSnapshot(secret)))
    let tokenID = try store.upsert(token, source: nil, now: 100)
    try store.upsert(token, source: nil, now: 200)
    check(try store.list().first(where: { $0.id == tokenID })?.expires == 3700)
    try store.upsert(token, source: nil, now: 3700)
    let fresh = try require(store.list().first(where: { $0.text == secret }))
    check(fresh.created == 3700 && fresh.expires == 7300 && !fresh.pinned)
    try store.deleteExpired(id: tokenID, now: 3700)
    check(try store.list().contains(where: { $0.text == secret }))
    check(try store.list().filter { $0.text == secret }.count == 1)
    try store.deleteExpired(id: fresh.id, now: 7300)
    check(try store.list().allSatisfy { $0.text != secret })
}

func ciphertexts(_ path: String) throws -> [Data] {
    var db: OpaquePointer?
    guard sqlite3_open(path, &db) == SQLITE_OK else { throw CheckFailure() }
    defer { sqlite3_close(db) }
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, "SELECT text FROM clips UNION ALL SELECT data FROM reps UNION ALL SELECT text FROM snippets", -1, &stmt, nil) == SQLITE_OK else { throw CheckFailure() }
    defer { sqlite3_finalize(stmt) }
    var result: [Data] = []
    while sqlite3_step(stmt) == SQLITE_ROW {
        if let p = sqlite3_column_blob(stmt, 0) { result.append(Data(bytes: p, count: Int(sqlite3_column_bytes(stmt, 0)))) }
    }
    return result
}

func round4PhysicalDeletion() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("homyak-r4-\(UUID().uuidString).sqlite").path
    defer { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) } }
    let cipher = try HistoryCipher(key: Data(repeating: 7, count: 32))
    let secret = "ghp_" + String(repeating: "a", count: 1000)
    do { _ = try ClipStore(path: path, cipher: cipher) }
    do {
        let store = try ClipStore(path: path, cipher: cipher)
        _ = try insert(store, secret, now: 100)
        let blobs = try ciphertexts(path)
        check(blobs.count == 2)
        check(try store.prune(now: 3700, retentionDays: 30, maxItems: 2000))
        check(try store.list().isEmpty)
        for suffix in ["", "-wal"] {
            let bytes = (try? Data(contentsOf: URL(fileURLWithPath: path + suffix))) ?? Data()
            for blob in blobs { check(bytes.range(of: blob) == nil) }
        }
        check(((try? Data(contentsOf: URL(fileURLWithPath: path + "-wal"))) ?? Data()).count == 0)
    }
    let reopened = try ClipStore(path: path, cipher: cipher)
    check(try reopened.list().isEmpty)
}

func assertNoCiphertexts(_ path: String, _ blobs: [Data]) throws {
    for suffix in ["", "-wal"] {
        let bytes = (try? Data(contentsOf: URL(fileURLWithPath: path + suffix))) ?? Data()
        for blob in blobs {
            check(bytes.range(of: blob) == nil)
            check(bytes.range(of: Data(blob.prefix(64))) == nil)
        }
    }
}

func round4DeletionPaths() throws {
    let cipher = try HistoryCipher(key: Data(repeating: 7, count: 32))
    for mode in 0..<6 {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("homyak-delete-\(UUID().uuidString).sqlite").path
        defer { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) } }
        do { _ = try ClipStore(path: path, cipher: cipher) }
        let store = try ClipStore(path: path, cipher: cipher)
        let secret = "glpat-" + String(repeating: "z", count: 8000)
        let id = mode >= 4 ? try store.saveSnippet(title: "secret", text: secret, hotkey: nil) : try insert(store, secret, now: 100)
        let blobs = try ciphertexts(path)
        check(!blobs.isEmpty)
        switch mode {
        case 0: try store.delete(id: id)
        case 1: try store.clearUnpinned()
        case 2: try store.deleteExpired(id: id, now: 3700)
        case 3: try store.prune(now: 3700, retentionDays: 30, maxItems: 2000)
        case 4: try store.deleteSnippet(id: id)
        default: try store.saveSnippet(id: id, title: "replacement", text: "ordinary", hotkey: nil)
        }
        try assertNoCiphertexts(path, blobs)
    }
}

func round4BusyDeletion() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("homyak-busy-delete-\(UUID().uuidString).sqlite").path
    defer { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) } }
    let cipher = try HistoryCipher(key: Data(repeating: 7, count: 32))
    var reader: OpaquePointer?
    guard sqlite3_open(path, &reader) == SQLITE_OK else { throw CheckFailure() }
    defer { sqlite3_close(reader) }
    var store: ClipStore? = try ClipStore(path: path, cipher: cipher)
    _ = try insert(try require(store), "ghp_" + String(repeating: "c", count: 100), now: 100)
    let blobs = try ciphertexts(path)
    try executeSQL(reader, "BEGIN")
    try executeSQL(reader, "SELECT id FROM clips")
    check(try require(store).prune(now: 3700, retentionDays: 30, maxItems: 2000))
    check(try require(store).list().isEmpty)
    check(((try? Data(contentsOf: URL(fileURLWithPath: path + "-wal"))) ?? Data()).count > 0)
    store = nil
    try executeSQL(reader, "ROLLBACK")
    store = try ClipStore(path: path, cipher: cipher)
    check(try require(store).list().isEmpty)
    try assertNoCiphertexts(path, blobs)
    _ = try insert(try require(store), "ghp_" + String(repeating: "d", count: 100), now: 100)
    let nextBlobs = try ciphertexts(path)
    try executeSQL(reader, "BEGIN")
    try executeSQL(reader, "SELECT id FROM clips")
    try require(store).prune(now: 3700, retentionDays: 30, maxItems: 2000)
    try executeSQL(reader, "ROLLBACK")
    check(try !require(store).prune(now: 3701, retentionDays: 30, maxItems: 2000))
    try assertNoCiphertexts(path, nextBlobs)
}
