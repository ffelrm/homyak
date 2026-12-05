import Foundation
import CryptoKit
import Security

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
}

public enum HistoryKeychain {
    public static func loadOrCreate() throws -> HistoryCipher {
        let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: "local.pult", kSecAttrAccount: "history-key"]
        func read() throws -> HistoryCipher {
            var lookup = query
            lookup[kSecReturnData] = true
            lookup[kSecMatchLimit] = kSecMatchLimitOne
            var result: CFTypeRef?
            let status = SecItemCopyMatching(lookup as CFDictionary, &result)
            guard status == errSecSuccess else { throw HistoryKeyError.unavailable(status) }
            guard let data = result as? Data else { throw HistoryKeyError.invalidKey }
            return try HistoryCipher(key: data)
        }
        do { return try read() }
        catch HistoryKeyError.unavailable(let status) where status == errSecItemNotFound {
            let key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
            var insert = query
            insert[kSecAttrLabel] = "Хомяк"
            insert[kSecValueData] = key
            insert[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let status = SecItemAdd(insert as CFDictionary, nil)
            guard status == errSecSuccess || status == errSecDuplicateItem else { throw HistoryKeyError.unavailable(status) }
            return try read()
        }
    }
}
