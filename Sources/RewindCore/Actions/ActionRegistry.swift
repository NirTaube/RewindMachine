import Foundation
import Observation

/// How much an action can affect. Confirmation depends on this, never on who is asking.
public enum ActionRisk: String, Codable, Sendable, CaseIterable {
    /// Looks only: state, lists, frames, search.
    case read
    /// Changes the project and can be undone or redone: marks, clips, settings.
    case reversible
    /// Takes real time or CPU (export, analysis), runs with visible, cancellable progress.
    case costly
    /// Reaches outside the app: sharing, writing outside the export folder, sending to a service.
    case outward
    /// Can't be undone inside the app: removing exported files.
    case destructive

    /// Outward and destructive actions need a person to say yes unless the person started them.
    public var needsConfirmation: Bool { self == .outward || self == .destructive }
}

/// Who asked for an action. Shown in history, and used to decide whether to confirm.
public enum Caller: Sendable, Equatable, CustomStringConvertible {
    /// A person, through a menu, a key or a button.
    case ui
    /// The Ask bar or the Director, on a person's request.
    case assistant
    /// Siri, Shortcuts or Spotlight.
    case intent
    /// An outside agent through the MCP server, named by its client.
    case mcp(String)
    /// The `rewind` command line tool.
    case cli

    public var description: String {
        switch self {
        case .ui: "You"
        case .assistant: "Ask Rewind"
        case .intent: "Shortcuts"
        case .mcp(let client): client
        case .cli: "Command line"
        }
    }
}

/// One argument an action takes. Turned into JSON Schema for agents and models.
public struct ParameterSpec: Sendable, Codable, Equatable {
    public enum Kind: String, Codable, Sendable {
        /// A `TimeRef` string such as "01:02:40", "83.5", "f120", "playhead", "in+12f".
        case time
        case string, integer, number, boolean
        /// A clip's UUID string.
        case clipID
        /// An array of clip UUID strings.
        case clipIDs
    }

    public var name: String
    public var kind: Kind
    public var summary: String
    public var required: Bool
    /// Allowed values for a string, when it is a fixed set.
    public var choices: [String]?

    public init(_ name: String, _ kind: Kind, _ summary: String, required: Bool = false, choices: [String]? = nil) {
        self.name = name
        self.kind = kind
        self.summary = summary
        self.required = required
        self.choices = choices
    }
}

/// What an action is, without how it runs. Menus, App Intents, MCP tools and the
/// Director's tool list are all built from these, so they can't drift apart.
public struct ActionSpec: Sendable, Codable, Equatable, Identifiable {
    /// Dotted id, e.g. "clip.make", "export.clips".
    public var id: String
    /// Menu-style title, e.g. "Make Clip".
    public var title: String
    /// One line for people and models.
    public var summary: String
    public var risk: ActionRisk
    public var parameters: [ParameterSpec]

    public init(_ id: String, title: String, summary: String, risk: ActionRisk, parameters: [ParameterSpec] = []) {
        self.id = id
        self.title = title
        self.summary = summary
        self.risk = risk
        self.parameters = parameters
    }

    /// JSON Schema for the arguments object.
    public var inputSchema: JSONValue {
        var properties: [String: JSONValue] = [:]
        for p in parameters {
            var prop: [String: JSONValue] = ["description": .string(p.summary)]
            switch p.kind {
            case .time:
                prop["type"] = "string"
                prop["description"] = .string(p.summary + " Time: \"01:02:40\", \"1:02:40:12\" (frames), \"83.5\" (seconds), \"f120\", \"playhead\", \"in\", \"out\", \"start\", \"end\", or an offset like \"in+12f\" or \"playhead-5s\".")
            case .string: prop["type"] = "string"
            case .integer: prop["type"] = "integer"
            case .number: prop["type"] = "number"
            case .boolean: prop["type"] = "boolean"
            case .clipID: prop["type"] = "string"; prop["format"] = "uuid"
            case .clipIDs: prop["type"] = "array"; prop["items"] = ["type": "string", "format": "uuid"]
            }
            if let choices = p.choices { prop["enum"] = .array(choices.map(JSONValue.string)) }
            properties[p.name] = .object(prop)
        }
        return [
            "type": "object",
            "properties": .object(properties),
            "required": .array(parameters.filter(\.required).map { .string($0.name) }),
            "additionalProperties": false,
        ]
    }
}

public enum ActionError: Error, Equatable, LocalizedError {
    case unknownAction(String)
    case missingArgument(String)
    case invalidArgument(String, String)
    /// The person said no to a confirmation, or nobody was there to ask.
    case declined(String)
    /// The caller isn't allowed this risk level (for example a read-only agent).
    case notAllowed(String)
    /// The action can't run right now (no video open, nothing selected…).
    case unavailable(String)

    public var errorDescription: String? {
        switch self {
        case .unknownAction(let id): "There is no action called \(id)."
        case .missingArgument(let name): "Missing \(name)."
        case .invalidArgument(let name, let why): "\(name): \(why)"
        case .declined(let title): "\(title) was not confirmed."
        case .notAllowed(let why): why
        case .unavailable(let why): why
        }
    }
}

/// An action's arguments with typed accessors that throw readable errors.
public struct ActionArguments: Sendable {
    public var values: [String: JSONValue]

    public init(_ values: [String: JSONValue] = [:]) { self.values = values }

    public func has(_ name: String) -> Bool {
        guard let v = values[name] else { return false }
        return v != .null
    }

    public func string(_ name: String) throws -> String? {
        guard has(name) else { return nil }
        guard let s = values[name]?.stringValue else { throw ActionError.invalidArgument(name, "expected text") }
        return s
    }

    public func requireString(_ name: String) throws -> String {
        guard let s = try string(name) else { throw ActionError.missingArgument(name) }
        return s
    }

    public func int(_ name: String) throws -> Int64? {
        guard has(name) else { return nil }
        guard let n = values[name]?.intValue else { throw ActionError.invalidArgument(name, "expected a whole number") }
        return n
    }

    public func double(_ name: String) throws -> Double? {
        guard has(name) else { return nil }
        guard let n = values[name]?.doubleValue else { throw ActionError.invalidArgument(name, "expected a number") }
        return n
    }

    public func bool(_ name: String) throws -> Bool? {
        guard has(name) else { return nil }
        guard let b = values[name]?.boolValue else { throw ActionError.invalidArgument(name, "expected true or false") }
        return b
    }

    public func time(_ name: String) throws -> TimeRef? {
        guard let s = try string(name) else { return nil }
        guard let ref = TimeRef(s) else { throw ActionError.invalidArgument(name, TimeResolveError.unreadable(s).description) }
        return ref
    }

    public func clipID(_ name: String) throws -> UUID? {
        guard let s = try string(name) else { return nil }
        guard let id = UUID(uuidString: s) else { throw ActionError.invalidArgument(name, "not a clip id") }
        return id
    }

    public func clipIDs(_ name: String) throws -> [UUID]? {
        guard has(name) else { return nil }
        if let single = values[name]?.stringValue, let id = UUID(uuidString: single) { return [id] }
        guard let items = values[name]?.arrayValue else { throw ActionError.invalidArgument(name, "expected a list of clip ids") }
        return try items.map {
            guard let s = $0.stringValue, let id = UUID(uuidString: s) else {
                throw ActionError.invalidArgument(name, "not a clip id")
            }
            return id
        }
    }
}

/// One line of the history: what ran, who asked, and how it went.
public struct ActionRecord: Sendable, Identifiable, Equatable {
    public enum Outcome: Sendable, Equatable {
        case succeeded
        case failed(String)
        case declined
    }

    public let id = UUID()
    public let actionID: String
    public let title: String
    public let caller: Caller
    public let arguments: [String: JSONValue]
    public let date: Date
    public let outcome: Outcome
}

/// Asks the person to confirm an outward or destructive action that someone else started.
@MainActor
public protocol ActionConfirming: AnyObject {
    func confirm(_ spec: ActionSpec, arguments: ActionArguments, caller: Caller) async -> Bool
}

/// Every operation in the app, by id. People and AI go through the same code here.
@MainActor
@Observable
public final class ActionRegistry {
    public typealias Handler = @MainActor (ActionArguments) async throws -> JSONValue

    private struct Entry {
        var spec: ActionSpec
        var handler: Handler
    }

    @ObservationIgnored private var entries: [String: Entry] = [:]
    /// Newest last. Capped so a long agent session can't grow it without bound.
    public private(set) var history: [ActionRecord] = []
    public static let historyLimit = 500

    /// Asks for confirmation. With none set, outward and destructive actions from anyone
    /// but the person are declined.
    @ObservationIgnored public weak var confirmer: ActionConfirming?

    public init() {}

    /// Adds an action, or replaces one with the same id (the app overrides some core
    /// actions, e.g. to make them aware of live mode).
    public func register(_ spec: ActionSpec, handler: @escaping Handler) {
        entries[spec.id] = Entry(spec: spec, handler: handler)
    }

    public var specs: [ActionSpec] { entries.values.map(\.spec).sorted { $0.id < $1.id } }

    public func spec(_ id: String) -> ActionSpec? { entries[id]?.spec }

    /// The handler registered for `id`, so a replacement can fall back to it.
    public func handler(_ id: String) -> Handler? { entries[id]?.handler }

    /// Runs an action. `allowing` limits the risk levels this caller may use (a
    /// read-only agent passes `[.read]`). Outward and destructive actions started by
    /// anyone but the person are confirmed first.
    @discardableResult
    public func perform(
        _ id: String,
        _ arguments: [String: JSONValue] = [:],
        caller: Caller,
        allowing: Set<ActionRisk> = Set(ActionRisk.allCases)
    ) async throws -> JSONValue {
        guard let entry = entries[id] else { throw ActionError.unknownAction(id) }
        let spec = entry.spec
        let args = ActionArguments(arguments)

        guard allowing.contains(spec.risk) else {
            record(spec, caller, arguments, .declined)
            throw ActionError.notAllowed("\(caller) may not run \(spec.title) (\(spec.risk.rawValue)).")
        }
        for p in spec.parameters where p.required && !args.has(p.name) {
            throw ActionError.missingArgument(p.name)
        }
        if let unknown = arguments.keys.first(where: { key in !spec.parameters.contains { $0.name == key } }) {
            throw ActionError.invalidArgument(unknown, "\(spec.id) has no such argument")
        }
        if spec.risk.needsConfirmation, caller != .ui {
            let ok = await confirmer?.confirm(spec, arguments: args, caller: caller) ?? false
            guard ok else {
                record(spec, caller, arguments, .declined)
                throw ActionError.declined(spec.title)
            }
        }
        do {
            let result = try await entry.handler(args)
            record(spec, caller, arguments, .succeeded)
            return result
        } catch {
            record(spec, caller, arguments, .failed(error.localizedDescription))
            throw error
        }
    }

    /// Fire and forget, for menus and buttons. Errors are kept in the history.
    public func run(_ id: String, _ arguments: [String: JSONValue] = [:]) {
        Task { _ = try? await perform(id, arguments, caller: .ui) }
    }

    private func record(_ spec: ActionSpec, _ caller: Caller, _ arguments: [String: JSONValue], _ outcome: ActionRecord.Outcome) {
        history.append(ActionRecord(actionID: spec.id, title: spec.title, caller: caller,
                                    arguments: arguments, date: .now, outcome: outcome))
        if history.count > Self.historyLimit { history.removeFirst(history.count - Self.historyLimit) }
    }
}
