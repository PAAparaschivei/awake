import Foundation

// The helper owns only a change from false to true. It refuses an existing override.
public final class LidLease {
    public private(set) var ownsOverride = false
    private var deadline: TimeInterval?
    private var heartbeatDeadline: TimeInterval = 0
    private let read: () -> Bool?
    private let write: (Bool) throws -> Void

    public init(read: @escaping () -> Bool?, write: @escaping (Bool) throws -> Void) {
        self.read = read
        self.write = write
    }

    public func start(duration: Double?, now: TimeInterval) throws {
        guard duration == nil || (duration!.isFinite && duration! > 0 && duration! <= 14_400) else {
            throw LidError("Choose a closed-lid duration of up to four hours.")
        }
        if !ownsOverride {
            guard read() == false else { throw LidError("Another tool already disabled sleep. Stop it before enabling closed-lid mode.") }
            ownsOverride = true // Cleanup is required even if pmset partially succeeds.
            do { try write(true) } catch { try? stop(); throw error }
        }
        deadline = duration.map { now + $0 }
        heartbeatDeadline = now + 10
    }

    public func heartbeat(now: TimeInterval) { heartbeatDeadline = now + 10 }

    public func stop() throws {
        guard ownsOverride else { return }
        if read() != false { try write(false) }
        ownsOverride = false
        deadline = nil
    }

    public func endReason(now: TimeInterval, batteryPercent: Int?, onBattery: Bool, thermalSerious: Bool) -> String? {
        guard ownsOverride else { return nil }
        if read() != true { return "The macOS sleep override changed outside Awake." }
        if thermalSerious { return "Closed-lid mode stopped because the Mac is getting hot." }
        if onBattery && (batteryPercent == nil || batteryPercent! <= 15) {
            return "Awake stopped to preserve the remaining battery (15% cutoff)."
        }
        if let deadline, now >= deadline { return "Session finished." }
        if now >= heartbeatDeadline { return "Awake stopped responding. Normal sleep was restored." }
        return nil
    }
}
