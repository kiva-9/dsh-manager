import Foundation

public enum StoppedReason: String, Sendable, Codable, Hashable {
    case userRequested
    case update
    case managerShutdown
    case recovery
    case startupFailure
    case unknown
}

public struct StopRequest: Sendable, Codable, Hashable {
    public let reason: StoppedReason
    public let requestedAt: Date
    public let gracePeriod: Duration

    public init(reason: StoppedReason, requestedAt: Date, gracePeriod: Duration = .seconds(10)) {
        self.reason = reason
        self.requestedAt = requestedAt
        self.gracePeriod = gracePeriod
    }
}

public enum StopPolicy: Sendable, Codable, Hashable {
    case graceful(timeout: Duration)
    case forceAfterGrace(timeout: Duration)
}

public struct LaunchOptions: Sendable, Codable, Hashable {
    public let requestedPort: UInt16?
    public let noOpen: Bool
    public let startupTimeout: Duration
    public let additionalAllowedArguments: [AllowedLaunchArgument]

    public init(requestedPort: UInt16? = nil,
                noOpen: Bool = true,
                startupTimeout: Duration = .seconds(60),
                additionalAllowedArguments: [AllowedLaunchArgument] = []) {
        self.requestedPort = requestedPort
        self.noOpen = noOpen
        self.startupTimeout = startupTimeout
        self.additionalAllowedArguments = additionalAllowedArguments
    }
}

public enum ProcessExitKind: String, Sendable, Codable, Hashable {
    case normal
    case signal
    case uncaughtException
    case startupFailure
    case argumentError
    case expectedStop
}

public struct ProcessExit: Sendable, Codable, Hashable {
    public let kind: ProcessExitKind
    public let exitCode: Int32
    public let signal: Int32?
    public let reason: StoppedReason?
    public let diagnosticPath: AbsolutePath?
    public let exitedAt: Date
    public let isExpected: Bool

    public init(kind: ProcessExitKind,
                exitCode: Int32,
                signal: Int32? = nil,
                reason: StoppedReason? = nil,
                diagnosticPath: AbsolutePath? = nil,
                exitedAt: Date,
                isExpected: Bool = false) {
        self.kind = kind
        self.exitCode = exitCode
        self.signal = signal
        self.reason = reason
        self.diagnosticPath = diagnosticPath
        self.exitedAt = exitedAt
        self.isExpected = isExpected
    }

    public var failure: ProcessFailure {
        let failureKind: ProcessFailureKind
        switch kind {
        case .normal: failureKind = .normal
        case .signal: failureKind = .signal
        case .uncaughtException: failureKind = .uncaughtException
        case .startupFailure: failureKind = .startupFailure
        case .argumentError: failureKind = .argumentError
        case .expectedStop: failureKind = .expectedStop
        }
        return ProcessFailure(kind: failureKind,
                       exitCode: exitCode,
                       signal: signal,
                       stopReason: reason,
                       diagnosticPath: diagnosticPath,
                       isExpected: isExpected,
                       occurredAt: exitedAt)
    }
}

public enum ProcessFailureKind: String, Sendable, Codable, Hashable {
    case normal
    case signal
    case uncaughtException
    case startupFailure
    case argumentError
    case expectedStop
}

public struct ProcessFailure: Sendable, Codable, Hashable {
    public let kind: ProcessFailureKind
    public let exitCode: Int32
    public let signal: Int32?
    public let stopReason: StoppedReason?
    public let diagnosticPath: AbsolutePath?
    public let isExpected: Bool
    public let occurredAt: Date

    public init(kind: ProcessFailureKind,
                exitCode: Int32,
                signal: Int32?,
                stopReason: StoppedReason?,
                diagnosticPath: AbsolutePath?,
                isExpected: Bool,
                occurredAt: Date) {
        self.kind = kind
        self.exitCode = exitCode
        self.signal = signal
        self.stopReason = stopReason
        self.diagnosticPath = diagnosticPath
        self.isExpected = isExpected
        self.occurredAt = occurredAt
    }

    public var isCrash: Bool { kind == .signal || kind == .uncaughtException }
}

public enum ProcessLiveness: Sendable, Codable, Hashable {
    case stopped(StoppedReason?)
    case starting
    case running
    case stopping(StopRequest)
    case exited(ProcessExit)
    case unknown
}

public enum StartupPhase: String, Sendable, Codable, Hashable {
    case spawning
    case loading
    case awaitingReadyURL
    case authenticating
    case observing
}

public enum APICapability: Sendable, Codable, Hashable {
    case unknown
    case notProbed
    case available
    case unavailable(reason: String)
}

public struct HealthSnapshot: Sendable, Codable, Hashable {
    public let readyURL: URL
    public let httpStatus: Int
    public let cookiePresent: Bool
    public let apiCapability: APICapability
    public let latency: Duration?
    public let verifiedAt: Date
    public let observedAt: Date

    public init(readyURL: URL,
                httpStatus: Int,
                cookiePresent: Bool,
                apiCapability: APICapability,
                latency: Duration?,
                verifiedAt: Date,
                observedAt: Date) {
        self.readyURL = readyURL
        self.httpStatus = httpStatus
        self.cookiePresent = cookiePresent
        self.apiCapability = apiCapability
        self.latency = latency
        self.verifiedAt = verifiedAt
        self.observedAt = observedAt
    }
}

public struct HealthReport: Sendable, Codable, Hashable {
    public let readyURL: URL?
    public let hasCurrentReadyLog: Bool
    public let httpStatus: Int?
    public let cookiePresent: Bool
    public let apiCapability: APICapability
    public let latency: Duration?
    public let probedAt: Date
    public let failureReason: String?

    public init(readyURL: URL?,
                hasCurrentReadyLog: Bool,
                httpStatus: Int?,
                cookiePresent: Bool,
                apiCapability: APICapability,
                latency: Duration?,
                probedAt: Date,
                failureReason: String? = nil) {
        self.readyURL = readyURL
        self.hasCurrentReadyLog = hasCurrentReadyLog
        self.httpStatus = httpStatus
        self.cookiePresent = cookiePresent
        self.apiCapability = apiCapability
        self.latency = latency
        self.probedAt = probedAt
        self.failureReason = failureReason
    }

    public var coreReadyEvidenceSatisfied: Bool {
        readyURL != nil && hasCurrentReadyLog && httpStatus == 303 && cookiePresent
    }
}

public enum DegradationReason: Sendable, Codable, Hashable {
    case authentication(String)
    case apiCapability(String)
    case plugin(String)
    case nativeComponent(String)
    case healthEvidenceUnavailable(String)
}

public enum TaskEvidenceSource: String, Sendable, Codable, Hashable {
    case unsupported
    case officialAPI
}

public struct TaskEvidence: Sendable, Codable, Hashable {
    public let source: TaskEvidenceSource
    public let observedAt: Date
    public let expiresAt: Date?
    public let coverage: EvidenceCoverage
    public let reasonCode: String

    public init(source: TaskEvidenceSource,
                observedAt: Date,
                expiresAt: Date?,
                coverage: EvidenceCoverage,
                reasonCode: String) {
        self.source = source
        self.observedAt = observedAt
        self.expiresAt = expiresAt
        self.coverage = coverage
        self.reasonCode = reasonCode
    }

    public static func unsupported(observedAt: Date) -> TaskEvidence {
        TaskEvidence(source: .unsupported,
                     observedAt: observedAt,
                     expiresAt: nil,
                     coverage: .none,
                     reasonCode: "task_api_unsupported")
    }
}

public enum TaskState: Sendable, Codable, Hashable {
    case unknown(TaskEvidence)
}

/// Future extension point. MVP producers never create this value.
public enum TaskActivityObservation: Sendable, Codable, Hashable {
    case busy(TaskEvidence)
}

public struct ProcessHandle: Sendable, Hashable {
    public let instanceID: InstanceID
    public let launchID: LaunchID
    public let activationID: ActivationID
    public let runtimeGenerationID: RuntimeGenerationID
    public let dataGenerationID: DataGenerationID
    public let pid: Int32
    public let processGroupID: Int32
    public let processStartTime: UInt64
    public let executableIdentity: String
    public let startedAt: Date

    public init(instanceID: InstanceID,
                launchID: LaunchID,
                activationID: ActivationID,
                runtimeGenerationID: RuntimeGenerationID,
                dataGenerationID: DataGenerationID,
                pid: Int32,
                processGroupID: Int32,
                processStartTime: UInt64,
                executableIdentity: String,
                startedAt: Date) {
        self.instanceID = instanceID
        self.launchID = launchID
        self.activationID = activationID
        self.runtimeGenerationID = runtimeGenerationID
        self.dataGenerationID = dataGenerationID
        self.pid = pid
        self.processGroupID = processGroupID
        self.processStartTime = processStartTime
        self.executableIdentity = executableIdentity
        self.startedAt = startedAt
    }
}

public struct ProcessMetrics: Sendable, Codable, Hashable {
    public let instanceID: InstanceID
    public let sampledAt: Date
    public let uptime: Duration
    public let cpuUsage: Double
    public let residentMemoryBytes: Int64
    public let threadCount: Int

    public init(instanceID: InstanceID,
                sampledAt: Date,
                uptime: Duration,
                cpuUsage: Double,
                residentMemoryBytes: Int64,
                threadCount: Int) {
        self.instanceID = instanceID
        self.sampledAt = sampledAt
        self.uptime = uptime
        self.cpuUsage = cpuUsage
        self.residentMemoryBytes = residentMemoryBytes
        self.threadCount = threadCount
    }
}

public struct InstanceStateProjection: Sendable, Codable, Hashable {
    public let instanceID: InstanceID
    public let process: ProcessLiveness
    public let health: HealthState
    public let task: TaskState
    public let update: UpdatePhase
    public let evidence: EvidenceFreshness
    public let storage: StorageUsage?
    public let observedAt: Date

    public init(instanceID: InstanceID,
                process: ProcessLiveness,
                health: HealthState,
                task: TaskState,
                update: UpdatePhase,
                evidence: EvidenceFreshness,
                storage: StorageUsage? = nil,
                observedAt: Date) {
        self.instanceID = instanceID
        self.process = process
        self.health = health
        self.task = task
        self.update = update
        self.evidence = evidence
        self.storage = storage
        self.observedAt = observedAt
    }
}

public enum HealthState: Sendable, Codable, Hashable {
    case unknown
    case checking(StartupPhase)
    case ready(HealthSnapshot)
    case degraded(DegradationReason)
}

public enum DisplayState: Sendable, Codable, Hashable {
    case stopped
    case starting
    case ready
    case busy(TaskEvidence)
    case degraded(DegradationReason)
    case updating(UpdatePhase)
    case stopping(StopRequest)
    case recovering(RecoveryReason)
    case failed(ProcessFailure)
    case unconfirmed(String)
}
