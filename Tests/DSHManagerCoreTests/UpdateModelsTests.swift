import Foundation
import Testing
@testable import DSHManagerCore

@Suite("UpdateModels")
struct UpdateModelsTests {
    @Test("Activation confirmation requires every risk acknowledgement")
    func confirmationContract() {
        let incomplete = InstallConfirmation(
            confirmsStopInstance: true,
            acknowledgesTaskStateUnknown: false,
            acknowledgesDataMigration: true,
            acknowledgesRollbackLimits: true,
            confirmedAt: Fixtures.now
        )
        let complete = InstallConfirmation(
            confirmsStopInstance: true,
            acknowledgesTaskStateUnknown: true,
            acknowledgesDataMigration: true,
            acknowledgesRollbackLimits: true,
            confirmedAt: Fixtures.now
        )
        #expect(!incomplete.canActivate)
        #expect(complete.canActivate)
    }

    @Test("Unknown totals do not produce fabricated progress")
    func progressRequiresKnownTotal() {
        let unknown = TransactionProgress(currentStep: "Downloading", processedBytes: 10, totalBytes: nil)
        let zero = TransactionProgress(currentStep: "Downloading", processedBytes: 0, totalBytes: 0, isIndeterminate: false)
        let known = TransactionProgress(currentStep: "Downloading", processedBytes: 5, totalBytes: 10, isIndeterminate: false)
        #expect(unknown.fractionCompleted == nil)
        #expect(zero.fractionCompleted == nil)
        #expect(known.fractionCompleted == 0.5)
    }

    @Test("Update transaction and history round-trip through Codable")
    func transactionCodableRoundTrip() throws {
        let prepared = try Fixtures.prepared()
        let transaction = UpdateTransaction(
            id: "transaction",
            instanceID: "instance",
            fromActivationID: "old-activation",
            target: prepared,
            targetGenerationID: "target-runtime",
            targetDataGenerationID: "target-data",
            targetActivationID: "target-activation",
            phase: .ready(try Fixtures.resolved(prepared: prepared)),
            backupID: nil,
            journalPath: try Fixtures.path("/tmp/dsh-manager-tests/updates/transaction/journal.json"),
            progress: TransactionProgress(currentStep: "Ready"),
            confirmation: nil,
            createdAt: Fixtures.now,
            updatedAt: Fixtures.now,
            completedAt: nil
        )
        let history = UpdateHistoryEntry(transaction: transaction, outcome: .deferred, resultingActivationID: nil, recordedAt: Fixtures.now)
        let decoded = try JSONDecoder().decode(UpdateHistoryEntry.self, from: JSONEncoder().encode(history))
        #expect(decoded == history)
        #expect(decoded.transaction.target.candidate.version.description == "1.2.3")
    }

    @Test("Backup scopes and log events preserve structured evidence")
    func backupAndLogModels() throws {
        let backup = try Fixtures.backup()
        #expect(backup.scope == [.dshHome, .agentsHome])
        #expect(backup.credentialsEncrypted)
        #expect(backup.state == .complete)

        let event = LogEvent(
            id: "log-event",
            timestamp: Fixtures.now,
            instanceID: "instance",
            generationID: "runtime-generation",
            transactionID: "transaction",
            source: .update,
            level: .notice,
            message: "Update staged",
            metadata: ["phase": "READY"],
            redactionVersion: 1
        )
        let decoded = try JSONDecoder().decode(LogEvent.self, from: JSONEncoder().encode(event))
        #expect(decoded == event)
    }

    @Test("Every update phase has the architecture spelling")
    func phaseNames() throws {
        let candidate = try Fixtures.candidate()
        let prepared = try Fixtures.prepared(candidate: candidate)
        let resolved = try Fixtures.resolved(prepared: prepared)
        let phases: [(UpdatePhase, String)] = [
            (.idle, "IDLE"), (.checking, "CHECKING"), (.updateAvailable(candidate), "UPDATE_AVAILABLE"),
            (.downloading(candidate), "DOWNLOADING"), (.verifying(candidate), "VERIFYING"),
            (.stagingInstall(prepared), "STAGING_INSTALL"), (.ready(resolved), "READY"),
            (.preflight(resolved), "PREFLIGHT"), (.deferred(.taskStateUnknown), "DEFERRED"),
            (.stopping(StopRequest(reason: .update, requestedAt: Fixtures.now)), "STOPPING"),
            (.backingUp("backup"), "BACKING_UP"), (.preparingData(old: "old-data", new: "new-data"), "PREPARING_DATA"),
            (.smokeTesting("activation"), "SMOKE_TESTING"), (.switching(old: "old", new: "new"), "SWITCHING"),
            (.restarting("activation"), "RESTARTING"), (.healthObserving("activation"), "HEALTH_OBSERVING"),
            (.committed("activation", .updated), "COMMITTED"),
            (.rollingBack(RollbackPlan(oldActivationID: "old", newActivationID: "new", retainedDataGenerationID: "data", backupID: nil, reason: "test")), "ROLLING_BACK"),
            (.retryableError(UpdateError.invalidTransition(from: .idle, to: .committed("activation", .updated))), "RETRYABLE_ERROR"),
            (.recoveryRequired(.switchOutcomeUnknown), "RECOVERY_REQUIRED")
        ]
        for (phase, name) in phases {
            #expect(phase.serializedName == name)
        }
    }
}
