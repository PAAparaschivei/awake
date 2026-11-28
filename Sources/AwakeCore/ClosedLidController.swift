import AwakePower
import Darwin
import Foundation

@MainActor
public protocol ClosedLidManaging: AnyObject {
    var onChange: ((Bool, String?, Bool) -> Void)? { get set }
    var helperProcessIdentifier: Int32? { get }
    func start(duration: TimeInterval?)
    func stop()
    func shutdown()
}

@MainActor
public final class ClosedLidController: ClosedLidManaging {
    public var onChange: ((Bool, String?, Bool) -> Void)?
    public private(set) var helperProcessIdentifier: Int32?
    private let helperURL: URL
    private let dryRun: Bool
    private var channel: LidChannel?
    private var connecting: Task<Void, Never>?
    private var authorization: Process?
    private var listener: LidListener?
    private var attemptID = UUID()
    private var heartbeat: Timer?
    private var desiredActive = false
    private var desiredDuration: TimeInterval?
    private var shuttingDown = false
    private var active = false

    public init(helperURL: URL, dryRun: Bool = false) {
        self.helperURL = helperURL
        self.dryRun = dryRun
    }

    public func start(duration: TimeInterval?) {
        desiredActive = true
        desiredDuration = duration
        if channel != nil { sendStart(); return }
        guard connecting == nil else { return }
        onChange?(false, dryRun ? "Preparing closed-lid test…" : "Waiting for administrator approval…", false)
        let attempt = UUID()
        attemptID = attempt
        connecting = Task { [weak self] in
            guard let self else { return }
            do {
                let directory = URL(fileURLWithPath: "/private/tmp/awake-\(UUID().uuidString)")
                let listener = try LidListener(directory: directory)
                self.listener = listener
                let task = Process()
                task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                task.arguments = ["-e", Self.launchScript(dryRun: self.dryRun), "--",
                                  Self.launchCommand(helper: self.helperURL.path, socket: listener.path,
                                                     ownerPID: getpid(), ownerUID: getuid(), dryRun: self.dryRun)]
                task.standardOutput = FileHandle.nullDevice
                task.standardError = FileHandle.nullDevice
                task.terminationHandler = { [weak self] process in
                    let status = process.terminationStatus
                    Task { @MainActor [weak self] in
                        guard let self, self.authorization === process else { return }
                        self.authorization = nil
                        guard self.channel == nil else { return }
                        if status == 0 {
                            // osascript returns once the detached helper has started. Give it time to connect.
                            try? await Task.sleep(for: .seconds(10))
                            guard self.attemptID == attempt, self.channel == nil else { return }
                        }
                        self.listener?.cancel()
                        self.connecting?.cancel()
                    }
                }
                self.authorization = task
                try task.run()
                let expectedUID = self.dryRun ? getuid() : 0
                let accepted = try await Task.detached {
                    try listener.accept(expectedUID: expectedUID)
                }.value
                guard !self.shuttingDown, self.attemptID == attempt else { accepted.close(); return }
                self.listener = nil
                self.channel = accepted
                self.connecting = nil
                self.startReader(accepted)
            } catch {
                guard self.attemptID == attempt else { return }
                self.listener = nil
                self.connecting = nil
                if !self.shuttingDown { self.onChange?(false, "Closed-lid approval was cancelled or the helper could not start. \(error.localizedDescription)", true) }
            }
        }
    }

    public func stop() {
        desiredActive = false
        heartbeat?.invalidate()
        heartbeat = nil
        if let channel { release(channel) }
        else {
            attemptID = UUID()
            listener?.cancel()
            listener = nil
            connecting?.cancel()
            connecting = nil
            if authorization?.isRunning == true { authorization?.terminate() }
            authorization = nil
        }
        onChange?(false, nil, false)
    }

    // A helper serves exactly one closed-lid session. Ending the session ends the helper, which
    // restores sleep on its way out, so nothing privileged stays resident between sessions.
    private func release(_ connection: LidChannel) {
        let owned = active
        try? connection.send(LidMessage(.quit))
        connection.close()
        channel = nil
        helperProcessIdentifier = nil
        active = false
        guard owned, !dryRun else { return }
        Task { @MainActor [weak self] in
            for _ in 0..<30 {
                if PowerState.sleepDisabled == false { return }
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard let self, !self.desiredActive, self.channel == nil else { return }
            self.onChange?(false, "Closed-lid helper stopped; normal sleep could not be confirmed.", false)
        }
    }

    public func shutdown() {
        shuttingDown = true
        desiredActive = false
        heartbeat?.invalidate()
        heartbeat = nil
        try? channel?.send(LidMessage(.quit))
        channel?.close()
        channel = nil
        connecting?.cancel()
        listener?.cancel()
        listener = nil
        if authorization?.isRunning == true && !active { authorization?.terminate() }
    }

    private func startReader(_ connection: LidChannel) {
        Task.detached { [weak self] in
            do {
                while true {
                    if let reply = try connection.receive() {
                        await self?.receive(reply, from: connection)
                    }
                }
            } catch {
                await self?.disconnected(connection)
            }
        }
    }

    private func receive(_ reply: LidMessage, from connection: LidChannel) {
        guard channel === connection else { return }
        switch reply.kind {
        case .ready:
            helperProcessIdentifier = reply.pid
            if desiredActive { sendStart() }
        case .active:
            active = true
            if desiredActive {
                onChange?(true, dryRun ? "Simulated closed-lid test. No sleep setting changed." : nil, false)
                heartbeat?.invalidate()
                let tick = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
                    Task { @MainActor [weak self] in self?.send(LidMessage(.ping)) }
                }
                heartbeat = tick
                RunLoop.main.add(tick, forMode: .common)
            } else { send(LidMessage(.stop)) }
        case .stopped:
            active = false
            if !desiredActive { onChange?(false, nil, false) }
        case .error, .cutoff:
            active = false
            desiredActive = false
            heartbeat?.invalidate()
            heartbeat = nil
            onChange?(false, reply.message ?? "Closed-lid mode stopped.", true)
        default:
            break
        }
    }

    private func sendStart() { send(LidMessage(.start, duration: desiredDuration)) }

    private func send(_ message: LidMessage) {
        do { try channel?.send(message) }
        catch { if let channel { disconnected(channel) } }
    }

    private func disconnected(_ connection: LidChannel) {
        guard channel === connection else { return }
        connection.close()
        channel = nil
        helperProcessIdentifier = nil
        heartbeat?.invalidate()
        heartbeat = nil
        let wasActive = active
        active = false
        if !shuttingDown {
            let restored = dryRun || PowerState.sleepDisabled == false
            onChange?(false, wasActive || desiredActive
                      ? (restored ? "Closed-lid helper stopped. Normal sleep is available." : "Closed-lid helper stopped; normal sleep could not be confirmed.") : nil,
                      wasActive || desiredActive)
        }
    }

    // `do shell script` blocks until the command's output closes and polls for a user cancel the whole
    // time: about 9% CPU and constant wakeups. The helper is therefore detached with its standard streams
    // on /dev/null, so osascript returns as soon as the helper has started. See docs/closed-lid.md.
    // The dry run uses the same launch path without administrator privileges, so tests cover it.
    // macOS runs the privileged command through authtrampoline. When osascript exits straight after
    // `do shell script` returns, the trampoline is sometimes left waiting forever as an idle root
    // process, so osascript stays two more seconds to let it finish.
    nonisolated public static func launchScript(dryRun: Bool) -> String {
        "on run argv\ndo shell script (item 1 of argv)\(dryRun ? "" : " with administrator privileges")\ndelay 2\nend run"
    }

    nonisolated public static func launchCommand(helper: String, socket: String, ownerPID: pid_t, ownerUID: uid_t, dryRun: Bool) -> String {
        var arguments = [helper, "--socket", socket, "--owner-pid", String(ownerPID), "--owner-uid", String(ownerUID)]
        if dryRun { arguments.append("--dry-run") }
        return arguments.map(shellQuote).joined(separator: " ") + " </dev/null >/dev/null 2>&1 &"
    }

    nonisolated private static func shellQuote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }
}
