import Foundation
import RewindBridge
import RewindCore

// `rewind`: lets agents and scripts drive the running Rewind Machine app.
//
//   rewind mcp                       MCP server on stdin/stdout (Claude Desktop, Claude Code, Xcode…)
//   rewind actions                   every action this terminal may run, with its arguments
//   rewind run <action> [name=value…] run one action, print its JSON result
//   rewind clip <in> <out> [name]    make a clip of the open video
//
// Everything goes to the app over a local socket only it and you can open. The app asks
// you, once, whether this client may only read or may also make changes.

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("rewind: \(message)\n".utf8))
    exit(1)
}

func connect(_ client: String, via: String) -> BridgeClient {
    do { return try BridgeClient(client: client, via: via) } catch { fail(error.localizedDescription) }
}

/// `to=1:02 count=3 on=true ids=a,b` → JSON: numbers and booleans when they read as one, lists at commas.
func parseArguments(_ words: ArraySlice<String>) -> [String: JSONValue] {
    var args: [String: JSONValue] = [:]
    for word in words {
        guard let eq = word.firstIndex(of: "=") else { fail("arguments look like name=value, not \(word)") }
        let name = String(word[..<eq]), raw = String(word[word.index(after: eq)...])
        if let json = try? JSONValue.parse(raw) {
            args[name] = json
        } else if raw.contains(",") {
            args[name] = .array(raw.split(separator: ",").map { .string($0.trimmingCharacters(in: .whitespaces)) })
        } else {
            args[name] = .string(raw)
        }
    }
    return args
}

func printJSON(_ value: JSONValue) {
    if case .string(let s) = value { print(s) } else { print(value.jsonText) }
}

let arguments = CommandLine.arguments.dropFirst()
switch arguments.first {
case "mcp":
    // One JSON-RPC message per line in, one per line out. Logs go to stderr only.
    var bridge: BridgeClient?
    var server = MCPServer { op, action, args, client in
        if bridge == nil { bridge = try BridgeClient(client: client, via: "mcp") }
        do {
            return try bridge!.send(op, action: action, arguments: args, client: client)
        } catch let e as BridgeError {
            bridge = nil // the app quit; reconnect on the next call
            throw e
        }
    }
    while let line = readLine(strippingNewline: true) {
        guard !line.isEmpty else { continue }
        let reply: JSONValue?
        if let message = try? JSONValue.parse(line) {
            reply = server.handle(message)
        } else {
            reply = ["jsonrpc": "2.0", "id": .null, "error": ["code": -32700, "message": "Parse error"]]
        }
        if let reply {
            print(reply.jsonText)
            fflush(stdout)
        }
    }

case "actions":
    let specs = (try? connect("Terminal", via: "cli").send(.list).arrayValue) ?? []
    for spec in specs {
        let params = (spec["parameters"]?.arrayValue ?? []).compactMap { p -> String? in
            guard let name = p["name"]?.stringValue else { return nil }
            return p["required"]?.boolValue == true ? name : "[\(name)]"
        }
        let id = spec["id"]?.stringValue ?? "?", risk = spec["risk"]?.stringValue ?? ""
        print("\(id) \(params.joined(separator: " "))".padding(toLength: 48, withPad: " ", startingAt: 0)
              + " \(risk.padding(toLength: 12, withPad: " ", startingAt: 0)) \(spec["summary"]?.stringValue ?? "")")
    }

case "run":
    guard arguments.count >= 2 else { fail("usage: rewind run <action> [name=value…]") }
    let action = arguments[arguments.startIndex + 1]
    do {
        printJSON(try connect("Terminal", via: "cli").send(.call, action: action,
                                                         arguments: parseArguments(arguments.dropFirst(2))))
    } catch { fail(error.localizedDescription) }

case "clip":
    guard arguments.count >= 3 else { fail("usage: rewind clip <in> <out> [name]") }
    let a = Array(arguments)
    var args: [String: JSONValue] = ["in": .string(a[1]), "out": .string(a[2])]
    if a.count > 3 { args["name"] = .string(a[3...].joined(separator: " ")) }
    do { printJSON(try connect("Terminal", via: "cli").send(.call, action: "clip.make", arguments: args)) }
    catch { fail(error.localizedDescription) }

default:
    print("""
        rewind: drive Rewind Machine from agents and scripts (the app must be open).

          rewind mcp                         MCP server for Claude and other agents (stdio)
          rewind actions                     list the actions you may run
          rewind run <action> [name=value…]  run one, e.g. rewind run playback.seek to=1:02:03
          rewind clip <in> <out> [name]      make a clip, e.g. rewind clip 1:02 1:17 Goal

        Add to Claude Code:  claude mcp add rewind -- \(URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.path) mcp
        """)
}
