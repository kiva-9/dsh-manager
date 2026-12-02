import Foundation
import DSHManagerCore
import DSHManagerStorage

public actor UpdateCoordinator: UpdateCoordinating {
    private struct Session {
        var machine: UpdateStateMachine
        var transactionID: UpdateTransactionID?
        var nodeIdentity: NodeRuntimeIdentity?
    }

    private let root: AbsolutePath
    private let registry: any DSHManagerCore.RegistryClient
    private let node: any NodeRuntimeManaging
    private let installer: any DSHInstalling
    private let instances: any InstanceStoring
    private let generations: any GenerationStoring
    private let supervisor: any ProcessSupervising
    private let health: any HealthProbing
    private let evidence: any StartupEvidenceProviding
    private let backupCoordinator: BackupCoordinator
    private let diskSpace: any DiskSpaceProviding
    private let sizing: any BackupSizing
    private let portChecking: any UpdatePortChecking
    private let journalFactory: UpdateJournalFactory
    private let archive: any UpdateTransactionArchiving
    private let recoveryService: (any TransactionRecoveryServicing)?
    private let preparer: DataGenerationPreparer
    private let switcher: ActivationSwitcher
    private let rollbackService: UpdateRollback
    private let historicalInstaller: HistoricalActivationInstaller

    private var sessions: [InstanceID: Session] = [:]
    private var transactions: [UpdateTransactionID: UpdateTransaction] = [:]
    private var journals: [UpdateTransactionID: any UpdateJournaling] = [:]
    private var inFlight: Set<InstanceID> = []

    public init(root: AbsolutePath,
                registry: any DSHManagerCore.RegistryClient,
                node: any NodeRuntimeManaging,
                installer: any DSHInstalling,
                instances: any InstanceStoring,
                generations: any GenerationStoring,
                supervisor: any ProcessSupervising,
                health: any HealthProbing,
                evidence: any StartupEvidenceProviding,
                backups: any BackupManaging,
                diskSpace: any DiskSpaceProviding,
                sizing: any BackupSizing,
                portChecking: any UpdatePortChecking,
                journalFactory: @escaping UpdateJournalFactory = storageJournalFactory,
                archive: (any UpdateTransactionArchiving)? = nil,
                recoveryService: (any TransactionRecoveryServicing)? = nil) {
        self.root = root
        self.registry = registry
        self.node = node
        self.installer = installer
        self.instances = instances
        self.generations = generations
        self.supervisor = supervisor
        self.health = health
        self.evidence = evidence
        let transactionArchive = archive ?? StorageUpdateTransactionArchive(root: root)
        self.archive = transactionArchive
        self.backupCoordinator = BackupCoordinator(backups: backups,
                                                   instances: instances,
                                                   supervisor: supervisor,
                                                   diskSpace: diskSpace,
                                                   sizing: sizing,
                                                   archive: transactionArchive)
        self.diskSpace = diskSpace
        self.sizing = sizing
        self.portChecking = portChecking
        self.journalFactory = journalFactory
        self.preparer = DataGenerationPreparer(generations: generations)
        let activationSwitcher = ActivationSwitcher(generations: generations, instances: instances)
        let rollbackService = UpdateRollback(generations: generations,
                                             instances: instances,
                                             switcher: activationSwitcher,
                                             supervisor: supervisor,
                                             installer: installer,
                                             health: health,
                                             evidence: evidence)
        self.switcher = activationSwitcher
        self.rollbackService = rollbackService
        self.recoveryService = recoveryService ?? RecoveryCoordinator(
            archive: transactionArchive,
            journalFactory: journalFactory,
            instances: instances,
            generations: generations,
            supervisor: supervisor,
            backups: backups,
            installer: installer,
            health: health,
            evidence: evidence,
            switcher: activationSwitcher,
            rollbackService: rollbackService
        )
        self.historicalInstaller = HistoricalActivationInstaller(registry: registry, generations: generations)
    }

    public func check(instanceID: InstanceID, channel: SourceChannel, forceRefresh: Bool) async throws -> UpdateAvailability {
        try begin(instanceID)
        defer { inFlight.remove(instanceID) }
        try await restoreLatestActive(instanceID)
        _ = try await requireInstance(instanceID)
        if let session = sessions[instanceID], let id = session.transactionID,
           let transaction = transactions[id] {
            if transaction.phase.serializedName == "RETRYABLE_ERROR" {
                _ = try await transition(instanceID: instanceID, to: .idle, completedAt: Date())
                sessions[instanceID]?.transactionID = nil
            } else {
                let candidate = try await registry.resolve(channel, packageName: transaction.target.candidate.packageName, forceRefresh: forceRefresh)
                let current = try await currentRelease(instanceID: instanceID)
                let currentActivationID = try await generations.currentActivation(instanceID: instanceID)?.id
                return UpdateAvailability(instanceID: instanceID,
                                          currentActivationID: currentActivationID,
                                          candidate: candidate,
                                          updateAvailable: current == nil || candidate.version != current?.prepared.candidate.version,
                                          checkedAt: Date())
            }
        }
        // No transaction owns this check. Re-evaluate the channel even after an earlier check.
        var session = Session(machine: UpdateStateMachine())
        _ = try session.machine.transition(to: .checking)
        sessions[instanceID] = session
        let candidate = try await registry.resolve(channel,
                                                   packageName: RegistryConfiguration.dshPackageName,
                                                   forceRefresh: forceRefresh)
        let current = try await currentRelease(instanceID: instanceID)
        let available = current == nil || candidate.version != current?.prepared.candidate.version ||
            candidate.registry.integrity != current?.prepared.candidate.registry.integrity
        if available {
            _ = try session.machine.transition(to: .updateAvailable(candidate))
        } else {
            _ = try session.machine.transition(to: .idle)
        }
        sessions[instanceID] = session
        let currentActivationID = try await generations.currentActivation(instanceID: instanceID)?.id
        return UpdateAvailability(instanceID: instanceID,
                                  currentActivationID: currentActivationID,
                                  candidate: candidate,
                                  updateAvailable: available,
                                  checkedAt: Date())
    }

    public func prepare(instanceID: InstanceID, target: RegistryCandidate) async throws -> UpdateTransaction {
        try begin(instanceID)
        defer { inFlight.remove(instanceID) }
        try await restoreLatestActive(instanceID)
        let instance = try await requireInstance(instanceID)
        if let transactionID = sessions[instanceID]?.transactionID, let existing = transactions[transactionID] {
            if case .ready = existing.phase {
                guard existing.target.candidate.describesSameRelease(as: target) else {
                    throw UpdateOperationError(code: "update.target_changed", message: "The prepared target differs from the READY transaction.")
                }
                return existing
            }
            throw UpdateOperationError(code: UpdateCode.transactionActive, message: "An update transaction is already active.")
        }
        var session = sessions[instanceID] ?? Session(machine: UpdateStateMachine())
        if session.machine.phase.serializedName == "IDLE" || session.machine.phase.serializedName == "RETRYABLE_ERROR" {
            session = Session(machine: UpdateStateMachine())
            _ = try session.machine.transition(to: .checking)
            _ = try session.machine.transition(to: .updateAvailable(target))
        } else if case .updateAvailable(let current) = session.machine.phase {
            guard current == target else {
                throw UpdateOperationError(code: "update.target_changed", message: "The prepared target differs from the checked candidate.")
            }
        } else if session.machine.phase.serializedName == "CHECKING" {
            _ = try session.machine.transition(to: .updateAvailable(target))
        } else {
            throw UpdateOperationError(code: UpdateCode.invalidPhase, message: "The update session is not ready for preparation.")
        }
        sessions[instanceID] = session
        _ = try session.machine.transition(to: .downloading(target))
        sessions[instanceID] = session

        let prepared: PreparedRelease
        do {
            let release = try await node.selectNode(for: target.engines, policy: .latestCompatible)
            let identity = try await node.ensureInstalled(release)
            session.nodeIdentity = identity
            prepared = try await installer.prepare(candidate: target, node: identity, progress: { _ in })
            _ = try session.machine.transition(to: .verifying(target))
            sessions[instanceID] = session
        } catch {
            await recordRetryableIfPossible(instanceID: instanceID, error: error)
            throw error
        }

        let transactionID = UpdateTransactionID(UUID().uuidString)
        let directory = transactionDirectory(instanceID, transactionID)
        var transaction = makeTransaction(id: transactionID,
                                          instance: instance,
                                          from: try await generations.currentActivation(instanceID: instanceID)?.id,
                                          target: prepared,
                                          phase: .verifying(target),
                                          journalDirectory: directory)
        transactions[transactionID] = transaction
        journals[transactionID] = journalFactory(transactionID, instanceID, directory)
        sessions[instanceID]?.transactionID = transactionID
        try await persist(transaction)

        do {
            _ = try await transition(instanceID: instanceID, to: .stagingInstall(prepared))
            let journal = try requireJournal(transactionID)
            let intent = try await journal.appendIntent(idempotencyKey: "installer.stage",
                                                        phase: .stagingInstall(prepared),
                                                        expectedPhase: .verifying(target),
                                                        expectedCurrentActivationID: transaction.fromActivationID,
                                                        targetActivationID: nil,
                                                        details: ["operation": "installer.stage"])
            let staged: StagedInstall
            do {
                guard let identity = sessions[instanceID]?.nodeIdentity else {
                    throw UpdateOperationError(code: "update.node_identity_missing", message: "The prepared Node identity is unavailable.")
                }
                staged = try await installer.stage(prepared: prepared, node: identity, progress: { _ in })
                _ = try await journal.appendResult(for: intent,
                                                   phase: .stagingInstall(prepared),
                                                   details: ["result": staged.cacheKey.rawValue])
            } catch {
                _ = try? await journal.appendResult(for: intent,
                                                    phase: .stagingInstall(prepared),
                                                    details: ["errorCode": (error as? DSHManagerError)?.code ?? "operation.failed"])
                throw error
            }
            let publishIntent = try await journal.appendIntent(idempotencyKey: "installer.publish",
                                                               phase: .stagingInstall(prepared),
                                                               expectedPhase: .stagingInstall(prepared),
                                                               expectedCurrentActivationID: transaction.fromActivationID,
                                                               targetActivationID: nil,
                                                               details: ["operation": "installer.publish"])
            let runtime = try await installer.publish(staged)
            _ = try await journal.appendResult(for: publishIntent,
                                               phase: .stagingInstall(prepared),
                                               details: ["result": runtime.id.rawValue])
            let expected = prepared.recordingScriptApprovals
            guard runtime.release.prepared == expected, runtime.release == staged.resolvedRelease,
                  runtime.instanceID == instanceID else {
                throw UpdateOperationError(code: "update.published_release_mismatch", message: "The published generation does not match the prepared release.")
            }
            transaction = updating(transaction, targetGenerationID: runtime.id)
            transactions[transactionID] = transaction
            let temporaryDataID = DataGenerationID(UUID().uuidString)
            let temporaryData = try await generations.createTemporaryData(instanceID: instanceID, id: temporaryDataID)
            let smokeIntent = try await journal.appendIntent(idempotencyKey: "installer.smoke.temporary",
                                                            phase: .stagingInstall(prepared),
                                                            expectedPhase: .stagingInstall(prepared),
                                                            expectedCurrentActivationID: transaction.fromActivationID,
                                                            targetActivationID: nil,
                                                            details: ["operation": "installer.smoke.temporary"])
            let smoke = try await installer.smokeTest(runtime, dataGeneration: temporaryData)
            guard smoke.passed, smoke.generationID == runtime.id, smoke.dataGenerationID == temporaryData.id else {
                _ = try? await journal.appendResult(for: smokeIntent,
                                                    phase: .stagingInstall(prepared),
                                                    details: ["errorCode": UpdateCode.smokeFailed])
                throw UpdateOperationError(code: UpdateCode.smokeFailed, message: "The staged runtime failed its temporary-data smoke test.")
            }
            _ = try await journal.appendResult(for: smokeIntent,
                                               phase: .stagingInstall(prepared),
                                               details: ["result": "passed"])
            try? await generations.deleteData(temporaryData.id)
            _ = try await transition(instanceID: instanceID, to: .ready(runtime.release))
            return try requireTransaction(transactionID)
        } catch {
            await recordRetryableIfPossible(instanceID: instanceID, error: error)
            throw error
        }
    }

    public func install(_ transactionID: UpdateTransactionID, confirmation: InstallConfirmation) async throws -> UpdateTransaction {
        try await restoreTransactionIfNeeded(transactionID)
        guard let instanceID = transactions[transactionID]?.instanceID else {
            throw UpdateOperationError(code: UpdateCode.transactionNotFound, message: "The update transaction does not exist.")
        }
        try begin(instanceID)
        defer { inFlight.remove(instanceID) }
        let transaction = try requireTransaction(transactionID)
        let resolved: ResolvedRelease
        if case .ready(let release) = transaction.phase {
            resolved = release
        } else if case .deferred = transaction.phase,
                  let release = readyReleaseFromHistory(transactionID) {
            resolved = release
        } else {
            throw UpdateOperationError(code: UpdateCode.invalidPhase, message: "Only a READY or DEFERRED transaction can be installed.")
        }
        return try await performInstall(transaction, resolved: resolved, confirmation: confirmation)
    }

    private func performInstall(_ initial: UpdateTransaction,
                                resolved: ResolvedRelease,
                                historicalTarget: HistoricalActivationTarget? = nil,
                                confirmation: InstallConfirmation) async throws -> UpdateTransaction {
        var transaction = initial
        let instanceID = transaction.instanceID
        let instance = try await requireInstance(instanceID)
        let source = try await verifiedUpdateSource(instance, generations: generations, supervisor: supervisor)
        guard source.activation?.id == transaction.fromActivationID else {
            try await retirePreparation(transaction)
            throw UpdateOperationError(code: "update.source_changed", message: "当前激活已改变，请重新准备更新。")
        }
        transaction = updating(transaction, confirmation: confirmation)
        transactions[transaction.id] = transaction
        _ = try await transition(instanceID: instanceID, to: .preflight(resolved))
        if !(await targetRuntimeMatches(transaction, resolved: resolved)) {
            _ = try await transition(instanceID: instanceID, to: .deferred(.compatibility))
            return try requireTransaction(transaction.id)
        }

        let handle = source.handle
        let processRunning = handle != nil
        let estimate = try await sizing.estimatedBytes(instanceID: instanceID, scope: BackupCoordinator.updateScope)
        let availableBytes = try await diskSpace.availableBytes(at: root)
        let reserve = max(64 * 1024 * 1024, availableBytes / 10)
        let requiredBytes = saturatingAdd(saturatingMultiply(estimate, 2), reserve)
        let portAvailable = processRunning ? true : await portChecking.isAvailable(instance)
        let context = UpdatePreflightContext(instance: instance,
                                             target: resolved,
                                             expectedRevision: instance.revision,
                                             confirmation: confirmation,
                                             taskEvidence: .unsupported(observedAt: Date()),
                                             processRunning: processRunning,
                                             portAvailable: portAvailable,
                                             availableBytes: availableBytes,
                                             requiredBytes: requiredBytes)
        switch UpdatePreflight().evaluate(context) {
        case .deferred(let reason):
            _ = try await transition(instanceID: instanceID, to: .deferred(reason))
            return try requireTransaction(transaction.id)
        case .approved:
            break
        }

        let latest = try await requireInstance(instanceID)
        let beforeStop: (activation: ActivationRecord?, handle: ProcessHandle?)
        do {
            beforeStop = try await verifiedUpdateSource(latest, generations: generations, supervisor: supervisor)
        } catch {
            _ = try await transition(instanceID: instanceID, to: .ready(resolved))
            throw error
        }
        guard beforeStop.activation?.id == transaction.fromActivationID else {
            try await retirePreparation(transaction)
            throw UpdateOperationError(code: "update.source_changed", message: "预检期间当前激活已改变，请重新准备更新。")
        }
        guard latest.revision == instance.revision, beforeStop.handle == handle else {
            _ = try await transition(instanceID: instanceID, to: .ready(resolved))
            throw UpdateOperationError(code: "update.preflight_changed", message: "预检期间实例或运行进程已改变，请重新确认。")
        }
        let stopRequest = StopRequest(reason: .update, requestedAt: Date(), gracePeriod: .seconds(10))
        transaction = updating(transaction, wasRunningBeforeStop: processRunning)
        transactions[transaction.id] = transaction
        _ = try await transition(instanceID: instanceID, to: .stopping(stopRequest))

        do {
            if let handle {
                do {
                    _ = try await supervisor.stop(handle: handle, policy: .graceful(timeout: .seconds(10)))
                } catch {
                    throw updateError(UpdateCode.stopTimeout,
                                      "The instance did not stop within the 10-second graceful grace period.",
                                      operation: "update.stop",
                                      actions: [.restartInstance, .exportDiagnostics, .manualRecovery])
                }
                if await supervisor.handle(for: instanceID) != nil {
                    throw updateError(UpdateCode.stopTimeout,
                                      "The instance still has a managed process after the graceful stop.",
                                      operation: "update.stop",
                                      actions: [.restartInstance, .manualRecovery])
                }
            }

            if processRunning, !(await portChecking.isAvailable(instance)) {
                throw UpdateOperationError(code: "update.port_in_use", message: "The configured port is still occupied after stopping the instance.")
            }
            let journal = try requireJournal(transaction.id)
            let backupAttempts = try await journal.entries().filter { $0.idempotencyKey == "backup.create" || $0.idempotencyKey.hasPrefix("backup.create.") }
            let previousAttempts = backupAttempts.filter { $0.kind == .intent }
            let finishedKeys = Set(backupAttempts.filter { $0.kind == .result }.map(\.idempotencyKey))
            guard previousAttempts.allSatisfy({ finishedKeys.contains($0.idempotencyKey) }) else {
                return try await markRecovery(transaction.id, reason: .manualIntervention("unconfirmed_backup_attempt"))
            }
            let backupKey = previousAttempts.isEmpty ? "backup.create" : "backup.create.\(previousAttempts.count + 1)"
            let backupIntent = try await journal.appendIntent(idempotencyKey: backupKey,
                                                              phase: .stopping(stopRequest),
                                                              expectedPhase: .stopping(stopRequest),
                                                              expectedCurrentActivationID: transaction.fromActivationID,
                                                              targetActivationID: nil,
                                                              details: ["operation": "backup.create"])
            let backup: Backup
            do {
                backup = try await backupCoordinator.createPreUpdate(transactionID: transaction.id, instanceID: instanceID)
                let manifest = try await backupCoordinator.verify(backup.id)
                guard backup.state == .complete,
                      backup.credentialsEncrypted,
                      manifest.permissionsValidated,
                      manifest.manifestHash == backup.manifestHash else {
                    throw UpdateOperationError(code: UpdateCode.backupInvalid, message: "The pre-update backup is not valid.")
                }
                _ = try await journal.appendResult(for: backupIntent,
                                                   phase: .stopping(stopRequest),
                                                   details: ["result": backup.id.rawValue])
            } catch {
                _ = try? await journal.appendResult(for: backupIntent,
                                                    phase: .stopping(stopRequest),
                                                    details: ["errorCode": (error as? DSHManagerError)?.code ?? "backup.failed"])
                throw error
            }
            transaction = updating(transaction, backupID: backup.id)
            transactions[transaction.id] = transaction
            _ = try await transition(instanceID: instanceID, to: .backingUp(backup.id))

            guard let oldActivationID = transaction.fromActivationID,
                  let oldActivation = try await generations.currentActivation(instanceID: instanceID),
                  oldActivation.id == oldActivationID else {
                throw UpdateOperationError(code: "update.current_activation_missing", message: "The update has no valid current activation.")
            }
            let oldData = try await generations.data(id: oldActivation.dataGenerationID)
            let historical: HistoricalActivationTarget?
            if let selected = transaction.historicalActivationID {
                if let historicalTarget, historicalTarget.activation.id == selected {
                    historical = historicalTarget
                } else {
                    historical = try await historicalInstaller.resolve(selected)
                }
                guard historical?.runtime.id == transaction.targetGenerationID else {
                    throw UpdateOperationError(code: "update.historical_generation_invalid", message: "Historical runtime identity changed.")
                }
            } else {
                historical = nil
            }
            let newDataID = historical?.data.id ?? DataGenerationID(UUID().uuidString)
            let newActivationID = historical?.activation.id ?? ActivationID(UUID().uuidString)
            transaction = updating(transaction,
                                       targetDataGenerationID: newDataID,
                                       targetActivationID: newActivationID)
            transactions[transaction.id] = transaction
            _ = try await transition(instanceID: instanceID, to: .preparingData(old: oldData.id, new: newDataID))
            let prepared: PreparedActivation
            if let historical {
                prepared = PreparedActivation(runtime: historical.runtime, data: historical.data, activation: historical.activation)
            } else {
                prepared = try await preparer.prepare(instanceID: instanceID,
                                                      runtimeGenerationID: resolvedTargetGeneration(transaction),
                                                      sourceDataGenerationID: oldData.id,
                                                      newDataGenerationID: newDataID,
                                                      activationID: newActivationID)
            }
            _ = try await transition(instanceID: instanceID, to: .smokeTesting(prepared.activation.id))
            let smoke = try await installer.smokeTest(prepared.runtime, dataGeneration: prepared.data)
            guard smoke.passed, smoke.generationID == prepared.runtime.id, smoke.dataGenerationID == prepared.data.id else {
                throw UpdateOperationError(code: UpdateCode.smokeFailed, message: "The candidate activation failed its smoke test.")
            }
            return try await finishSwitch(transaction, prepared: prepared, instance: instance)
        } catch {
            if (error as? UpdateError)?.code == UpdateCode.stopTimeout {
                throw error
            }
            do {
                _ = try await transition(instanceID: instanceID, to: .ready(resolved))
                if transaction.wasRunningBeforeStop == true {
                    try await resumeOldActivation(transaction)
                }
            } catch let recovery as RecoveryRequiredError {
                throw recovery
            } catch {
                throw error
            }
            throw error
        }
    }

    private func finishSwitch(_ transaction: UpdateTransaction,
                              prepared: PreparedActivation,
                              instance: Instance) async throws -> UpdateTransaction {
        let instanceID = transaction.instanceID
        guard let oldActivationID = transaction.fromActivationID else {
            throw UpdateOperationError(code: "update.current_activation_missing", message: "The update has no previous activation.")
        }
        _ = try await transition(instanceID: instanceID, to: .switching(old: oldActivationID, new: prepared.activation.id))
        let journal = try requireJournal(transaction.id)
        let intent = try await journal.appendIntent(idempotencyKey: "activation.switch",
                                                    phase: .switching(old: oldActivationID, new: prepared.activation.id),
                                                    expectedPhase: .smokeTesting(prepared.activation.id),
                                                    expectedCurrentActivationID: oldActivationID,
                                                    targetActivationID: prepared.activation.id,
                                                    details: ["operation": "activation.switch"])
        let outcome: ActivationSwitchOutcome
        do {
            outcome = try await switcher.switchTo(prepared.activation,
                                                  expectedCurrent: oldActivationID,
                                                  instanceID: instanceID,
                                                  expectedRevision: instance.revision)
        } catch {
            _ = try? await journal.appendResult(for: intent,
                                                phase: .switching(old: oldActivationID, new: prepared.activation.id),
                                                details: ["errorCode": "activation.switch_failed"])
            return try await markRecovery(transaction.id, reason: .switchOutcomeUnknown)
        }
        switch outcome {
        case .unknown:
            _ = try? await journal.appendResult(for: intent,
                                                phase: .switching(old: oldActivationID, new: prepared.activation.id),
                                                details: ["errorCode": "activation.switch_outcome_unknown"])
            return try await markRecovery(transaction.id, reason: .switchOutcomeUnknown)
        case .unchanged:
            _ = try await journal.appendResult(for: intent,
                                               phase: .switching(old: oldActivationID, new: prepared.activation.id),
                                               details: ["result": "unchanged"])
            return try await rollbackAfterSwitch(transaction,
                                                 reason: "activation_switch_unchanged",
                                                 instance: instance)
        case .switched:
            _ = try await journal.appendResult(for: intent,
                                               phase: .switching(old: oldActivationID, new: prepared.activation.id),
                                               details: ["result": "switched"])
        }

        do {
            _ = try await transition(instanceID: instanceID, to: .restarting(prepared.activation.id))
            let process = try await supervisor.start(instance: instance,
                                                     activation: prepared.activation,
                                                     options: launchOptions(for: instance))
            guard process.activationID == prepared.activation.id,
                  process.runtimeGenerationID == prepared.runtime.id,
                  process.dataGenerationID == prepared.data.id else {
                throw UpdateOperationError(code: UpdateCode.processIdentityLost, message: "The new process identity does not match the candidate activation.")
            }
            _ = try await transition(instanceID: instanceID, to: .healthObserving(prepared.activation.id))
            let report = try await observe(process)
            guard report.coreReadyEvidenceSatisfied else {
                throw UpdateOperationError(code: UpdateCode.healthFailed, message: "The new activation did not produce current ready-log and 303 Cookie evidence.")
            }
            _ = try await transition(instanceID: instanceID,
                               to: .committed(prepared.activation.id, .updated),
                               completedAt: Date())
            return try requireTransaction(transaction.id)
        } catch {
            return try await rollbackAfterSwitch(transaction,
                                                 reason: (error as? DSHManagerError)?.code ?? "post_switch_failed",
                                                 instance: instance)
        }
    }

    private func rollbackAfterSwitch(_ transaction: UpdateTransaction,
                                     reason: String,
                                     instance: Instance) async throws -> UpdateTransaction {
        guard let oldActivationID = transaction.fromActivationID,
              let newActivationID = transaction.targetActivationID,
              let dataGenerationID = transaction.targetDataGenerationID else {
            return try await markRecovery(transaction.id, reason: .manualIntervention("rollback_plan_incomplete"))
        }
        let plan = RollbackPlan(oldActivationID: oldActivationID,
                                newActivationID: newActivationID,
                                retainedDataGenerationID: dataGenerationID,
                                backupID: transaction.backupID,
                                reason: reason)
        if case .rollingBack = transactions[transaction.id]?.phase {
            // Continue an already journaled rollback without entering the phase twice.
        } else {
            _ = try await transition(instanceID: transaction.instanceID, to: .rollingBack(plan))
        }
        _ = instance
        do {
            let journal = try requireJournal(transaction.id)
            let entries = try await journal.entries()
            let idempotencyKey = "activation.rollback"
            if entries.contains(where: { $0.kind == .result && $0.idempotencyKey == idempotencyKey }) {
                _ = try await transition(instanceID: transaction.instanceID,
                                         to: .committed(oldActivationID, .restoredPrevious),
                                         completedAt: Date())
                return try requireTransaction(transaction.id)
            }
            if entries.contains(where: { $0.kind == .intent && $0.idempotencyKey == idempotencyKey }) {
                throw RecoveryRequiredError(reason: .rollbackInProgress)
            }
            let intent = try await journal.appendIntent(idempotencyKey: idempotencyKey,
                                                        phase: .rollingBack(plan),
                                                        expectedPhase: .rollingBack(plan),
                                                        expectedCurrentActivationID: newActivationID,
                                                        targetActivationID: oldActivationID,
                                                        details: ["operation": "activation.switch", "direction": "rollback"])
            try await rollbackService.restore(instanceID: transaction.instanceID, plan: plan,
                                              wasRunning: transaction.wasRunningBeforeStop)
            _ = try await journal.appendResult(for: intent,
                                               phase: .rollingBack(plan),
                                               details: ["result": "restored_previous"])
            _ = try await transition(instanceID: transaction.instanceID,
                                     to: .committed(oldActivationID, .restoredPrevious),
                                     completedAt: Date())
            return try requireTransaction(transaction.id)
        } catch {
            return try await markRecovery(transaction.id,
                                          reason: .rollbackFailed(reason: reason))
        }
    }

    private func markRecovery(_ transactionID: UpdateTransactionID,
                              reason: RecoveryReason) async throws -> UpdateTransaction {
        guard let transaction = transactions[transactionID] else {
            throw UpdateOperationError(code: UpdateCode.transactionNotFound, message: "The update transaction does not exist.")
        }
        _ = try await transition(instanceID: transaction.instanceID, to: .recoveryRequired(reason))
        return try requireTransaction(transactionID)
    }

    private func resumeOldActivation(_ transaction: UpdateTransaction) async throws {
        guard let oldActivationID = transaction.fromActivationID else { return }
        let instance = try await requireInstance(transaction.instanceID)
        let source = try await verifiedUpdateSource(instance, generations: generations, supervisor: supervisor)
        guard let oldActivation = source.activation, oldActivation.id == oldActivationID else {
            throw RecoveryRequiredError(reason: .switchOutcomeUnknown)
        }
        var process = source.handle
        if process == nil {
            let runtime = try await generations.runtime(id: oldActivation.runtimeGenerationID)
            let data = try await generations.data(id: oldActivation.dataGenerationID)
            let smoke = try await installer.smokeTest(runtime, dataGeneration: data)
            guard smoke.passed else {
                throw RecoveryRequiredError(reason: .rollbackFailed(reason: "old_smoke_failed_before_switch"))
            }
            process = try await supervisor.start(instance: instance,
                                                 activation: oldActivation,
                                                 options: launchOptions(for: instance))
        }
        guard let process, process.activationID == oldActivation.id else {
            throw RecoveryRequiredError(reason: .processIdentityLost)
        }
        let report = try await observe(process)
        guard report.coreReadyEvidenceSatisfied else {
            throw RecoveryRequiredError(reason: .rollbackFailed(reason: "old_health_failed_before_switch"))
        }
    }

    private func observe(_ process: ProcessHandle) async throws -> HealthReport {
        let startup = try await evidence.evidence(for: process)
        guard let readyURL = startup.readyURL, let token = startup.startupToken else {
            throw UpdateOperationError(code: UpdateCode.healthFailed, message: "Current-launch ready evidence is unavailable.")
        }
        return try await health.observe(handle: process,
                                        readyURL: readyURL,
                                        startupToken: token,
                                        timeout: .seconds(60))
    }

    public func cancel(_ transactionID: UpdateTransactionID) async throws -> UpdateTransaction {
        try await restoreTransactionIfNeeded(transactionID)
        guard let instanceID = transactions[transactionID]?.instanceID else {
            throw UpdateOperationError(code: UpdateCode.transactionNotFound, message: "The update transaction does not exist.")
        }
        try begin(instanceID)
        defer { inFlight.remove(instanceID) }
        let transaction = try requireTransaction(transactionID)
        switch transaction.phase {
        case .ready:
            _ = try await transition(instanceID: instanceID, to: .idle, completedAt: Date())
        case .preflight, .deferred:
            if let release = readyReleaseFromHistory(transactionID) {
                _ = try await transition(instanceID: instanceID, to: .ready(release))
            }
        case .stopping, .backingUp, .preparingData, .smokeTesting:
            if let release = readyReleaseFromHistory(transactionID) {
                _ = try await transition(instanceID: instanceID, to: .ready(release))
                if transaction.wasRunningBeforeStop == true {
                    try await resumeOldActivation(transaction)
                }
            }
        case .switching, .restarting, .healthObserving:
            return try await rollbackAfterSwitch(transaction, reason: "user_cancelled", instance: try await requireInstance(instanceID))
        default:
            throw UpdateOperationError(code: UpdateCode.invalidPhase, message: "The transaction cannot be cancelled from its current phase.")
        }
        return try requireTransaction(transactionID)
    }

    public func rollback(_ transactionID: UpdateTransactionID, mode: RollbackMode) async throws -> UpdateTransaction {
        try await restoreTransactionIfNeeded(transactionID)
        guard let instanceID = transactions[transactionID]?.instanceID else {
            throw UpdateOperationError(code: UpdateCode.transactionNotFound, message: "The update transaction does not exist.")
        }
        try begin(instanceID)
        defer { inFlight.remove(instanceID) }
        let transaction = try requireTransaction(transactionID)
        switch transaction.phase {
        case .switching, .restarting, .healthObserving, .rollingBack:
            return try await rollbackAfterSwitch(transaction,
                                                 reason: mode == .automaticAfterFailure ? "automatic_after_failure" : "explicit_user_request",
                                                 instance: try await requireInstance(instanceID))
        default:
            throw UpdateOperationError(code: UpdateCode.invalidPhase,
                                       message: "Rollback is only available after activation switching begins; use historical activation for committed versions.")
        }
    }

    public func activateHistorical(_ activationID: ActivationID, confirmation: InstallConfirmation) async throws -> UpdateTransaction {
        let selected = try await generations.activation(id: activationID)
        try begin(selected.instanceID)
        defer { inFlight.remove(selected.instanceID) }
        try await restoreLatestActive(selected.instanceID)
        if let activeID = sessions[selected.instanceID]?.transactionID,
           let pending = transactions[activeID], pending.phase.isActive || pending.phase.serializedName == "RECOVERY_REQUIRED" {
            throw UpdateOperationError(code: UpdateCode.transactionActive, message: "Resolve the current transaction before selecting a historical activation.")
        }
        let target = try await historicalInstaller.resolve(activationID)
        guard let instance = try await instances.instance(id: target.activation.instanceID) else {
            throw UpdateOperationError(code: UpdateCode.transactionNotFound, message: "The historical instance does not exist.")
        }
        guard let current = try await generations.currentActivation(instanceID: instance.id), current.id != activationID else {
            throw UpdateOperationError(code: UpdateCode.invalidPhase, message: "The selected historical activation is already current.")
        }
        let prepared = target.runtime.release.prepared
        let machine = UpdateStateMachine(restoring: .ready(target.runtime.release), history: [])
        let transactionID = UpdateTransactionID(UUID().uuidString)
        let directory = transactionDirectory(instance.id, transactionID)
        var transaction = makeTransaction(id: transactionID,
                                          instance: instance,
                                          from: current.id,
                                          historicalActivationID: activationID,
                                          target: prepared,
                                          phase: .ready(target.runtime.release),
                                          journalDirectory: directory)
        transaction = updating(transaction,
                                   targetGenerationID: target.runtime.id,
                                   confirmation: confirmation)
        transactions[transactionID] = transaction
        journals[transactionID] = journalFactory(transactionID, instance.id, directory)
        sessions[instance.id] = Session(machine: machine, transactionID: transactionID)
        try await persist(transaction)
        _ = try await journals[transactionID]?.recordPhase(.ready(target.runtime.release), details: [:])
        return try await performInstall(transaction, resolved: target.runtime.release, historicalTarget: target, confirmation: confirmation)
    }

    public func history(instanceID: InstanceID?) async throws -> [UpdateTransaction] {
        var merged = transactions
        for persisted in try await archive.transactions(instanceID: instanceID) where merged[persisted.id] == nil {
            merged[persisted.id] = persisted
        }
        return merged.values
            .filter { instanceID == nil || $0.instanceID == instanceID }
            .sorted { $0.createdAt < $1.createdAt }
    }

    public func phaseHistory(for transactionID: UpdateTransactionID) -> [UpdatePhase] {
        guard let instanceID = transactions[transactionID]?.instanceID else { return [] }
        return sessions[instanceID]?.machine.history ?? []
    }

    public func journalEntries(for transactionID: UpdateTransactionID) async throws -> [JournalEntry] {
        try await restoreTransactionIfNeeded(transactionID)
        return try await journals[transactionID]?.entries() ?? []
    }

    public func recoverInterruptedTransactions() async throws -> [RecoveryReport] {
        if let recoveryService { return try await recoveryService.recoverInterruptedTransactions() }
        let active = try await archive.activeTransactions()
        return active.map {
            RecoveryReport(transactionID: $0.id,
                           outcome: .recoveryRequired,
                           reason: "recovery_service_unavailable",
                           recoveredAt: Date())
        }
    }

    private func restoreLatestActive(_ instanceID: InstanceID) async throws {
        if let id = sessions[instanceID]?.transactionID, let current = transactions[id] {
            switch current.phase {
            case .committed, .idle: sessions[instanceID] = nil
            default:
                try await retireStalePreparation(current)
                if sessions[instanceID] != nil { return }
            }
        }
        let active = try await archive.transactions(instanceID: instanceID).filter {
            $0.phase.isActive || $0.phase.serializedName == "RECOVERY_REQUIRED"
        }
        guard let latest = active.max(by: { $0.updatedAt < $1.updatedAt }) else { return }
        try await restoreTransaction(latest)
        try await retireStalePreparation(latest)
    }

    private func retireStalePreparation(_ transaction: UpdateTransaction) async throws {
        switch transaction.phase {
        case .ready, .deferred: break
        default: return
        }
        let instance = try await requireInstance(transaction.instanceID)
        let source = try await verifiedUpdateSource(instance, generations: generations, supervisor: supervisor)
        guard source.activation?.id != transaction.fromActivationID else { return }
        try await retirePreparation(transaction)
    }

    private func retirePreparation(_ transaction: UpdateTransaction) async throws {
        _ = try await transition(instanceID: transaction.instanceID, to: .idle, completedAt: Date())
        sessions[transaction.instanceID] = nil
    }

    private func restoreTransactionIfNeeded(_ transactionID: UpdateTransactionID) async throws {
        if transactions[transactionID] != nil { return }
        guard let persisted = try await archive.transaction(id: transactionID) else { return }
        try await restoreTransaction(persisted)
    }

    private func restoreTransaction(_ transaction: UpdateTransaction) async throws {
        guard transaction.restoredBackupID == nil else {
            throw UpdateOperationError(code: UpdateCode.transactionActive, message: "请在维护页重新检查正在执行的备份恢复。")
        }
        if let currentID = sessions[transaction.instanceID]?.transactionID,
           currentID != transaction.id,
           transactions[currentID]?.phase.isActive == true {
            throw UpdateOperationError(code: UpdateCode.transactionActive,
                                       message: "Another update transaction is already active for this instance.")
        }
        let directory = AbsolutePath(transaction.journalPath.url.deletingLastPathComponent().path)!
        let journal = journalFactory(transaction.id, transaction.instanceID, directory)
        let entries = try await journal.entries()
        let history = entries.filter { $0.kind == .phase }.compactMap(\.phase)
        let machine = UpdateStateMachine(restoring: transaction.phase, history: history)
        transactions[transaction.id] = transaction
        journals[transaction.id] = journal
        sessions[transaction.instanceID] = Session(machine: machine, transactionID: transaction.id)
    }

    private func transactionPhaseHistory(_ transactionID: UpdateTransactionID) -> [UpdatePhase] {
        guard let instanceID = transactions[transactionID]?.instanceID else { return [] }
        return sessions[instanceID]?.machine.history ?? []
    }

    private func readyReleaseFromHistory(_ transactionID: UpdateTransactionID) -> ResolvedRelease? {
        for phase in transactionPhaseHistory(transactionID).reversed() {
            if case .ready(let release) = phase { return release }
        }
        return nil
    }

    @discardableResult
    private func transition(instanceID: InstanceID,
                            to next: UpdatePhase,
                            completedAt: Date? = nil) async throws -> UpdateTransaction? {
        guard var session = sessions[instanceID] else {
            throw UpdateOperationError(code: UpdateCode.invalidPhase, message: "The update session is missing.")
        }
        let previous = session.machine.phase
        _ = try session.machine.transition(to: next)
        sessions[instanceID] = session
        guard let transactionID = session.transactionID,
              var transaction = transactions[transactionID] else {
            return nil
        }
        transaction = updating(transaction, phase: next, completedAt: completedAt)
        transactions[transactionID] = transaction
        try await persist(transaction)
        _ = try await journals[transactionID]?.recordPhase(next, details: ["phaseFrom": previous.serializedName])
        return transaction
    }

    private func persist(_ transaction: UpdateTransaction) async throws {
        guard let journal = journals[transaction.id] else {
            throw UpdateOperationError(code: "update.journal_missing", message: "The transaction journal is missing.")
        }
        try await journal.saveState(transaction)
    }

    private func updating(_ transaction: UpdateTransaction,
                          wasRunningBeforeStop: Bool? = nil,
                          phase: UpdatePhase? = nil,
                          targetGenerationID: RuntimeGenerationID? = nil,
                          targetDataGenerationID: DataGenerationID? = nil,
                          targetActivationID: ActivationID? = nil,
                          backupID: BackupID? = nil,
                          confirmation: InstallConfirmation? = nil,
                          completedAt: Date? = nil) -> UpdateTransaction {
        UpdateTransaction(id: transaction.id,
                          instanceID: transaction.instanceID,
                          fromActivationID: transaction.fromActivationID,
                          historicalActivationID: transaction.historicalActivationID,
                          wasRunningBeforeStop: wasRunningBeforeStop ?? transaction.wasRunningBeforeStop,
                          target: transaction.target,
                          targetGenerationID: targetGenerationID ?? transaction.targetGenerationID,
                          targetDataGenerationID: targetDataGenerationID ?? transaction.targetDataGenerationID,
                          targetActivationID: targetActivationID ?? transaction.targetActivationID,
                          phase: phase ?? transaction.phase,
                          backupID: backupID ?? transaction.backupID,
                          restoredBackupID: transaction.restoredBackupID,
                          journalPath: transaction.journalPath,
                          progress: TransactionProgress(currentStep: (phase ?? transaction.phase).serializedName),
                          confirmation: confirmation ?? transaction.confirmation,
                          createdAt: transaction.createdAt,
                          updatedAt: Date(),
                          completedAt: completedAt ?? transaction.completedAt)
    }

    private func makeTransaction(id: UpdateTransactionID,
                                 instance: Instance,
                                 from: ActivationID?,
                                 historicalActivationID: ActivationID? = nil,
                                 target: PreparedRelease,
                                 phase: UpdatePhase,
                                 journalDirectory: AbsolutePath) -> UpdateTransaction {
        UpdateTransaction(id: id,
                          instanceID: instance.id,
                          fromActivationID: from,
                          historicalActivationID: historicalActivationID,
                          target: target,
                          targetGenerationID: nil,
                          targetDataGenerationID: nil,
                          targetActivationID: nil,
                          phase: phase,
                          backupID: nil,
                          journalPath: journalDirectory.appending("journal.json") ?? journalDirectory,
                          progress: TransactionProgress(currentStep: phase.serializedName),
                          confirmation: nil,
                          createdAt: Date(),
                          updatedAt: Date(),
                          completedAt: nil)
    }

    private func requireTransaction(_ id: UpdateTransactionID) throws -> UpdateTransaction {
        guard let transaction = transactions[id] else {
            throw UpdateOperationError(code: UpdateCode.transactionNotFound, message: "The update transaction does not exist.")
        }
        return transaction
    }

    private func requireJournal(_ id: UpdateTransactionID) throws -> any UpdateJournaling {
        guard let journal = journals[id] else {
            throw UpdateOperationError(code: "update.journal_missing", message: "The transaction journal is missing.")
        }
        return journal
    }

    private func requireInstance(_ id: InstanceID) async throws -> Instance {
        guard let instance = try await instances.instance(id: id) else {
            throw UpdateOperationError(code: UpdateCode.transactionNotFound, message: "The instance does not exist.")
        }
        return instance
    }

    private func begin(_ instanceID: InstanceID) throws {
        guard inFlight.insert(instanceID).inserted else {
            throw UpdateOperationError(code: UpdateCode.transactionActive,
                                       message: "Another operation is already active for this instance.")
        }
    }

    private func targetRuntimeMatches(_ transaction: UpdateTransaction, resolved: ResolvedRelease) async -> Bool {
        guard let id = transaction.targetGenerationID,
              let runtime = try? await generations.runtime(id: id) else { return false }
        let prepared = resolved.prepared
        let validState: Bool
        switch runtime.state {
        case .verified, .active, .retained: validState = true
        case .staging, .quarantined: validState = false
        }
        let osMatches = runtime.node.os == prepared.candidate.platform.os ||
            (runtime.node.os == "macos" && prepared.candidate.platform.os == "darwin")
        return validState &&
            runtime.instanceID == transaction.instanceID &&
            runtime.release == resolved &&
            runtime.installKey == resolved.installKey &&
            runtime.node.version == prepared.lockfile.nodeVersion &&
            runtime.node.abi == prepared.lockfile.nodeABI &&
            osMatches &&
            prepared.candidate.platform.architectures.contains(runtime.node.arch)
    }

    private func readyRelease(_ transaction: UpdateTransaction) throws -> ResolvedRelease {
        guard case .ready(let release) = transaction.phase else {
            throw UpdateOperationError(code: UpdateCode.invalidPhase, message: "The transaction is not READY.")
        }
        return release
    }

    private func resolvedTargetGeneration(_ transaction: UpdateTransaction) throws -> RuntimeGenerationID {
        guard let id = transaction.targetGenerationID else {
            throw UpdateOperationError(code: UpdateCode.generationNotFound, message: "The target runtime generation is missing.")
        }
        return id
    }

    private func currentRelease(instanceID: InstanceID) async throws -> ResolvedRelease? {
        guard let activation = try await generations.currentActivation(instanceID: instanceID) else { return nil }
        return try await generations.runtime(id: activation.runtimeGenerationID).release
    }

    private func transactionDirectory(_ instanceID: InstanceID,
                                      _ transactionID: UpdateTransactionID) -> AbsolutePath {
        let instances = root.appending("instances") ?? root
        let instance = instances.appending(instanceID.rawValue) ?? instances
        let updates = instance.appending("updates") ?? instance
        return updates.appending(transactionID.rawValue) ?? updates
    }

    private func launchOptions(for instance: Instance) -> LaunchOptions {
        let port: UInt16?
        if case .fixed(let value) = instance.portPolicy { port = value } else { port = nil }
        return LaunchOptions(requestedPort: port,
                             noOpen: true,
                             startupTimeout: .seconds(120),
                             additionalAllowedArguments: instance.launchArguments)
    }

    private func saturatingMultiply(_ value: Int64, _ factor: Int64) -> Int64 {
        value > Int64.max / factor ? Int64.max : value * factor
    }

    private func saturatingAdd(_ lhs: Int64, _ rhs: Int64) -> Int64 {
        lhs > Int64.max - rhs ? Int64.max : lhs + rhs
    }

    private func recordRetryableIfPossible(instanceID: InstanceID, error: Error) async {
        guard let session = sessions[instanceID] else { return }
        let code = (error as? DSHManagerError)?.code ?? "operation.failed"
        let retryable = updateError(code, error.localizedDescription, retryable: true)
        if session.machine.canTransition(to: .retryableError(retryable)) {
            _ = try? await transition(instanceID: instanceID, to: .retryableError(retryable))
        }
    }
}
