import Foundation
import RewindCore
@testable import RewindBridge
import Testing

/// A pretend app: two actions, and a log of what was called.
private final class FakeApp: @unchecked Sendable {
    var calls: [(String, [String: JSONValue], String)] = []
    let specs: JSONValue = [
        ["id": "state.get", "title": "Current State", "summary": "The open video.", "risk": "read",
         "inputSchema": ["type": "object", "properties": [:], "additionalProperties": false]],
        ["id": "clip.make", "title": "Make Clip", "summary": "Make a clip.", "risk": "reversible",
         "inputSchema": ["type": "object", "properties": ["in": ["type": "string"]], "additionalProperties": false]],
    ]

    func backend(_ op: BridgeRequest.Op, _ action: String?, _ args: [String: JSONValue]?, _ client: String) throws -> JSONValue {
        switch op {
        case .hello: return "hi"
        case .list: return specs
        case .call:
            calls.append((action ?? "", args ?? [:], client))
            if action == "clip.make", args?["in"] == "never" { throw BridgeCallError(message: "Can't read the time \"never\".") }
            return ["ok": true]
        }
    }
}

private func request(_ id: Int, _ method: String, _ params: JSONValue = [:]) -> JSONValue {
    ["jsonrpc": "2.0", "id": .int(Int64(id)), "method": .string(method), "params": params]
}

@Suite struct MCPTests {
    @Test func discoverAndLegacyInitialize() {
        let app = FakeApp()
        var server = MCPServer(backend: app.backend)
        let discover = server.handle(request(1, "server/discover"))?["result"]
        #expect(discover?["resultType"] == "complete")
        #expect(discover?["supportedVersions"]?.arrayValue?.first == "2026-07-28")
        #expect(discover?["capabilities"]?["tools"] != nil)

        let initialize = server.handle(request(2, "initialize", [
            "protocolVersion": "2025-06-18", "capabilities": [:], "clientInfo": ["name": "claude-code", "version": "2"],
        ]))?["result"]
        #expect(initialize?["protocolVersion"] == "2025-06-18")
        #expect(server.clientName == "claude-code")
        #expect(server.handle(["jsonrpc": "2.0", "method": "notifications/initialized"]) == nil)
    }

    @Test func toolsAreActionsWithUnderscores() {
        let app = FakeApp()
        var server = MCPServer(backend: app.backend)
        let tools = server.handle(request(1, "tools/list"))?["result"]?["tools"]?.arrayValue ?? []
        #expect(tools.map { $0["name"] } == ["state_get", "clip_make"])
        #expect(tools[0]["annotations"]?["readOnlyHint"] == true)
        #expect(tools[1]["annotations"]?["readOnlyHint"] == false)
        #expect(tools[1]["inputSchema"]?["properties"]?["in"] != nil)
        #expect(MCPServer.actionID("mark_goToIn") == "mark.goToIn")
    }

    @Test func callsGoToTheAppAsTheClient() {
        let app = FakeApp()
        var server = MCPServer(backend: app.backend)
        let meta: JSONValue = ["io.modelcontextprotocol/protocolVersion": "2026-07-28",
                               "io.modelcontextprotocol/clientInfo": ["name": "claude", "title": "Claude", "version": "1"]]
        let ok = server.handle(request(3, "tools/call", ["name": "clip_make", "arguments": ["in": "1:02"], "_meta": meta]))?["result"]
        #expect(ok?["isError"] == false)
        #expect(ok?["structuredContent"]?["ok"] == true)
        #expect(app.calls.first?.0 == "clip.make")
        #expect(app.calls.first?.2 == "Claude")

        // A failed action is a tool error the model can read, not a protocol error.
        let bad = server.handle(request(4, "tools/call", ["name": "clip_make", "arguments": ["in": "never"]]))?["result"]
        #expect(bad?["isError"] == true)
    }

    @Test func rejectsUnknownVersionsAndMethods() {
        var server = MCPServer(backend: FakeApp().backend)
        let old = server.handle(request(1, "tools/list", ["_meta": ["io.modelcontextprotocol/protocolVersion": "1900-01-01"]]))
        #expect(old?["error"]?["code"] == -32022)
        #expect(server.handle(request(2, "sampling/createMessage"))?["error"]?["code"] == -32601)
    }

    @Test func appNotRunningIsAProtocolError() {
        var server = MCPServer { _, _, _, _ in throw BridgeError.appNotRunning }
        let reply = server.handle(request(1, "tools/list"))
        #expect(reply?["error"]?["message"]?.stringValue?.contains("isn't running") == true)
    }
}

@Suite(.serialized) struct SocketTests {
    @Test func roundTripOverTheLocalSocket() throws {
        let path = "/tmp/rm-test-\(UUID().uuidString.prefix(8)).sock"
        let server = try AgentServer(path: path) { request in
            BridgeResponse(id: request.id, result: ["op": .string(request.op.rawValue), "client": .string(request.client)])
        }
        server.start()
        defer { server.stop() }

        // Only this user may open it.
        let mode = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
        #expect(mode == 0o600)

        let client = try BridgeClient(client: "Tester", via: "cli", path: path)
        let reply = try client.send(.list)
        #expect(reply["op"] == "list")
        #expect(reply["client"] == "Tester")
        #expect(try client.send(.hello)["op"] == "hello")

        // A second app can't take the socket over.
        #expect(throws: BridgeError.self) { try AgentServer(path: path) { BridgeResponse(id: $0.id) } }
    }

    @Test func nothingListeningSaysTheAppIsClosed() {
        #expect(throws: BridgeError.appNotRunning) {
            try BridgeClient(client: "Tester", via: "cli", path: "/tmp/rm-none-\(UUID().uuidString.prefix(8)).sock")
        }
    }
}
