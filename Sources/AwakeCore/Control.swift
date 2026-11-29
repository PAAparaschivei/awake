import Darwin
import Foundation

// The `awake` command talks to the running app over a local UNIX socket that only the owner can
// open. No IP networking. One request line in, one reply line out.

public enum Control {
    public struct Unreachable: Error, LocalizedError {
        public var errorDescription: String? { "Awake is not running." }
    }

    public struct Failure: Error, LocalizedError {
        public let message: String
        public init(message: String) { self.message = message }
        public var errorDescription: String? { message }
    }

    /// `AWAKE_CONTROL_SOCKET` moves the socket for tests and unbundled development builds.
    public static var defaultPath: String {
        if let override = ProcessInfo.processInfo.environment["AWAKE_CONTROL_SOCKET"], !override.isEmpty { return override }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Awake/control.sock").path
    }

    public static func send(_ line: String, path: String = defaultPath, timeout: Int = 5) throws -> String {
        let fd = try makeSocket()
        defer { close(fd) }
        let connected = try withAddress(path) { connect(fd, $0, $1) == 0 }
        guard connected else { throw Unreachable() }
        setTimeout(fd, seconds: timeout)
        try write(fd, line + "\n")
        guard let reply = readLine(fd) else { throw Failure(message: "Awake did not answer.") }
        return reply
    }

    static func makeSocket() throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Failure(message: "Could not create a local socket.") }
        var noSignal: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        return fd
    }

    static func setTimeout(_ fd: Int32, seconds: Int) {
        var time = timeval(tv_sec: seconds, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &time, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &time, socklen_t(MemoryLayout<timeval>.size))
    }

    static func write(_ fd: Int32, _ text: String) throws {
        let bytes = Array(text.utf8)
        var offset = 0
        while offset < bytes.count {
            let count = bytes[offset...].withUnsafeBytes { Darwin.send(fd, $0.baseAddress, $0.count, 0) }
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { throw Failure(message: "Could not reach Awake.") }
            offset += count
        }
    }

    static func readLine(_ fd: Int32, limit: Int = 1024) -> String? {
        var data = [UInt8]()
        var chunk = [UInt8](repeating: 0, count: 256)
        while data.count < limit {
            let count = recv(fd, &chunk, chunk.count, 0)
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { break }
            data.append(contentsOf: chunk[..<count])
            if let newline = data.firstIndex(of: 10) { data.removeSubrange(newline...); break }
        }
        return data.isEmpty ? nil : String(decoding: data, as: UTF8.self)
    }

    static func withAddress<T>(_ path: String, body: (UnsafePointer<sockaddr>, socklen_t) -> T) throws -> T {
        var address = sockaddr_un()
        let bytes = Array(path.utf8) + [0]
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
            throw Failure(message: "The control socket path is too long.")
        }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        return withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                body($0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
    }
}

public final class ControlServer: @unchecked Sendable {
    public let path: String
    private let descriptor: Int32
    private let source: DispatchSourceRead
    private let handler: @MainActor (String) -> String

    public init(path: String = Control.defaultPath, handler: @escaping @MainActor (String) -> String) throws {
        self.path = path
        self.handler = handler
        let directory = URL(fileURLWithPath: path).deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        // Only one Awake runs at a time, so a socket found here was left by an earlier run.
        unlink(path)
        let fd = try Control.makeSocket()
        let bound = try Control.withAddress(path) { bind(fd, $0, $1) == 0 }
        guard bound, chmod(path, 0o600) == 0, listen(fd, 4) == 0 else {
            close(fd)
            throw Control.Failure(message: "Could not open the control socket.")
        }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        descriptor = fd
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: DispatchQueue(label: "awake.control"))
        source.setEventHandler { [weak self] in self?.answer() }
        source.setCancelHandler { close(fd) }
        source.resume()
    }

    public func stop() {
        guard !source.isCancelled else { return }
        source.cancel()
        unlink(path)
    }

    deinit { stop() }

    private func answer() {
        let client = accept(descriptor, nil, nil)
        guard client >= 0 else { return }
        defer { close(client) }
        // The socket file is owner-only; check the peer too.
        var uid: uid_t = 0
        var gid: gid_t = 0
        guard getpeereid(client, &uid, &gid) == 0, uid == getuid() else { return }
        _ = fcntl(client, F_SETFL, fcntl(client, F_GETFL) & ~O_NONBLOCK)
        var noSignal: Int32 = 1
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
        Control.setTimeout(client, seconds: 2)
        guard let line = Control.readLine(client, limit: 256) else { return }
        let handler = self.handler
        let reply = DispatchQueue.main.sync { MainActor.assumeIsolated { handler(line) } }
        try? Control.write(client, reply.replacingOccurrences(of: "\n", with: " ") + "\n")
    }
}
