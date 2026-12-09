import Foundation

/// The only way a request carrying an API key leaves the app. It refuses any URL that
/// isn't the provider's own HTTPS host, never follows redirects (so a key can't be
/// bounced somewhere else), keeps no cookies or cache, and scrubs the key out of errors.
public final class KeyedHTTPClient: Sendable {
    public static let anthropicVersion = "2026-10-21"

    private let session: URLSession

    public init() {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 60
        session = URLSession(configuration: config)
    }

    public enum Failure: Error, LocalizedError, Equatable {
        case hostNotAllowed(String)
        case http(Int, String)
        case transport(String)

        public var errorDescription: String? {
            switch self {
            case .hostNotAllowed(let host): "Refused to send an API key to \(host)."
            case .http(let code, let body): "The service answered \(code). \(body)"
            case .transport(let why): why
            }
        }
    }

    /// Sends `request` with the provider's auth headers added. `key` comes from
    /// `AIKeys.key(for:sendingTo:)`, which has already checked the host.
    public func send(_ request: URLRequest, provider: AIProvider, key: String) async throws -> (Data, HTTPURLResponse) {
        guard let url = request.url, SecretHygiene.mayCarryKey(url, for: provider) else {
            throw Failure.hostNotAllowed(request.url?.host ?? "an unknown host")
        }
        var req = request
        switch provider {
        case .anthropic:
            req.setValue(key, forHTTPHeaderField: "x-api-key")
            req.setValue(Self.anthropicVersion, forHTTPHeaderField: "anthropic-version")
        }
        do {
            let (data, response) = try await session.data(for: req, delegate: NoRedirects())
            guard let http = response as? HTTPURLResponse else { throw Failure.transport("No HTTP response.") }
            guard (200..<300).contains(http.statusCode) else {
                let body = String(decoding: data.prefix(500), as: UTF8.self)
                throw Failure.http(http.statusCode, SecretHygiene.scrub(body, removing: [key]))
            }
            return (data, http)
        } catch let failure as Failure {
            throw failure
        } catch {
            throw Failure.transport(SecretHygiene.scrub(error.localizedDescription, removing: [key]))
        }
    }
}

/// Cancels every redirect, so headers carrying a key never follow one.
private final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}

/// "Test" in Settings: one cheap, read-only request that tells whether a key works.
public enum ProviderCheck {
    public enum Result: Sendable, Equatable {
        case ok
        case rejected
        case failed(String)
    }

    @MainActor
    public static func test(_ provider: AIProvider, keys: AIKeys, client: KeyedHTTPClient = KeyedHTTPClient()) async -> Result {
        let url = provider.baseURL.appending(path: "v1/models")
        guard keys.cloudAllowed else { return .failed("Turn on cloud AI first.") }
        guard let key = keys.key(for: provider, sendingTo: url) else { return .failed("Add a key first.") }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        do {
            _ = try await client.send(request, provider: provider, key: key)
            return .ok
        } catch KeyedHTTPClient.Failure.http(let code, _) where code == 401 || code == 403 {
            return .rejected
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}
