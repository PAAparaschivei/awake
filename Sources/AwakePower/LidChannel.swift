import Darwin
import Foundation

public struct LidMessage: Codable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case start, stop, ping, quit, ready, active, stopped, error, cutoff
    }
    public let kind: Kind
    public let duration: Double?
    public let message: String?
    public let pid: Int32?
    public init(_ kind: Kind, duration: Double? = nil, message: String? = nil, pid: Int32? = nil) {
        self.kind = kind
        self.duration = duration
        self.message = message
        self.pid = pid
    }
}

// Local UNIX socket only. No IP networking or externally supplied commands.
public final class LidChannel: @unchecked Sendable {
    public struct Closed: Error {}
    public let descriptor: Int32
    private var buffer = Data()
    private let writeLock = NSLock()
    private var closed = false

    public init(descriptor: Int32) { self.descriptor = descriptor }
    deinit { close() }

    public func send(_ message: LidMessage) throws {
        var bytes = try JSONEncoder().encode(message)
        bytes.append(10)
        writeLock.lock()
        defer { writeLock.unlock() }
        guard !closed else { throw LidError("Closed-lid helper disconnected.") }
        try bytes.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let count = Darwin.send(descriptor, raw.baseAddress!.advanced(by: offset), raw.count - offset, 0)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw LidError("Could not contact the closed-lid helper.") }
                offset += count
            }
        }
    }

    public func receive(timeout: Int32 = 1000) throws -> LidMessage? {
        while true {
            if let newline = buffer.firstIndex(of: 10) {
                let line = buffer[..<newline]
                buffer.removeSubrange(...newline)
                return try JSONDecoder().decode(LidMessage.self, from: line)
            }
            var event = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
            let ready = poll(&event, 1, timeout)
            if ready == 0 { return nil }
            if ready < 0 && errno == EINTR { continue }
            guard ready > 0 else { throw LidError("Closed-lid helper disconnected.") }
            var bytes = [UInt8](repeating: 0, count: 512)
            let count = Darwin.recv(descriptor, &bytes, bytes.count, 0)
            if count < 0 && errno == EINTR { continue }
            if count == 0 { throw Closed() }
            guard count > 0 else { throw LidError("Closed-lid helper disconnected.") }
            buffer.append(contentsOf: bytes[..<count])
            guard buffer.count <= 4096 else { throw LidError("Invalid helper message.") }
        }
    }

    public func close() {
        writeLock.lock()
        defer { writeLock.unlock() }
        guard !closed else { return }
        closed = true
        Darwin.shutdown(descriptor, SHUT_RDWR)
        Darwin.close(descriptor)
    }

    public static func connect(path: String, expectedUID: uid_t, expectedPID: pid_t) throws -> LidChannel {
        let fd = try makeSocket()
        do {
            try withAddress(path) { address, length in
                guard Darwin.connect(fd, address, length) == 0 else { throw LidError("Awake is no longer waiting for the helper.") }
            }
            try verifyPeer(fd, uid: expectedUID, pid: expectedPID)
            return LidChannel(descriptor: fd)
        } catch { Darwin.close(fd); throw error }
    }

    static func makeSocket() throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw LidError("Could not create the local helper connection.") }
        var noSignal: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        return fd
    }

    static func verifyPeer(_ fd: Int32, uid: uid_t, pid: pid_t? = nil) throws {
        var peerUID: uid_t = 0
        var peerGID: gid_t = 0
        guard getpeereid(fd, &peerUID, &peerGID) == 0, peerUID == uid else {
            throw LidError("The helper connection has an unexpected owner.")
        }
        if let pid {
            var peerPID: pid_t = 0
            var size = socklen_t(MemoryLayout<pid_t>.size)
            guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &peerPID, &size) == 0, peerPID == pid else {
                throw LidError("The helper connection belongs to another process.")
            }
        }
    }

    static func withAddress<T>(_ path: String, body: (UnsafePointer<sockaddr>, socklen_t) throws -> T) throws -> T {
        var address = sockaddr_un()
        let bytes = Array(path.utf8) + [0]
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw LidError("Helper socket path is too long.") }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        return try withUnsafePointer(to: &address) { pointer in
            try pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                try body($0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
    }
}

public final class LidListener: @unchecked Sendable {
    public let path: String
    private let descriptor: Int32
    private let lock = NSLock()
    private var cancelled = false

    public init(directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        path = directory.appendingPathComponent("control").path
        descriptor = try LidChannel.makeSocket()
        do {
            try LidChannel.withAddress(path) { address, length in
                guard bind(descriptor, address, length) == 0, listen(descriptor, 1) == 0 else {
                    throw LidError("Could not open the local helper connection.")
                }
            }
        } catch { Darwin.close(descriptor); throw error }
    }

    deinit {
        Darwin.close(descriptor)
        unlink(path)
        rmdir(URL(fileURLWithPath: path).deletingLastPathComponent().path)
    }

    public func cancel() {
        lock.withLock { cancelled = true }
        Darwin.shutdown(descriptor, SHUT_RDWR)
    }

    public func accept(timeout: Int32 = 120_000, expectedUID: uid_t = 0) throws -> LidChannel {
        let deadline = Date().addingTimeInterval(Double(timeout) / 1000)
        while true {
            guard !lock.withLock({ cancelled }) else { throw LidError("Helper connection cancelled.") }
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { throw LidError("Administrator approval timed out. Try again when ready.") }
            var event = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
            let result = poll(&event, 1, min(200, Int32(ceil(remaining * 1000))))
            if result > 0 { break }
            if result < 0 && errno != EINTR { throw LidError("Helper connection cancelled.") }
        }
        let fd = Darwin.accept(descriptor, nil, nil)
        guard fd >= 0 else { throw LidError("Could not accept the helper connection.") }
        do {
            try LidChannel.verifyPeer(fd, uid: expectedUID)
            var noSignal: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
            return LidChannel(descriptor: fd)
        } catch { Darwin.close(fd); throw error }
    }
}
