import Foundation
import Security
import Synchronization

/// Where API keys live. The app uses the Keychain; tests use memory.
public protocol SecretStoring: Sendable {
    func read(_ provider: AIProvider) throws -> String?
    func write(_ key: String, for provider: AIProvider) throws
    func delete(_ provider: AIProvider) throws
}

public enum SecretStoreError: Error, LocalizedError, Equatable {
    case keychain(OSStatus)
    case badFormat(AIProvider)

    public var errorDescription: String? {
        switch self {
        case .keychain(let status):
            let message = SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)"
            return "Keychain: \(message)"
        case .badFormat(let provider):
            return "That doesn't look like a \(provider.displayName) key. It should start with \(provider.keyPrefix)."
        }
    }
}

/// Keys in the login Keychain, one generic password per provider. Readable only while
/// the Mac is unlocked, never synced to iCloud, never written anywhere else.
public struct KeychainSecretStore: SecretStoring {
    public let service: String

    public init(service: String = "app.rewindmachine.api-keys") { self.service = service }

    private func query(_ provider: AIProvider) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider.rawValue,
            kSecAttrSynchronizable as String: false,
        ]
    }

    public func read(_ provider: AIProvider) throws -> String? {
        var q = query(provider)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw SecretStoreError.keychain(status) }
        return String(data: data, encoding: .utf8)
    }

    public func write(_ key: String, for provider: AIProvider) throws {
        let data = Data(key.utf8)
        let update: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        let status = SecItemUpdate(query(provider) as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var add = query(provider)
            add.merge(update) { _, new in new }
            add[kSecAttrLabel as String] = "Rewind Machine: \(provider.displayName) API key"
            let added = SecItemAdd(add as CFDictionary, nil)
            guard added == errSecSuccess else { throw SecretStoreError.keychain(added) }
        } else if status != errSecSuccess {
            throw SecretStoreError.keychain(status)
        }
    }

    public func delete(_ provider: AIProvider) throws {
        let status = SecItemDelete(query(provider) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw SecretStoreError.keychain(status) }
    }
}

/// For tests and previews. Never used by the app.
public final class MemorySecretStore: SecretStoring {
    private let keys = Mutex<[AIProvider: String]>([:])

    public init() {}

    public func read(_ provider: AIProvider) throws -> String? { keys.withLock { $0[provider] } }
    public func write(_ key: String, for provider: AIProvider) throws { keys.withLock { $0[provider] = key } }
    public func delete(_ provider: AIProvider) throws { _ = keys.withLock { $0.removeValue(forKey: provider) } }
}
