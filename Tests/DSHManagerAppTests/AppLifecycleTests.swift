import AppKit
import DSHManagerCore
import DSHManagerStorage
import Foundation
import XCTest
@testable import DSHManagerApp

@MainActor
final class ApplicationDelegateTests: XCTestCase {
    func testCancelDoesNotStopOrDetach() async throws {
        let services = LifecycleFake(running: ["one"])
        let model = AppModel(services: services)
        var reply: Bool?
        let delegate = ApplicationDelegate(model: model, services: services, confirm: { _ in .cancel }, complete: { reply = $0 })
        XCTAssertEqual(delegate.applicationShouldTerminate(NSApplication.shared), .terminateLater)
        await waitForCompletion(delegate)
        XCTAssertEqual(reply, false)
        XCTAssertEqual(delegate.lastPlan, .cancelled)
        let stopped = await services.stops
        let detached = await services.detached
        XCTAssertTrue(stopped.isEmpty)
        XCTAssertFalse(detached)
    }

    func testKeepRunningDetachesWithoutStopping() async throws {
        let services = LifecycleFake(running: ["one"])
        let model = AppModel(services: services)
        var reply: Bool?
        let delegate = ApplicationDelegate(model: model, services: services, confirm: { _ in .keepRunning }, complete: { reply = $0 })
        XCTAssertEqual(delegate.applicationShouldTerminate(NSApplication.shared), .terminateLater)
        await waitForCompletion(delegate)
        XCTAssertEqual(reply, true)
        XCTAssertEqual(delegate.lastPlan, .detachThenTerminate(instanceIDs: ["one"]))
        let stopped = await services.stops
        let detached = await services.detached
        XCTAssertTrue(stopped.isEmpty)
        XCTAssertTrue(detached)
    }

    func testStopInstancesUsesTenSecondGracefulPolicy() async throws {
        let services = LifecycleFake(running: ["one", "two"])
        let model = AppModel(services: services)
        var reply: Bool?
        let delegate = ApplicationDelegate(model: model, services: services, confirm: { _ in .stopInstances }, complete: { reply = $0 })
        XCTAssertEqual(delegate.applicationShouldTerminate(NSApplication.shared), .terminateLater)
        await waitForCompletion(delegate)
        XCTAssertEqual(reply, true)
        XCTAssertEqual(delegate.lastPlan, .stopThenTerminate(instanceIDs: ["one", "two"]))
        let policies = await services.policies
        XCTAssertEqual(policies, [.graceful(timeout: .seconds(10)), .graceful(timeout: .seconds(10))])
        let detached = await services.detached
        XCTAssertTrue(detached)
    }

    func testNoRunningInstanceTerminatesWithoutPrompt() async throws {
        let services = LifecycleFake(running: [])
        let model = AppModel(services: services)
        var prompted = false
        var reply: Bool?
        let delegate = ApplicationDelegate(model: model, services: services,
                                           confirm: { _ in prompted = true; return .cancel }, complete: { reply = $0 })
        XCTAssertEqual(delegate.applicationShouldTerminate(NSApplication.shared), .terminateLater)
        await waitForCompletion(delegate)
        XCTAssertFalse(prompted)
        XCTAssertEqual(reply, true)
        XCTAssertEqual(delegate.lastPlan, .terminate)
    }

    private func waitForCompletion(_ delegate: ApplicationDelegate) async {
        for _ in 0..<30 where delegate.lastPlan == nil { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNotNil(delegate.lastPlan)
    }
}

final class AppQuitPolicyTests: XCTestCase {
    func testUnknownTaskStillRequiresExplicitChoice() async throws {
        let policy = QuitPolicy(runningInstanceIDs: { ["one"] })
        let plan = try await policy.plan(choice: .stopInstances)
        XCTAssertEqual(plan, .stopThenTerminate(instanceIDs: ["one"]))
    }

    func testQuitPlanUsesTheScopeShownInConfirmation() async throws {
        let policy = QuitPolicy(runningInstanceIDs: { ["new-unconfirmed-instance"] })
        let plan = try await policy.plan(choice: .stopInstances, observedInstanceIDs: ["confirmed-instance"])
        XCTAssertEqual(plan, .stopThenTerminate(instanceIDs: ["confirmed-instance"]))
    }
}

@MainActor
final class ManagerInstanceCoordinatorTests: XCTestCase {
    func testContendedSecondInstanceActivatesExistingAndReleasesLease() async throws {
        let root = AbsolutePath(validating: NSTemporaryDirectory())!.appending("manager-coordinator-\(UUID().uuidString)")!
        defer { try? FileManager.default.removeItem(at: root.url) }
        let lease = try await ManagerLease.acquire(managerRoot: root)
        var activations = 0
        var posts = 0
        let second = ManagerInstanceCoordinator(acquire: { _ in nil }, activateExisting: { activations += 1 }, postActivation: { path in XCTAssertEqual(path, root.rawValue); posts += 1 })
        let result = try await second.start(managerRoot: root)
        XCTAssertEqual(result, .activatedExisting)
        XCTAssertEqual(activations, 0)
        XCTAssertEqual(posts, 1)
        await second.release()
        await lease.release()
    }

    func testAcquiredOwnerRetainsLeaseUntilRelease() async throws {
        let root = AbsolutePath(validating: NSTemporaryDirectory())!.appending("manager-coordinator-\(UUID().uuidString)")!
        defer { try? FileManager.default.removeItem(at: root.url) }
        let coordinator = ManagerInstanceCoordinator(acquire: { try await ManagerLease.acquire(managerRoot: $0) })
        let result = try await coordinator.start(managerRoot: root)
        XCTAssertEqual(result, .acquired)
        let contender = ManagerInstanceCoordinator(acquire: { _ in nil })
        _ = try await contender.start(managerRoot: root)
        await coordinator.release()
        let lease = try await ManagerLease.acquire(managerRoot: root)
        await lease.release()
    }
}

private actor LifecycleFake: AppModelServicing {
    var running: [InstanceID]
    var stops: [InstanceID] = []
    var policies: [StopPolicy] = []
    var detached = false
    init(running: [String]) { self.running = running.map { InstanceID(rawValue: $0) } }
    func snapshot() async throws -> AppSnapshot { AppSnapshot(rows: [], observedAt: Date(), hasError: false, errorSummary: nil) }
    func start(instanceID: InstanceID) async throws {}
    func stop(instanceID: InstanceID, policy: StopPolicy) async throws { stops.append(instanceID); policies.append(policy) }
    func restart(instanceID: InstanceID) async throws {}
    func openWeb(instanceID: InstanceID) async throws {}
    func recover() async throws -> [RecoveryReport] { [] }
    func runningInstanceIDs() async throws -> [InstanceID] { running }
    func detachAll() async { detached = true }
    func exportDiagnostics(instanceID: InstanceID?) async throws -> DiagnosticExportReport { throw CancellationError() }
}
