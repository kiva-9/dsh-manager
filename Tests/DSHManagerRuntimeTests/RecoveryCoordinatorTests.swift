import Foundation
import XCTest
import DSHManagerCore
import DSHManagerStorage
@testable import DSHManagerRuntime

final class RecoveryCoordinatorTests: XCTestCase {
    func testPendingSwitchIntentRequiresRecoveryAndPersistsPhase() async throws {
        let harness = try await WS06Harness(running: false)
        defer { harness.cleanup() }
        let directory = transactionDirectory(harness)
        let transaction = makeTransaction(harness, phase: .switching(old: harness.oldActivation.id, new: "activation-new"), directory: directory)
        let journal = TransactionJournal(directory: directory,
                                         transactionID: transaction.id,
                                         instanceID: transaction.instanceID)
        try await journal.saveState(transaction)
        _ = try await journal.appendIntent(idempotencyKey: "activation.switch",
                                           phase: .switching(old: harness.oldActivation.id, new: "activation-new"),
                                           expectedPhase: .smokeTesting("activation-new"),
                                           expectedCurrentActivationID: harness.oldActivation.id,
                                           targetActivationID: "activation-new",
                                           details: ["operation": "activation.switch"])
        await harness.archive.set([transaction])

        let reports = try await harness.makeRecoveryCoordinator().recoverInterruptedTransactions()
        XCTAssertEqual(reports.count, 1)
        XCTAssertEqual(reports[0].outcome, .recoveryRequired)
        XCTAssertEqual(reports[0].reason, "switch_outcome_unknown")
        let state = try await journal.loadState()
        XCTAssertEqual(state?.phase.serializedName, "RECOVERY_REQUIRED")
    }

    func testAdoptedHealthyPostSwitchProcessIsCommitted() async throws {
        let harness = try await WS06Harness(running: false)
        defer { harness.cleanup() }
        let runtime = WS06Fixtures.runtime(id: "runtime-new",
                                           instanceID: harness.instance.id,
                                           root: harness.root,
                                           prepared: WS06Fixtures.prepared())
        let data = WS06Fixtures.data(id: "data-new", instanceID: harness.instance.id, root: harness.root)
        let activation = WS06Fixtures.activation(id: "activation-new",
                                                instanceID: harness.instance.id,
                                                runtimeID: runtime.id,
                                                dataID: data.id)
        await harness.generations.seed(runtime: runtime)
        await harness.generations.seed(data: data)
        await harness.generations.seed(activation: activation)
        _ = try await harness.generations.activate(activation,
                                                   previousActivationID: harness.oldActivation.id,
                                                   instanceID: harness.instance.id,
                                                   expectedRevision: harness.instance.revision)
        await harness.supervisor.seed(WS06Fixtures.process(activation, runtime: runtime, data: data, pid: 901))
        let directory = transactionDirectory(harness)
        let transaction = makeTransaction(harness,
                                          phase: .healthObserving(activation.id),
                                          directory: directory,
                                          targetData: data.id,
                                          targetActivation: activation.id)
        let journal = TransactionJournal(directory: directory,
                                         transactionID: transaction.id,
                                         instanceID: transaction.instanceID)
        try await journal.saveState(transaction)
        await harness.archive.set([transaction])

        let reports = try await harness.makeRecoveryCoordinator().recoverInterruptedTransactions()
        XCTAssertEqual(reports[0].outcome, .committed)
        let state = try await journal.loadState()
        XCTAssertEqual(state?.phase.serializedName, "COMMITTED")
    }

    func testUnknownBackupResultDoesNotAdvancePastBackup() async throws {
        let harness = try await WS06Harness(running: false)
        defer { harness.cleanup() }
        let directory = transactionDirectory(harness)
        let transaction = makeTransaction(harness,
                                          phase: .backingUp("backup"),
                                          directory: directory,
                                          backupID: "backup")
        let journal = TransactionJournal(directory: directory,
                                         transactionID: transaction.id,
                                         instanceID: transaction.instanceID)
        try await journal.saveState(transaction)
        _ = try await journal.appendIntent(idempotencyKey: "backup.create",
                                           phase: .backingUp("backup"),
                                           details: ["operation": "backup.create"])
        await harness.archive.set([transaction])

        let reports = try await harness.makeRecoveryCoordinator().recoverInterruptedTransactions()
        XCTAssertEqual(reports[0].outcome, .recoveryRequired)
        XCTAssertEqual(reports[0].reason, "backup_result_unknown")
        let current = try await harness.generations.currentActivation(instanceID: harness.instance.id)
        XCTAssertEqual(current?.id, harness.oldActivation.id)
    }

    func testRecoveringStoppedInstanceKeepsOriginalProcessIntent() async throws {
        for running in [false, true] {
            let harness = try await WS06Harness(running: false)
            defer { harness.cleanup() }
            let directory = transactionDirectory(harness)
            let transaction = makeTransaction(harness, phase: .preparingData(old: harness.oldData.id, new: "candidate"),
                                              directory: directory, wasRunning: running)
            let journal = TransactionJournal(directory: directory, transactionID: transaction.id, instanceID: transaction.instanceID)
            _ = try await journal.recordPhase(.ready(WS06Fixtures.resolved(WS06Fixtures.prepared())), details: [:])
            try await journal.saveState(transaction)
            let persisted = try await journal.loadState()
            let recorded = try XCTUnwrap(persisted)
            await harness.archive.set([recorded])
            let reports = try await harness.makeRecoveryCoordinator().recoverInterruptedTransactions()
            let process = await harness.supervisor.handle(for: harness.instance.id)
            XCTAssertEqual(reports.first?.outcome, .ready)
            XCTAssertEqual(process?.activationID, running ? harness.oldActivation.id : nil)
        }
    }

    private func transactionDirectory(_ harness: WS06Harness) -> AbsolutePath {
        let instances = harness.root.appending("instances") ?? harness.root
        let instance = instances.appending(harness.instance.id.rawValue) ?? instances
        let updates = instance.appending("updates") ?? instance
        return updates.appending("transaction-recovery") ?? updates
    }

    private func makeTransaction(_ harness: WS06Harness,
                                 phase: UpdatePhase,
                                 directory: AbsolutePath,
                                 wasRunning: Bool? = nil,
                                 targetData: DataGenerationID? = nil,
                                 targetActivation: ActivationID? = nil,
                                 backupID: BackupID? = nil) -> UpdateTransaction {
        UpdateTransaction(id: "transaction-recovery",
                          instanceID: harness.instance.id,
                          fromActivationID: harness.oldActivation.id,
                          wasRunningBeforeStop: wasRunning,
                          target: WS06Fixtures.prepared(),
                          targetGenerationID: "runtime-new",
                          targetDataGenerationID: targetData,
                          targetActivationID: targetActivation,
                          phase: phase,
                          backupID: backupID,
                          journalPath: directory.appending("journal.json") ?? directory,
                          progress: TransactionProgress(currentStep: phase.serializedName),
                          confirmation: nil,
                          createdAt: Date(),
                          updatedAt: Date(),
                          completedAt: nil)
    }
}
