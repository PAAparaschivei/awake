import AwakePower
import Darwin
import Foundation

nonisolated(unsafe) var shouldExit: sig_atomic_t = 0
signal(SIGTERM) { _ in shouldExit = 1 }
signal(SIGINT) { _ in shouldExit = 1 }
signal(SIGHUP) { _ in shouldExit = 1 }

func argument(_ name: String) -> String? {
    guard let index = CommandLine.arguments.firstIndex(of: name),
          CommandLine.arguments.indices.contains(index + 1) else { return nil }
    return CommandLine.arguments[index + 1]
}

func runGuard() throws {
    let dryRun = CommandLine.arguments.contains("--dry-run")
    guard dryRun || geteuid() == 0 else { throw LidError("Closed-lid mode needs administrator approval.") }
    guard let path = argument("--socket"),
          let pidText = argument("--owner-pid"), let ownerPID = pid_t(pidText), ownerPID > 1,
          let uidText = argument("--owner-uid"), let ownerUID = uid_t(uidText) else {
        throw LidError("Missing Awake connection details.")
    }
    var info = stat()
    let directory = URL(fileURLWithPath: path).deletingLastPathComponent().path
    guard lstat(directory, &info) == 0, info.st_uid == ownerUID,
          info.st_mode & S_IFMT == S_IFDIR, info.st_mode & 0o777 == 0o700 else {
        throw LidError("The Awake connection directory is not private.")
    }
    let channel = try LidChannel.connect(path: path, expectedUID: ownerUID, expectedPID: ownerPID)
    defer { channel.close() }

    var lockFD: Int32 = -1
    if !dryRun {
        lockFD = open("/private/var/run/com.aparaschivei.awake.sleep.lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        // A previous session's helper may still be restoring sleep. It releases the lock only afterwards.
        var locked = false
        if lockFD >= 0, fstat(lockFD, &info) == 0, info.st_uid == 0, info.st_mode & S_IFMT == S_IFREG {
            for _ in 0..<25 {
                if flock(lockFD, LOCK_EX | LOCK_NB) == 0 { locked = true; break }
                Thread.sleep(forTimeInterval: 0.2)
            }
        }
        guard locked else {
            if lockFD >= 0 { close(lockFD) }
            throw LidError("Another Awake helper is still running. Try again in a few seconds.")
        }
    }
    defer { if lockFD >= 0 { close(lockFD) } }

    var fakeSetting = false
    let lease = LidLease(
        read: { dryRun ? fakeSetting : PowerState.sleepDisabled },
        write: { if dryRun { fakeSetting = $0 } else { try PowerState.setSleepDisabled($0) } }
    )
    defer {
        // The socket's lifetime belongs to Awake. EOF, parent death and signals all restore sleep.
        for _ in 0..<3 {
            do { try lease.stop(); break } catch { Thread.sleep(forTimeInterval: 0.2) }
        }
        if dryRun {
            print("DRY_RUN_CLEANUP sleepDisabled=\(fakeSetting ? 1 : 0)")
            fflush(stdout)
        }
    }
    // One helper per closed-lid session. It exits when the session ends (stop, cutoff, failed start,
    // quit, socket loss or owner death) and if no session starts within 10 seconds of connecting.
    let startDeadline = ProcessInfo.processInfo.systemUptime + 10
    try channel.send(LidMessage(.ready, pid: getpid()))
    while shouldExit == 0 && kill(ownerPID, 0) == 0 {
        let now = ProcessInfo.processInfo.systemUptime
        if !lease.ownsOverride && now >= startDeadline { return }
        let battery = PowerState.battery
        if let reason = lease.endReason(now: now,
                                        batteryPercent: dryRun ? 80 : battery?.percent,
                                        onBattery: dryRun || battery?.onBattery != false,
                                        thermalSerious: !dryRun && ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue) {
            try lease.stop()
            try channel.send(LidMessage(.cutoff, message: reason))
            return
        }
        let request: LidMessage?
        do { request = try channel.receive(timeout: 500) }
        catch is LidChannel.Closed { return }
        guard let request else { continue }
        switch request.kind {
        case .start:
            do {
                if !dryRun {
                    guard let battery else { throw LidError("Could not read the MacBook battery. Closed-lid mode was not enabled.") }
                    guard !battery.onBattery || battery.percent > 15 else { throw LidError("Charge above 15% before starting closed-lid mode on battery.") }
                    guard ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue else {
                        throw LidError("Let the Mac cool down before starting closed-lid mode.")
                    }
                }
                try lease.start(duration: request.duration, now: ProcessInfo.processInfo.systemUptime)
                try channel.send(LidMessage(.active))
            } catch {
                try channel.send(LidMessage(.error, message: error.localizedDescription))
                return
            }
        case .stop:
            try lease.stop()
            try channel.send(LidMessage(.stopped))
            return
        case .ping:
            lease.heartbeat(now: ProcessInfo.processInfo.systemUptime)
        case .quit:
            return
        default:
            throw LidError("Unexpected Awake request.")
        }
    }
}

do {
    try runGuard()
} catch {
    // No credentials, socket payloads or battery records are logged.
    fputs("AwakeLidGuard: \(error.localizedDescription)\n", stderr)
    exit(1)
}
