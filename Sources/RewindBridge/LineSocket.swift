import Darwin
import Foundation

/// A Unix-domain stream socket carrying newline-separated JSON. Blocking I/O, used from
/// dedicated threads (the app) or a command-line process (the helper).
public final class LineConnection: @unchecked Sendable {
    private let fd: Int32
    private var buffer = Data()
    private let lock = NSLock()
    /// Longest line accepted, so a bad peer can't make us buffer forever.
    static let maxLine = 16 << 20

    init(fd: Int32) {
        self.fd = fd
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    deinit { Darwin.close(fd) }

    /// Connects to the app's socket. Throws `appNotRunning` when nothing is listening.
    public static func connect(to path: String) throws -> LineConnection {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw BridgeError.socket(String(cString: strerror(errno))) }
        var addr = try address(path)
        let result = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard result == 0 else {
            Darwin.close(fd)
            throw BridgeError.appNotRunning
        }
        return LineConnection(fd: fd)
    }

    /// The next line without its newline, or nil when the peer closed.
    public func readLine() -> Data? {
        lock.lock(); defer { lock.unlock() }
        while true {
            if let nl = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<nl]
                buffer.removeSubrange(buffer.startIndex...nl)
                return Data(line)
            }
            guard buffer.count < Self.maxLine else { return nil }
            var chunk = [UInt8](repeating: 0, count: 64 * 1024)
            let n = chunk.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { return nil }
            buffer.append(contentsOf: chunk[0..<n])
        }
    }

    /// Writes `data` and a newline. False when the peer has gone.
    @discardableResult
    public func writeLine(_ data: Data) -> Bool {
        var out = data
        out.append(0x0A)
        return out.withUnsafeBytes { raw -> Bool in
            var sent = 0
            while sent < raw.count {
                let n = Darwin.write(fd, raw.baseAddress! + sent, raw.count - sent)
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { return false }
                sent += n
            }
            return true
        }
    }

    /// True when the process on the other end runs as the same user as this one.
    public var peerIsSameUser: Bool {
        var uid: uid_t = 0, gid: gid_t = 0
        return getpeereid(fd, &uid, &gid) == 0 && uid == getuid()
    }

    public func close() { shutdown(fd, SHUT_RDWR) }

    static func address(_ path: String) throws -> sockaddr_un {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: addr.sun_path)
        guard bytes.count < capacity else { throw BridgeError.socket("socket path too long") }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        return addr
    }
}

/// Listens on the app's socket. The file is made readable and writable by this user only,
/// and every connection is checked to come from the same user.
public final class LineListener: @unchecked Sendable {
    private let fd: Int32
    public let path: String

    /// Fails with `socket("already running")` when another copy of the app is listening.
    public init(path: String) throws {
        if (try? LineConnection.connect(to: path)) != nil { throw BridgeError.socket("already running") }
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent,
                                                withIntermediateDirectories: true)
        unlink(path) // a stale socket from a crash
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw BridgeError.socket(String(cString: strerror(errno))) }
        var addr = try LineConnection.address(path)
        let old = umask(0o077) // created as 0600
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        umask(old)
        guard bound == 0, listen(fd, 8) == 0 else {
            let why = String(cString: strerror(errno))
            Darwin.close(fd)
            throw BridgeError.socket(why)
        }
        chmod(path, 0o600)
        self.fd = fd
        self.path = path
    }

    /// Blocks until a client connects; nil once closed.
    public func accept() -> LineConnection? {
        while true {
            let client = Darwin.accept(fd, nil, nil)
            if client >= 0 { return LineConnection(fd: client) }
            if errno == EINTR { continue }
            return nil
        }
    }

    public func close() {
        shutdown(fd, SHUT_RDWR)
        Darwin.close(fd)
        unlink(path)
    }
}
