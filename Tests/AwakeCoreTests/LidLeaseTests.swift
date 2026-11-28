import AwakePower
import XCTest

final class LidLeaseTests: XCTestCase {
    func testOwnsOnlyItsChangeAndRestoresIt() throws {
        var setting = false
        var writes: [Bool] = []
        let lease = LidLease(read: { setting }, write: { setting = $0; writes.append($0) })
        try lease.start(duration: nil, now: 0)
        XCTAssertTrue(setting)
        try lease.start(duration: 4, now: 1)
        XCTAssertEqual(writes, [true])
        try lease.stop()
        try lease.stop()
        XCTAssertFalse(setting)
        XCTAssertEqual(writes, [true, false])
    }

    func testDoesNotTakeOverAnotherToolsSetting() {
        var writes = 0
        let lease = LidLease(read: { true }, write: { _ in writes += 1 })
        XCTAssertThrowsError(try lease.start(duration: 1, now: 0))
        XCTAssertNoThrow(try lease.stop())
        XCTAssertEqual(writes, 0)
    }

    func testTimerAndHeartbeatAreIndependent() throws {
        var setting = false
        let lease = LidLease(read: { setting }, write: { setting = $0 })
        try lease.start(duration: 4, now: 0)
        lease.heartbeat(now: 3)
        XCTAssertNil(lease.endReason(now: 3.9, batteryPercent: 80, onBattery: true, thermalSerious: false))
        XCTAssertEqual(lease.endReason(now: 4, batteryPercent: 80, onBattery: true, thermalSerious: false), "Session finished.")
        try lease.stop()
        try lease.start(duration: nil, now: 20)
        XCTAssertNotNil(lease.endReason(now: 30, batteryPercent: 80, onBattery: true, thermalSerious: false))
    }

    func testLowBatteryMissingBatteryAndThermalCutoffs() throws {
        var setting = false
        let lease = LidLease(read: { setting }, write: { setting = $0 })
        try lease.start(duration: nil, now: 0)
        XCTAssertNil(lease.endReason(now: 1, batteryPercent: 16, onBattery: true, thermalSerious: false))
        XCTAssertNotNil(lease.endReason(now: 1, batteryPercent: 15, onBattery: true, thermalSerious: false))
        XCTAssertNotNil(lease.endReason(now: 1, batteryPercent: nil, onBattery: true, thermalSerious: false))
        XCTAssertNil(lease.endReason(now: 1, batteryPercent: 10, onBattery: false, thermalSerious: false))
        XCTAssertNotNil(lease.endReason(now: 1, batteryPercent: 80, onBattery: false, thermalSerious: true))
    }

    func testFailedRestorationIsRetriedAndExternalChangesAreNotReasserted() throws {
        var setting = false
        var denyRestore = true
        let lease = LidLease(read: { setting }, write: {
            if !$0 && denyRestore { throw LidError("test failure") }
            setting = $0
        })
        try lease.start(duration: nil, now: 0)
        XCTAssertThrowsError(try lease.stop())
        XCTAssertTrue(lease.ownsOverride)
        denyRestore = false
        try lease.stop()
        XCTAssertFalse(lease.ownsOverride)
        try lease.start(duration: nil, now: 0)
        setting = false
        XCTAssertNotNil(lease.endReason(now: 1, batteryPercent: 80, onBattery: true, thermalSerious: false))
        try lease.stop()
        XCTAssertFalse(setting)
    }

    func testRejectsInvalidDurationsWithoutChangingPower() {
        var writes = 0
        let lease = LidLease(read: { false }, write: { _ in writes += 1 })
        for duration in [0.0, -1, .infinity, .nan, 14_401] {
            XCTAssertThrowsError(try lease.start(duration: duration, now: 0))
        }
        XCTAssertEqual(writes, 0)
    }
}
