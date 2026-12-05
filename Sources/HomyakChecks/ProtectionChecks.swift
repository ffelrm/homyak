import Foundation
import ClipboardModule
import SQLite3
import HomyakCore
import Carbon.HIToolbox

func secretPatterns() {
    let values = [
        "-----BEGIN RSA PRIVATE KEY-----", "-----BEGIN PRIVATE KEY-----",
        "AKIA" + String(repeating: "A", count: 16),
        "ghp_" + String(repeating: "a", count: 36), "github_pat_" + String(repeating: "a", count: 50),
        "glpat-" + String(repeating: "a", count: 20), "xoxb-" + "123456789012-abcdefghijklmnop",
        "sk-" + String(repeating: "a", count: 32), "sk-ant-" + String(repeating: "a", count: 32),
        "AIza" + String(repeating: "a", count: 35), "eyJabc.eyJdef.abcdef123456",
        "https://example.bitrix24.ru/rest/12/abcdefghijklmnop/", "Bearer " + String(repeating: "a", count: 40)
    ] + ["token", "access_token", "secret", "password", "apikey", "api_key"].map { "https://example.org/?\($0)=somevalue" }
    for value in values { check(secretKind(text: value) != nil) }
    for ordinary in ["Hello world", "https://example.org/news", "a short sk- hint", "token=word", "Bearer short"] { check(secretKind(text: ordinary) == nil) }
}

func encryptionChecks() throws {
    let cipher = try HistoryCipher(key: Data(repeating: 7, count: 32))
    let other = try HistoryCipher(key: Data(repeating: 8, count: 32))
    let value = Data("private value".utf8)
    let encrypted = try cipher.encrypt(value)
    check(encrypted != value)
    check(try cipher.decrypt(encrypted) == value)
    check(try cipher.encrypt(value) != encrypted)
    check(cipher.digest(value) == cipher.digest(value))
    check(cipher.digest(value) != other.digest(value))
    check(try cipher.decrypt(cipher.encrypt(Data())) == Data())
    do { _ = try other.decrypt(encrypted); check(false) } catch { check(true) }
    var tampered = encrypted
    tampered[tampered.count - 1] ^= 1
    do { _ = try cipher.decrypt(tampered); check(false) } catch { check(true) }
}

func pasteProtection() {
    check(shouldPaste(expectedChangeCount: 10, actualChangeCount: 10, expectedPID: 42, actualPID: 42))
    check(!shouldPaste(expectedChangeCount: 10, actualChangeCount: 11, expectedPID: 42, actualPID: 42))
    check(!shouldPaste(expectedChangeCount: 10, actualChangeCount: 10, expectedPID: 42, actualPID: 43))
    check(!shouldPaste(expectedChangeCount: 10, actualChangeCount: 10, expectedPID: nil, actualPID: nil))
}

func historyBudget() throws {
    let store = try makeStore()
    let pin = try insert(store, "pin", now: 1)
    try store.setPinned(id: pin, true)
    _ = try insert(store, "123456", now: 2)
    let fresh = try insert(store, "abcdef", now: 3)
    try store.prune(now: 4, retentionDays: 30, maxItems: 100, maxBytes: 9)
    check(try store.list().map(\.id) == [pin, fresh])
    try store.prune(now: 4, retentionDays: 30, maxItems: 100, maxBytes: 0)
    check(try store.list().map(\.id) == [pin])
}

func secretExpiry() throws {
    let store = try makeStore()
    let value = "ghp_" + String(repeating: "a", count: 36)
    let id = try insert(store, value, now: 100)
    try store.setPinned(id: id, true)
    let record = try require(store.list().first)
    check(!record.pinned)
    check(record.expires == 3700)
    check(record.displayText == String(value.prefix(4)) + "•••")
    _ = try insert(store, value, now: 200)
    check(try store.list().first?.expires == 3700)
    try store.touch(id: id, now: 300)
    try store.prune(now: 3699, retentionDays: 30, maxItems: 100)
    check(try store.list().count == 1)
    try store.prune(now: 3700, retentionDays: 30, maxItems: 100)
    check(try store.list().isEmpty)
}

func boundedReading() throws {
    var calls: [String] = []
    let snapshot = try readSnapshot(types: [["org.chromium.web-custom-data", "public.html", "public.utf8-plain-text", "public.rtf"]], sourceBundleID: nil, maxBytes: 8) { _, type in
        calls.append(type)
        return Data(repeating: 65, count: type == "public.utf8-plain-text" ? 5 : 4)
    }
    check(calls.first == "public.utf8-plain-text")
    check(!calls.contains("org.chromium.web-custom-data"))
    check(classify(snapshot)?.bytes == 5)
    check(calls.count == 2)
    expectThrows(SkipReason.tooLarge) {
        _ = try readSnapshot(types: [["public.utf8-plain-text", "public.rtf"]], sourceBundleID: nil, maxBytes: 4) { _, _ in Data(repeating: 0, count: 5) }
    }
}

func encryptedDatabase() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("homyak-check-\(UUID().uuidString).sqlite").path
    defer { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) } }
    let cipher = try HistoryCipher(key: Data(repeating: 7, count: 32))
    let value = "unique plaintext Привет"
    do {
        let store = try ClipStore(path: path, cipher: cipher)
        _ = try insert(store, value, now: 1)
        check(try store.list().first?.text == value)
    }
    let raw = try Data(contentsOf: URL(fileURLWithPath: path))
    check(raw.range(of: Data(value.utf8)) == nil)
    let reopened = try ClipStore(path: path, cipher: cipher)
    check(try reopened.list().first?.text == value)
    check(try reopened.representations(id: require(reopened.list().first).id)[0][0].data == Data(value.utf8))
    var database: OpaquePointer?
    check(sqlite3_open(path, &database) == SQLITE_OK)
    defer { sqlite3_close(database) }
    var stmt: OpaquePointer?
    check(sqlite3_prepare_v2(database, "PRAGMA user_version", -1, &stmt, nil) == SQLITE_OK)
    defer { sqlite3_finalize(stmt) }
    check(sqlite3_step(stmt) == SQLITE_ROW)
    check(sqlite3_column_int(stmt, 0) == 1)
}

func executeSQL(_ database: OpaquePointer?, _ sql: String, values: [String] = []) throws {
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(database, sql, -1, &stmt, nil) == SQLITE_OK else { throw CheckFailure() }
    defer { sqlite3_finalize(stmt) }
    for (index, value) in values.enumerated() {
        let status = value.withCString { sqlite3_bind_text(stmt, Int32(index + 1), $0, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
        guard status == SQLITE_OK else { throw CheckFailure() }
    }
    var result = sqlite3_step(stmt)
    while result == SQLITE_ROW { result = sqlite3_step(stmt) }
    guard result == SQLITE_DONE else { throw CheckFailure() }
}

func migrationAndExpiredPin() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("homyak-legacy-\(UUID().uuidString).sqlite").path
    defer { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) } }
    let secret = "ghp_" + String(repeating: "x", count: 36)
    let classified = try require(classify(textSnapshot(secret)))
    var database: OpaquePointer?
    guard sqlite3_open(path, &database) == SQLITE_OK else { throw CheckFailure() }
    try executeSQL(database, "CREATE TABLE clips(id INTEGER PRIMARY KEY,hash TEXT NOT NULL UNIQUE,kind TEXT NOT NULL,text TEXT NOT NULL,source TEXT,created REAL NOT NULL,used REAL NOT NULL,pinned INTEGER NOT NULL DEFAULT 0,bytes INTEGER NOT NULL)")
    try executeSQL(database, "CREATE TABLE reps(clip_id INTEGER NOT NULL REFERENCES clips(id) ON DELETE CASCADE,item INTEGER NOT NULL,type TEXT NOT NULL,data BLOB NOT NULL,PRIMARY KEY(clip_id,item,type))")
    try executeSQL(database, "INSERT INTO clips VALUES(1,?,'text',?,NULL,100,100,1,40)", values: [classified.hash, secret])
    try executeSQL(database, "INSERT INTO reps VALUES(1,0,'public.utf8-plain-text',?)", values: [secret])
    sqlite3_close(database)
    database = nil
    let cipher = try HistoryCipher(key: Data(repeating: 7, count: 32))
    do {
        let store = try ClipStore(path: path, cipher: cipher)
        let record = try require(store.list().first)
        check(record.expires == 3700)
        check(!record.pinned)
        check(record.hash == cipher.digest(Data(classified.hash.utf8)))
        check(try store.representations(id: 1, now: 3699)[0][0].data == Data(secret.utf8))
        check(try store.representations(id: 1, now: 3700).isEmpty)
        check(try store.upsert(classified, source: nil, now: 500) == 1)
        check(try store.list().count == 1)
        guard sqlite3_open(path, &database) == SQLITE_OK else { throw CheckFailure() }
        try executeSQL(database, "UPDATE clips SET pinned=1 WHERE id=1")
        sqlite3_close(database)
        database = nil
        try store.prune(now: 3700, retentionDays: 365, maxItems: 100)
        check(try store.list().isEmpty)
        check(try store.representations(id: 1).isEmpty)
    }
    check(try Data(contentsOf: URL(fileURLWithPath: path)).range(of: Data(secret.utf8)) == nil)
}

func encryptionContextAndWrongKey() throws {
    let cipher = try HistoryCipher(key: Data(repeating: 7, count: 32))
    let data = try cipher.encrypt(Data("text".utf8), context: "first")
    do { _ = try cipher.decrypt(data, context: "second"); check(false) } catch { check(true) }
    do { _ = try HistoryCipher(key: Data(repeating: 1, count: 31)); check(false) } catch { check(true) }
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("homyak-wrong-key-\(UUID().uuidString).sqlite").path
    defer { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) } }
    do {
        let store = try ClipStore(path: path, cipher: cipher)
        _ = try insert(store, "persisted text", now: 1)
    }
    do { _ = try ClipStore(path: path, cipher: HistoryCipher(key: Data(repeating: 8, count: 32))); check(false) }
    catch { check(true) }
}

func pinShortcutChecks() {
    check(isPinShortcut(keyCode: UInt16(kVK_ANSI_P), charactersIgnoringModifiers: "з", command: true))
    check(isPinShortcut(keyCode: UInt16(kVK_ANSI_P), charactersIgnoringModifiers: nil, command: true))
    check(isPinShortcut(keyCode: UInt16(kVK_ANSI_P), charactersIgnoringModifiers: "P", command: true))
    check(!isPinShortcut(keyCode: UInt16(kVK_ANSI_P), charactersIgnoringModifiers: "p", command: false))
    check(!isPinShortcut(keyCode: UInt16(kVK_ANSI_A), charactersIgnoringModifiers: "a", command: true))
}

func resumedMigrationCleanup() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("homyak-cleanup-\(UUID().uuidString).sqlite").path
    defer { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) } }
    let cipher = try HistoryCipher(key: Data(repeating: 7, count: 32))
    do { let store = try ClipStore(path: path, cipher: cipher); _ = try insert(store, "encrypted row", now: 1) }
    var database: OpaquePointer?
    guard sqlite3_open(path, &database) == SQLITE_OK else { throw CheckFailure() }
    try executeSQL(database, "PRAGMA secure_delete=OFF")
    try executeSQL(database, "CREATE TABLE migration_residue(value TEXT)")
    let residue = "legacy-plaintext-residue-" + String(repeating: "R", count: 12000)
    try executeSQL(database, "INSERT INTO migration_residue VALUES(?)", values: [residue])
    try executeSQL(database, "DROP TABLE migration_residue")
    try executeSQL(database, "PRAGMA application_id=0x50554C55")
    sqlite3_close(database)
    check(try Data(contentsOf: URL(fileURLWithPath: path)).range(of: Data(String(residue.prefix(80)).utf8)) != nil)
    do {
        let store = try ClipStore(path: path, cipher: cipher)
        check(try store.list().first?.text == "encrypted row")
    }
    check(try Data(contentsOf: URL(fileURLWithPath: path)).range(of: Data(String(residue.prefix(80)).utf8)) == nil)
}

func busyMigrationCleanup() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("homyak-busy-\(UUID().uuidString).sqlite").path
    defer { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) } }
    let cipher = try HistoryCipher(key: Data(repeating: 7, count: 32))
    do { let store = try ClipStore(path: path, cipher: cipher); _ = try insert(store, "encrypted row", now: 1) }
    var writer: OpaquePointer?
    var reader: OpaquePointer?
    guard sqlite3_open(path, &writer) == SQLITE_OK, sqlite3_open(path, &reader) == SQLITE_OK else { throw CheckFailure() }
    defer { sqlite3_close(reader); sqlite3_close(writer) }
    try executeSQL(writer, "PRAGMA application_id=0x50554C55")
    try executeSQL(reader, "BEGIN")
    try executeSQL(reader, "SELECT id FROM clips")
    try executeSQL(writer, "UPDATE clips SET used=2")
    do { _ = try ClipStore(path: path, cipher: cipher); check(false, "busy cleanup must stop opening") }
    catch let error as ClipStoreError { check(error.code == SQLITE_BUSY) }
    try executeSQL(reader, "ROLLBACK")
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(writer, "PRAGMA application_id", -1, &statement, nil) == SQLITE_OK else { throw CheckFailure() }
    check(sqlite3_step(statement) == SQLITE_ROW)
    check(sqlite3_column_int(statement, 0) == 0x50554C55)
    sqlite3_finalize(statement)
    do { let store = try ClipStore(path: path, cipher: cipher); check(try store.list().first?.text == "encrypted row") }
}
