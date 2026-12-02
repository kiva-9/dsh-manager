import Foundation
import DSHManagerCore

public actor RecoveryCoordinator: TransactionRecoveryServicing {
    private let archive: any UpdateTransactionArchiving
    private let journalFactory: UpdateJournalFactory
    private let instances: any InstanceStoring
    private let generations: any GenerationStoring
    private let supervisor: any ProcessSupervising
    private let backups: any BackupManaging
    private let installer: any DSHInstalling
    private let health: any HealthProbing
    private let evidence: any StartupEvidenceProviding
    private let switcher: ActivationSwitcher
    private let restoreCoordinator: RestoreCoordinator?
    private let rollbackService: UpdateRollback

    public init(archive: any UpdateTransactionArchiving,
                journalFactory: @escaping UpdateJournalFactory = storageJournalFactory,
                instances: any InstanceStoring,
                generations: any GenerationStoring,
                supervisor: any ProcessSupervising,
                backups: any BackupManaging,
                installer: any DSHInstalling,
                health: any HealthProbing,
                evidence: any StartupEvidenceProviding,
                switcher: ActivationSwitcher,
                rollbackService: UpdateRollback,
                restoreCoordinator: RestoreCoordinator? = nil) {
        self.restoreCoordinator = restoreCoordinator
        self.archive = archive
        self.journalFactory = journalFactory
        self.instances = instances
        self.generations = generations
        self.supervisor = supervisor
        self.backups = backups
        self.installer = installer
        self.health = health
        self.evidence = evidence
        self.switcher = switcher
        self.rollbackService = rollbackService
    }

    public func recoverInterruptedTransactions() async throws -> [RecoveryReport] {
        let transactions = try await archive.activeTransactions()
        var reports: [RecoveryReport] = []
        for transaction in transactions {
            reports.append(try await recover(transaction))
        }
        return reports
    }

    private func recover(_ transaction: UpdateTransaction) async throws -> RecoveryReport {
        if transaction.restoredBackupID != nil {
            guard let restoreCoordinator else {
                return RecoveryReport(transactionID: transaction.id, outcome: .recoveryRequired,
                                      reason: "restore_coordinator_unavailable", recoveredAt: Date())
            }
            return await restoreCoordinator.reconcile(transaction)
        }
        let directory = AbsolutePath(transaction.journalPath.url.deletingLastPathComponent().path)!
        let journal = journalFactory(transaction.id, transaction.instanceID, directory)
        let entries = try await journal.entries()
        let history = entries.filter { $0.kind == .phase }.compactMap(\.phase)
        var machine = UpdateStateMachine(restoring: transaction.phase, history: history)
        let current = try? await generations.currentActivation(instanceID: transaction.instanceID)
        let pending = try await journal.pendingIntents()

        switch transaction.phase {
        case .ready, .deferred, .preflight:
            if current?.id != transaction.fromActivationID {
                guard let instance = try await instances.instance(id: transaction.instanceID),
                      let source = try? await verifiedUpdateSource(instance, generations: generations, supervisor: supervisor),
                      source.activation != nil, source.activation?.id != transaction.fromActivationID else {
                    return RecoveryReport(transactionID: transaction.id, outcome: .recoveryRequired,
                                          reason: "preparation_source_unconfirmed", recoveredAt: Date())
                }
                _ = try await persistTransition(transaction, machine: &machine, journal: journal, to: .idle)
                return RecoveryReport(transactionID: transaction.id, outcome: .ready, reason: "stale_preparation_discarded", recoveredAt: Date(),
                                      preservedStoppedInstanceID: source.handle == nil ? instance.id : nil)
            }
        default: break
        }

        switch transaction.phase {
        case .committed(let activationID, _):
            guard current?.id == activationID else {
                return RecoveryReport(transactionID: transaction.id,
                                      outcome: .recoveryRequired,
                                      reason: "committed_activation_mismatch",
                                      recoveredAt: Date())
            }
            return RecoveryReport(transactionID: transaction.id, outcome: .committed, reason: nil, recoveredAt: Date())

        case .recoveryRequired:
            return RecoveryReport(transactionID: transaction.id,
                                  outcome: .recoveryRequired,
                                  reason: "transaction_marked_recovery_required",
                                  recoveredAt: Date())

        case .rollingBack(let plan):
            guard current?.id == plan.oldActivationID,
                  !pending.contains(where: { $0.details["operation"] == "activation.switch" }) else {
                return await markRecovery(transaction, machine: &machine, journal: journal, reason: "rollback_outcome_unknown")
            }
            _ = try await persistTransition(transaction, machine: &machine, journal: journal, to: .committed(plan.oldActivationID, .restoredPrevious))
            return RecoveryReport(transactionID: transaction.id,
                                  outcome: .committed,
                                  reason: "restored_previous_activation",
                                  recoveredAt: Date())

        case .switching:
            guard !pending.contains(where: { $0.details["operation"] == "activation.switch" }) else {
                return await markRecovery(transaction, machine: &machine, journal: journal, reason: "switch_outcome_unknown")
            }
            guard let target = transaction.targetActivationID, let old = transaction.fromActivationID else {
                return await markRecovery(transaction, machine: &machine, journal: journal, reason: "switch_plan_incomplete")
            }
            if current?.id == old {
                return await recoverByRollback(transaction, machine: &machine, journal: journal, old: old, target: target, reason: "switch_preserved_old")
            }
            guard current?.id == target else {
                return await markRecovery(transaction, machine: &machine, journal: journal, reason: "current_activation_unknown")
            }
            _ = try await persistTransition(transaction, machine: &machine, journal: journal, to: .restarting(target))
            return await recoverPostSwitch(transaction, machine: &machine, journal: journal, target: target)

        case .restarting, .healthObserving:
            guard let target = transaction.targetActivationID, current?.id == target else {
                return await markRecovery(transaction, machine: &machine, journal: journal, reason: "post_switch_activation_mismatch")
            }
            return await recoverPostSwitch(transaction, machine: &machine, journal: journal, target: target)

        case .stopping, .backingUp, .preparingData, .smokeTesting:
            guard current?.id == transaction.fromActivationID else {
                return RecoveryReport(transactionID: transaction.id,
                                      outcome: .recoveryRequired,
                                      reason: "pre_switch_current_mismatch",
                                      recoveredAt: Date())
            }
            if pending.contains(where: { $0.details["operation"] == "backup.create" }) {
                return RecoveryReport(transactionID: transaction.id,
                                      outcome: .recoveryRequired,
                                      reason: "backup_result_unknown",
                                      recoveredAt: Date())
            }
            if let backupID = transaction.backupID {
                do { _ = try await backups.verify(backupID) }
                catch {
                    return RecoveryReport(transactionID: transaction.id,
                                          outcome: .recoveryRequired,
                                          reason: "backup_invalid",
                                          recoveredAt: Date())
                }
            }
            let ready = readyRelease(from: transaction, history: history)
            if let ready {
                if transaction.wasRunningBeforeStop == true, let old = transaction.fromActivationID {
                    do { try await resumeOld(transaction.instanceID, old) }
                    catch { return await markRecovery(transaction, machine: &machine, journal: journal, reason: "old_activation_restart_failed") }
                }
                _ = try await persistTransition(transaction, machine: &machine, journal: journal, to: .ready(ready))
            }
            return RecoveryReport(transactionID: transaction.id, outcome: .ready, reason: "pre_switch_state_preserved", recoveredAt: Date())

        case .preflight, .deferred:
            if let ready = readyRelease(from: transaction, history: history) {
                _ = try await persistTransition(transaction, machine: &machine, journal: journal, to: .ready(ready))
            }
            return RecoveryReport(transactionID: transaction.id, outcome: .ready, reason: "preflight_preserved", recoveredAt: Date())

        case .ready:
            return RecoveryReport(transactionID: transaction.id, outcome: .ready, reason: "ready_preserved", recoveredAt: Date())

        default:
            guard current?.id == transaction.fromActivationID,
                  !pending.contains(where: { $0.details["operation"] == "activation.switch" }) else {
                return RecoveryReport(transactionID: transaction.id, outcome: .recoveryRequired, reason: "pre_switch_state_unknown", recoveredAt: Date())
            }
            let retryable = updateError("update.interrupted", "The transaction was interrupted before activation switching.", retryable: true)
            if machine.canTransition(to: .retryableError(retryable)) {
                _ = try await persistTransition(transaction, machine: &machine, journal: journal, to: .retryableError(retryable))
            }
            return RecoveryReport(transactionID: transaction.id, outcome: .ready, reason: "pre_switch_retryable", recoveredAt: Date())
        }
    }

    private func recoverPostSwitch(_ transaction: UpdateTransaction,
                                   machine: inout UpdateStateMachine,
                                   journal: any UpdateJournaling,
                                   target: ActivationID) async -> RecoveryReport {
        guard let handle = try? await supervisor.adopt(instanceID: transaction.instanceID),
              handle.activationID == target,
              handle.runtimeGenerationID == transaction.targetGenerationID,
              handle.dataGenerationID == transaction.targetDataGenerationID else {
            return await markRecovery(transaction, machine: &machine, journal: journal, reason: "process_identity_or_health_unconfirmed")
        }
        do {
            let report = try await observe(handle)
            guard report.coreReadyEvidenceSatisfied else {
                throw RecoveryRequiredError(reason: .manualIntervention("ready_evidence_missing"))
            }
            if case .restarting = machine.phase {
                _ = try await persistTransition(transaction, machine: &machine, journal: journal, to: .healthObserving(target))
            }
            _ = try await persistTransition(transaction, machine: &machine, journal: journal, to: .committed(target, .updated))
            return RecoveryReport(transactionID: transaction.id, outcome: .committed, reason: "health_observation_confirmed", recoveredAt: Date())
        } catch {
            guard let old = transaction.fromActivationID,
                  let data = transaction.targetDataGenerationID,
                  machine.canTransition(to: .rollingBack(RollbackPlan(oldActivationID: old,
                                                                      newActivationID: target,
                                                                      retainedDataGenerationID: data,
                                                                      backupID: transaction.backupID,
                                                                      reason: "recovery_health_failed"))) else {
                return await markRecovery(transaction, machine: &machine, journal: journal, reason: "rollback_plan_incomplete")
            }
            let plan = RollbackPlan(oldActivationID: old,
                                    newActivationID: target,
                                    retainedDataGenerationID: data,
                                    backupID: transaction.backupID,
                                    reason: "recovery_health_failed")
            do {
                _ = try await persistTransition(transaction, machine: &machine, journal: journal, to: .rollingBack(plan))
                let intent = try await journal.appendIntent(idempotencyKey: "activation.rollback",
                                                            phase: .rollingBack(plan),
                                                            expectedPhase: .rollingBack(plan),
                                                            expectedCurrentActivationID: target,
                                                            targetActivationID: old,
                                                            details: ["operation": "activation.switch", "direction": "rollback"])
                try await rollbackService.restore(instanceID: transaction.instanceID, plan: plan, wasRunning: transaction.wasRunningBeforeStop)
                _ = try await journal.appendResult(for: intent,
                                                   phase: .rollingBack(plan),
                                                   details: ["result": "restored_previous"])
                _ = try await persistTransition(transaction, machine: &machine, journal: journal, to: .committed(old, .restoredPrevious))
                return RecoveryReport(transactionID: transaction.id, outcome: .committed, reason: "restored_previous_activation", recoveredAt: Date())
            } catch {
                return await markRecovery(transaction, machine: &machine, journal: journal, reason: "rollback_failed")
            }
        }
    }

    private func recoverByRollback(_ transaction: UpdateTransaction,
                                   machine: inout UpdateStateMachine,
                                   journal: any UpdateJournaling,
                                   old: ActivationID,
                                   target: ActivationID,
                                   reason: String) async -> RecoveryReport {
        guard let data = transaction.targetDataGenerationID else {
            return await markRecovery(transaction, machine: &machine, journal: journal, reason: "rollback_plan_incomplete")
        }
        let plan = RollbackPlan(oldActivationID: old,
                                newActivationID: target,
                                retainedDataGenerationID: data,
                                backupID: transaction.backupID,
                                reason: reason)
        do {
            _ = try await persistTransition(transaction, machine: &machine, journal: journal, to: .rollingBack(plan))
            let intent = try await journal.appendIntent(idempotencyKey: "activation.rollback",
                                                        phase: .rollingBack(plan),
                                                        expectedPhase: .rollingBack(plan),
                                                        expectedCurrentActivationID: target,
                                                        targetActivationID: old,
                                                        details: ["operation": "activation.switch", "direction": "rollback"])
            try await rollbackService.restore(instanceID: transaction.instanceID, plan: plan, wasRunning: transaction.wasRunningBeforeStop)
            _ = try await journal.appendResult(for: intent,
                                               phase: .rollingBack(plan),
                                               details: ["result": "restored_previous"])
            _ = try await persistTransition(transaction, machine: &machine, journal: journal, to: .committed(old, .restoredPrevious))
            return RecoveryReport(transactionID: transaction.id, outcome: .committed, reason: "restored_previous_activation", recoveredAt: Date())
        } catch {
            return await markRecovery(transaction, machine: &machine, journal: journal, reason: "rollback_failed")
        }
    }

    private func markRecovery(_ transaction: UpdateTransaction,
                              machine: inout UpdateStateMachine,
                              journal: any UpdateJournaling,
                              reason: String) async -> RecoveryReport {
        let recoveryReason = RecoveryReason.manualIntervention(reason)
        if machine.canTransition(to: .recoveryRequired(recoveryReason)) {
            _ = try? await persistTransition(transaction, machine: &machine, journal: journal, to: .recoveryRequired(recoveryReason))
        }
        return RecoveryReport(transactionID: transaction.id,
                              outcome: .recoveryRequired,
                              reason: reason,
                              recoveredAt: Date())
    }

    @discardableResult
    private func persistTransition(_ transaction: UpdateTransaction,
                                   machine: inout UpdateStateMachine,
                                   journal: any UpdateJournaling,
                                   to phase: UpdatePhase) async throws -> UpdateTransaction {
        _ = try machine.transition(to: phase)
        let updated = transaction.recording(phase)
        try await journal.saveState(updated)
        _ = try await journal.recordPhase(phase, details: ["recovery": "true"])
        return updated
    }

    private func readyRelease(from transaction: UpdateTransaction, history: [UpdatePhase]) -> ResolvedRelease? {
        for phase in history.reversed() {
            if case .ready(let release) = phase { return release }
        }
        if case .ready(let release) = transaction.phase { return release }
        return nil
    }

    private func resumeOld(_ instanceID: InstanceID, _ activationID: ActivationID) async throws {
        guard let instance = try await instances.instance(id: instanceID) else { throw RecoveryRequiredError(reason: .switchOutcomeUnknown) }
        let source = try await verifiedUpdateSource(instance, generations: generations, supervisor: supervisor)
        guard let activation = source.activation, activation.id == activationID else { throw RecoveryRequiredError(reason: .switchOutcomeUnknown) }
        var process = source.handle
        if process == nil {
            let runtime = try await generations.runtime(id: activation.runtimeGenerationID)
            let data = try await generations.data(id: activation.dataGenerationID)
            let smoke = try await installer.smokeTest(runtime, dataGeneration: data)
            guard smoke.passed else { throw RecoveryRequiredError(reason: .rollbackFailed(reason: "old_smoke_failed")) }
            process = try await supervisor.start(instance: instance, activation: activation, options: launchOptions(for: instance))
        }
        guard let process, process.activationID == activationID else { throw RecoveryRequiredError(reason: .processIdentityLost) }
        let report = try await observe(process)
        guard report.coreReadyEvidenceSatisfied else { throw RecoveryRequiredError(reason: .rollbackFailed(reason: "old_health_failed")) }
    }

    private func observe(_ process: ProcessHandle) async throws -> HealthReport {
        let startup = try await evidence.evidence(for: process)
        guard let readyURL = startup.readyURL, let token = startup.startupToken else {
            throw RecoveryRequiredError(reason: .processIdentityLost)
        }
        return try await health.observe(handle: process, readyURL: readyURL, startupToken: token, timeout: .seconds(60))
    }

    private func launchOptions(for instance: Instance) -> LaunchOptions {
        let port: UInt16?
        if case .fixed(let value) = instance.portPolicy { port = value } else { port = nil }
        return LaunchOptions(requestedPort: port,
                             noOpen: true,
                             startupTimeout: .seconds(120),
                             additionalAllowedArguments: instance.launchArguments)
    }
}
