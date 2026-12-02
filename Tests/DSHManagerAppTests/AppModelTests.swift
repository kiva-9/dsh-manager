import DSHManagerCore
import DSHManagerRuntime
import Foundation
import XCTest
@testable import DSHManagerApp

private actor FakeAppServices: AppModelServicing {
    var rows: [AppSnapshot.Row]
    var snapshotCalls = 0
    var starts: [InstanceID] = []
    var stops: [InstanceID] = []
    var recoveryCalls = 0
    var reports: [RecoveryReport]
    var running: [InstanceID]
    var detached = false
    var failNext = false

    init(rows: [AppSnapshot.Row] = [], reports: [RecoveryReport] = [], running: [InstanceID] = []) {
        self.rows = rows; self.reports = reports; self.running = running
    }
    func snapshot() async throws -> AppSnapshot {
        snapshotCalls += 1
        if failNext { failNext = false; throw CancellationError() }
        return AppSnapshot(rows: rows, observedAt: Date(), hasError: false, errorSummary: nil)
    }
    func start(instanceID: InstanceID) async throws { starts.append(instanceID) }
    func stop(instanceID: InstanceID, policy: StopPolicy) async throws { stops.append(instanceID) }
    func restart(instanceID: InstanceID) async throws { starts.append(instanceID) }
    func openWeb(instanceID: InstanceID) async throws {}
    func recover() async throws -> [RecoveryReport] { recoveryCalls += 1; return reports }
    func runningInstanceIDs() async throws -> [InstanceID] { running }
    func detachAll() async { detached = true }
    func exportDiagnostics(instanceID: InstanceID?) async throws -> DiagnosticExportReport {
        DiagnosticExportReport(url: URL(fileURLWithPath: "/tmp/diagnostic.zip"), createdAt: Date(), redactionVersion: 1)
    }
    func setRunning(_ ids: [InstanceID]) { running = ids }
}

private func makeInstance(_ id: String = "one") -> Instance {
    let now = Date()
    return Instance(id: InstanceID(id), displayName: "Test \(id)", profileName: "test",
                    dshHome: AbsolutePath("/tmp/dsh-home-\(id)")!, agentsHome: AbsolutePath("/tmp/agents-\(id)")!,
                    portPolicy: .automatic, launchArguments: [], autoStart: false,
                    desiredChannel: .exact(SemanticVersion(major: 1, minor: 0, patch: 0)),
                    currentActivationID: nil, previousActivationID: nil, sharedRoots: [],
                    revision: 1, createdAt: now, updatedAt: now)
}

private func makeRow(_ instance: Instance, state: DisplayState = .ready) -> AppSnapshot.Row {
    AppSnapshot.Row(instance: instance, state: state, observedAt: Date(), uptime: nil, exactVersion: nil,
                    taskEvidence: .unsupported(observedAt: Date()))
}

@MainActor
final class AppModelTests: XCTestCase {
    func testCommandsAreGatedUntilRecoveryCompletes() async throws {
        let services = FakeAppServices(rows: [makeRow(makeInstance())])
        let model = AppModel(services: services)
        let id = InstanceID("one")
        await model.start(instanceID: id)
        let duringRecovery = await services.starts
        XCTAssertTrue(duringRecovery.isEmpty)
        await model.start()
        await model.start(instanceID: id)
        let afterRecovery = await services.starts
        XCTAssertEqual(afterRecovery, [id])
        XCTAssertTrue(model.recoveryCompleted)
    }

    func testRecoveryRequiredDoesNotOpenAutomaticCommands() async throws {
        let report = RecoveryReport(transactionID: "tx", outcome: .recoveryRequired, reason: "unknown", recoveredAt: Date())
        let services = FakeAppServices(reports: [report])
        let model = AppModel(services: services)
        await model.start()
        XCTAssertFalse(model.recoveryCompleted)
        await model.start(instanceID: "one")
        let starts = await services.starts
        XCTAssertTrue(starts.isEmpty)
        XCTAssertTrue(model.lastActionMessage?.contains("恢复") == true)
    }

    func testTwoSubscribersReceiveSamePublishedEnvelope() async throws {
        let bus = EventBus<DSHManagerRuntime.ProcessEvent>()
        let first = await bus.subscribe()
        let second = await bus.subscribe()
        let expected = await bus.publish(.detached(InstanceID("one")))
        async let a = nextEnvelope(first)
        async let b = nextEnvelope(second)
        let envelopes = await [a, b]
        XCTAssertEqual(envelopes.map { $0?.sequence }, [expected, expected])
        await first.cancel()
        await second.cancel()
    }

    func testProcessEventsTriggerIndependentSnapshotRefresh() async throws {
        let bus = EventBus<DSHManagerRuntime.ProcessEvent>()
        let services = FakeAppServices(rows: [makeRow(makeInstance())])
        let model = AppModel(services: services, processEvents: bus)
        await model.start()
        let initial = await services.snapshotCalls
        await bus.publish(.detached(InstanceID("one")))
        for _ in 0..<30 where await services.snapshotCalls == initial {
            try await Task.sleep(for: .milliseconds(20))
        }
        let final = await services.snapshotCalls
        XCTAssertGreaterThan(final, initial)
        XCTAssertEqual(model.snapshot.rows.count, 1)
        model.stop()
    }

    func testFailedSnapshotRetainsPreviousRowsAndMarksError() async {
        let services = FakeAppServices(rows: [makeRow(makeInstance())])
        let model = AppModel(services: services)
        await model.start()
        await services.failSnapshot()
        await model.refresh()
        XCTAssertTrue(model.snapshot.hasError)
        XCTAssertEqual(model.snapshot.rows.count, 1)
        XCTAssertNotNil(model.snapshot.errorSummary)
    }

    func testDuplicateCommandWhileBusyIsNotQueued() async {
        let services = FakeAppServices(rows: [makeRow(makeInstance())])
        let model = AppModel(services: services)
        await model.start()
        async let first: Void = model.start(instanceID: "one")
        async let second: Void = model.start(instanceID: "one")
        _ = await (first, second)
        let starts = await services.starts
        XCTAssertEqual(starts.count, 1)
    }
}

private extension FakeAppServices {
    func failSnapshot() { failNext = true }
}

private func nextEnvelope<Event: Sendable>(_ subscription: EventSubscription<Event>) async -> EventEnvelope<Event>? {
    var iterator = subscription.makeAsyncIterator()
    return await iterator.next()
}
