import DSHManagerCore
import Darwin
import Foundation
import XCTest
@testable import DSHManagerRuntime

final class ProcessSupervisorTests: XCTestCase {
    func testStartIsIdempotentAndReadyTokenNeverEntersLogEvents() async throws {
        let fixture = try await SupervisorTestFixture()
        let subscription = await fixture.supervisor.events.subscribe()
        let collector = Task {
            var events: [ProcessEvent] = []
            for await envelope in subscription { events.append(envelope.event) }
            return events
        }

        let handle = try await fixture.start()
        let ready = try await fixture.waitForReady(handle)
        XCTAssertEqual(ready.startupToken, SupervisorTestFixture.readyToken)
        let initialLaunchCount = await fixture.launchCount()
        XCTAssertEqual(initialLaunchCount, 1)

        let second = try await fixture.start()
        let adopted = try await fixture.supervisor.adopt(instanceID: handle.instanceID)
        XCTAssertEqual(second, handle)
        XCTAssertEqual(adopted, handle)
        let reusedLaunchCount = await fixture.launchCount()
        XCTAssertEqual(reusedLaunchCount, 1)
        let storedToken = try await fixture.startupToken(handle: handle)
        XCTAssertEqual(storedToken, SupervisorTestFixture.readyToken)

        await subscription.cancel()
        let events = await collector.value
        let logText = events.compactMap { event -> String? in
            if case .log(let log) = event { return log.message }
            return nil
        }.joined(separator: "\n")
        XCTAssertFalse(logText.contains(SupervisorTestFixture.readyToken))
        XCTAssertTrue(events.contains { event in
            if case .ready(_, let url) = event { return !url.absoluteString.contains("token=") }
            return false
        })
        let operations = await fixture.operations()
        XCTAssertTrue(operations.contains(.adopt))
        XCTAssertTrue(operations.contains(.subscribeLogs))
        XCTAssertFalse(operations.contains(.stop))
    }

    func testDetachKeepsSecretsAndAllowsAdoptWithoutRespawn() async throws {
        let fixture = try await SupervisorTestFixture()
        let handle = try await fixture.start()
        _ = try await fixture.waitForReady(handle)

        await fixture.supervisor.detach(instanceID: handle.instanceID)
        let detachedHandle = await fixture.supervisor.handle(for: handle.instanceID)
        XCTAssertNil(detachedHandle)
        let hasDetachedCredential = try await fixture.hasControlToken(handle: handle)
        XCTAssertTrue(hasDetachedCredential)
        let detachedToken = try await fixture.startupToken(handle: handle)
        XCTAssertEqual(detachedToken, SupervisorTestFixture.readyToken)
        let detachedOperations = await fixture.operations()
        XCTAssertTrue(detachedOperations.contains(.detach))
        XCTAssertFalse(detachedOperations.contains(.stop))
        XCTAssertFalse(detachedOperations.contains(.forceStop))

        let adopted = try await fixture.supervisor.adopt(instanceID: handle.instanceID)
        XCTAssertEqual(adopted, handle)
        let adoptedLaunchCount = await fixture.launchCount()
        XCTAssertEqual(adoptedLaunchCount, 1)
    }

    func testGracefulStopNeverForcesAndDeletesCurrentLaunchSecrets() async throws {
        let fixture = try await SupervisorTestFixture()
        let handle = try await fixture.start()
        _ = try await fixture.waitForReady(handle)

        let exit = try await fixture.supervisor.stop(instanceID: handle.instanceID,
                                                     policy: .graceful(timeout: .seconds(10)))
        XCTAssertTrue(exit.isExpected)
        XCTAssertNil(exit.signal)
        let stoppedHandle = await fixture.supervisor.handle(for: handle.instanceID)
        XCTAssertNil(stoppedHandle)
        let hasStoppedCredential = try await fixture.hasControlToken(handle: handle)
        XCTAssertFalse(hasStoppedCredential)
        let remainingToken = try await fixture.startupToken(handle: handle)
        XCTAssertNil(remainingToken)
        let operations = await fixture.operations()
        XCTAssertEqual(operations.filter { $0 == .stop }.count, 1)
        XCTAssertFalse(operations.contains(.forceStop))
    }

    func testGracefulTimeoutRemainsStoppingAndOnlyExplicitForceKills() async throws {
        let fixture = try await SupervisorTestFixture()
        let handle = try await fixture.start()
        _ = try await fixture.waitForReady(handle)
        await fixture.setStopOutcome(.timedOut)

        do {
            _ = try await fixture.supervisor.stop(instanceID: handle.instanceID,
                                                  policy: .graceful(timeout: .seconds(10)))
            XCTFail("Expected graceful stop timeout")
        } catch let error as ProcessError {
            XCTAssertEqual(error.code, "process.stop_timeout")
        }
        let timedOutHandle = await fixture.supervisor.handle(for: handle.instanceID)
        XCTAssertNotNil(timedOutHandle)
        let afterTimeout = await fixture.operations()
        XCTAssertEqual(afterTimeout.filter { $0 == .stop }.count, 1)
        XCTAssertFalse(afterTimeout.contains(.forceStop))

        let exit = try await fixture.supervisor.stop(instanceID: handle.instanceID,
                                                     policy: .forceAfterGrace(timeout: .seconds(10)))
        XCTAssertEqual(exit.signal, SIGKILL)
        XCTAssertTrue(exit.isExpected)
        let forcedHandle = await fixture.supervisor.handle(for: handle.instanceID)
        XCTAssertNil(forcedHandle)
        let afterForce = await fixture.operations()
        XCTAssertEqual(afterForce.filter { $0 == .forceStop }.count, 1)
    }

    func testIdentityMismatchRejectsStopBeforeAnyControlCommand() async throws {
        let fixture = try await SupervisorTestFixture()
        let handle = try await fixture.start()
        _ = try await fixture.waitForReady(handle)
        await fixture.mismatchChild(launchID: handle.launchID)
        let before = await fixture.operations()

        do {
            _ = try await fixture.supervisor.stop(instanceID: handle.instanceID,
                                                  policy: .graceful(timeout: .seconds(10)))
            XCTFail("Expected identity mismatch")
        } catch let error as ProcessError {
            XCTAssertEqual(error.code, "process.identity_mismatch")
        }
        let after = await fixture.operations()
        XCTAssertEqual(after.count, before.count)
        XCTAssertFalse(after.contains(.stop))
        XCTAssertFalse(after.contains(.forceStop))
    }

    func testRestartConfirmsStopBeforeSpawningNewLaunch() async throws {
        let fixture = try await SupervisorTestFixture()
        let oldHandle = try await fixture.start()
        _ = try await fixture.waitForReady(oldHandle)

        let newHandle = try await fixture.supervisor.restart(instance: fixture.instance,
                                                             activation: fixture.activation,
                                                             options: LaunchOptions())
        XCTAssertNotEqual(newHandle.launchID, oldHandle.launchID)
        let restartLaunchCount = await fixture.launchCount()
        XCTAssertEqual(restartLaunchCount, 2)
        let operations = await fixture.operations()
        guard let stopIndex = operations.firstIndex(of: .stop),
              let adoptIndex = operations.lastIndex(of: .adopt) else {
            return XCTFail("Expected stop followed by adopt")
        }
        XCTAssertLessThan(stopIndex, adoptIndex)
    }

    func testStopPolicyMustUseTenSecondGraceAndDesktopProfileIsRejected() async throws {
        let fixture = try await SupervisorTestFixture()
        let handle = try await fixture.start()
        _ = try await fixture.waitForReady(handle)
        let before = await fixture.operations()

        do {
            _ = try await fixture.supervisor.stop(instanceID: handle.instanceID,
                                                  policy: .graceful(timeout: .seconds(5)))
            XCTFail("Expected invalid stop policy")
        } catch let error as ProcessError {
            XCTAssertEqual(error.code, "process.invalid_stop_policy")
        }
        let afterRejection = await fixture.operations()
        XCTAssertEqual(afterRejection, before)

        let desktop = Instance(id: fixture.instance.id,
                               displayName: fixture.instance.displayName,
                               profileName: "Desktop",
                               dshHome: fixture.instance.dshHome,
                               agentsHome: fixture.instance.agentsHome,
                               portPolicy: fixture.instance.portPolicy,
                               launchArguments: fixture.instance.launchArguments,
                               autoStart: fixture.instance.autoStart,
                               desiredChannel: fixture.instance.desiredChannel,
                               currentActivationID: fixture.instance.currentActivationID,
                               previousActivationID: fixture.instance.previousActivationID,
                               sharedRoots: fixture.instance.sharedRoots,
                               revision: fixture.instance.revision,
                               createdAt: fixture.instance.createdAt,
                               updatedAt: fixture.instance.updatedAt)
        do {
            _ = try await fixture.supervisor.start(instance: desktop,
                                                   activation: fixture.activation,
                                                   options: LaunchOptions())
            XCTFail("Expected reserved profile rejection")
        } catch let error as DSHManagerError {
            XCTAssertEqual(error.code, "instance.invalid_profile")
        }
    }
}
