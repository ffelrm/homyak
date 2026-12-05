import Foundation
import CryptoKit
import Security
import Darwin
import os

public struct HistoryCipher: Sendable {
    private let key: SymmetricKey

    public init(key: Data) throws {
        guard key.count == 32 else { throw HistoryKeyError.invalidKey }
        self.key = SymmetricKey(data: key)
    }

    public func encrypt(_ data: Data, context: String = "") throws -> Data {
        guard let combined = try AES.GCM.seal(data, using: key, authenticating: Data(context.utf8)).combined else { throw HistoryKeyError.invalidKey }
        return combined
    }

    public func decrypt(_ data: Data, context: String = "") throws -> Data {
        try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key, authenticating: Data(context.utf8))
    }

    public func digest(_ data: Data) -> String {
        HMAC<SHA256>.authenticationCode(for: data, using: key).map { String(format: "%02x", $0) }.joined()
    }
}

public enum HistoryKeyError: Error {
    case unavailable(OSStatus)
    case invalidKey
    case fileUnavailable(Int32)
}

public enum HistoryKeyFile {
    public static func loadOrCreate(at url: URL) throws -> HistoryCipher {
        try loadOrCreate(at: url, readKeychain: readLegacyKey, addKeychain: addLegacyKey)
    }

    public static func loadOrCreate(at url: URL, readKeychain: () throws -> Data, addKeychain: (Data) -> OSStatus, beforeInstall: () throws -> Void = {}) throws -> HistoryCipher {
        if let key = try readFile(at: url) {
            excludeFromBackup(url)
            return try HistoryCipher(key: key)
        }

        let key: Data
        do { key = try readKeychain() }
        catch HistoryKeyError.unavailable(let status) where status == errSecItemNotFound {
            let generated = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
            switch addKeychain(generated) {
            case errSecSuccess:
                key = generated
            case errSecDuplicateItem:
                key = try readKeychain()
            default:
                Logger(subsystem: "local.pult", category: "history-key").error("history.key: could not add key to keychain")
                key = generated
            }
        }
        guard key.count == 32 else { throw HistoryKeyError.invalidKey }
        do { try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true) }
        catch { throw HistoryKeyError.fileUnavailable(EIO) }
        try writeFile(key, at: url, beforeInstall: beforeInstall)
        guard let storedKey = try readFile(at: url) else { throw HistoryKeyError.fileUnavailable(ENOENT) }
        excludeFromBackup(url)
        return try HistoryCipher(key: storedKey)
    }

    private static func readLegacyKey() throws -> Data {
        let lookup: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: "local.pult", kSecAttrAccount: "history-key", kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &result)
        guard status == errSecSuccess else { throw HistoryKeyError.unavailable(status) }
        guard let key = result as? Data else { throw HistoryKeyError.invalidKey }
        return key
    }

    private static func addLegacyKey(_ key: Data) -> OSStatus {
        let insert: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: "local.pult", kSecAttrAccount: "history-key", kSecAttrLabel: "Хомяк", kSecValueData: key, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        return SecItemAdd(insert as CFDictionary, nil)
    }

    private static func readFile(at url: URL) throws -> Data? {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else {
            let status = errno
            if status == ENOENT { return nil }
            if status == ELOOP { throw HistoryKeyError.invalidKey }
            var metadata = stat()
            if lstat(url.path, &metadata) == 0,
               metadata.st_mode & S_IFMT != S_IFREG || metadata.st_uid != getuid() || metadata.st_size != 32 {
                throw HistoryKeyError.invalidKey
            }
            throw HistoryKeyError.fileUnavailable(status)
        }
        defer { close(descriptor) }
        var metadata = stat()
        guard fstat(descriptor, &metadata) == 0 else { throw HistoryKeyError.fileUnavailable(errno) }
        guard metadata.st_mode & S_IFMT == S_IFREG, metadata.st_uid == getuid(), metadata.st_size == 32 else {
            throw HistoryKeyError.invalidKey
        }
        if metadata.st_mode & 0o7777 & ~mode_t(0o600) != 0 {
            guard fchmod(descriptor, 0o600) == 0 else { throw HistoryKeyError.fileUnavailable(errno) }
        }
        var key = Data(count: 32)
        try key.withUnsafeMutableBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.read(descriptor, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if count < 0 {
                    if errno == EINTR { continue }
                    throw HistoryKeyError.fileUnavailable(errno)
                }
                guard count > 0 else { throw HistoryKeyError.invalidKey }
                offset += count
            }
        }
        var extra: UInt8 = 0
        while true {
            let count = Darwin.read(descriptor, &extra, 1)
            if count < 0 {
                if errno == EINTR { continue }
                throw HistoryKeyError.fileUnavailable(errno)
            }
            guard count == 0 else { throw HistoryKeyError.invalidKey }
            return key
        }
    }

    private static func writeFile(_ key: Data, at url: URL, beforeInstall: () throws -> Void) throws {
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".history.key-\(UUID().uuidString)")
        var descriptor = open(temporary.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, mode_t(0o600))
        guard descriptor >= 0 else { throw HistoryKeyError.fileUnavailable(errno) }
        defer {
            if descriptor >= 0 { close(descriptor) }
            unlink(temporary.path)
        }
        guard fchmod(descriptor, 0o600) == 0 else { throw HistoryKeyError.fileUnavailable(errno) }
        try key.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.write(descriptor, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if count < 0 {
                    if errno == EINTR { continue }
                    throw HistoryKeyError.fileUnavailable(errno)
                }
                guard count > 0 else { throw HistoryKeyError.fileUnavailable(EIO) }
                offset += count
            }
        }
        guard fsync(descriptor) == 0 else { throw HistoryKeyError.fileUnavailable(errno) }
        let completed = descriptor
        descriptor = -1
        guard close(completed) == 0 else { throw HistoryKeyError.fileUnavailable(errno) }
        try beforeInstall()
        guard link(temporary.path, url.path) == 0 else {
            if errno == EEXIST { return }
            throw HistoryKeyError.fileUnavailable(errno)
        }
    }

    private static func excludeFromBackup(_ url: URL) {
        do {
            var url = url
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try url.setResourceValues(values)
        } catch {
            Logger(subsystem: "local.pult", category: "history-key").error("history.key: could not exclude from backup")
        }
    }
}
