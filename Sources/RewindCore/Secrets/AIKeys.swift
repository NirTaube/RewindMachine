import Foundation
import Observation

/// The app's view of plugged-in API keys: which providers have one (shown redacted),
/// whether cloud AI is allowed at all, and the one place code can get a key to send.
@MainActor
@Observable
public final class AIKeys {
    /// Redacted key per provider that has one, e.g. "sk-ant-…a1b2". Never the key itself.
    public private(set) var saved: [AIProvider: String] = [:]
    /// Master switch. Off by default: nothing goes to a cloud model until it is turned on.
    public private(set) var cloudAllowed: Bool

    @ObservationIgnored private let store: any SecretStoring
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let environment: [String: String]
    static let cloudAllowedKey = "ai.cloudAllowed"

    public init(store: any SecretStoring = KeychainSecretStore(), defaults: UserDefaults = .standard,
                environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.store = store
        self.defaults = defaults
        self.environment = environment
        cloudAllowed = defaults.bool(forKey: Self.cloudAllowedKey)
        refresh()
    }

    public func setCloudAllowed(_ on: Bool) {
        cloudAllowed = on
        defaults.set(on, forKey: Self.cloudAllowedKey)
    }

    public func refresh() {
        var found: [AIProvider: String] = [:]
        for provider in AIProvider.allCases {
            if let key = try? store.read(provider) { found[provider] = SecretHygiene.redact(key) }
        }
        saved = found
    }

    /// Checks and stores a pasted key. Throws a readable error for a malformed one.
    public func save(_ pasted: String, for provider: AIProvider) throws {
        let key = SecretHygiene.clean(pasted)
        guard SecretHygiene.looksValid(key, for: provider) else { throw SecretStoreError.badFormat(provider) }
        try store.write(key, for: provider)
        refresh()
    }

    public func remove(_ provider: AIProvider) throws {
        try store.delete(provider)
        refresh()
    }

    /// Where a provider's key comes from, for the Settings pane.
    public func source(of provider: AIProvider) -> String? {
        if saved[provider] != nil { return "Keychain" }
        if environment[provider.environmentVariable] != nil { return provider.environmentVariable }
        return nil
    }

    /// The key to send with a request to `url`. Nil unless cloud AI is on, a key exists,
    /// and `url` is the provider's own HTTPS host. Package-only: no action, intent or
    /// MCP tool can return it.
    package func key(for provider: AIProvider, sendingTo url: URL) -> String? {
        guard cloudAllowed, SecretHygiene.mayCarryKey(url, for: provider) else { return nil }
        if let key = try? store.read(provider) { return key }
        if let key = environment[provider.environmentVariable].map(SecretHygiene.clean),
           SecretHygiene.looksValid(key, for: provider) { return key }
        return nil
    }
}
