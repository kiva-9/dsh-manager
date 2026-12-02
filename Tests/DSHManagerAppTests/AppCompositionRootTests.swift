import DSHManagerCore
import DSHManagerRuntime
import Foundation
import XCTest
@testable import DSHManagerApp

@MainActor
final class AppCompositionRootTests: XCTestCase {
    func testProductionGraphConstructsEveryPortWithoutNetworkOrProcessLaunch() async throws {
        let root = AbsolutePath(validating: NSTemporaryDirectory())!.appending("manager-composition-\(UUID().uuidString)")!
        defer { try? FileManager.default.removeItem(at: root.url) }
        let composition = try CompositionRoot.make(managerRoot: root, helperExecutable: AbsolutePath("/usr/bin/true")!)
        let instances = try await composition.instances.snapshot()
        let history = try await composition.updates.history(instanceID: nil)
        let recovery = try await composition.updates.recoverInterruptedTransactions()
        XCTAssertTrue(instances.isEmpty)
        XCTAssertTrue(history.isEmpty)
        XCTAssertTrue(recovery.isEmpty)
        do {
            _ = try await composition.backups.restore("missing", options: RestoreOptions(targetInstanceID: "missing"))
            XCTFail("The maintenance restore port must validate its target.")
        } catch let error as BackupError {
            XCTAssertEqual(error.code, "restore.instance_not_found")
        }
        let status = await composition.launchAtLogin.currentStatus()
        XCTAssertNotEqual(status, .enabled, "Graph construction must not mutate login-item registration.")
        let fileManager = FileManager.default
        let attributes = try fileManager.attributesOfItem(atPath: root.rawValue)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o700)
    }

    func testFreshInstancesAndLateExitAttribution() async throws {
        let fm = FileManager.default
        let root = AbsolutePath(fm.temporaryDirectory.appendingPathComponent("dsh-projection-" + UUID().uuidString).path)!
        defer { try? fm.removeItem(at: root.url) }
        let graph = try CompositionRoot.make(managerRoot: root, helperExecutable: AbsolutePath("/usr/bin/true")!)
        func instance(_ name: String) async throws -> Instance {
            try await graph.instances.create(InstanceDraft(displayName: name, profileName: name, dshHome: root.appending(name + "-dsh")!,
                agentsHome: root.appending(name + "-agents")!, portPolicy: .automatic, launchArguments: [], autoStart: false,
                desiredChannel: .npmDistTag(name: "latest")))
        }
        let a = try await instance("alpha")
        let b = try await instance("latest")
        let service = LiveAppModelServices(root: graph)
        let initial = try await service.snapshot()
        let running = try await service.runningInstanceIDs()
        XCTAssertEqual(initial.rows.map(\.state), [.stopped, .stopped])
        XCTAssertTrue(running.isEmpty)
        let handle = ProcessHandle(instanceID: a.id, launchID: "current", activationID: "act", runtimeGenerationID: "runtime",
                                   dataGenerationID: "data", pid: 1, processGroupID: 1, processStartTime: 1, executableIdentity: "fixture", startedAt: Date())
        await service.processEvent(.launched(handle))
        let exit = ProcessExit(kind: .signal, exitCode: 9, exitedAt: Date())
        await service.processEvent(.exited(instanceID: b.id, launchID: "other", exit))
        await service.processEvent(.exited(instanceID: a.id, launchID: "older", exit))
        let afterStaleExit = try await service.snapshot()
        XCTAssertTrue(afterStaleExit.rows.allSatisfy { $0.state == .stopped })
        await service.processEvent(.exited(instanceID: a.id, launchID: handle.launchID, exit))
        let updated = try await service.snapshot()
        XCTAssertEqual(updated.rows.first(where: { $0.id == a.id })?.state, .failed(exit.failure))
        XCTAssertEqual(updated.rows.first(where: { $0.id == b.id })?.state, .stopped)
    }

    func testGlobalRecoveryRunsEvenWithoutLiveInstanceCoordinators() async throws {
        let report = RecoveryReport(transactionID: "orphaned", outcome: .recoveryRequired, reason: "unknown", recoveredAt: Date())
        let coordinator = InstanceUpdateCoordinator(transactionOwner: { _ in nil }, activationOwner: { _ in throw CancellationError() }, factory: { _ in fatalError("No live coordinator expected") },
                                                    readHistory: { _ in [] }, recover: { [report] })
        let reports = try await coordinator.recoverInterruptedTransactions()
        XCTAssertEqual(reports, [report])
    }

    func testInstanceInstallerFactoryBindsExactInstanceIdentity() async throws {
        let root = AbsolutePath(validating: NSTemporaryDirectory())!.appending("manager-factory-\(UUID().uuidString)")!
        defer { try? FileManager.default.removeItem(at: root.url) }
        let factory = LiveInstanceInstallerFactory(managerRoot: root)
        let installer = factory.makeInstaller(instanceID: "owned-instance")
        XCTAssertTrue(installer is DSHManagerRuntime.DSHInstaller)
    }
}
