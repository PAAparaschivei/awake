import AppKit
import AwakeCore
import AwakePower
import Darwin

// Invoked only by --verify-installed. Exercises the installed session actions and lifecycle.
@MainActor
enum InstalledVerification {
    static func run(session: SessionController, statusButton: NSButton, root: NSView, shortDuration: TimeInterval?) async {
        do {
            try check(!session.isActive && session.ownedProcessIdentifier == nil, "Launch is inactive")
            try check(NSApp.activationPolicy() == .accessory, "App has no Dock icon")
            try check(root.window?.isVisible == true, "Actual popover window is visible")
            print("WINDOW \(root.window?.windowNumber ?? -1)")
            fflush(stdout)
            await capturePoint(root, state: "inactive")
            let inactiveIcon = statusButton.image?.tiffRepresentation
            session.start()
            try await Task.sleep(for: .milliseconds(200))
            let first = try pid(session)
            try check(session.isActive && session.remainingSeconds == nil, "On starts an indefinite session")
            try check(statusButton.image?.tiffRepresentation != inactiveIcon, "Active menu bar icon changes")
            try check(statusButton.toolTip == "Awake: On", "Menu bar reports On")
            await capturePoint(root, state: "on")
            var previous = first
            for hours in 1...4 {
                session.start(duration: shortDuration ?? Double(hours * 3600), hours: hours)
                try await Task.sleep(for: .milliseconds(100))
                let current = try pid(session)
                try check(kill(previous, 0) == -1, "\(hours)h replaces the previous process")
                try check(session.selectedHours == hours, "\(hours)h is selected")
                try check(session.remainingSeconds != nil && statusButton.toolTip?.contains("remaining") == true,
                          "\(hours)h displays time remaining")
                previous = current
            }
            session.stop()
            try await Task.sleep(for: .milliseconds(100))
            try check(!session.isActive && kill(previous, 0) == -1, "Off immediately stops the owned process")
            try check(statusButton.image?.tiffRepresentation == inactiveIcon, "Inactive menu bar icon returns")
            guard let shortDuration else { throw Failure(message: "Pass --test-duration-seconds for expiry verification") }
            session.start(duration: shortDuration, hours: 1)
            let expiring = try pid(session)
            await capturePoint(root, state: "timed")
            try await Task.sleep(for: .seconds(shortDuration + 0.5))
            try check(!session.isActive && kill(expiring, 0) == -1, "Short timer expires and cleans up")
            try check(session.errorMessage == nil, "Normal timer expiry shows no error")
            if CommandLine.arguments.contains("--verify-lid") {
                // Each closed-lid session runs its own helper, so expiry, Off and Quit each need one approval.
                session.setAllowsClosedLid(true)
                let first = try await startClosedLid(session)
                await capturePoint(root, state: "closed-lid")
                print("LID_STEADY Holding closed-lid mode for 8 seconds.")
                fflush(stdout)
                try await Task.sleep(for: .seconds(8))
                try check(session.closedLidActive && session.ownedClosedLidProcessIdentifier == first, "Closed-lid mode holds steady")
                if CommandLine.arguments.contains("--physical-lid-test") {
                    try await physicalLidTest(session)
                }
                session.start(duration: shortDuration, hours: 1)
                try await waitFor(session, seconds: 5) { session.closedLidActive }
                try check(session.ownedClosedLidProcessIdentifier == first, "Replacing the session renews the same helper")
                try await waitFor(session, seconds: shortDuration + 5) { !session.isActive && !session.closedLidActive }
                try await closedLidEnded(first, "Expiry")
                let second = try await startClosedLid(session)
                session.stop()
                try await waitFor(session, seconds: 5) { !session.closedLidActive }
                try await closedLidEnded(second, "Off")
            }
            if session.allowsClosedLid { _ = try await startClosedLid(session) } else { session.start() }
            let quitting = try pid(session)
            print("QUIT_CHILD \(quitting)")
            fflush(stdout)
            if CommandLine.arguments.contains("--test-crash") { kill(getpid(), SIGKILL) }
            NSApp.terminate(nil)
        } catch {
            print("FAIL \(error)")
            fflush(stdout)
            session.stop()
            NSApp.terminate(nil)
        }
    }

    private static func waitFor(_ session: SessionController, seconds: Double, condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            if let error = session.errorMessage { throw Failure(message: error) }
            guard Date() < deadline else { throw Failure(message: "Timed out waiting for the closed-lid helper.") }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    private static var simulated: Bool { CommandLine.arguments.contains("--test-lid-helper") }

    private static func startClosedLid(_ session: SessionController) async throws -> Int32 {
        session.start()
        print("AWAITING_LID_APPROVAL Authenticate in the native macOS dialog if requested.")
        fflush(stdout)
        try await waitFor(session, seconds: 125) { session.closedLidActive }
        guard let helper = session.ownedClosedLidProcessIdentifier else { throw Failure(message: "Closed-lid helper PID is missing") }
        try check(simulated || PowerState.sleepDisabled == true, "Closed-lid helper is active and the sleep setting is verified")
        print("LID_GUARD \(helper)")
        fflush(stdout)
        return helper
    }

    // The helper must not outlive closed-lid mode, and normal sleep must come back with it.
    private static func closedLidEnded(_ helper: Int32, _ cause: String) async throws {
        let deadline = Date().addingTimeInterval(5)
        while kill(helper, 0) == 0 || errno == EPERM || (!simulated && PowerState.sleepDisabled != false) {
            guard Date() < deadline else { throw Failure(message: "\(cause): helper \(helper) outlived closed-lid mode or sleep stayed disabled") }
            try await Task.sleep(for: .milliseconds(100))
        }
        try check(true, "\(cause) ends the helper and restores normal lid sleep")
        print("LID_OFF \(helper)")
        fflush(stdout)
    }

    private static func physicalLidTest(_ session: SessionController) async throws {
        // Displays are checked once with the lid open. With the lid shut, macOS can list a stand-in
        // display, so during closure the count is only logged.
        try check(PowerState.battery?.onBattery == true, "On battery before the physical lid test")
        try check(PowerState.externalDisplayCount == 0, "No external display before the physical lid test")
        print("PHYSICAL_LID_READY Close the lid for 20 seconds, then reopen it.")
        fflush(stdout)
        let deadline = Date().addingTimeInterval(180)
        var previous = Date()
        var closedSeconds: Double = 0
        var samples = 0
        while Date() < deadline {
            try await Task.sleep(for: .seconds(1))
            guard session.isActive && session.closedLidActive else { throw Failure(message: "Closed-lid session stopped during the physical test.") }
            let now = Date()
            let delta = now.timeIntervalSince(previous)
            previous = now
            let closed = PowerState.lidClosed == true
            let battery = PowerState.battery?.onBattery == true
            if closed || samples > 0 {
                let displays = PowerState.externalDisplayCount.map(String.init) ?? "unknown"
                print("LID_SAMPLE closed=\(closed ? 1 : 0) battery=\(battery ? 1 : 0) displays=\(displays) gap=\(String(format: "%.1f", delta))s elapsed=\(Int(closedSeconds + (closed ? delta : 0)))")
                fflush(stdout)
            }
            if closed {
                guard delta < 2.5 else { throw Failure(message: "Execution paused during lid closure.") }
                guard battery else { throw Failure(message: "Power was connected during the physical lid test.") }
                closedSeconds += delta
                samples += 1
            } else if samples >= 15 && closedSeconds >= 15 {
                try check(delta < 2.5, "No execution pause on reopening the lid")
                try check(true, "Physical lid-closed run on battery (\(samples) uninterrupted samples)")
                return
            } else if samples > 0 {
                print("LID_REOPENED_EARLY after \(Int(closedSeconds)) seconds. Close it again for 20 seconds.")
                fflush(stdout)
                closedSeconds = 0
                samples = 0
            }
        }
        throw Failure(message: "Physical lid test was not completed within three minutes.")
    }

    private static func capturePoint(_ root: NSView, state: String) async {
        guard let directory = ProcessInfo.processInfo.environment["AWAKE_CAPTURE_DIR"] else { return }
        try? await Task.sleep(for: .milliseconds(250))
        root.layoutSubtreeIfNeeded()
        guard let bitmap = root.bitmapImageRepForCachingDisplay(in: root.bounds) else { return }
        root.cacheDisplay(in: root.bounds, to: bitmap)
        let url = URL(fileURLWithPath: directory).appendingPathComponent(state + ".png")
        try? bitmap.representation(using: .png, properties: [:])?.write(to: url)
    }

    private static func pid(_ session: SessionController) throws -> Int32 {
        guard let pid = session.ownedProcessIdentifier, kill(pid, 0) == 0 else {
            throw Failure(message: "Owned caffeinate process is missing")
        }
        return pid
    }

    private static func check(_ condition: Bool, _ message: String) throws {
        guard condition else { throw Failure(message: message) }
        print("PASS \(message)")
        fflush(stdout)
    }

    private struct Failure: Error { let message: String }
}
