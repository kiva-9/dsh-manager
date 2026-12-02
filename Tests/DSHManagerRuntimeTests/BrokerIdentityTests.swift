import Foundation
import XCTest

final class BrokerIdentityTests: XCTestCase {
    func testLaunchIdentityPermissionsEOFDetachAndAdoptDoNotRespawn() throws {
        let fixture = try BrokerFixture()
        let fd = try fixture.connect()
        let challenge = try fixture.readChallenge(fd)
        let response = try fixture.sendRequest(fd, operation: "status", challenge: challenge)
        XCTAssertTrue(response.ok)
        let record = try XCTUnwrap(response.record)
        XCTAssertEqual(record.child.pgid, record.child.pid)
        XCTAssertEqual(record.child.sid, record.child.pid)
        XCTAssertGreaterThan(record.child.startTime, 0)
        XCTAssertFalse(record.child.path.isEmpty)
        XCTAssertNotNil(record.child.cdHash)
        XCTAssertFalse(record.bootID.isEmpty)
        XCTAssertEqual(record.protocolVersion, 2)
        XCTAssertEqual(record.state, "running")

        let socketAttributes = try FileManager.default.attributesOfItem(atPath: fixture.socketURL.path)
        XCTAssertEqual((socketAttributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        let recordAttributes = try FileManager.default.attributesOfItem(atPath: fixture.recordURL.path)
        XCTAssertEqual((recordAttributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)

        fixture.close(fd)
        let detached = try fixture.waitForRecord(state: "detached")
        XCTAssertNotNil(detached.detachedAt)
        XCTAssertTrue(fixture.childIsAlive(detached))
        XCTAssertNil(fixture.pollHelperExit())

        let wrongFD = try fixture.connect()
        let wrongChallenge = try fixture.readChallenge(wrongFD)
        let wrong = try fixture.sendRequest(wrongFD,
                                            operation: "adopt",
                                            challenge: wrongChallenge,
                                            expectedLaunchID: "wrong-launch")
        XCTAssertFalse(wrong.ok)
        XCTAssertEqual(wrong.errorCode, "launch_mismatch")
        fixture.close(wrongFD)

        let adoptFD = try fixture.connect()
        let adoptChallenge = try fixture.readChallenge(adoptFD)
        let adopted = try fixture.sendRequest(adoptFD,
                                              operation: "adopt",
                                              challenge: adoptChallenge,
                                              expectedLaunchID: fixture.launchID)
        XCTAssertTrue(adopted.ok)
        XCTAssertEqual(adopted.record?.child.pid, record.child.pid)
        XCTAssertEqual(adopted.record?.child.startTime, record.child.startTime)
        XCTAssertNotNil(adopted.record?.adoptedAt)
        XCTAssertEqual(adopted.record?.state, "running")
        fixture.close(adoptFD)
    }
}
