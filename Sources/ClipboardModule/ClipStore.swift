import Foundation
import SQLite3
import HomyakCore

public struct ClipRecord: Identifiable, Equatable, Sendable {
    public let id: Int64
    public let hash: String
    public let kind: ClipKind
    public let text: String
    public let source: String?
    public let created: Double
    public let used: Double
    public let pinned: Bool
    public let bytes: Int
    public let expires: Double?
    public let hasTrackingLinks: Bool
    public var displayText: String { expires == nil ? text : String(text.prefix(4)) + "•••" }
    var identity: ClipIdentity { ClipIdentity(id: id, hash: hash, created: created) }
}

struct ClipIdentity: Hashable, Sendable {
    let id: Int64
    let hash: String
    let created: Double
}

public struct ClipStoreError: Error {
    public let code: Int32
}

public final class ClipStore: @unchecked Sendable {
    private let cipher: HistoryCipher
    private let queue = DispatchQueue(label: "local.pult.clipboard.sqlite")
    private var database: OpaquePointer?
    private var deletionCleanupPending = false
    private let linkEligibility = NSCache<NSString, NSNumber>()
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    public static func defaultPath() throws -> String {
        let directory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true).appendingPathComponent("Pult", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("clipboard.sqlite").path
    }

    public init(path: String, cipher: HistoryCipher) throws {
        self.cipher = cipher
        try queue.sync {
            let result = sqlite3_open_v2(path, &database, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOMUTEX, nil)
            guard result == SQLITE_OK else {
                sqlite3_close(database)
                database = nil
                throw ClipStoreError(code: result)
            }
            do {
                sqlite3_busy_timeout(database, 3000)
                try run("PRAGMA journal_mode=WAL")
                try run("PRAGMA foreign_keys=ON")
                try run("PRAGMA secure_delete=ON")
                try run("CREATE TABLE IF NOT EXISTS clips(id INTEGER PRIMARY KEY, hash TEXT NOT NULL UNIQUE, kind TEXT NOT NULL, text BLOB NOT NULL, source TEXT, created REAL NOT NULL, used REAL NOT NULL, pinned INTEGER NOT NULL DEFAULT 0, bytes INTEGER NOT NULL, expires REAL)")
                try run("CREATE TABLE IF NOT EXISTS reps(clip_id INTEGER NOT NULL REFERENCES clips(id) ON DELETE CASCADE, item INTEGER NOT NULL, type TEXT NOT NULL, data BLOB NOT NULL, PRIMARY KEY(clip_id, item, type))")
                try run("CREATE INDEX IF NOT EXISTS clips_order ON clips(pinned DESC, used DESC)")
                try run("CREATE TEMP TABLE presentation_holds(session TEXT NOT NULL, id INTEGER NOT NULL, hash TEXT NOT NULL, created REAL NOT NULL, PRIMARY KEY(id,hash,created,session))")
                try run("CREATE TABLE IF NOT EXISTS snippets(id INTEGER PRIMARY KEY, title TEXT NOT NULL, text BLOB NOT NULL, hotkey TEXT UNIQUE, created REAL NOT NULL)")
                let version = try statement("PRAGMA user_version") { stmt -> Int32 in
                    guard sqlite3_step(stmt) == SQLITE_ROW else { throw ClipStoreError(code: SQLITE_ERROR) }
                    return sqlite3_column_int(stmt, 0)
                }
                guard version == 0 || version == 1 else { throw ClipStoreError(code: SQLITE_SCHEMA) }
                let cleanupPending = try statement("PRAGMA application_id") { stmt -> Bool in
                    guard sqlite3_step(stmt) == SQLITE_ROW else { throw ClipStoreError(code: SQLITE_ERROR) }
                    deletionCleanupPending = sqlite3_column_int(stmt, 0) == 0x50554C56
                    return sqlite3_column_int(stmt, 0) == 0x50554C55
                }
                if version == 0 {
                    try run("PRAGMA secure_delete=ON")
                    try migratePlaintext()
                }
                if version == 0 || cleanupPending {
                    try run("VACUUM")
                    try check(sqlite3_wal_checkpoint_v2(database, nil, SQLITE_CHECKPOINT_TRUNCATE, nil, nil))
                    try run("PRAGMA application_id=0x50554C54")
                }
                try finishDeletionCleanup()

            } catch {
                sqlite3_close(database)
                database = nil
                throw error
            }
        }
        _ = try list(limit: 1)
        _ = try snippets(limit: 1)
    }

    private func migratePlaintext() throws {
        let hasExpiry = try statement("PRAGMA table_info(clips)") { stmt -> Bool in
            while sqlite3_step(stmt) == SQLITE_ROW { if string(stmt, 1) == "expires" { return true } }
            return false
        }
        try transaction {
            if !hasExpiry { try run("ALTER TABLE clips ADD COLUMN expires REAL") }
            let rows = try statement("SELECT id,hash,text,created FROM clips") { stmt -> [(Int64, String, String, Double)] in
                var rows: [(Int64, String, String, Double)] = []
                while true {
                    let result = sqlite3_step(stmt)
                    if result == SQLITE_DONE { return rows }
                    guard result == SQLITE_ROW else { throw ClipStoreError(code: result) }
                    rows.append((sqlite3_column_int64(stmt, 0), string(stmt, 1), string(stmt, 2), sqlite3_column_double(stmt, 3)))
                }
            }
            for (id, oldHash, text, created) in rows {
                let hash = cipher.digest(Data(oldHash.utf8))
                try statement("UPDATE clips SET hash=?,text=?,expires=?,pinned=CASE WHEN ? THEN 0 ELSE pinned END WHERE id=?") { stmt in
                    try bind(hash, to: 1, in: stmt)
                    try bind(cipher.encrypt(Data(text.utf8), context: hash), to: 2, in: stmt)
                    let secret = secretKind(text: text) != nil
                    if secret { try check(sqlite3_bind_double(stmt, 3, created + 3600)) }
                    else { try check(sqlite3_bind_null(stmt, 3)) }
                    try check(sqlite3_bind_int(stmt, 4, secret ? 1 : 0))
                    try check(sqlite3_bind_int64(stmt, 5, id))
                    try step(stmt)
                }
                let representations = try statement("SELECT item,type FROM reps WHERE clip_id=? ORDER BY item,type") { stmt -> [(Int64, String)] in
                    try check(sqlite3_bind_int64(stmt, 1, id))
                    var result: [(Int64, String)] = []
                    while true {
                        let status = sqlite3_step(stmt)
                        if status == SQLITE_DONE { return result }
                        guard status == SQLITE_ROW else { throw ClipStoreError(code: status) }
                        result.append((sqlite3_column_int64(stmt, 0), string(stmt, 1)))
                    }
                }
                for (item, type) in representations {
                    let encrypted = try statement("SELECT data FROM reps WHERE clip_id=? AND item=? AND type=?") { stmt -> Data in
                        try check(sqlite3_bind_int64(stmt, 1, id))
                        try check(sqlite3_bind_int64(stmt, 2, item))
                        try bind(type, to: 3, in: stmt)
                        guard sqlite3_step(stmt) == SQLITE_ROW else { throw ClipStoreError(code: SQLITE_ERROR) }
                        return try cipher.encrypt(blob(stmt, 0), context: "\(hash):\(item):\(type)")
                    }
                    try statement("UPDATE reps SET data=? WHERE clip_id=? AND item=? AND type=?") { stmt in
                        try bind(encrypted, to: 1, in: stmt)
                        try check(sqlite3_bind_int64(stmt, 2, id))
                        try check(sqlite3_bind_int64(stmt, 3, item))
                        try bind(type, to: 4, in: stmt)
                        try step(stmt)
                    }
                }
            }
            try run("PRAGMA application_id=0x50554C55")
            try run("PRAGMA user_version=1")
        }
    }

    deinit { queue.sync { _ = sqlite3_close(database) } }

    private func statement<T>(_ sql: String, _ body: (OpaquePointer) throws -> T) throws -> T {
        var prepared: OpaquePointer?
        let result = sqlite3_prepare_v2(database, sql, -1, &prepared, nil)
        guard result == SQLITE_OK, let prepared else { throw ClipStoreError(code: result) }
        defer { sqlite3_finalize(prepared) }
        return try body(prepared)
    }

    private func check(_ result: Int32) throws {
        guard result == SQLITE_OK else { throw ClipStoreError(code: result) }
    }

    private func bind(_ value: String, to index: Int32, in stmt: OpaquePointer) throws {
        try value.utf8CString.withUnsafeBufferPointer {
            try check(sqlite3_bind_text(stmt, index, $0.baseAddress, Int32($0.count - 1), transient))
        }
    }

    private func bind(_ data: Data, to index: Int32, in stmt: OpaquePointer) throws {
        try data.withUnsafeBytes { try check(sqlite3_bind_blob(stmt, index, $0.baseAddress, Int32($0.count), transient)) }
    }

    private func blob(_ stmt: OpaquePointer, _ column: Int32) -> Data {
        sqlite3_column_blob(stmt, column).map { Data(bytes: $0, count: Int(sqlite3_column_bytes(stmt, column))) } ?? Data()
    }

    private func step(_ stmt: OpaquePointer) throws {
        let result = sqlite3_step(stmt)
        guard result == SQLITE_DONE else { throw ClipStoreError(code: result) }
    }

    private func run(_ sql: String) throws {
        try statement(sql) { stmt in
            var result = sqlite3_step(stmt)
            while result == SQLITE_ROW { result = sqlite3_step(stmt) }
            guard result == SQLITE_DONE else { throw ClipStoreError(code: result) }
        }
    }

    private func transaction<T>(_ body: () throws -> T) throws -> T {
        try run("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try run("COMMIT")
            return result
        } catch {
            try? run("ROLLBACK")
            throw error
        }
    }

    @discardableResult public func upsert(_ clip: Classified, source: String?, now: Double = Date().timeIntervalSince1970) throws -> Int64 {
        try save(clip, source: source, now: now, favorite: nil)
    }

    @discardableResult public func mergeArchived(_ clip: Classified, source: String?, created: Double, favorite: Bool, importedAt: Double = Date().timeIntervalSince1970) throws -> Int64 {
        try save(clip, source: source, now: created, favorite: favorite, importedAt: importedAt)
    }

    private func save(_ clip: Classified, source: String?, now: Double, favorite: Bool?, importedAt: Double? = nil) throws -> Int64 {
        try queue.sync {
            let before = sqlite3_total_changes64(database)
            let secret = containsSecret(clip)
            let secretExpiry = min(now, importedAt ?? now) + 3600
            let id = try transaction {
                let hash = cipher.digest(Data(clip.hash.utf8))
                try statement("DELETE FROM clips WHERE hash=? AND expires<=?") { stmt in
                    try bind(hash, to: 1, in: stmt)
                    try check(sqlite3_bind_double(stmt, 2, importedAt ?? now))
                    try step(stmt)
                }
                if sqlite3_total_changes64(database) != before { try markDeletionCleanup() }
                let existing: (id: Int64, used: Double, expires: Double?)? = try statement("SELECT id,used,expires FROM clips WHERE hash=?") { stmt in
                    try bind(hash, to: 1, in: stmt)
                    let result = sqlite3_step(stmt)
                    if result == SQLITE_ROW { return (sqlite3_column_int64(stmt, 0), sqlite3_column_double(stmt, 1), sqlite3_column_type(stmt, 2) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, 2)) }
                    guard result == SQLITE_DONE else { throw ClipStoreError(code: result) }
                    return nil
                }
                let archivedSecrets = favorite == nil ? Set<String>() : secretValues(clip.items.map(\.reps))
                let storedSecrets: Set<String> = try favorite != nil ? existing.map { try secretValues(loadRepresentations(id: $0.id, now: -.infinity)) } ?? [] : []
                let sameSecret = !archivedSecrets.isEmpty && !storedSecrets.isEmpty
                if let favorite, let existing, existing.used >= now {
                    let retainedSecret = !storedSecrets.isEmpty
                    let expires = retainedSecret ? (sameSecret ? min(existing.expires ?? existing.used + 3600, secretExpiry) : existing.expires) : nil
                    try statement("UPDATE clips SET expires=?,pinned=CASE WHEN ? THEN 0 WHEN ? THEN 1 ELSE pinned END WHERE id=?") { stmt in
                        if let expires { try check(sqlite3_bind_double(stmt, 1, expires)) }
                        else { try check(sqlite3_bind_null(stmt, 1)) }
                        try check(sqlite3_bind_int(stmt, 2, retainedSecret ? 1 : 0))
                        try check(sqlite3_bind_int(stmt, 3, favorite ? 1 : 0))
                        try check(sqlite3_bind_int64(stmt, 4, existing.id))
                        try step(stmt)
                    }
                    return existing.id
                }
                let id: Int64
                if let existing {
                    id = existing.id
                    let expires: Double?
                    if favorite != nil {
                        expires = secret ? min(sameSecret ? existing.expires ?? secretExpiry : secretExpiry, secretExpiry) : nil
                    } else {
                        expires = secret ? min(existing.expires ?? secretExpiry, secretExpiry) : existing.expires
                    }
                    try statement("UPDATE clips SET used=?,bytes=?,source=?,expires=?,pinned=CASE WHEN ? THEN 0 ELSE pinned END WHERE id=?") { stmt in
                        try check(sqlite3_bind_double(stmt, 1, now))
                        try check(sqlite3_bind_int64(stmt, 2, Int64(clip.bytes)))
                        if let source { try bind(source, to: 3, in: stmt) } else { try check(sqlite3_bind_null(stmt, 3)) }
                        if let expires { try check(sqlite3_bind_double(stmt, 4, expires)) }
                        else { try check(sqlite3_bind_null(stmt, 4)) }
                        try check(sqlite3_bind_int(stmt, 5, secret ? 1 : 0))
                        try check(sqlite3_bind_int64(stmt, 6, id))
                        try step(stmt)
                    }
                    try statement("DELETE FROM reps WHERE clip_id=?") { stmt in
                        try check(sqlite3_bind_int64(stmt, 1, id))
                        try step(stmt)
                    }
                    try markDeletionCleanup()
                } else {
                    try statement("INSERT INTO clips(hash,kind,text,source,created,used,bytes,expires) VALUES(?,?,?,?,?,?,?,?)") { stmt in
                        try bind(hash, to: 1, in: stmt)
                        try bind(clip.kind.rawValue, to: 2, in: stmt)
                        try bind(cipher.encrypt(Data(clip.text.utf8), context: hash), to: 3, in: stmt)
                        if let source { try bind(source, to: 4, in: stmt) } else { try check(sqlite3_bind_null(stmt, 4)) }
                        try check(sqlite3_bind_double(stmt, 5, now))
                        try check(sqlite3_bind_double(stmt, 6, now))
                        try check(sqlite3_bind_int64(stmt, 7, Int64(clip.bytes)))
                        if secret { try check(sqlite3_bind_double(stmt, 8, secretExpiry)) }
                        else { try check(sqlite3_bind_null(stmt, 8)) }
                        try step(stmt)
                    }
                    id = sqlite3_last_insert_rowid(database)
                }
                for (index, item) in clip.items.enumerated() {
                    for rep in item.reps {
                        try statement("INSERT INTO reps(clip_id,item,type,data) VALUES(?,?,?,?)") { stmt in
                            try check(sqlite3_bind_int64(stmt, 1, id))
                            try check(sqlite3_bind_int64(stmt, 2, Int64(index)))
                            try bind(rep.type, to: 3, in: stmt)
                            try bind(cipher.encrypt(rep.data, context: "\(hash):\(index):\(rep.type)"), to: 4, in: stmt)
                            try step(stmt)
                        }
                    }
                }
                if let favorite {
                    try statement("UPDATE clips SET pinned=CASE WHEN expires IS NOT NULL THEN 0 WHEN ? THEN 1 ELSE pinned END WHERE id=?") { stmt in
                        try check(sqlite3_bind_int(stmt, 1, favorite ? 1 : 0))
                        try check(sqlite3_bind_int64(stmt, 2, id))
                        try step(stmt)
                    }
                }
                return id
            }
            try finishDeletionCleanup()
            return id
        }
    }

    private func markDeletionCleanup() throws {
        try run("PRAGMA application_id=0x50554C56")
        deletionCleanupPending = true
    }

    private func finishDeletionCleanup() throws {
        guard deletionCleanupPending else { return }
        sqlite3_busy_timeout(database, 0)
        let status = sqlite3_wal_checkpoint_v2(database, nil, SQLITE_CHECKPOINT_TRUNCATE, nil, nil)
        sqlite3_busy_timeout(database, 3000)
        if status == SQLITE_BUSY || status == SQLITE_LOCKED { return }
        try check(status)
        try run("PRAGMA application_id=0x50554C54")
        deletionCleanupPending = false
        sqlite3_busy_timeout(database, 0)
        let finalStatus = sqlite3_wal_checkpoint_v2(database, nil, SQLITE_CHECKPOINT_TRUNCATE, nil, nil)
        sqlite3_busy_timeout(database, 3000)
        if finalStatus != SQLITE_BUSY && finalStatus != SQLITE_LOCKED { try check(finalStatus) }
    }

    private func string(_ stmt: OpaquePointer, _ column: Int32) -> String {
        guard let pointer = sqlite3_column_text(stmt, column) else { return "" }
        return String(decoding: UnsafeBufferPointer(start: pointer, count: Int(sqlite3_column_bytes(stmt, column))), as: UTF8.self)
    }

    public func list(limit: Int = Int.max) throws -> [ClipRecord] {
        try queue.sync {
            try statement("SELECT id,hash,kind,text,source,created,used,pinned,bytes,expires FROM clips ORDER BY pinned DESC,used DESC,id DESC LIMIT ?") { stmt in
                try check(sqlite3_bind_int64(stmt, 1, Int64(max(0, limit))))
                var records: [ClipRecord] = []
                while true {
                    let result = sqlite3_step(stmt)
                    if result == SQLITE_DONE { return records }
                    guard result == SQLITE_ROW else { throw ClipStoreError(code: result) }
                    guard let kind = ClipKind(rawValue: string(stmt, 2)) else { continue }
                    let hash = string(stmt, 1)
                    let text = String(decoding: try cipher.decrypt(blob(stmt, 3), context: hash), as: UTF8.self)
                    let eligible: Bool
                    if let cached = linkEligibility.object(forKey: hash as NSString) { eligible = cached.boolValue }
                    else {
                        eligible = (kind == .text || kind == .url) && linksContainTracking(text)
                        linkEligibility.countLimit = 2000
                        linkEligibility.setObject(NSNumber(value: eligible), forKey: hash as NSString)
                    }
                    records.append(ClipRecord(id: sqlite3_column_int64(stmt, 0), hash: string(stmt, 1), kind: kind, text: text, source: sqlite3_column_type(stmt, 4) == SQLITE_NULL ? nil : string(stmt, 4), created: sqlite3_column_double(stmt, 5), used: sqlite3_column_double(stmt, 6), pinned: sqlite3_column_int(stmt, 7) != 0, bytes: Int(sqlite3_column_int64(stmt, 8)), expires: sqlite3_column_type(stmt, 9) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, 9), hasTrackingLinks: eligible))
                }
            }
        }
    }

    private func secretValues(_ items: [[Representation]]) -> Set<String> {
        Set(items.flatMap { $0 }.compactMap { rep in
            guard rep.type == "public.utf8-plain-text" || rep.type == "public.url",
                  let text = String(data: rep.data, encoding: .utf8), secretKind(text: text) != nil else { return nil }
            return text
        })
    }

    public func representations(id: Int64, now: Double = Date().timeIntervalSince1970) throws -> [[Representation]] {
        try queue.sync { try loadRepresentations(id: id, now: now) }
    }

    private func loadRepresentations(id: Int64, now: Double) throws -> [[Representation]] {
        try statement("SELECT item,type,data,hash FROM reps JOIN clips ON clips.id=reps.clip_id WHERE clip_id=? AND (expires IS NULL OR expires>?) ORDER BY item,type") { stmt in
            try check(sqlite3_bind_int64(stmt, 1, id))
            try check(sqlite3_bind_double(stmt, 2, now))
            var items: [[Representation]] = []
            var lastItem: Int64?
            while true {
                let result = sqlite3_step(stmt)
                if result == SQLITE_DONE { return items }
                guard result == SQLITE_ROW else { throw ClipStoreError(code: result) }
                let item = sqlite3_column_int64(stmt, 0)
                if lastItem != item { items.append([]); lastItem = item }
                let size = Int(sqlite3_column_bytes(stmt, 2))
                let data = sqlite3_column_blob(stmt, 2).map { Data(bytes: $0, count: size) } ?? Data()
                items[items.count - 1].append(Representation(type: string(stmt, 1), data: try cipher.decrypt(data, context: "\(string(stmt, 3)):\(item):\(string(stmt, 1))")))
            }
        }
    }

    private func updateUsed(id: Int64, now: Double) throws {
        try statement("UPDATE clips SET used=? WHERE id=?") { stmt in
            try check(sqlite3_bind_double(stmt, 1, now))
            try check(sqlite3_bind_int64(stmt, 2, id))
            try step(stmt)
        }
    }

    public func touch(id: Int64, now: Double = Date().timeIntervalSince1970) throws {
        try queue.sync { try updateUsed(id: id, now: now) }
    }

    public func setPinned(id: Int64, _ pinned: Bool) throws {
        try queue.sync {
            try statement("UPDATE clips SET pinned=? WHERE id=? AND expires IS NULL") { stmt in
                try check(sqlite3_bind_int(stmt, 1, pinned ? 1 : 0))
                try check(sqlite3_bind_int64(stmt, 2, id))
                try step(stmt)
            }
        }
    }

    func setPinned(_ record: ClipRecord, _ pinned: Bool, retainingFor session: UUID?) throws {
        try queue.sync {
            try transaction {
                if let session, !pinned {
                    try statement("INSERT OR REPLACE INTO presentation_holds SELECT ?,id,hash,created FROM clips WHERE id=? AND hash=? AND created=? AND expires IS NULL") { stmt in
                        try bind(session.uuidString, to: 1, in: stmt)
                        try check(sqlite3_bind_int64(stmt, 2, record.id))
                        try bind(record.hash, to: 3, in: stmt)
                        try check(sqlite3_bind_double(stmt, 4, record.created))
                        try step(stmt)
                    }
                }
                try statement("UPDATE clips SET pinned=? WHERE id=? AND hash=? AND created=? AND expires IS NULL") { stmt in
                    try check(sqlite3_bind_int(stmt, 1, pinned ? 1 : 0))
                    try check(sqlite3_bind_int64(stmt, 2, record.id))
                    try bind(record.hash, to: 3, in: stmt)
                    try check(sqlite3_bind_double(stmt, 4, record.created))
                    try step(stmt)
                }
            }
        }
    }

    func releasePresentation(_ session: UUID) throws {
        try queue.sync {
            try statement("DELETE FROM presentation_holds WHERE session=?") { stmt in
                try bind(session.uuidString, to: 1, in: stmt)
                try step(stmt)
            }
        }
    }

    private func discardMissingPresentationHolds() throws {
        try run("DELETE FROM presentation_holds WHERE NOT EXISTS (SELECT 1 FROM clips WHERE clips.id=presentation_holds.id AND clips.hash=presentation_holds.hash AND clips.created=presentation_holds.created)")
    }

    // A confirmation dialog can outlive the selection. SQLite can reuse a deleted row id.
    func deleteSelection(records: [ClipRecord], snippets: [Snippet]) throws {
        try queue.sync {
            try transaction {
                for record in records {
                    try statement("DELETE FROM clips WHERE id=? AND hash=? AND created=?") { stmt in
                        try check(sqlite3_bind_int64(stmt, 1, record.id))
                        try bind(record.hash, to: 2, in: stmt)
                        try check(sqlite3_bind_double(stmt, 3, record.created))
                        try step(stmt)
                    }
                }
                for snippet in snippets {
                    try statement("DELETE FROM snippets WHERE id=? AND created=?") { stmt in
                        try check(sqlite3_bind_int64(stmt, 1, snippet.id))
                        try check(sqlite3_bind_double(stmt, 2, snippet.created))
                        try step(stmt)
                    }
                }
                try markDeletionCleanup()
                try discardMissingPresentationHolds()
            }
            try finishDeletionCleanup()
        }
    }

    public func delete(id: Int64) throws {
        try queue.sync {
            try transaction {
                try statement("DELETE FROM clips WHERE id=?") { stmt in
                    try check(sqlite3_bind_int64(stmt, 1, id))
                    try step(stmt)
                }
                if sqlite3_changes(database) > 0 { try markDeletionCleanup() }
                try discardMissingPresentationHolds()
            }
            try finishDeletionCleanup()
        }
    }

    public func deleteExpired(id: Int64, now: Double = Date().timeIntervalSince1970) throws {
        try queue.sync {
            try transaction {
                try statement("DELETE FROM clips WHERE id=? AND expires<=?") { stmt in
                    try check(sqlite3_bind_int64(stmt, 1, id))
                    try check(sqlite3_bind_double(stmt, 2, now))
                    try step(stmt)
                }
                if sqlite3_changes(database) > 0 { try markDeletionCleanup() }
                try discardMissingPresentationHolds()
            }
            try finishDeletionCleanup()
        }
    }

    public func clearUnpinned() throws {
        try queue.sync {
            try transaction {
                try run("DELETE FROM clips WHERE pinned=0")
                if sqlite3_changes(database) > 0 { try markDeletionCleanup() }
                try discardMissingPresentationHolds()
            }
            try finishDeletionCleanup()
        }
    }

    @discardableResult public func prune(now: Double = Date().timeIntervalSince1970, retentionDays: Int, maxItems: Int, maxBytes: Int = Int.max) throws -> Bool {
        try queue.sync {
            let before = sqlite3_total_changes64(database)
            let held = "EXISTS (SELECT 1 FROM presentation_holds AS hold WHERE hold.id=clips.id AND hold.hash=clips.hash AND hold.created=clips.created)"
            let protected = "(pinned=1 OR \(held))"
            let disposable = "(pinned=0 AND NOT \(held))"
            try transaction {
                try statement("DELETE FROM clips WHERE expires<=?") { stmt in
                    try check(sqlite3_bind_double(stmt, 1, now))
                    try step(stmt)
                }
                try statement("DELETE FROM clips WHERE \(disposable) AND used<?") { stmt in
                    try check(sqlite3_bind_double(stmt, 1, now - Double(retentionDays) * 86400))
                    try step(stmt)
                }
                try statement("DELETE FROM clips WHERE id IN (SELECT id FROM clips WHERE \(disposable) ORDER BY used DESC,id DESC LIMIT -1 OFFSET MAX(0,?-(SELECT COUNT(id) FROM clips WHERE \(protected))))") { stmt in
                    try check(sqlite3_bind_int64(stmt, 1, Int64(max(0, maxItems))))
                    try step(stmt)
                }
                try statement("DELETE FROM clips WHERE id IN (SELECT id FROM (SELECT id,SUM(bytes) OVER (ORDER BY used DESC,id DESC ROWS UNBOUNDED PRECEDING) AS running FROM clips WHERE \(disposable)) WHERE running>MAX(0,?-(SELECT COALESCE(SUM(bytes),0) FROM clips WHERE \(protected))))") { stmt in
                    try check(sqlite3_bind_int64(stmt, 1, Int64(max(0, maxBytes))))
                    try step(stmt)
                }
                if sqlite3_total_changes64(database) != before { try markDeletionCleanup() }
                try discardMissingPresentationHolds()
            }
            let changed = sqlite3_total_changes64(database) != before
            try finishDeletionCleanup()
            return changed
        }
    }
    public func snippets(limit: Int = Int.max) throws -> [Snippet] {
        try queue.sync {
            try statement("SELECT id,title,text,hotkey,created FROM snippets ORDER BY created DESC,id DESC LIMIT ?") { stmt in
                try check(sqlite3_bind_int64(stmt, 1, Int64(max(0, limit))))
                var rows: [Snippet] = []
                while true {
                    let result = sqlite3_step(stmt)
                    if result == SQLITE_DONE { return rows }
                    guard result == SQLITE_ROW else { throw ClipStoreError(code: result) }
                    let id = sqlite3_column_int64(stmt, 0)
                    let data = try cipher.decrypt(blob(stmt, 2), context: "snippet:\(id)")
                    guard let text = String(data: data, encoding: .utf8) else { throw ClipStoreError(code: SQLITE_CORRUPT) }
                    let parts = string(stmt, 3).split(separator: ":")
                    var combo: KeyCombo?
                    if parts.count == 2, let key = UInt32(parts[0]), let flags = UInt32(parts[1]) { combo = KeyCombo(keyCode: key, carbonModifiers: flags) }
                    rows.append(Snippet(id: id, title: string(stmt, 1), text: text, hotkey: combo, created: sqlite3_column_double(stmt, 4)))
                }
            }
        }
    }

    @discardableResult public func saveSnippet(id: Int64? = nil, title: String, text: String, hotkey: KeyCombo?, now: Double = Date().timeIntervalSince1970) throws -> Int64 {
        try queue.sync {
            let saved = try transaction {
                var savedID = id
                if savedID == nil {
                    try statement("INSERT INTO snippets(title,text,created) VALUES(?,?,?)") { stmt in
                        try bind(title, to: 1, in: stmt)
                        try bind(cipher.encrypt(Data(text.utf8), context: "snippet"), to: 2, in: stmt)
                        try check(sqlite3_bind_double(stmt, 3, now))
                        try step(stmt)
                    }
                    savedID = sqlite3_last_insert_rowid(database)
                }
                let value = savedID!
                try statement("UPDATE snippets SET title=?,text=?,hotkey=? WHERE id=?") { stmt in
                    try bind(title, to: 1, in: stmt)
                    try bind(cipher.encrypt(Data(text.utf8), context: "snippet:\(value)"), to: 2, in: stmt)
                    if let hotkey { try bind("\(hotkey.keyCode):\(hotkey.carbonModifiers)", to: 3, in: stmt) }
                    else { try check(sqlite3_bind_null(stmt, 3)) }
                    try check(sqlite3_bind_int64(stmt, 4, value))
                    try step(stmt)
                    guard sqlite3_changes(database) == 1 else { throw ClipStoreError(code: SQLITE_NOTFOUND) }
                }
                if id != nil { try markDeletionCleanup() }
                return value
            }
            try finishDeletionCleanup()
            return saved
        }
    }

    public func deleteSnippet(id: Int64) throws {
        try queue.sync {
            try transaction {
                try statement("DELETE FROM snippets WHERE id=?") { stmt in
                    try check(sqlite3_bind_int64(stmt, 1, id))
                    try step(stmt)
                }
                if sqlite3_changes(database) > 0 { try markDeletionCleanup() }
            }
            try finishDeletionCleanup()
        }
    }

}
