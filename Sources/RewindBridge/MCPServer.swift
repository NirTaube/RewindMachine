import Foundation
import RewindCore

/// Model Context Protocol over stdio, translated to bridge requests. Speaks the stateless
/// 2026-07-28 revision (`server/discover`, per-request `_meta`) and still answers the
/// older `initialize` handshake, so current and older clients both work.
///
/// Tools are the app's actions: `clip.make` is the tool `clip_make`, with the action's JSON
/// schema and its risk in the description and annotations. What a client may run is
/// decided in the app (read only until the person allows edits), never here.
public struct MCPServer {
    public static let latest = "2026-07-28"
    public static let supported = ["2026-07-28", "2025-11-25", "2025-06-18", "2025-03-26"]
    public static let serverInfo: JSONValue = ["name": "rewind-machine", "title": "Rewind Machine", "version": "1.0.0"]
    static let instructions = """
        Controls Rewind Machine, a video clipper on this Mac. Call state_get first to see the open video, \
        playhead and marks. Times are strings: "1:02:03", "83.5" seconds, "f120" frames, "playhead", "in", "out", \
        or offsets like "playhead-10s". Analyze a video (index_build with wait true) before index_search, \
        index_transcript or highlights. Clip ids come from clip_list. Exports and deletions ask the person in the app.
        """

    public typealias Backend = (BridgeRequest.Op, _ action: String?, _ arguments: [String: JSONValue]?, _ client: String) throws -> JSONValue

    private let backend: Backend
    /// From `initialize` (older clients) or each request's `_meta` (current ones).
    public private(set) var clientName = "MCP client"

    public init(backend: @escaping Backend) { self.backend = backend }

    /// The response to one JSON-RPC message, or nil for a notification.
    public mutating func handle(_ message: JSONValue) -> JSONValue? {
        let id = message["id"]
        guard let method = message["method"]?.stringValue else {
            return id == nil ? nil : error(id, -32600, "Invalid request")
        }
        let params = message["params"]
        let meta = params?["_meta"]
        if let name = meta?["io.modelcontextprotocol/clientInfo"]?["title"]?.stringValue
            ?? meta?["io.modelcontextprotocol/clientInfo"]?["name"]?.stringValue {
            clientName = name
        }
        guard let id else { return nil } // notifications/initialized, cancelled… need no answer

        if let version = meta?["io.modelcontextprotocol/protocolVersion"]?.stringValue, !Self.supported.contains(version) {
            return error(id, -32022, "Unsupported protocol version",
                         data: ["supported": .array(Self.supported.map(JSONValue.string)), "requested": .string(version)])
        }

        switch method {
        case "server/discover":
            return result(id, [
                "supportedVersions": .array(Self.supported.map(JSONValue.string)),
                "capabilities": ["tools": [:]],
                "_meta": ["io.modelcontextprotocol/serverInfo": Self.serverInfo],
                "instructions": .string(Self.instructions),
                "ttlMs": 0, "cacheScope": "private",
            ])
        case "initialize":
            if let name = params?["clientInfo"]?["title"]?.stringValue ?? params?["clientInfo"]?["name"]?.stringValue {
                clientName = name
            }
            let asked = params?["protocolVersion"]?.stringValue ?? ""
            return result(id, [
                "protocolVersion": .string(Self.supported.contains(asked) && asked != Self.latest ? asked : "2025-11-25"),
                "capabilities": ["tools": [:]],
                "serverInfo": Self.serverInfo,
                "instructions": .string(Self.instructions),
            ])
        case "ping":
            return result(id, [:])
        case "tools/list":
            do {
                let specs = try backend(.list, nil, nil, clientName).arrayValue ?? []
                return result(id, ["tools": .array(specs.compactMap(Self.tool)), "ttlMs": 0, "cacheScope": "private"])
            } catch {
                return self.error(id, -32603, error.localizedDescription)
            }
        case "tools/call":
            guard let name = params?["name"]?.stringValue else { return error(id, -32602, "tools/call needs a name") }
            let arguments = params?["arguments"]?.objectValue ?? [:]
            do {
                let value = try backend(.call, Self.actionID(name), arguments, clientName)
                var content: [String: JSONValue] = [
                    "content": [["type": "text", "text": .string(value.jsonText)]],
                    "isError": false,
                ]
                if value != .null { content["structuredContent"] = value }
                return result(id, .object(content))
            } catch let e as BridgeCallError {
                return result(id, ["content": [["type": "text", "text": .string(e.message)]], "isError": true])
            } catch {
                return self.error(id, -32603, error.localizedDescription)
            }
        default:
            return error(id, -32601, "Method not found: \(method)")
        }
    }

    // MARK: Tools

    /// `clip.make` → `clip_make` (Claude's tool names allow no dots).
    public static func toolName(_ actionID: String) -> String { actionID.replacingOccurrences(of: ".", with: "_") }

    /// `clip_make` → `clip.make`. Action ids are `group.name` with no underscores.
    public static func actionID(_ toolName: String) -> String {
        guard let r = toolName.range(of: "_") else { return toolName }
        return toolName.replacingCharacters(in: r, with: ".")
    }

    /// An action spec from the app as an MCP tool.
    static func tool(_ spec: JSONValue) -> JSONValue? {
        guard let id = spec["id"]?.stringValue, let title = spec["title"]?.stringValue,
              let risk = spec["risk"]?.stringValue else { return nil }
        let summary = spec["summary"]?.stringValue ?? ""
        let note: String = switch risk {
        case "read": "Read only."
        case "reversible": "Changes the project; undo brings it back."
        case "costly": "Takes time or battery (runs on this Mac)."
        case "outward": "Writes files or shares outside the app; the person confirms in the app."
        case "destructive": "Can't be undone; the person confirms in the app."
        default: ""
        }
        return [
            "name": .string(toolName(id)),
            "title": .string(title),
            "description": .string("\(summary) \(note)".trimmingCharacters(in: .whitespaces)),
            "inputSchema": spec["inputSchema"] ?? ["type": "object", "additionalProperties": false],
            "annotations": [
                "title": .string(title),
                "readOnlyHint": .bool(risk == "read"),
                "destructiveHint": .bool(risk == "destructive"),
                "openWorldHint": .bool(risk == "outward"),
            ],
        ]
    }

    // MARK: JSON-RPC

    private func result(_ id: JSONValue, _ body: JSONValue) -> JSONValue {
        var o = body.objectValue ?? [:]
        o["resultType"] = "complete"
        return ["jsonrpc": "2.0", "id": id, "result": .object(o)]
    }

    private func error(_ id: JSONValue?, _ code: Int64, _ message: String, data: JSONValue? = nil) -> JSONValue {
        var e: [String: JSONValue] = ["code": .int(code), "message": .string(message)]
        if let data { e["data"] = data }
        return ["jsonrpc": "2.0", "id": id ?? .null, "error": .object(e)]
    }
}
