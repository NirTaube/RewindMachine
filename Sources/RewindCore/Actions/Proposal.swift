import Foundation

/// One step of a plan: an action id and its arguments.
public struct ActionCall: Codable, Sendable, Equatable {
    public var action: String
    public var arguments: [String: JSONValue]

    public init(_ action: String, _ arguments: [String: JSONValue] = [:]) {
        self.action = action
        self.arguments = arguments
    }
}

/// What the Ask bar or an assistant wants to do, shown to the person before it runs.
public struct Proposal: Sendable, Identifiable {
    public let id = UUID()
    public var request: String
    public var calls: [ActionCall]
    /// What the assistant says back: the plan in a sentence, or the answer to a question.
    public var reply: String
    /// Who made the plan: "Instant", "On this Mac", "Claude".
    public var planner: String
    /// Steps the planner suggested that were dropped, with why.
    public var dropped: [String]

    public init(request: String, calls: [ActionCall], reply: String, planner: String, dropped: [String] = []) {
        self.request = request
        self.calls = calls
        self.reply = reply
        self.planner = planner
        self.dropped = dropped
    }
}

extension ActionRegistry {
    /// Why `call` can't run as written, or nil when it can: the action exists, every
    /// argument is one it takes, and the required ones are there.
    public func problem(with call: ActionCall) -> String? {
        guard let spec = spec(call.action) else { return "\(call.action) isn't an action" }
        if let unknown = call.arguments.keys.sorted().first(where: { key in !spec.parameters.contains { $0.name == key } }) {
            return "\(call.action) has no argument \(unknown)"
        }
        if let missing = spec.parameters.first(where: { $0.required && call.arguments[$0.name] == nil }) {
            return "\(call.action) needs \(missing.name)"
        }
        return nil
    }

    /// Turns text values a model produced into the JSON types the action expects
    /// ("3" → 3 for an integer, "a, b" → ["a", "b"] for clip ids).
    public func coerce(_ action: String, _ pairs: [(String, String)]) -> ActionCall {
        let spec = spec(action)
        var args: [String: JSONValue] = [:]
        for (name, raw) in pairs {
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { continue }
            switch spec?.parameters.first(where: { $0.name == name })?.kind {
            case .integer: args[name] = Int64(value).map(JSONValue.int) ?? .string(value)
            case .number: args[name] = Double(value).map(JSONValue.double) ?? .string(value)
            case .boolean: args[name] = JSONValue.string(value).boolValue.map(JSONValue.bool) ?? .string(value)
            case .clipIDs:
                args[name] = .array(value.split(separator: ",").map { .string($0.trimmingCharacters(in: .whitespaces)) })
            default: args[name] = .string(value)
            }
        }
        return ActionCall(action, args)
    }

    /// One line per action for a model's prompt: `clip.make(in: time, out: time, name: text): Make a clip…`
    public func catalog(_ ids: [String]? = nil) -> String {
        let chosen = ids.map { Set($0) }
        return specs.filter { chosen?.contains($0.id) ?? true }.map { spec in
            let params = spec.parameters.map { p in
                let kind: String = switch p.kind {
                case .time: "time"
                case .string: p.choices.map { $0.joined(separator: "|") } ?? "text"
                case .integer: "integer"
                case .number: "number"
                case .boolean: "true|false"
                case .clipID: "clip id"
                case .clipIDs: "clip ids, comma separated"
                }
                return "\(p.name)\(p.required ? "" : "?"): \(kind)"
            }.joined(separator: ", ")
            return "\(spec.id)(\(params)): \(spec.summary)"
        }.joined(separator: "\n")
    }

    /// Runs a proposal's steps in order, as `caller`. Stops at the first failure and
    /// returns what each step gave back.
    public func perform(_ proposal: Proposal, caller: Caller) async throws -> [JSONValue] {
        var results: [JSONValue] = []
        for call in proposal.calls {
            results.append(try await perform(call.action, call.arguments, caller: caller))
        }
        return results
    }
}
