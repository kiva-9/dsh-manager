import Foundation
import XCTest

final class BrokerStopControllerTests: XCTestCase {
    func testGracefulStopSendsTermOnceAndRecordsExpectedExit() throws {
        let fixture = try BrokerFixture(mode: .termCounter)
        let fd = try fixture.connect()
        let challenge = try fixture.readChallenge(fd)
        let response = try fixture.sendRequest(fd,
                                               operation: "stop",
                                               challenge: challenge,
                                               reason: "userRequested")
        XCTAssertTrue(response.ok)
        let stopped = try XCTUnwrap(response.record)
        XCTAssertEqual(stopped.state, "stopped")
        XCTAssertNotNil(stopped.stop?.termSentAt)
        XCTAssertNil(stopped.stop?.killSentAt)
        fixture.close(fd)

        XCTAssertNotEqual(fixture.waitForHelperExit(), -1)
        let exited = try fixture.waitForRecord(state: "exited")
        XCTAssertEqual(exited.exit?.isExpected, true)
        XCTAssertEqual(exited.exit?.reason, "userRequested")
        let countFile = fixture.rootURL.appendingPathComponent("term-count.txt")
        let countText = try String(contentsOf: countFile, encoding: .utf8)
        XCTAssertEqual(countText.trimmingCharacters(in: .whitespacesAndNewlines), "1")
    }

    func testTimeoutDoesNotAutoKillAndExplicitForceStopDoes() throws {
        let fixture = try BrokerFixture(mode: .ignoreTerm)
        let fd = try fixture.connect()
        let challenge = try fixture.readChallenge(fd)
        let startedAt = Date()
        let response = try fixture.sendRequest(fd,
                                               operation: "stop",
                                               challenge: challenge,
                                               reason: "userRequested")
        let elapsed = Date().timeIntervalSince(startedAt)
        XCTAssertTrue(response.ok)
        let timedOut = try XCTUnwrap(response.record)
        XCTAssertEqual(timedOut.state, "stopTimedOut")
        XCTAssertEqual(timedOut.stop?.outcomeCode, "timedOut")
        XCTAssertNotNil(timedOut.stop?.termSentAt)
        XCTAssertNil(timedOut.stop?.killSentAt)
        XCTAssertGreaterThanOrEqual(elapsed, 9.5)
        XCTAssertTrue(fixture.childIsAlive(timedOut))
        fixture.close(fd)

        let forceFD = try fixture.connect()
        let forceChallenge = try fixture.readChallenge(forceFD)
        let forced = try fixture.sendRequest(forceFD,
                                             operation: "forceStop",
                                             challenge: forceChallenge,
                                             reason: "userRequested")
        XCTAssertTrue(forced.ok)
        let stopped = try XCTUnwrap(forced.record)
        XCTAssertEqual(stopped.state, "stopped")
        XCTAssertNotNil(stopped.stop?.killSentAt)
        fixture.close(forceFD)

        XCTAssertNotEqual(fixture.waitForHelperExit(), -1)
        let exited = try fixture.waitForRecord(state: "exited")
        XCTAssertEqual(exited.exit?.signal, 9)
        XCTAssertEqual(exited.exit?.isExpected, true)
    }
}
