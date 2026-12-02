import DSHManagerCore
import Foundation
import XCTest
@testable import DSHManagerRuntime

final class ProcessHelperControlClientTests: XCTestCase {
    func testAuthenticatedStatusAndDetachParseHelperProtocol() async throws {
        let fixture = try BrokerFixture()
        let socketPath = try XCTUnwrap(AbsolutePath(fixture.socketURL.path))
        let launchID = LaunchID(fixture.launchID)
        let client = HelperControlClient()
        let session = try await client.connect(socketPath: socketPath,
                                               launchID: launchID,
                                               token: fixture.token,
                                               requestID: 1)

        let status = try await session.command(.init(operation: .status), requestID: 1)
        XCTAssertTrue(status.ok)
        XCTAssertEqual(status.protocolVersion, 2)
        XCTAssertEqual(status.record?.launchID, launchID)
        let childPID = try XCTUnwrap(status.record?.child.pid)

        let detach = try await session.command(.init(operation: .detach), requestID: 2)
        XCTAssertTrue(detach.ok)
        XCTAssertEqual(detach.record?.state, .detached)
        await session.close()
        XCTAssertEqual(detach.record?.child.pid, childPID)
        XCTAssertEqual(kill(childPID, 0), 0)
        XCTAssertNotEqual(childPID, 0)
    }

    func testIdleLogSubscriptionAllowsASecondControlSession() async throws {
        let fixture = try BrokerFixture()
        let path = try XCTUnwrap(AbsolutePath(fixture.socketURL.path))
        let launch = LaunchID(fixture.launchID)
        let client = HelperControlClient()
        let logs = try await client.connect(socketPath: path, launchID: launch, token: fixture.token, requestID: 1)
        let received = expectation(description: "subscription received the child's startup output")
        received.assertForOverFulfill = false
        let reader = Task {
            try await logs.logs(after: 0, requestID: 1) { _ in received.fulfill() }
        }
        defer { Task { await logs.close() } }
        await fulfillment(of: [received], timeout: 5)
        let control = try await client.connect(socketPath: path, launchID: launch, token: fixture.token, requestID: 2)
        let response = try await control.command(.init(operation: .status), requestID: 2)
        XCTAssertEqual(response.record?.launchID, launch)
        await control.close()
        await logs.close()
        _ = await reader.result
    }

    func testInvalidCredentialAndCommandFailClosed() async throws {
        let fixture = try BrokerFixture()
        let socketPath = try XCTUnwrap(AbsolutePath(fixture.socketURL.path))
        let client = HelperControlClient()
        do {
            _ = try await client.connect(socketPath: socketPath,
                                         launchID: LaunchID(fixture.launchID),
                                         token: Data(repeating: 0, count: 31),
                                         requestID: 1)
            XCTFail("Invalid credential length was accepted")
        } catch {
            XCTAssertTrue(error is HelperControlError)
        }

        XCTAssertThrowsError(try HelperControlCommand(operation: .adopt).validate())
        XCTAssertThrowsError(try HelperControlCommand(operation: .stop).validate())
        XCTAssertThrowsError(try HelperControlCommand(operation: .status, reason: .userRequested).validate())
    }
}
