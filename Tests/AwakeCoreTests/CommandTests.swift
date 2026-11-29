import AwakeCore
import Darwin
import Foundation
import XCTest

final class CommandTests: XCTestCase {
    func testDurationsAndCommandsParse() throws {
        XCTAssertEqual(AwakeCommand.duration("1h"), 3600)
        XCTAssertEqual(AwakeCommand.duration("90m"), 5400)
        XCTAssertEqual(AwakeCommand.duration("1h30m"), 5400)
        XCTAssertEqual(AwakeCommand.duration("1h30"), 5400)
        XCTAssertEqual(AwakeCommand.duration("1.5H"), 5400)
        XCTAssertEqual(AwakeCommand.duration("45"), 2700)
        XCTAssertEqual(AwakeCommand.duration("30s"), 30)
        XCTAssertEqual(AwakeCommand.duration("24h"), 86400)
        XCTAssertEqual(AwakeCommand.duration("2:15"), 8100)
        XCTAssertEqual(AwakeCommand.duration("0:45"), 2700)
        XCTAssertEqual(AwakeCommand.duration("12:00"), 43200)
        for bad in ["", "0", "0m", "25h", "h", "1x", "1h1h", "30m15", "-1h", "1h-5m", "abc",
                    "2:", ":30", "2:60", "0:00", "25:00", "1:2:3", "2:1h", "2:.5"] {
            XCTAssertNil(AwakeCommand.duration(bad), bad)
        }

        XCTAssertEqual(try AwakeCommand.parse(arguments: []), .status)
        XCTAssertEqual(try AwakeCommand.parse(arguments: ["status"]), .status)
        XCTAssertEqual(try AwakeCommand.parse(arguments: ["On"]), .on)
        XCTAssertEqual(try AwakeCommand.parse(arguments: ["off"]), .off)
        XCTAssertEqual(try AwakeCommand.parse(arguments: ["stop"]), .off)
        XCTAssertEqual(try AwakeCommand.parse(arguments: ["sleep"]), .sleep)
        XCTAssertEqual(try AwakeCommand.parse(arguments: ["2h"]), .start(7200))
        XCTAssertEqual(try AwakeCommand.parse(arguments: ["for", "1h", "30m"]), .start(5400))
        XCTAssertEqual(try AwakeCommand.parse(arguments: ["+1h"]), .extend(3600))
        XCTAssertEqual(try AwakeCommand.parse(arguments: ["add", "15m"]), .extend(900))
        XCTAssertEqual(try AwakeCommand.parse(arguments: ["extend", "1h"]), .extend(3600))
        XCTAssertEqual(try AwakeCommand.parse(arguments: ["2:15"]), .start(8100))
        XCTAssertEqual(try AwakeCommand.parse(arguments: ["+0:30"]), .extend(1800))
        XCTAssertThrowsError(try AwakeCommand.parse(arguments: ["banana"]))
        XCTAssertThrowsError(try AwakeCommand.parse(arguments: ["on", "1h"]))
        XCTAssertThrowsError(try AwakeCommand.parse(arguments: ["+"]))
    }

    func testWireFormRoundTripsAndRejectsOtherInput() {
        for command in [AwakeCommand.status, .on, .off, .start(5400), .extend(900)] {
            XCTAssertEqual(AwakeCommand(wire: command.wire!), command)
        }
        XCTAssertNil(AwakeCommand.sleep.wire)
        for bad in ["", "sleep", "start", "start 0", "start abc", "start 999999", "on now", "rm -rf"] {
            XCTAssertNil(AwakeCommand(wire: bad), bad)
        }
    }

    @MainActor
    func testExtendAddsToTheRunningSession() throws {
        let session = SessionController()
        defer { session.stop() }
        session.extend(by: 3600)
        XCTAssertEqual(session.remainingTime, "1:00:00")
        let first = try XCTUnwrap(session.ownedProcessIdentifier)
        session.start(duration: 900)
        session.extend(by: 3600)
        XCTAssertEqual(session.remainingTime, "1:15:00")
        XCTAssertEqual(kill(first, 0), -1)
        XCTAssertNil(session.selectedHours)
        let end = try XCTUnwrap(session.endsAt)
        XCTAssertEqual(end.timeIntervalSinceNow, 4500, accuracy: 2)

        session.start()
        let unlimited = try XCTUnwrap(session.ownedProcessIdentifier)
        session.extend(by: 3600)
        XCTAssertEqual(session.ownedProcessIdentifier, unlimited)
        XCTAssertNil(session.remainingSeconds)
        XCTAssertNil(session.endsAt)
    }

    @MainActor
    func testPerformDrivesTheSessionAndReports() {
        let session = SessionController()
        defer { session.stop() }
        XCTAssertTrue(session.perform(.status).hasPrefix("Off."))
        XCTAssertTrue(session.perform(.on).hasPrefix("On with no limit."))
        XCTAssertTrue(session.perform(.start(7200)).hasPrefix("On for 2:00:00, until "))
        XCTAssertEqual(session.selectedHours, 2)
        XCTAssertTrue(session.perform(.extend(1800)).hasPrefix("On for 2:30:00, until "))
        XCTAssertNil(session.selectedHours)
        XCTAssertTrue(session.perform(.off).hasPrefix("Off."))
        XCTAssertFalse(session.isActive)
        XCTAssertTrue(session.perform(.sleep).hasPrefix("error: "))
    }

    /// The real socket: a command line in, the session changed, one reply line out.
    @MainActor
    func testSocketCarriesCommandsToTheSession() async throws {
        let path = "/tmp/awake-test-\(getpid())-\(UInt32.random(in: 0...UInt32.max)).sock"
        let session = SessionController()
        defer { session.stop() }
        let server = try ControlServer(path: path) { line in
            guard let command = AwakeCommand(wire: line) else { return "error: Unknown command." }
            return session.perform(command)
        }
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int, 0o600)

        // The server answers on the main actor, so the client must wait off it.
        func send(_ line: String) async throws -> String {
            try await Task.detached { try Control.send(line, path: path) }.value
        }
        let started = try await send("start 3600")
        XCTAssertTrue(started.hasPrefix("On for 1:00:00, until "), started)
        XCTAssertTrue(session.isActive)
        let extended = try await send("extend 3600")
        XCTAssertTrue(extended.hasPrefix("On for 2:00:00, until "), extended)
        let rejected = try await send("launch missiles")
        XCTAssertEqual(rejected, "error: Unknown command.")
        XCTAssertTrue(session.isActive)
        let stopped = try await send("off")
        XCTAssertTrue(stopped.hasPrefix("Off."), stopped)
        XCTAssertFalse(session.isActive)

        server.stop()
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        do {
            _ = try await send("status")
            XCTFail("A stopped server must be unreachable")
        } catch is Control.Unreachable {}
    }
}
