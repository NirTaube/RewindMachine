import Foundation
import RewindCore

/// One request from the `rewind` helper to the running app, as a line of JSON on the
/// local socket. Local only: there is no network listener anywhere.
public struct BridgeRequest: Codable, Sendable, Equatable {
    public enum Op: String, Codable, Sendable {
        /// Say who is asking; the app asks the person once per client.
        case hello
        /// The actions this client may use, with their JSON schemas.
        case list
        /// Run one action.
        case call
    }

    public var id: Int
    public var op: Op
    /// Who is asking, as the agent names itself ("Claude", "Claude Code", "Terminal").
    public var client: String
    /// "mcp" or "cli": decides how the app's history labels the call.
    public var via: String
    public var action: String?
    public var arguments: [String: JSONValue]?

    public init(id: Int, op: Op, client: String, via: String, action: String? = nil, arguments: [String: JSONValue]? = nil) {
        self.id = id
        self.op = op
        self.client = client
        self.via = via
        self.action = action
        self.arguments = arguments
    }
}

public struct BridgeResponse: Codable, Sendable, Equatable {
    public var id: Int
    public var result: JSONValue?
    /// Set when the request failed; a sentence a person or a model can act on.
    public var error: String?

    public init(id: Int, result: JSONValue? = nil, error: String? = nil) {
        self.id = id
        self.result = result
        self.error = error
    }
}

public enum BridgePaths {
    /// ~/Library/Application Support/RewindMachine/agent.sock, readable only by this user.
    public static var socket: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appending(path: "RewindMachine/agent.sock")
    }
}

public enum BridgeError: Error, LocalizedError, Equatable {
    case appNotRunning
    case socket(String)
    case badMessage

    public var errorDescription: String? {
        switch self {
        case .appNotRunning: "Rewind Machine isn't running. Open it, then try again."
        case .socket(let why): "Couldn't talk to Rewind Machine: \(why)"
        case .badMessage: "Rewind Machine sent something unreadable."
        }
    }
}
