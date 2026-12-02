import Foundation
import DSHManagerCore

public enum RestoreExecutionOutcome: String, Sendable, Codable, Hashable {
    case committed
    case restoredPrevious
}

public struct RestoreExecutionReport: Sendable, Hashable {
    public let restore: RestoreReport
    public let outcome: RestoreExecutionOutcome
    public let resultingActivationID: ActivationID?
    public let previousActivationID: ActivationID?
    public let retainedDataGenerationID: DataGenerationID
    public let preRestoreBackupID: BackupID?

    public init(restore: RestoreReport,
                outcome: RestoreExecutionOutcome,
                resultingActivationID: ActivationID?,
                previousActivationID: ActivationID?,
                retainedDataGenerationID: DataGenerationID,
                preRestoreBackupID: BackupID?) {
        self.restore = restore
        self.outcome = outcome
        self.resultingActivationID = resultingActivationID
        self.previousActivationID = previousActivationID
        self.retainedDataGenerationID = retainedDataGenerationID
        self.preRestoreBackupID = preRestoreBackupID
    }
}

public actor RestoreCoordinator: BackupManaging {
    private let root: AbsolutePath
    private var busy: Set<InstanceID> = []
    private let backups: any BackupManaging
    private let backupCoordinator: BackupCoordinator
    private let instances: any InstanceStoring
    private let generations: any GenerationStoring
    private let supervisor: any ProcessSupervising
    private let installer: any DSHInstalling
    private let health: any HealthProbing
    private let evidence: any StartupEvidenceProviding
    private let switcher: ActivationSwitcher
    private let diskSpace: any DiskSpaceProviding
    private let sizing: any BackupSizing

    public init(root: AbsolutePath,
                backups: any BackupManaging,
                backupCoordinator: BackupCoordinator,
                instances: any InstanceStoring,
                generations: any GenerationStoring,
                supervisor: any ProcessSupervising,
                installer: any DSHInstalling,
                health: any HealthProbing,
                evidence: any StartupEvidenceProviding,
                switcher: ActivationSwitcher,
                diskSpace: any DiskSpaceProviding,
                sizing: any BackupSizing) {
        self.root = root
        self.backups = backups
        self.backupCoordinator = backupCoordinator
        self.instances = instances
        self.generations = generations
        self.supervisor = supervisor
        self.installer = installer
        self.health = health
        self.evidence = evidence
        self.switcher = switcher
        self.diskSpace = diskSpace
        self.sizing = sizing
    }

    public func create(instanceID: InstanceID, kind: BackupKind, scope: [BackupScope]) async throws -> Backup {
        try await backupCoordinator.create(instanceID: instanceID, kind: kind, scope: scope)
    }

    public func list(instanceID: InstanceID?) async throws -> [Backup] {
        try await backups.list(instanceID: instanceID)
    }

    public func verify(_ backupID: BackupID) async throws -> BackupManifest {
        try await backupCoordinator.verify(backupID)
    }

    public func delete(_ backupID: BackupID) async throws {
        try await backups.delete(backupID)
    }

    public func prune(policy: BackupRetentionPolicy, protectedIDs: Set<BackupID>) async throws -> PruneReport {
        try await backups.prune(policy: policy, protectedIDs: protectedIDs)
    }

    public func restore(_ backupID: BackupID, options: RestoreOptions) async throws -> RestoreReport {
        guard options.createNewDataGeneration else {
            throw restoreError("backup.overwrite_forbidden", "Restore requires a new data generation.")
        }
        let result = try await restore(backupID: backupID, targetInstanceID: options.targetInstanceID)
        guard result.outcome == .committed else {
            throw restoreError("restore.reverted", "恢复后的健康检查失败，已重新启动原有版本。恢复的数据副本已保留，世代 ID 为 \(result.retainedDataGenerationID.rawValue)。")
        }
        return result.restore
    }

    public func restore(backupID: BackupID,
                        targetInstanceID: InstanceID,
                        observationTimeout: Duration = .seconds(60)) async throws -> RestoreExecutionReport {
        guard busy.insert(targetInstanceID).inserted else {
            throw restoreError("restore.busy", "该实例正在恢复。")
        }
        defer { busy.remove(targetInstanceID) }
        guard try await instances.instance(id: targetInstanceID) != nil else {
            throw restoreError("restore.instance_not_found", "The restore target instance does not exist.")
        }
        try await requireStopped(targetInstanceID)
        _ = try await backupCoordinator.verify(backupID)
        guard let backup = try await backups.list(instanceID: nil).first(where: { $0.id == backupID }) else {
            throw restoreError("restore.backup_not_found", "The selected backup does not exist.")
        }
        guard backup.instanceID == targetInstanceID else {
            throw restoreError("restore.instance_mismatch", "The backup belongs to a different instance.")
        }
        let archived = try await StorageUpdateTransactionArchive(root: root).transactions(instanceID: targetInstanceID)
        for transaction in archived where transaction.restoredBackupID != nil && transaction.phase.isActive {
            let report = await reconcileInterrupted(transaction, explicitRestore: true)
            guard report.outcome != .recoveryRequired else {
                throw restoreError("restore.awaiting_reconciliation", report.reason ?? "请核对实例状态后重试。")
            }
        }
        let instance = try await requireInstance(targetInstanceID)
        let available = try await diskSpace.availableBytes(at: instance.dshHome)
        let estimate = try await sizing.estimatedBytes(instanceID: targetInstanceID, scope: BackupCoordinator.updateScope)
        let reserve = max(64 * 1024 * 1024, available / 10)
        guard available >= saturatingAdd(saturatingAdd(estimate, backup.totalBytes), reserve) else {
            throw restoreError("restore.insufficient_space", "There is not enough important-usage free space for restore.")
        }

        guard let oldActivation = try await generations.currentActivation(instanceID: targetInstanceID),
              oldActivation.id == instance.currentActivationID else {
            throw restoreError("restore.previous_activation_unavailable", "无法核实目标实例的原有版本，已保留当前数据。")
        }
        let preRestoreBackupID = try await backupCoordinator.createPreRestore(instanceID: targetInstanceID).id
        let restored = try await backups.restore(backupID,
                                                 options: RestoreOptions(targetInstanceID: targetInstanceID,
                                                                         createNewDataGeneration: true,
                                                                         requireSmokeTest: false))
        let data = try await generations.data(id: restored.dataGenerationID)
        let runtimeID = backup.sourceGenerationID ?? oldActivation.runtimeGenerationID
        let runtime = try await generations.runtime(id: runtimeID)
        guard runtime.instanceID == targetInstanceID else {
            throw restoreError("restore.runtime_instance_mismatch", "The retained runtime belongs to a different instance.")
        }
        let activationID = ActivationID(UUID().uuidString)
        let activation = try await generations.publishActivation(instanceID: targetInstanceID,
                                                                  runtimeGenerationID: runtime.id,
                                                                  dataGenerationID: data.id,
                                                                  id: activationID)
        let smoke = try await installer.smokeTest(runtime, dataGeneration: data)
        guard smoke.passed, smoke.generationID == runtime.id, smoke.dataGenerationID == data.id else {
            throw restoreError("restore.smoke_failed", "The restored data generation failed its smoke test.")
        }
        try await requireStopped(targetInstanceID)
        let id = UpdateTransactionID(UUID().uuidString)
        let directory = try transactionDirectory(instance.id, id)
        let phase = UpdatePhase.switching(old: oldActivation.id, new: activation.id)
        let transaction = UpdateTransaction(id: id, instanceID: instance.id, fromActivationID: oldActivation.id,
                                            wasRunningBeforeStop: false, target: runtime.release.prepared,
                                            targetGenerationID: runtime.id, targetDataGenerationID: data.id,
                                            targetActivationID: activation.id, phase: phase, backupID: preRestoreBackupID,
                                            restoredBackupID: backupID, journalPath: directory.appending("journal.jsonl")!,
                                            progress: TransactionProgress(currentStep: phase.serializedName, message: "恢复备份"),
                                            confirmation: nil, createdAt: Date(), updatedAt: Date(), completedAt: nil)
        let journal = StorageUpdateJournal(directory: directory, transactionID: id, instanceID: instance.id)
        // Durable intent precedes the pointer CAS, and stays visible until health or rollback is confirmed.
        try await journal.saveState(transaction)
        let outcome = try await switcher.switchTo(activation,
                                                  expectedCurrent: oldActivation.id,
                                                  instanceID: targetInstanceID,
                                                  expectedRevision: instance.revision)
        switch outcome {
        case .unknown:
            throw RecoveryRequiredError(reason: .switchOutcomeUnknown)
        case .unchanged:
            guard try await instances.instance(id: instance.id)?.currentActivationID == oldActivation.id else {
                throw RecoveryRequiredError(reason: .switchOutcomeUnknown)
            }
            try await journal.saveState(transaction.recording(.committed(oldActivation.id, .restoredPrevious)))
            throw restoreError("restore.switch_unchanged", "The restore activation switch did not change current.")
        case .switched(let updated):
            guard updated.currentActivationID == activation.id, updated.previousActivationID == oldActivation.id else {
                throw RecoveryRequiredError(reason: .switchOutcomeUnknown)
            }
        }

        let process: ProcessHandle
        do {
            process = try await supervisor.start(instance: instance,
                                                 activation: activation,
                                                 options: launchOptions(for: instance))
            guard process.activationID == activation.id,
                  process.runtimeGenerationID == runtime.id,
                  process.dataGenerationID == data.id else {
                throw RecoveryRequiredError(reason: .processIdentityLost)
            }
            let report = try await observe(process, timeout: observationTimeout)
            guard report.coreReadyEvidenceSatisfied else {
                throw RecoveryRequiredError(reason: .restoreInProgress)
            }
        } catch {
            let plan = RollbackPlan(oldActivationID: oldActivation.id, newActivationID: activation.id,
                                    retainedDataGenerationID: data.id, backupID: preRestoreBackupID, reason: "restore_health_failed")
            try await journal.saveState(transaction.recording(.rollingBack(plan)))
            let result = try await rollbackRestore(instance: instance,
                                             oldActivation: oldActivation,
                                             activation: activation,
                                             restored: restored,
                                             preRestoreBackupID: preRestoreBackupID,
                                             observationTimeout: observationTimeout)
            try await journal.saveState(transaction.recording(.committed(oldActivation.id, .restoredPrevious)))
            return result
        }
        try await journal.saveState(transaction.recording(.committed(activation.id, .updated)))
        let verified = RestoreReport(backupID: backupID, instanceID: targetInstanceID,
                                     dataGenerationID: data.id, activationID: activation.id,
                                     permissionsValidated: restored.permissionsValidated,
                                     versionReadable: smoke.versionPassed, smokePassed: smoke.passed,
                                     restoredAt: Date())
        return RestoreExecutionReport(restore: verified,
                                      outcome: .committed,
                                      resultingActivationID: activation.id,
                                      previousActivationID: oldActivation.id,
                                      retainedDataGenerationID: data.id,
                                      preRestoreBackupID: preRestoreBackupID)
    }

    private func rollbackRestore(instance: Instance,
                                 oldActivation: ActivationRecord,
                                 activation: ActivationRecord,
                                 restored: RestoreReport,
                                 preRestoreBackupID: BackupID?,
                                 observationTimeout: Duration) async throws -> RestoreExecutionReport {
        if let running = try await supervisor.adopt(instanceID: instance.id) {
            guard running.activationID == activation.id,
                  running.runtimeGenerationID == activation.runtimeGenerationID,
                  running.dataGenerationID == activation.dataGenerationID else {
                throw RecoveryRequiredError(reason: .processIdentityLost)
            }
            do {
                _ = try await supervisor.stop(instanceID: instance.id, policy: .graceful(timeout: .seconds(10)))
            } catch {
                throw RecoveryRequiredError(reason: .rollbackFailed(reason: "restore_process_stop_failed"))
            }
            if try await supervisor.adopt(instanceID: instance.id) != nil {
                throw RecoveryRequiredError(reason: .processIdentityLost)
            }
        }
        let currentInstance = try await requireInstance(instance.id)
        let outcome = try await switcher.restore(oldActivation,
                                                expectedCurrent: activation.id,
                                                instanceID: instance.id,
                                                expectedRevision: currentInstance.revision)
        guard case .switched = outcome else { throw RecoveryRequiredError(reason: .switchOutcomeUnknown) }
        let oldRuntime = try await generations.runtime(id: oldActivation.runtimeGenerationID)
        let oldData = try await generations.data(id: oldActivation.dataGenerationID)
        let smoke = try await installer.smokeTest(oldRuntime, dataGeneration: oldData)
        guard smoke.passed else { throw RecoveryRequiredError(reason: .rollbackFailed(reason: "restore_old_smoke_failed")) }
        let process = try await supervisor.start(instance: instance,
                                                 activation: oldActivation,
                                                 options: launchOptions(for: instance))
        guard process.activationID == oldActivation.id, process.runtimeGenerationID == oldRuntime.id,
              process.dataGenerationID == oldData.id else { throw RecoveryRequiredError(reason: .processIdentityLost) }
        let health = try await observe(process, timeout: observationTimeout)
        guard health.coreReadyEvidenceSatisfied else {
            throw RecoveryRequiredError(reason: .rollbackFailed(reason: "restore_old_health_failed"))
        }
        return RestoreExecutionReport(restore: restored,
                                      outcome: .restoredPrevious,
                                      resultingActivationID: oldActivation.id,
                                      previousActivationID: oldActivation.id,
                                      retainedDataGenerationID: restored.dataGenerationID,
                                      preRestoreBackupID: preRestoreBackupID)
    }

    private func transactionDirectory(_ instance: InstanceID, _ transaction: UpdateTransactionID) throws -> AbsolutePath {
        guard let directory = root.appending("instances")?.appending(instance.rawValue)?.appending("updates")?.appending(transaction.rawValue) else {
            throw RecoveryRequiredError(reason: .manifestMismatch)
        }
        return directory
    }

    func reconcile(_ transaction: UpdateTransaction) async -> RecoveryReport {
        guard busy.insert(transaction.instanceID).inserted else {
            return RecoveryReport(transactionID: transaction.id, outcome: .recoveryRequired,
                                  reason: "实例恢复仍在执行。", recoveredAt: Date())
        }
        defer { busy.remove(transaction.instanceID) }
        return await reconcileInterrupted(transaction)
    }

    private func reconcileInterrupted(_ listed: UpdateTransaction, explicitRestore: Bool = false) async -> RecoveryReport {
        func report(_ outcome: RecoveryOutcome, _ reason: String, preservedStopped: InstanceID? = nil) -> RecoveryReport {
            RecoveryReport(transactionID: listed.id, outcome: outcome, reason: reason, recoveredAt: Date(), preservedStoppedInstanceID: preservedStopped)
        }
        do {
            let directory = try transactionDirectory(listed.instanceID, listed.id)
            let journal = StorageUpdateJournal(directory: directory, transactionID: listed.id, instanceID: listed.instanceID)
            guard let transaction = try await journal.loadState(), transaction.id == listed.id,
                  transaction.instanceID == listed.instanceID, transaction.restoredBackupID != nil else {
                return report(.recoveryRequired, "备份恢复记录无法核实。")
            }
            // A concurrent archive scan can predate completion by the live restore.
            if case .committed = transaction.phase { return report(.committed, "恢复记录已完成。") }
            let instance = try await requireInstance(transaction.instanceID)
            guard let oldID = transaction.fromActivationID, let targetID = transaction.targetActivationID,
                  targetID != oldID, let current = try await generations.currentActivation(instanceID: instance.id),
                  current.instanceID == instance.id else {
                return report(.recoveryRequired, "无法读取备份恢复涉及的世代，请检查实例并导出诊断。")
            }
            if current.id != oldID && current.id != targetID {
                // Only a fresh confirmed restore may supersede an interrupted intent on a verified third activation.
                guard explicitRestore, current.id == instance.currentActivationID else {
                    return report(.recoveryRequired, "当前指针与中断的备份恢复不符。请核对当前版本、停止实例并在维护页重新确认恢复。")
                }
                try await requireStopped(instance.id)
                let runtime = try await generations.runtime(id: current.runtimeGenerationID)
                let data = try await generations.data(id: current.dataGenerationID)
                guard runtime.instanceID == instance.id, data.instanceID == instance.id else {
                    return report(.recoveryRequired, "无法验证当前运行时或数据的归属。")
                }
                try await journal.saveState(transaction.recording(.idle, message: "由用户重新确认的备份恢复取代"))
                return report(.ready, "已保留当前世代，按新确认继续。")
            }
            let running = try await supervisor.adopt(instanceID: instance.id)
            if let running {
                guard running.activationID == current.id, running.runtimeGenerationID == current.runtimeGenerationID,
                      running.dataGenerationID == current.dataGenerationID, running.instanceID == instance.id else {
                    return report(.recoveryRequired, "恢复中断，现有进程与当前指针不一致。请确认任务后停止该实例并重新检查。")
                }
            }
            let rollingBack: Bool
            switch transaction.phase {
            case .rollingBack: rollingBack = true
            case .switching: rollingBack = false
            default: return report(.recoveryRequired, "备份恢复阶段无法核实，已保留备份与两个世代。")
            }
            let kind: CommitKind
            let finalID: ActivationID
            if current.id == targetID {
                guard current.runtimeGenerationID == transaction.targetGenerationID,
                      current.dataGenerationID == transaction.targetDataGenerationID else {
                    return report(.recoveryRequired, "恢复目标与记录的数据或运行时世代不符。")
                }
                var healthy = false
                if !rollingBack, let running, instance.currentActivationID == targetID, instance.previousActivationID == oldID {
                    do { healthy = try await observe(running, timeout: .seconds(60)).coreReadyEvidenceSatisfied }
                    catch is CancellationError { throw CancellationError() }
                    catch { healthy = false }
                }
                if healthy {
                    kind = .updated
                    finalID = targetID
                } else {
                    let plan = RollbackPlan(oldActivationID: oldID, newActivationID: targetID,
                                            retainedDataGenerationID: current.dataGenerationID,
                                            backupID: transaction.backupID, reason: "interrupted_backup_restore")
                    try await journal.saveState(transaction.recording(.rollingBack(plan)))
                    let rollback = UpdateRollback(generations: generations, instances: instances, switcher: switcher,
                                                  supervisor: supervisor, installer: installer, health: health, evidence: evidence)
                    // The confirmed restore began with a stopped instance.
                    try await rollback.restore(instanceID: instance.id, plan: plan, wasRunning: false)
                    kind = .restoredPrevious
                    finalID = oldID
                }
            } else {
                if let running {
                    guard try await observe(running, timeout: .seconds(60)).coreReadyEvidenceSatisfied else {
                        return report(.recoveryRequired, "原有版本的进程尚未通过健康检查。请停止实例后重新检查。")
                    }
                }
                if rollingBack && (instance.currentActivationID != oldID || instance.previousActivationID != targetID) {
                    // Repair a crash between the current rename and the previous link/instance metadata writes.
                    guard instance.currentActivationID == targetID || instance.currentActivationID == oldID else {
                        return report(.recoveryRequired, "恢复指针与实例记录不符，已保留数据。")
                    }
                    try await generations.finishInterruptedRollback(current, replaced: targetID, revision: instance.revision)
                }
                kind = .restoredPrevious
                finalID = oldID
            }
            guard try await generations.currentActivation(instanceID: instance.id)?.id == finalID,
                  try await instances.instance(id: instance.id)?.currentActivationID == finalID else {
                return report(.recoveryRequired, "恢复指针与实例记录尚未一致。请重新检查。")
            }
            let preserveStopped = kind == .restoredPrevious && (current.id == targetID || running == nil)
            try await journal.saveState(transaction.recording(.committed(finalID, kind)))
            return report(.committed, kind == .updated ? "已核实恢复后服务健康。" : "已保留原有版本与恢复的数据副本。",
                          preservedStopped: preserveStopped ? instance.id : nil)
        } catch {
            return report(.recoveryRequired, "备份恢复中断，尚无法核实指针、进程或健康状态。请检查实例和钥匙串后重新检查。")
        }
    }

    private func requireStopped(_ id: InstanceID) async throws {
        guard try await supervisor.adopt(instanceID: id) == nil else {
            throw restoreError("restore.instance_running", "请先在「实例」页确认任务已结束并停止目标实例，再恢复备份。")
        }
    }

    private func observe(_ process: ProcessHandle, timeout: Duration) async throws -> HealthReport {
        let startup = try await evidence.evidence(for: process)
        guard let readyURL = startup.readyURL, let token = startup.startupToken else {
            throw RecoveryRequiredError(reason: .processIdentityLost)
        }
        return try await health.observe(handle: process, readyURL: readyURL, startupToken: token, timeout: timeout)
    }

    private func requireInstance(_ id: InstanceID) async throws -> Instance {
        guard let instance = try await instances.instance(id: id) else {
            throw restoreError("restore.instance_not_found", "The restore target instance does not exist.")
        }
        return instance
    }

    private func launchOptions(for instance: Instance) -> LaunchOptions {
        let port: UInt16?
        if case .fixed(let value) = instance.portPolicy { port = value } else { port = nil }
        return LaunchOptions(requestedPort: port,
                             noOpen: true,
                             startupTimeout: .seconds(120),
                             additionalAllowedArguments: instance.launchArguments)
    }

    private func saturatingAdd(_ lhs: Int64, _ rhs: Int64) -> Int64 {
        lhs > Int64.max - rhs ? Int64.max : lhs + rhs
    }

    private func restoreError(_ code: String, _ message: String) -> BackupError {
        BackupError(code: code,
                    message: message,
                    diagnosticContext: DiagnosticContext(operation: "restore.coordinate", errorCategory: "backup"),
                    isRetryable: false,
                    userImpact: "The current activation was not overwritten in place.",
                    recoveryActions: [.retry, .restoreBackup, .exportDiagnostics, .manualRecovery])
    }
}
