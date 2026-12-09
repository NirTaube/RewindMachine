import Foundation
import RewindCore

/// Plans with Claude through the person's own API key. Only text goes out (the request,
/// the situation and matching transcript lines), never video, and only when cloud AI
/// is on. The key comes from `AIKeys` and travels only through `KeyedHTTPClient`.
public struct ClaudePlanner: Planner {
    public let name = "Claude"
    public static let model = "claude-opus-5-5"

    private let key: String
    private let client: KeyedHTTPClient

    /// `key` must come from `AIKeys.key(for: .anthropic, sendingTo: ClaudePlanner.endpoint)`.
    public init(key: String, client: KeyedHTTPClient = KeyedHTTPClient()) {
        self.key = key
        self.client = client
    }

    public static var endpoint: URL { AIProvider.anthropic.baseURL.appending(path: "v1/messages") }

    public func plan(_ context: PlanContext) async throws -> PlanDraft {
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        // Server-side fallback: if a safety classifier declines, the API retries on its
        // recommended model instead of returning a refusal.
        request.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
        request.httpBody = try JSONEncoder().encode(Self.body(context))

        let (data, _) = try await client.send(request, provider: .anthropic, key: key)
        return try Self.parse(data)
    }

    static func body(_ context: PlanContext) -> JSONValue {
        let pair: JSONValue = [
            "type": "object",
            "properties": ["name": ["type": "string"], "value": ["type": "string"]],
            "required": ["name", "value"],
            "additionalProperties": false,
        ]
        let step: JSONValue = [
            "type": "object",
            "properties": [
                "action": ["type": "string", "enum": .array(context.actionIDs.map(JSONValue.string))],
                "arguments": ["type": "array", "items": pair],
            ],
            "required": ["action", "arguments"],
            "additionalProperties": false,
        ]
        let schema: JSONValue = [
            "type": "object",
            "properties": ["reply": ["type": "string"], "steps": ["type": "array", "items": step]],
            "required": ["reply", "steps"],
            "additionalProperties": false,
        ]
        return [
            "model": .string(model),
            "max_tokens": 8000,
            "fallbacks": "default",
            "system": .string(PlannerPrompt.instructions),
            "messages": [["role": "user", "content": .string(PlannerPrompt.prompt(context))]],
            // Low effort: these are short plans and the person is waiting.
            "output_config": ["effort": "low", "format": ["type": "json_schema", "schema": schema]],
        ]
    }

    static func parse(_ data: Data) throws -> PlanDraft {
        let response = try JSONDecoder().decode(JSONValue.self, from: data)
        if response["stop_reason"]?.stringValue == "refusal" { throw PlannerError.refused }
        guard let blocks = response["content"]?.arrayValue,
              let text = blocks.first(where: { $0["type"]?.stringValue == "text" })?["text"]?.stringValue else {
            throw PlannerError.badAnswer("no text in the response")
        }
        let plan = try JSONValue.parse(text)
        guard let reply = plan["reply"]?.stringValue, let steps = plan["steps"]?.arrayValue else {
            throw PlannerError.badAnswer("missing reply or steps")
        }
        return PlanDraft(reply: reply, steps: steps.compactMap { step in
            guard let action = step["action"]?.stringValue else { return nil }
            let args = (step["arguments"]?.arrayValue ?? []).compactMap { pair -> PlanDraft.Pair? in
                guard let name = pair["name"]?.stringValue, let value = pair["value"]?.stringValue else { return nil }
                return PlanDraft.Pair(name: name, value: value)
            }
            return PlanDraft.Step(action: action, arguments: args)
        })
    }
}
