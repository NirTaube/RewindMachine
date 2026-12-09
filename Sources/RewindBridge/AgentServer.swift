import Foundation
import RewindCore

/// The app's end of the bridge: accepts local connections from the `rewind` helper and
/// hands each request to `handler` (which runs actions on the main actor). One thread
/// per connection; requests on a connection are answered in order.
public final class AgentServer: @unchecked Sendable {
    public typealias Handler = @Sendable (BridgeRequest) async -> BridgeResponse

    private let listener: LineListener
    private let handler: Handler

    public init(path: String = BridgePaths.socket.path, handler: @escaping Handler) throws {
        listener = try LineListener(path: path)
        self.handler = handler
    }

    public func start() {
        let thread = Thread { [self] in
            while let connection = listener.accept() {
                let worker = Thread { [self] in serve(connection) }
                worker.name = "Rewind agent connection"
                worker.start()
            }
        }
        thread.name = "Rewind agent listener"
        thread.start()
    }

    public func stop() { listener.close() }

    private func serve(_ connection: LineConnection) {
        guard connection.peerIsSameUser else { connection.close(); return }
        let decoder = JSONDecoder(), encoder = JSONEncoder()
        while let line = connection.readLine() {
            let response: BridgeResponse
            if let request = try? decoder.decode(BridgeRequest.self, from: line) {
                response = Self.wait { await self.handler(request) }
            } else {
                response = BridgeResponse(id: -1, error: "Unreadable request.")
            }
            guard let data = try? encoder.encode(response), connection.writeLine(data) else { break }
        }
        connection.close()
    }

    /// Runs `work` and blocks this (non-pool) thread until it finishes.
    private static func wait(_ work: @escaping @Sendable () async -> BridgeResponse) -> BridgeResponse {
        final class Box: @unchecked Sendable { var value: BridgeResponse? }
        let box = Box(), done = DispatchSemaphore(value: 0)
        Task {
            box.value = await work()
            done.signal()
        }
        done.wait()
        return box.value!
    }
}

/// The helper's end: one connection, one request at a time.
public final class BridgeClient: @unchecked Sendable {
    private let connection: LineConnection
    private var nextID = 1
    public let client: String
    public let via: String

    public init(client: String, via: String, path: String = BridgePaths.socket.path) throws {
        connection = try LineConnection.connect(to: path)
        self.client = client
        self.via = via
    }

    public func send(_ op: BridgeRequest.Op, action: String? = nil, arguments: [String: JSONValue]? = nil,
                     client: String? = nil) throws -> JSONValue {
        let request = BridgeRequest(id: nextID, op: op, client: client ?? self.client, via: via,
                                    action: action, arguments: arguments)
        nextID += 1
        guard connection.writeLine(try JSONEncoder().encode(request)) else { throw BridgeError.appNotRunning }
        guard let line = connection.readLine() else { throw BridgeError.appNotRunning }
        guard let response = try? JSONDecoder().decode(BridgeResponse.self, from: line) else { throw BridgeError.badMessage }
        if let error = response.error { throw BridgeCallError(message: error) }
        return response.result ?? .null
    }
}

/// An action that ran and failed (bad argument, declined by the person, not allowed…).
public struct BridgeCallError: Error, LocalizedError, Equatable {
    public var message: String
    public var errorDescription: String? { message }
}
