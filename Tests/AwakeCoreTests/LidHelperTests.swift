import AwakeCore
import AwakePower
import Darwin
import Foundation
import XCTest

final class LidHelperTests: XCTestCase {
    private var helper: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent(".build/debug/AwakeLidGuard")
    }

    private func launch(killAfter seconds: Double = 8) throws -> (LidChannel, Process, Pipe) {
        let listener = try LidListener(directory: URL(fileURLWithPath: "/private/tmp/awake-test-\(UUID().uuidString)"))
        let task = Process()
        task.executableURL = helper
        task.arguments = ["--socket", listener.path, "--owner-pid", String(getpid()), "--owner-uid", String(getuid()), "--dry-run"]
        let output = Pipe()
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        try task.run()
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds) {
            if task.isRunning { task.terminate() }
        }
        let channel = try listener.accept(timeout: 5000, expectedUID: getuid())
        XCTAssertEqual(try channel.receive(timeout: 2000)?.kind, .ready)
        return (channel, task, output)
    }

    func testSocketLossRestoresBeforeHelperExits() throws {
        let baseline = PowerState.sleepDisabled
        let (channel, task, output) = try launch()
        defer { channel.close(); if task.isRunning { task.terminate(); task.waitUntilExit() } }
        try channel.send(LidMessage(.start))
        XCTAssertEqual(try channel.receive(timeout: 2000)?.kind, .active)
        channel.close()
        task.waitUntilExit()
        XCTAssertEqual(task.terminationStatus, 0)
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertTrue(text.contains("sleepDisabled=0"), text)
        XCTAssertEqual(PowerState.sleepDisabled, baseline)
    }

    func testHelperTimerExpiryEndsTheHelper() throws {
        let (channel, task, output) = try launch()
        defer { channel.close(); if task.isRunning { task.terminate(); task.waitUntilExit() } }
        try channel.send(LidMessage(.start, duration: 0.2))
        XCTAssertEqual(try channel.receive(timeout: 2000)?.kind, .active)
        XCTAssertEqual(try channel.receive(timeout: 2000)?.kind, .cutoff)
        let ended = Date()
        task.waitUntilExit()
        XCTAssertLessThan(Date().timeIntervalSince(ended), 2, "The helper outlived its expired session")
        XCTAssertEqual(task.terminationStatus, 0)
        XCTAssertTrue(String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).contains("sleepDisabled=0"))
    }

    func testStopEndsTheHelper() throws {
        let (channel, task, output) = try launch()
        defer { channel.close(); if task.isRunning { task.terminate(); task.waitUntilExit() } }
        try channel.send(LidMessage(.start))
        XCTAssertEqual(try channel.receive(timeout: 2000)?.kind, .active)
        try channel.send(LidMessage(.stop))
        XCTAssertEqual(try channel.receive(timeout: 2000)?.kind, .stopped)
        let stopped = Date()
        task.waitUntilExit()
        XCTAssertLessThan(Date().timeIntervalSince(stopped), 2, "The helper outlived closed-lid mode")
        XCTAssertTrue(String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).contains("sleepDisabled=0"))
    }

    func testIdleHelperExitsWhenNoSessionStarts() throws {
        let (channel, task, _) = try launch(killAfter: 20)
        defer { channel.close(); if task.isRunning { task.terminate(); task.waitUntilExit() } }
        let connected = Date()
        task.waitUntilExit()
        let elapsed = Date().timeIntervalSince(connected)
        XCTAssertGreaterThan(elapsed, 8)
        XCTAssertLessThan(elapsed, 13, "An idle helper stayed resident")
        XCTAssertEqual(task.terminationStatus, 0)
    }

    func testListenerCancellationUnblocksApprovalWait() throws {
        let listener = try LidListener(directory: URL(fileURLWithPath: "/private/tmp/awake-cancel-\(UUID().uuidString)"))
        listener.cancel()
        let start = Date()
        XCTAssertThrowsError(try listener.accept(timeout: 30_000))
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.1)
    }

    func testLaunchCommandDetachesTheHelper() {
        let command = ClosedLidController.launchCommand(helper: "/A/Helper", socket: "/tmp/s", ownerPID: 7, ownerUID: 501, dryRun: false)
        XCTAssertEqual(command, "'/A/Helper' '--socket' '/tmp/s' '--owner-pid' '7' '--owner-uid' '501' </dev/null >/dev/null 2>&1 &")
        XCTAssertTrue(ClosedLidController.launchScript(dryRun: false).contains("with administrator privileges\ndelay 2\n"))
        XCTAssertFalse(ClosedLidController.launchScript(dryRun: true).contains("administrator"))
    }

    // Runs the real osascript launch path, without administrator privileges.
    @MainActor
    func testOsascriptExitsWhileHelperRunsAndStopEndsHelper() async throws {
        let controller = ClosedLidController(helperURL: helper, dryRun: true)
        var active = false
        controller.onChange = { state, _, _ in active = state }
        defer { controller.shutdown() }
        controller.start(duration: nil)
        try await waitUntil(seconds: 15, "Closed-lid dry run became active") { active }
        let helperPID = try XCTUnwrap(controller.helperProcessIdentifier)
        try await waitUntil(seconds: 5, "osascript exited while the helper runs") { !Self.childNames().contains("osascript") }
        XCTAssertTrue(Self.alive(helperPID))
        XCTAssertFalse(Self.childPIDs().contains(helperPID), "The helper should be detached from Awake")
        controller.stop()
        XCTAssertFalse(active)
        try await waitUntil(seconds: 3, "The helper exited when closed-lid mode ended") { !Self.alive(helperPID) }
    }

    @MainActor
    private func waitUntil(seconds: Double, _ what: String, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            guard Date() < deadline else { return XCTFail("Timed out: \(what)") }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    private static func alive(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 || errno == EPERM }

    private static func childPIDs() -> [pid_t] {
        var pids = [pid_t](repeating: 0, count: 256)
        let count = proc_listchildpids(getpid(), &pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        return Array(pids.prefix(max(0, min(Int(count), pids.count)))).filter { $0 > 0 }
    }

    private static func childNames() -> [String] {
        childPIDs().map { pid in
            var name = [CChar](repeating: 0, count: 256)
            proc_name(pid, &name, UInt32(name.count))
            return String(decoding: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        }
    }
}
