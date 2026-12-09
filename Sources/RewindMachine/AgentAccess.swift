import AppKit
import Observation
import RewindBridge
import RewindCore

/// Who may drive the app from outside (Claude and other agents through `rewind mcp`,
/// scripts through `rewind run`), and how far. The first request from each client asks
/// the person; the answer is remembered and can be changed in Settings ▸ Agents.
@MainActor
@Observable
final class AgentAccess {
    enum Level: String, CaseIterable, Identifiable {
        case denied, readOnly, edits
        var id: String { rawValue }
        var title: String {
            switch self {
            case .denied: "Not allowed"
            case .readOnly: "Read only"
            case .edits: "Can make changes"
            }
        }
        /// Edits still confirm outward and destructive actions in the app.
        var allowed: Set<ActionRisk> {
            switch self {
            case .denied: []
            case .readOnly: [.read]
            case .edits: Set(ActionRisk.allCases)
            }
        }
    }

    private(set) var clients: [String: Level]
    /// Set when the socket couldn't open (another copy of the app is running…).
    private(set) var problem: String?

    @ObservationIgnored private let actions: ActionRegistry
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var asking: [String: Task<Level, Never>] = [:]
    @ObservationIgnored private var server: AgentServer?
    static let defaultsKey = "agents.access"

    init(actions: ActionRegistry, defaults: UserDefaults = .standard) {
        self.actions = actions
        self.defaults = defaults
        let saved = defaults.dictionary(forKey: Self.defaultsKey) as? [String: String] ?? [:]
        clients = saved.compactMapValues(Level.init(rawValue:))
    }

    /// Opens the local socket. Safe to call once at launch.
    func start() {
        do {
            let server = try AgentServer { [weak self] request in
                guard let self else { return BridgeResponse(id: request.id, error: "Rewind Machine is closing.") }
                return await self.handle(request)
            }
            server.start()
            self.server = server
        } catch {
            problem = error.localizedDescription
        }
    }

    func set(_ level: Level, for client: String) {
        clients[client] = level
        save()
    }

    func forget(_ client: String) {
        clients[client] = nil
        save()
    }

    /// Where `rewind` was built, next to this executable.
    static var helperPath: String {
        (Bundle.main.executableURL?.deletingLastPathComponent().appending(path: "rewind").path) ?? "rewind"
    }

    // MARK: Requests

    func handle(_ request: BridgeRequest) async -> BridgeResponse {
        let client = Self.clean(request.client)
        let level = await level(for: client)
        guard level != .denied else {
            return BridgeResponse(id: request.id, error: "\(client) isn't allowed to control Rewind Machine. The person can change this in Settings ▸ Agents.")
        }
        switch request.op {
        case .hello:
            return BridgeResponse(id: request.id, result: ["app": "Rewind Machine", "access": .string(level.rawValue)])
        case .list:
            let specs = actions.specs.filter { level.allowed.contains($0.risk) }.sorted { $0.id < $1.id }
            return BridgeResponse(id: request.id, result: .array(specs.map(Self.json)))
        case .call:
            guard let id = request.action else { return BridgeResponse(id: request.id, error: "No action named.") }
            let caller: Caller = request.via == "cli" ? .cli : .mcp(client)
            do {
                let value = try await actions.perform(id, request.arguments ?? [:], caller: caller, allowing: level.allowed)
                return BridgeResponse(id: request.id, result: value)
            } catch ActionError.notAllowed(_) {
                return BridgeResponse(id: request.id, error: "\(client) has read-only access, so it can't run \(id). The person can allow changes in Settings ▸ Agents.")
            } catch {
                return BridgeResponse(id: request.id, error: error.localizedDescription)
            }
        }
    }

    /// The saved level, or the person's answer the first time (one question per client,
    /// however many requests arrive while it is open).
    private func level(for client: String) async -> Level {
        if let level = clients[client] { return level }
        if let pending = asking[client] { return await pending.value }
        let task = Task { @MainActor in Self.ask(client) }
        asking[client] = task
        let level = await task.value
        asking[client] = nil
        set(level, for: client)
        return level
    }

    private static func ask(_ client: String) -> Level {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "“\(client)” wants to control Rewind Machine"
        alert.informativeText = """
            It connected through the rewind helper on this Mac.

            Read only lets it see the open video, its transcript, sounds and clips.
            Allow changes also lets it play, mark, make, trim and delete clips. Exports and anything that can't be undone still ask you here first.

            You can change this later in Settings ▸ Agents.
            """
        alert.addButton(withTitle: "Read Only")
        alert.addButton(withTitle: "Allow Changes")
        alert.addButton(withTitle: "Don't Allow")
        NSApp.activate()
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .readOnly
        case .alertSecondButtonReturn: return .edits
        default: return .denied
        }
    }

    private func save() {
        defaults.set(clients.mapValues(\.rawValue), forKey: Self.defaultsKey)
    }

    /// Client names are self-reported: keep them short and printable.
    static func clean(_ name: String) -> String {
        let printable = name.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        let text = String(String.UnicodeScalarView(printable)).trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? "Unnamed agent" : String(text.prefix(60))
    }

    static func json(_ spec: ActionSpec) -> JSONValue {
        [
            "id": .string(spec.id),
            "title": .string(spec.title),
            "summary": .string(spec.summary),
            "risk": .string(spec.risk.rawValue),
            "inputSchema": spec.inputSchema,
            "parameters": .array(spec.parameters.map { p in
                ["name": .string(p.name), "kind": .string(p.kind.rawValue), "required": .bool(p.required), "summary": .string(p.summary)]
            }),
        ]
    }
}
