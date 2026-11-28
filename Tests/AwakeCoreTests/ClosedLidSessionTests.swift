import AwakeCore
import Foundation
import XCTest

@MainActor
private final class FakeClosedLid: ClosedLidManaging {
    var onChange: ((Bool, String?, Bool) -> Void)?
    var helperProcessIdentifier: Int32? { nil }
    var starts: [TimeInterval?] = []
    var stops = 0
    var shutDown = false
    func start(duration: TimeInterval?) { starts.append(duration); onChange?(true, nil, false) }
    func stop() { stops += 1; onChange?(false, nil, false) }
    func shutdown() { shutDown = true }
}

final class ClosedLidSessionTests: XCTestCase {
    @MainActor
    func testClosedLidFollowsSessionReplacementOffAndQuit() {
        let lid = FakeClosedLid()
        let session = SessionController(closedLid: lid)
        defer { session.shutdown() }
        session.setAllowsClosedLid(true)
        session.start()
        XCTAssertTrue(session.closedLidActive)
        let stopsBeforeReplacement = lid.stops
        session.start(duration: 3600, hours: 1)
        XCTAssertEqual(lid.stops, stopsBeforeReplacement)
        XCTAssertEqual(lid.starts.count, 2)
        XCTAssertEqual(lid.starts.last!, 3600)
        session.stop()
        XCTAssertFalse(session.closedLidActive)
        XCTAssertFalse(session.isActive)
        session.shutdown()
        XCTAssertTrue(lid.shutDown)
    }

    @MainActor
    func testHelperCutoffStopsCaffeinateAndShowsTheReason() {
        let lid = FakeClosedLid()
        let session = SessionController(closedLid: lid)
        defer { session.shutdown() }
        session.setAllowsClosedLid(true)
        session.start()
        lid.onChange?(false, "Battery cutoff", true)
        XCTAssertFalse(session.isActive)
        XCTAssertNil(session.ownedProcessIdentifier)
        XCTAssertEqual(session.errorMessage, "Battery cutoff")
    }
}
