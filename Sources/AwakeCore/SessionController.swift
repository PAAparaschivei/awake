import Combine
import Foundation

@MainActor
public final class SessionController: ObservableObject {
    @Published public private(set) var isActive = false
    @Published public private(set) var remainingSeconds: Int?
    @Published public private(set) var selectedHours: Int?
    @Published public private(set) var errorMessage: String?
    @Published public private(set) var allowsClosedLid = false
    @Published public private(set) var closedLidActive = false
    @Published public private(set) var closedLidMessage: String?

    private var process: Process?
    private var deadline: Date?
    private var timer: Timer?
    private let closedLid: (any ClosedLidManaging)?

    public var supportsClosedLid: Bool { closedLid != nil }
    public var ownedClosedLidProcessIdentifier: Int32? { closedLid?.helperProcessIdentifier }

    public var ownedProcessIdentifier: Int32? { process?.processIdentifier }

    /// When the timed session ends. Nil when off or running with no limit.
    public var endsAt: Date? { deadline }

    public var status: String {
        if !isActive { return "Inactive" }
        return remainingSeconds == nil ? "On until you turn it off" : "Timed session running"
    }

    public var remainingTime: String? {
        guard let seconds = remainingSeconds else { return nil }
        return String(format: "%d:%02d:%02d", seconds / 3600, (seconds % 3600) / 60, seconds % 60)
    }

    public init(closedLid: (any ClosedLidManaging)? = nil) {
        self.closedLid = closedLid
        closedLid?.onChange = { [weak self] active, message, shouldStop in
            guard let self else { return }
            self.closedLidActive = active
            self.closedLidMessage = message
            if shouldStop && self.isActive {
                self.stop()
                self.errorMessage = message == "Session finished." ? nil : message
            }
        }
    }

    public func setAllowsClosedLid(_ enabled: Bool) {
        allowsClosedLid = enabled && supportsClosedLid
        closedLidMessage = nil
        if isActive && allowsClosedLid {
            closedLid?.start(duration: deadline.map { max(0.1, $0.timeIntervalSinceNow) })
        } else { closedLid?.stop() }
    }

    public func shutdown() {
        stop()
        closedLid?.shutdown()
    }

    public func start(duration: TimeInterval? = nil, hours: Int? = nil) {
        if let duration, !duration.isFinite || duration <= 0 || duration >= Double(Int.max) {
            stop()
            errorMessage = "Choose a duration greater than zero."
            return
        }
        // Replacing the caffeinate child must not briefly re-enable lid sleep.
        stopProcess(releaseClosedLid: !allowsClosedLid)
        errorMessage = nil

        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate")
        // -w releases the assertion even if Awake is force-quit or crashes.
        var arguments = ["-i", "-w", String(ProcessInfo.processInfo.processIdentifier)]
        if let duration { arguments += ["-t", String(Int(ceil(duration)))] }
        child.arguments = arguments
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        child.terminationHandler = { [weak self] terminated in
            Task { @MainActor [weak self] in
                guard let self, self.process === terminated else { return }
                let expired = self.deadline.map { $0 <= Date() } ?? false
                self.clearState()
                if !expired {
                    self.errorMessage = "The awake session ended. Press On to start again."
                }
            }
        }

        let expiresAt = duration.map { Date().addingTimeInterval($0) }
        do {
            try child.run()
            process = child
            deadline = expiresAt
            selectedHours = hours
            remainingSeconds = duration.map { Int(ceil($0)) }
            isActive = true
            if allowsClosedLid { closedLid?.start(duration: duration) }
            if duration != nil {
                let tick = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
                    Task { @MainActor [weak self] in self?.refreshRemainingTime() }
                }
                tick.tolerance = 0.1
                timer = tick
                RunLoop.main.add(tick, forMode: .common)
            }
        } catch {
            closedLid?.stop()
            errorMessage = "Could not start caffeinate: \(error.localizedDescription)"
        }
    }

    /// Adds time to a timed session. Starts one when off; a session with no limit stays as it is.
    public func extend(by seconds: TimeInterval) {
        guard seconds.isFinite, seconds > 0 else {
            errorMessage = "Choose a duration greater than zero."
            return
        }
        if isActive && deadline == nil { return }
        start(duration: (deadline.map { max(0, $0.timeIntervalSinceNow) } ?? 0) + seconds)
    }

    public func stop() {
        stopProcess()
    }

    private func stopProcess(releaseClosedLid: Bool = true) {
        // Retain the exact Process object. Never find or kill processes by name.
        let child = process
        clearState(releaseClosedLid: releaseClosedLid)
        errorMessage = nil
        if let child, child.isRunning {
            child.terminate()
            child.waitUntilExit()
        }
    }

    public func refreshRemainingTime() {
        guard let deadline else { return }
        let remaining = deadline.timeIntervalSinceNow
        if remaining <= 0 {
            stop()
        } else if remainingSeconds != Int(ceil(remaining)) {
            // Publish once a second, not on every tick: each change redraws the menu bar item.
            remainingSeconds = Int(ceil(remaining))
        }
    }

    private func clearState(releaseClosedLid: Bool = true) {
        if releaseClosedLid { closedLid?.stop() }
        timer?.invalidate()
        timer = nil
        process = nil
        deadline = nil
        isActive = false
        remainingSeconds = nil
        selectedHours = nil
    }
}
