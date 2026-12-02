import XCTest

final class BrokerProtocolTests: XCTestCase {
    func testAuthenticationVersionAndReplayFailClosedWithoutKillingChild() throws {
        let fixture = try BrokerFixture()
        let firstFD = try fixture.connect()
        let firstChallenge = try fixture.readChallenge(firstFD)
        let first = try fixture.sendRequest(firstFD, operation: "status", challenge: firstChallenge,
                                            paddedPayloadBytes: 64 * 1024)
        XCTAssertTrue(first.ok)
        let childPID = try XCTUnwrap(first.record).child.pid

        let nextChallenge = try fixture.readChallenge(firstFD)
        let replay = try fixture.sendRequest(firstFD,
                                             operation: "status",
                                             challenge: nextChallenge,
                                             requestID: 1)
        XCTAssertFalse(replay.ok)
        XCTAssertEqual(replay.errorCode, "replay_rejected")
        fixture.close(firstFD)

        let versionFD = try fixture.connect()
        let versionChallenge = try fixture.readChallenge(versionFD)
        let incompatible = try fixture.sendRequest(versionFD,
                                                   operation: "status",
                                                   challenge: versionChallenge,
                                                   protocolVersion: 99)
        XCTAssertFalse(incompatible.ok)
        XCTAssertEqual(incompatible.errorCode, "protocol_incompatible")
        fixture.close(versionFD)

        let badMACFD = try fixture.connect()
        let badMACChallenge = try fixture.readChallenge(badMACFD)
        let badMAC = try fixture.sendRequest(badMACFD,
                                             operation: "status",
                                             challenge: badMACChallenge,
                                             invalidMAC: true)
        XCTAssertFalse(badMAC.ok)
        XCTAssertEqual(badMAC.errorCode, "authentication_failed")
        fixture.close(badMACFD)

        let finalFD = try fixture.connect()
        let finalChallenge = try fixture.readChallenge(finalFD)
        let final = try fixture.sendRequest(finalFD, operation: "status", challenge: finalChallenge)
        XCTAssertTrue(final.ok)
        XCTAssertEqual(final.record?.child.pid, childPID)
        XCTAssertTrue(fixture.childIsAlive(try XCTUnwrap(final.record)))
        fixture.close(finalFD)
    }

    func testDetachCommandClosesControlSessionButLeavesChildRunning() throws {
        let fixture = try BrokerFixture()
        let fd = try fixture.connect()
        let challenge = try fixture.readChallenge(fd)
        let response = try fixture.sendRequest(fd,
                                               operation: "detach",
                                               challenge: challenge)
        XCTAssertTrue(response.ok)
        XCTAssertEqual(response.record?.state, "detached")
        fixture.close(fd)
        let record = try fixture.waitForRecord(state: "detached")
        XCTAssertTrue(fixture.childIsAlive(record))
        XCTAssertNil(fixture.pollHelperExit())
    }
}
