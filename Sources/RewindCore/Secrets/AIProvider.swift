import Foundation

/// A cloud model service someone can plug their own API key into. Keys stay on this Mac,
/// in the login Keychain, and are only ever sent to the provider's own API host.
public enum AIProvider: String, CaseIterable, Codable, Sendable, Identifiable {
    case anthropic

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .anthropic: "Anthropic (Claude)"
        }
    }

    /// The only host a key for this provider is ever sent to.
    public var apiHost: String {
        switch self {
        case .anthropic: "api.anthropic.com"
        }
    }

    public var baseURL: URL { URL(string: "https://\(apiHost)")! }

    /// What every key for this provider starts with; used to catch a pasted wrong value.
    public var keyPrefix: String {
        switch self {
        case .anthropic: "sk-ant-"
        }
    }

    /// Read when there is no key in the Keychain, for the command line and development.
    public var environmentVariable: String {
        switch self {
        case .anthropic: "ANTHROPIC_API_KEY"
        }
    }

    public var whereToGetAKey: String {
        switch self {
        case .anthropic: "Create a key in the Claude Console under API keys."
        }
    }
}

/// Rules that keep keys from leaking: format checks, redaction, and where a key may go.
public enum SecretHygiene {
    /// A plausible key for `provider`: right prefix, sane length, no spaces or line breaks.
    public static func looksValid(_ key: String, for provider: AIProvider) -> Bool {
        key.hasPrefix(provider.keyPrefix)
            && (20...400).contains(key.count)
            && key.unicodeScalars.allSatisfy { $0.isASCII && !CharacterSet.whitespacesAndNewlines.contains($0) && $0.value >= 0x21 }
    }

    /// Removes stray whitespace and quotes that come along when a key is copied.
    public static func clean(_ pasted: String) -> String {
        pasted.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'`"))
    }

    /// "sk-ant-…a1b2": enough to recognize which key it is, never enough to use it.
    public static func redact(_ key: String) -> String {
        guard key.count > 12 else { return "••••" }
        let prefix = key.hasPrefix("sk-ant-") ? "sk-ant-" : String(key.prefix(3))
        return prefix + "…" + key.suffix(4)
    }

    /// Replaces any of `secrets` inside `text`, for error messages and logs.
    public static func scrub(_ text: String, removing secrets: [String]) -> String {
        secrets.filter { $0.count >= 8 }.reduce(text) { $0.replacingOccurrences(of: $1, with: redact($1)) }
    }

    /// True only for an HTTPS request to the provider's own host on the default port,
    /// with no user or password in the URL. Every request that carries a key checks this.
    public static func mayCarryKey(_ url: URL, for provider: AIProvider) -> Bool {
        guard let c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        return c.scheme?.lowercased() == "https"
            && c.host?.lowercased() == provider.apiHost
            && (c.port == nil || c.port == 443)
            && c.user == nil && c.password == nil
    }
}
