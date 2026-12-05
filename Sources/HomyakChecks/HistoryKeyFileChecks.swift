import Foundation
import Darwin
import Security
import HomyakCore

func historyKeyFileChecks() throws {
    let manager = FileManager.default
    let root = URL(fileURLWithPath: manager.currentDirectoryPath, isDirectory: true).appendingPathComponent(".build/HomyakKeyChecks-\(UUID().uuidString)", isDirectory: true)
    try manager.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? manager.removeItem(at: root) }
    let key = Data(repeating: 19, count: 32)
    let otherKey = Data(repeating: 71, count: 32)
    let plaintext = Data("history-key-check".utf8)
    let encrypted = try HistoryCipher(key: key).encrypt(plaintext)
    var keychainReads = 0
    var keychainAdds = 0
    func unexpectedKeychain() throws -> Data {
        keychainReads += 1
        throw CheckFailure()
    }
    func unexpectedKeychainAdd(_ key: Data) -> OSStatus {
        keychainAdds += 1
        check(false, "existing key must not be added to keychain")
        return errSecNotAvailable
    }
    func path(_ name: String) -> URL { root.appendingPathComponent(name).appendingPathComponent("history.key") }
    func install(_ data: Data, at url: URL, mode: mode_t = 0o600) throws {
        try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        check(chmod(url.path, mode) == 0)
    }
    func permissions(_ url: URL) throws -> mode_t {
        var metadata = stat()
        guard lstat(url.path, &metadata) == 0 else { throw CheckFailure() }
        return metadata.st_mode & 0o7777
    }
    func invalid(_ body: () throws -> Void) {
        do { try body(); check(false, "invalid history.key must fail") }
        catch HistoryKeyError.invalidKey { check(true) }
        catch { check(false, "history.key must report invalidKey") }
    }

    let existing = path("existing")
    try install(key, at: existing)
    let loaded = try HistoryKeyFile.loadOrCreate(at: existing, readKeychain: unexpectedKeychain, addKeychain: unexpectedKeychainAdd)
    expectEqual(try loaded.decrypt(encrypted), plaintext)
    expectEqual(try Data(contentsOf: existing), key)
    expectEqual(try permissions(existing), 0o600)

    let wide = path("wide")
    try install(key, at: wide, mode: 0o644)
    let tightened = try HistoryKeyFile.loadOrCreate(at: wide, readKeychain: unexpectedKeychain, addKeychain: unexpectedKeychainAdd)
    expectEqual(try tightened.decrypt(encrypted), plaintext)
    expectEqual(try permissions(wide), 0o600)

    for size in [0, 1, 31, 33, 64] {
        let url = path("invalid-\(size)")
        let bytes = Data(repeating: 5, count: size)
        try install(bytes, at: url)
        invalid { _ = try HistoryKeyFile.loadOrCreate(at: url, readKeychain: unexpectedKeychain, addKeychain: unexpectedKeychainAdd) }
        expectEqual(try Data(contentsOf: url), bytes)
        expectEqual(try permissions(url), 0o600)
    }

    let symbolic = path("symbolic")
    try manager.createDirectory(at: symbolic.deletingLastPathComponent(), withIntermediateDirectories: true)
    try manager.createSymbolicLink(at: symbolic, withDestinationURL: existing)
    invalid { _ = try HistoryKeyFile.loadOrCreate(at: symbolic, readKeychain: unexpectedKeychain, addKeychain: unexpectedKeychainAdd) }
    expectEqual(try manager.destinationOfSymbolicLink(atPath: symbolic.path), existing.path)
    expectEqual(try Data(contentsOf: existing), key)
    let dangling = path("dangling")
    try manager.createDirectory(at: dangling.deletingLastPathComponent(), withIntermediateDirectories: true)
    try manager.createSymbolicLink(at: dangling, withDestinationURL: root.appendingPathComponent("absent"))
    invalid { _ = try HistoryKeyFile.loadOrCreate(at: dangling, readKeychain: unexpectedKeychain, addKeychain: unexpectedKeychainAdd) }

    let directory = path("directory")
    try manager.createDirectory(at: directory, withIntermediateDirectories: true)
    invalid { _ = try HistoryKeyFile.loadOrCreate(at: directory, readKeychain: unexpectedKeychain, addKeychain: unexpectedKeychainAdd) }
    let fifo = path("fifo")
    try manager.createDirectory(at: fifo.deletingLastPathComponent(), withIntermediateDirectories: true)
    check(mkfifo(fifo.path, 0o600) == 0)
    invalid { _ = try HistoryKeyFile.loadOrCreate(at: fifo, readKeychain: unexpectedKeychain, addKeychain: unexpectedKeychainAdd) }
    let socketURL = URL(fileURLWithPath: "/private/tmp/hk-\(UUID().uuidString)")
    let socketDescriptor = socket(AF_UNIX, SOCK_STREAM, 0)
    guard socketDescriptor >= 0 else { throw CheckFailure() }
    defer { close(socketDescriptor); unlink(socketURL.path) }
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    let socketPath = Array(socketURL.path.utf8CString)
    withUnsafeMutableBytes(of: &address.sun_path) { bytes in
        bytes.copyBytes(from: socketPath.map { UInt8(bitPattern: $0) })
    }
    let bound = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            bind(socketDescriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    check(bound == 0)
    invalid { _ = try HistoryKeyFile.loadOrCreate(at: socketURL, readKeychain: unexpectedKeychain, addKeychain: unexpectedKeychainAdd) }
    expectEqual(keychainReads, 0)

    let migrated = path("migration")
    var migrationReads = 0
    let migratedCipher = try HistoryKeyFile.loadOrCreate(at: migrated, readKeychain: { migrationReads += 1; return key }, addKeychain: unexpectedKeychainAdd)
    expectEqual(migrationReads, 1)
    expectEqual(try migratedCipher.decrypt(encrypted), plaintext)
    expectEqual(try Data(contentsOf: migrated), key)
    expectEqual(try permissions(migrated), 0o600)
    let backupAttribute = "com.apple.metadata:com_apple_backup_excludeItem"
    let backupSize = getxattr(migrated.path, backupAttribute, nil, 0, 0, 0)
    guard backupSize > 0 else { check(false, "history.key excluded from backup"); throw CheckFailure() }
    var backupData = Data(count: backupSize)
    let backupRead = backupData.withUnsafeMutableBytes {
        getxattr(migrated.path, backupAttribute, $0.baseAddress, $0.count, 0, 0)
    }
    expectEqual(backupRead, backupSize)
    let backupMarker = try PropertyListSerialization.propertyList(from: backupData, format: nil) as? String
    expectEqual(backupMarker, "com.apple.backupd")
    expectEqual(try manager.contentsOfDirectory(atPath: migrated.deletingLastPathComponent().path), ["history.key"])
    let repeated = try HistoryKeyFile.loadOrCreate(at: migrated, readKeychain: unexpectedKeychain, addKeychain: unexpectedKeychainAdd)
    expectEqual(try repeated.decrypt(encrypted), plaintext)
    expectEqual(keychainReads, 0)

    let fresh = path("missing-keychain-item")
    var missingReads = 0
    var newAdds = 0
    var savedKey: Data?
    let created = try HistoryKeyFile.loadOrCreate(at: fresh, readKeychain: {
        missingReads += 1
        throw HistoryKeyError.unavailable(errSecItemNotFound)
    }, addKeychain: { data in
        newAdds += 1
        check(!manager.fileExists(atPath: fresh.path), "keychain copy precedes key file publication")
        savedKey = data
        return errSecSuccess
    })
    let createdBytes = try Data(contentsOf: fresh)
    expectEqual(createdBytes.count, 32)
    expectEqual(missingReads, 1)
    expectEqual(newAdds, 1)
    expectEqual(savedKey, createdBytes)
    expectEqual(try permissions(fresh), 0o600)
    let freshEncrypted = try created.encrypt(plaintext)
    expectEqual(try HistoryCipher(key: createdBytes).decrypt(freshEncrypted), plaintext)
    let createdAgain = try HistoryKeyFile.loadOrCreate(at: fresh, readKeychain: unexpectedKeychain, addKeychain: unexpectedKeychainAdd)
    expectEqual(try createdAgain.decrypt(freshEncrypted), plaintext)
    expectEqual(keychainReads, 0)

    try manager.removeItem(at: fresh)
    var recoveryReads = 0
    let recovered = try HistoryKeyFile.loadOrCreate(at: fresh, readKeychain: {
        recoveryReads += 1
        return try require(savedKey)
    }, addKeychain: unexpectedKeychainAdd)
    expectEqual(recoveryReads, 1)
    expectEqual(try Data(contentsOf: fresh), createdBytes)
    expectEqual(try permissions(fresh), 0o600)
    expectEqual(try recovered.decrypt(freshEncrypted), plaintext)

    let duplicate = path("duplicate-keychain-item")
    var duplicateReads = 0
    var duplicateAdds = 0
    let duplicateCipher = try HistoryKeyFile.loadOrCreate(at: duplicate, readKeychain: {
        duplicateReads += 1
        if duplicateReads == 1 { throw HistoryKeyError.unavailable(errSecItemNotFound) }
        return otherKey
    }, addKeychain: { data in
        duplicateAdds += 1
        expectEqual(data.count, 32)
        check(!manager.fileExists(atPath: duplicate.path))
        return errSecDuplicateItem
    })
    expectEqual(duplicateReads, 2)
    expectEqual(duplicateAdds, 1)
    expectEqual(try Data(contentsOf: duplicate), otherKey)
    expectEqual(try permissions(duplicate), 0o600)
    let duplicateEncrypted = try HistoryCipher(key: otherKey).encrypt(plaintext)
    expectEqual(try duplicateCipher.decrypt(duplicateEncrypted), plaintext)

    for status in [errSecAuthFailed, errSecUserCanceled, errSecNotAvailable] {
        let fallback = path("add-failed-\(status)")
        var fallbackReads = 0
        var attemptedKey: Data?
        let fallbackCipher = try HistoryKeyFile.loadOrCreate(at: fallback, readKeychain: {
            fallbackReads += 1
            throw HistoryKeyError.unavailable(errSecItemNotFound)
        }, addKeychain: { data in attemptedKey = data; return status })
        let fallbackBytes = try Data(contentsOf: fallback)
        expectEqual(fallbackReads, 1)
        expectEqual(fallbackBytes.count, 32)
        expectEqual(attemptedKey, fallbackBytes)
        expectEqual(try permissions(fallback), 0o600)
        expectEqual(try fallbackCipher.decrypt(HistoryCipher(key: fallbackBytes).encrypt(plaintext)), plaintext)
        let fallbackAgain = try HistoryKeyFile.loadOrCreate(at: fallback, readKeychain: unexpectedKeychain, addKeychain: unexpectedKeychainAdd)
        expectEqual(try fallbackAgain.decrypt(HistoryCipher(key: fallbackBytes).encrypt(plaintext)), plaintext)
    }

    for malformedDuplicate in [false, true] {
        let unresolved = path("duplicate-unresolved-\(malformedDuplicate)")
        var unresolvedReads = 0
        let load = {
            try HistoryKeyFile.loadOrCreate(at: unresolved, readKeychain: {
                unresolvedReads += 1
                if unresolvedReads == 1 { throw HistoryKeyError.unavailable(errSecItemNotFound) }
                if malformedDuplicate { return Data([1]) }
                throw HistoryKeyError.unavailable(errSecUserCanceled)
            }, addKeychain: { _ in errSecDuplicateItem })
        }
        if malformedDuplicate { invalid { _ = try load() } }
        else {
            do { _ = try load(); check(false, "duplicate read failure must propagate") }
            catch HistoryKeyError.unavailable(let status) { expectEqual(status, errSecUserCanceled) }
            catch { check(false, "duplicate read failure must preserve status") }
        }
        expectEqual(unresolvedReads, 2)
        check(!manager.fileExists(atPath: unresolved.path))
    }

    for status in [errSecAuthFailed, errSecUserCanceled, errSecInteractionNotAllowed] {
        let denied = path("denied-\(status)")
        var attempts = 0
        for _ in 0..<2 {
            do {
                _ = try HistoryKeyFile.loadOrCreate(at: denied, readKeychain: {
                    attempts += 1
                    throw HistoryKeyError.unavailable(status)
                }, addKeychain: unexpectedKeychainAdd)
                check(false, "denied keychain must fail")
            } catch HistoryKeyError.unavailable(let actual) { expectEqual(actual, status) }
            catch { check(false, "keychain status must be preserved") }
            check(!manager.fileExists(atPath: denied.path))
        }
        expectEqual(attempts, 2)
    }

    let malformed = path("malformed-keychain")
    invalid { _ = try HistoryKeyFile.loadOrCreate(at: malformed, readKeychain: { Data([1]) }, addKeychain: unexpectedKeychainAdd) }
    check(!manager.fileExists(atPath: malformed.path))

    for winnerIsValid in [true, false] {
        let racing = path("race-\(winnerIsValid)")
        let winner = winnerIsValid ? otherKey : Data([4])
        let load = {
            try HistoryKeyFile.loadOrCreate(at: racing, readKeychain: { key }, addKeychain: unexpectedKeychainAdd, beforeInstall: {
                let names = try manager.contentsOfDirectory(atPath: racing.deletingLastPathComponent().path)
                expectEqual(names.count, 1)
                let temporary = racing.deletingLastPathComponent().appendingPathComponent(try require(names.first))
                expectEqual(try Data(contentsOf: temporary), key)
                expectEqual(try permissions(temporary), 0o600)
                try install(winner, at: racing)
            })
        }
        if winnerIsValid {
            let cipher = try load()
            let winnerEncrypted = try HistoryCipher(key: otherKey).encrypt(plaintext)
            expectEqual(try cipher.decrypt(winnerEncrypted), plaintext)
        } else { invalid { _ = try load() } }
        expectEqual(try Data(contentsOf: racing), winner)
        expectEqual(try manager.contentsOfDirectory(atPath: racing.deletingLastPathComponent().path), ["history.key"])
    }

    let interrupted = path("interrupted")
    do {
        _ = try HistoryKeyFile.loadOrCreate(at: interrupted, readKeychain: { key }, addKeychain: unexpectedKeychainAdd, beforeInstall: { throw CheckFailure() })
        check(false, "interrupted publication must fail")
    } catch is CheckFailure { check(true) }
    check(!manager.fileExists(atPath: interrupted.path))
    check(try manager.contentsOfDirectory(atPath: interrupted.deletingLastPathComponent().path).isEmpty)
    expectEqual(keychainReads, 0)
    expectEqual(keychainAdds, 0)
}
