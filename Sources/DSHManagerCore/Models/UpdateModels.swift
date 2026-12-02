import Foundation

public enum UpdatePhase: Sendable, Codable, Hashable {
    case idle
    case checking
    case updateAvailable(RegistryCandidate)
    case downloading(RegistryCandidate)
    case verifying(RegistryCandidate)
    case stagingInstall(PreparedRelease)
    case ready(ResolvedRelease)
    case preflight(ResolvedRelease)
    case deferred(DeferReason)
    case stopping(StopRequest)
    case backingUp(BackupID)
    case preparingData(old: DataGenerationID, new: DataGenerationID)
    case smokeTesting(ActivationID)
    case switching(old: ActivationID?, new: ActivationID)
    case restarting(ActivationID)
    case healthObserving(ActivationID)
    case committed(ActivationID, CommitKind)
    case rollingBack(RollbackPlan)
    case retryableError(UpdateError)
    case recoveryRequired(RecoveryReason)
}

public enum CommitKind: String, Sendable, Codable, Hashable {
    case updated
    case restoredPrevious
}

public enum DeferReason: Sendable, Codable, Hashable {
    case taskStateUnknown
    case insufficientSpace(requiredBytes: Int64, availableBytes: Int64)
    case permissionDenied
    case compatibility
    case lockContention
    case instanceRunning
    case backupUnavailable
    case confirmationRequired
}

public enum RecoveryReason: Sendable, Codable, Hashable {
    case switchOutcomeUnknown
    case rollbackFailed(reason: String)
    case manifestMismatch
    case processIdentityLost
    case backupInvalid
    case restoreInProgress
    case rollbackInProgress
    case manualIntervention(String)
}

public struct RollbackPlan: Sendable, Codable, Hashable {
    public let oldActivationID: ActivationID
    public let newActivationID: ActivationID
    public let retainedDataGenerationID: DataGenerationID
    public let backupID: BackupID?
    public let reason: String

    public init(oldActivationID: ActivationID,
                newActivationID: ActivationID,
                retainedDataGenerationID: DataGenerationID,
                backupID: BackupID?,
                reason: String) {
        self.oldActivationID = oldActivationID
        self.newActivationID = newActivationID
        self.retainedDataGenerationID = retainedDataGenerationID
        self.backupID = backupID
        self.reason = reason
    }
}

public struct TransactionProgress: Sendable, Codable, Hashable {
    public let currentStep: String
    public let processedBytes: Int64?
    public let totalBytes: Int64?
    public let isIndeterminate: Bool
    public let message: String

    public init(currentStep: String,
                processedBytes: Int64? = nil,
                totalBytes: Int64? = nil,
                isIndeterminate: Bool = true,
                message: String = "") {
        self.currentStep = currentStep
        self.processedBytes = processedBytes
        self.totalBytes = totalBytes
        self.isIndeterminate = isIndeterminate
        self.message = message
    }

    public var fractionCompleted: Double? {
        guard !isIndeterminate, let processedBytes, let totalBytes, totalBytes > 0,
              processedBytes >= 0, processedBytes <= totalBytes else { return nil }
        return Double(processedBytes) / Double(totalBytes)
    }
}

public struct InstallConfirmation: Sendable, Codable, Hashable {
    public let confirmsStopInstance: Bool
    public let acknowledgesTaskStateUnknown: Bool
    public let acknowledgesDataMigration: Bool
    public let acknowledgesRollbackLimits: Bool
    public let confirmedAt: Date

    public init(confirmsStopInstance: Bool,
                acknowledgesTaskStateUnknown: Bool,
                acknowledgesDataMigration: Bool,
                acknowledgesRollbackLimits: Bool,
                confirmedAt: Date) {
        self.confirmsStopInstance = confirmsStopInstance
        self.acknowledgesTaskStateUnknown = acknowledgesTaskStateUnknown
        self.acknowledgesDataMigration = acknowledgesDataMigration
        self.acknowledgesRollbackLimits = acknowledgesRollbackLimits
        self.confirmedAt = confirmedAt
    }

    public var canActivate: Bool {
        confirmsStopInstance && acknowledgesTaskStateUnknown && acknowledgesDataMigration && acknowledgesRollbackLimits
    }
}

public struct UpdateTransaction: Sendable, Codable, Hashable, Identifiable {
    public let id: UpdateTransactionID
    public let instanceID: InstanceID
    public let fromActivationID: ActivationID?
    public let wasRunningBeforeStop: Bool?
    public let historicalActivationID: ActivationID?
    public let target: PreparedRelease
    public let targetGenerationID: RuntimeGenerationID?
    public let targetDataGenerationID: DataGenerationID?
    public let targetActivationID: ActivationID?
    public private(set) var phase: UpdatePhase
    public let backupID: BackupID?
    public let restoredBackupID: BackupID?
    public let journalPath: AbsolutePath
    public private(set) var progress: TransactionProgress
    public let confirmation: InstallConfirmation?
    public let createdAt: Date
    public private(set) var updatedAt: Date
    public private(set) var completedAt: Date?

    public init(id: UpdateTransactionID,
                instanceID: InstanceID,
                fromActivationID: ActivationID?,
                historicalActivationID: ActivationID? = nil,
                wasRunningBeforeStop: Bool? = nil,
                target: PreparedRelease,
                targetGenerationID: RuntimeGenerationID?,
                targetDataGenerationID: DataGenerationID?,
                targetActivationID: ActivationID?,
                phase: UpdatePhase,
                backupID: BackupID?,
                restoredBackupID: BackupID? = nil,
                journalPath: AbsolutePath,
                progress: TransactionProgress,
                confirmation: InstallConfirmation?,
                createdAt: Date,
                updatedAt: Date,
                completedAt: Date?) {
        self.id = id
        self.instanceID = instanceID
        self.fromActivationID = fromActivationID
        self.wasRunningBeforeStop = wasRunningBeforeStop
        self.historicalActivationID = historicalActivationID
        self.target = target
        self.targetGenerationID = targetGenerationID
        self.targetDataGenerationID = targetDataGenerationID
        self.targetActivationID = targetActivationID
        self.phase = phase
        self.backupID = backupID
        self.restoredBackupID = restoredBackupID
        self.journalPath = journalPath
        self.progress = progress
        self.confirmation = confirmation
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.completedAt = completedAt
    }

    public func recording(_ phase: UpdatePhase, message: String = "", at date: Date = Date()) -> Self {
        var updated = self
        updated.phase = phase
        updated.progress = TransactionProgress(currentStep: phase.serializedName, message: message)
        updated.updatedAt = date
        if case .committed = phase { updated.completedAt = date }
        return updated
    }
}

public struct UpdateAvailability: Sendable, Codable, Hashable {
    public let instanceID: InstanceID
    public let currentActivationID: ActivationID?
    public let candidate: RegistryCandidate
    public let updateAvailable: Bool
    public let checkedAt: Date

    public init(instanceID: InstanceID,
                currentActivationID: ActivationID?,
                candidate: RegistryCandidate,
                updateAvailable: Bool,
                checkedAt: Date) {
        self.instanceID = instanceID
        self.currentActivationID = currentActivationID
        self.candidate = candidate
        self.updateAvailable = updateAvailable
        self.checkedAt = checkedAt
    }
}

public enum UpdateOutcome: String, Sendable, Codable, Hashable {
    case committed
    case restoredPrevious
    case failed
    case deferred
}

public struct UpdateHistoryEntry: Sendable, Codable, Hashable {
    public let transaction: UpdateTransaction
    public let outcome: UpdateOutcome
    public let resultingActivationID: ActivationID?
    public let recordedAt: Date

    public init(transaction: UpdateTransaction, outcome: UpdateOutcome, resultingActivationID: ActivationID?, recordedAt: Date) {
        self.transaction = transaction
        self.outcome = outcome
        self.resultingActivationID = resultingActivationID
        self.recordedAt = recordedAt
    }
}

public struct UpdateEvent: Sendable, Codable, Hashable {
    public let transactionID: UpdateTransactionID
    public let phase: UpdatePhase
    public let progress: TransactionProgress
    public let userReadableStatus: String
    public let diagnosticReference: String?
    public let occurredAt: Date

    public init(transactionID: UpdateTransactionID,
                phase: UpdatePhase,
                progress: TransactionProgress,
                userReadableStatus: String,
                diagnosticReference: String?,
                occurredAt: Date) {
        self.transactionID = transactionID
        self.phase = phase
        self.progress = progress
        self.userReadableStatus = userReadableStatus
        self.diagnosticReference = diagnosticReference
        self.occurredAt = occurredAt
    }
}

public enum BackupKind: Sendable, Codable, Hashable {
    case manual
    case preUpdate(UpdateTransactionID)
    case preRestore
}

public enum BackupScope: String, Sendable, Codable, Hashable, CaseIterable {
    case dshHome
    case agentsHome
    case profile
    case sessions
    case storages
    case attachments
    case credentials
    case environment
    case managerMetadata
}

public enum BackupState: String, Sendable, Codable, Hashable {
    case creating
    case verifying
    case complete
    case failed
    case restoring
}

public struct Backup: Sendable, Codable, Hashable, Identifiable {
    public let id: BackupID
    public let instanceID: InstanceID
    public let kind: BackupKind
    public let sourceGenerationID: RuntimeGenerationID?
    public let scope: [BackupScope]
    public let manifestPath: AbsolutePath
    public let manifestHash: String
    public let totalBytes: Int64
    public let credentialsEncrypted: Bool
    public let state: BackupState
    public let createdAt: Date
    public let expiresAt: Date?

    public init(id: BackupID,
                instanceID: InstanceID,
                kind: BackupKind,
                sourceGenerationID: RuntimeGenerationID?,
                scope: [BackupScope],
                manifestPath: AbsolutePath,
                manifestHash: String,
                totalBytes: Int64,
                credentialsEncrypted: Bool,
                state: BackupState,
                createdAt: Date,
                expiresAt: Date?) {
        self.id = id
        self.instanceID = instanceID
        self.kind = kind
        self.sourceGenerationID = sourceGenerationID
        self.scope = scope
        self.manifestPath = manifestPath
        self.manifestHash = manifestHash
        self.totalBytes = totalBytes
        self.credentialsEncrypted = credentialsEncrypted
        self.state = state
        self.createdAt = createdAt
        self.expiresAt = expiresAt
    }
}

public struct BackupManifest: Sendable, Codable, Hashable {
    public let backupID: BackupID
    public let manifestHash: String
    public let fileCount: Int
    public let totalBytes: Int64
    public let credentialsEncrypted: Bool
    public let permissionsValidated: Bool
    public let verifiedAt: Date

    public init(backupID: BackupID,
                manifestHash: String,
                fileCount: Int,
                totalBytes: Int64,
                credentialsEncrypted: Bool,
                permissionsValidated: Bool,
                verifiedAt: Date) {
        self.backupID = backupID
        self.manifestHash = manifestHash
        self.fileCount = fileCount
        self.totalBytes = totalBytes
        self.credentialsEncrypted = credentialsEncrypted
        self.permissionsValidated = permissionsValidated
        self.verifiedAt = verifiedAt
    }
}

public struct RestoreOptions: Sendable, Codable, Hashable {
    public let targetInstanceID: InstanceID
    public let createNewDataGeneration: Bool
    public let requireSmokeTest: Bool

    public init(targetInstanceID: InstanceID, createNewDataGeneration: Bool = true, requireSmokeTest: Bool = true) {
        self.targetInstanceID = targetInstanceID
        self.createNewDataGeneration = createNewDataGeneration
        self.requireSmokeTest = requireSmokeTest
    }
}

public struct RestoreReport: Sendable, Codable, Hashable {
    public let backupID: BackupID
    public let instanceID: InstanceID
    public let dataGenerationID: DataGenerationID
    public let activationID: ActivationID?
    public let permissionsValidated: Bool
    public let versionReadable: Bool
    public let smokePassed: Bool
    public let restoredAt: Date

    public init(backupID: BackupID,
                instanceID: InstanceID,
                dataGenerationID: DataGenerationID,
                activationID: ActivationID?,
                permissionsValidated: Bool,
                versionReadable: Bool,
                smokePassed: Bool,
                restoredAt: Date) {
        self.backupID = backupID
        self.instanceID = instanceID
        self.dataGenerationID = dataGenerationID
        self.activationID = activationID
        self.permissionsValidated = permissionsValidated
        self.versionReadable = versionReadable
        self.smokePassed = smokePassed
        self.restoredAt = restoredAt
    }
}

public struct BackupRetentionPolicy: Sendable, Codable, Hashable {
    public let minimumBackupCount: Int
    public let maximumBackupCount: Int?
    public let maximumAge: Duration?
    public let protectCurrentAndPrevious: Bool

    public init(minimumBackupCount: Int,
                maximumBackupCount: Int? = nil,
                maximumAge: Duration? = nil,
                protectCurrentAndPrevious: Bool = true) {
        self.minimumBackupCount = minimumBackupCount
        self.maximumBackupCount = maximumBackupCount
        self.maximumAge = maximumAge
        self.protectCurrentAndPrevious = protectCurrentAndPrevious
    }
}

public struct PruneReport: Sendable, Codable, Hashable {
    public let removedRuntimeGenerationIDs: [RuntimeGenerationID]
    public let removedDataGenerationIDs: [DataGenerationID]
    public let removedBackupIDs: [BackupID]
    public let reclaimedBytes: Int64?

    public init(removedRuntimeGenerationIDs: [RuntimeGenerationID] = [],
                removedDataGenerationIDs: [DataGenerationID] = [],
                removedBackupIDs: [BackupID] = [],
                reclaimedBytes: Int64? = nil) {
        self.removedRuntimeGenerationIDs = removedRuntimeGenerationIDs
        self.removedDataGenerationIDs = removedDataGenerationIDs
        self.removedBackupIDs = removedBackupIDs
        self.reclaimedBytes = reclaimedBytes
    }
}

public enum InstallPhase: String, Sendable, Codable, Hashable {
    case resolving
    case downloading
    case verifying
    case npmInstalling
    case scripting
    case nativeAuditing
    case smokeTesting
    case staged
    case published
}

public struct InstallProgress: Sendable, Codable, Hashable {
    public let phase: InstallPhase
    public let processedBytes: Int64?
    public let totalBytes: Int64?
    public let currentPackage: String?
    public let isCancellable: Bool
    public let message: String

    public init(phase: InstallPhase,
                processedBytes: Int64? = nil,
                totalBytes: Int64? = nil,
                currentPackage: String? = nil,
                isCancellable: Bool = true,
                message: String = "") {
        self.phase = phase
        self.processedBytes = processedBytes
        self.totalBytes = totalBytes
        self.currentPackage = currentPackage
        self.isCancellable = isCancellable
        self.message = message
    }

    public var fractionCompleted: Double? {
        guard let processedBytes, let totalBytes, totalBytes > 0,
              processedBytes >= 0, processedBytes <= totalBytes else { return nil }
        return Double(processedBytes) / Double(totalBytes)
    }
}

public enum RollbackMode: Sendable, Codable, Hashable {
    case automaticAfterFailure
    case explicitUserRequest
}

public enum RecoveryOutcome: String, Sendable, Codable, Hashable {
    case ready
    case committed
    case recoveryRequired
}

public struct RecoveryReport: Sendable, Codable, Hashable {
    public let transactionID: UpdateTransactionID
    public let outcome: RecoveryOutcome
    public let reason: String?
    public let recoveredAt: Date
    public let preservedStoppedInstanceID: InstanceID?

    public init(transactionID: UpdateTransactionID, outcome: RecoveryOutcome, reason: String?, recoveredAt: Date, preservedStoppedInstanceID: InstanceID? = nil) {
        self.transactionID = transactionID
        self.outcome = outcome
        self.reason = reason
        self.recoveredAt = recoveredAt
        self.preservedStoppedInstanceID = preservedStoppedInstanceID
    }
}

public enum LogSource: String, Sendable, Codable, Hashable, CaseIterable {
    case manager
    case stdout
    case stderr
    case installer
    case health
    case update
    case backup
    case system
}

public enum LogLevel: String, Sendable, Codable, Hashable, CaseIterable {
    case debug
    case info
    case notice
    case warning
    case error
    case critical
}

public struct LogEvent: Sendable, Codable, Hashable, Identifiable {
    public let id: LogEventID
    public let timestamp: Date
    public let instanceID: InstanceID?
    public let generationID: RuntimeGenerationID?
    public let transactionID: UpdateTransactionID?
    public let source: LogSource
    public let level: LogLevel
    public let message: String
    public let metadata: [String: String]
    public let redactionVersion: Int

    public init(id: LogEventID,
                timestamp: Date,
                instanceID: InstanceID?,
                generationID: RuntimeGenerationID?,
                transactionID: UpdateTransactionID?,
                source: LogSource,
                level: LogLevel,
                message: String,
                metadata: [String: String],
                redactionVersion: Int) {
        self.id = id
        self.timestamp = timestamp
        self.instanceID = instanceID
        self.generationID = generationID
        self.transactionID = transactionID
        self.source = source
        self.level = level
        self.message = message
        self.metadata = metadata
        self.redactionVersion = redactionVersion
    }
}

public struct LogSearchQuery: Sendable, Codable, Hashable {
    public let instanceID: InstanceID?
    public let levels: Set<LogLevel>
    public let sources: Set<LogSource>
    public let from: Date?
    public let to: Date?
    public let text: String?
    public let limit: Int?

    public init(instanceID: InstanceID? = nil,
                levels: Set<LogLevel> = [],
                sources: Set<LogSource> = [],
                from: Date? = nil,
                to: Date? = nil,
                text: String? = nil,
                limit: Int? = nil) {
        self.instanceID = instanceID
        self.levels = levels
        self.sources = sources
        self.from = from
        self.to = to
        self.text = text
        self.limit = limit
    }
}
