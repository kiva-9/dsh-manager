import Foundation

public enum StoppedReason: String, Sendable, Codable, Hashable {
    case userRequested
    case update
    case managerShutdown
    case recovery
    case startupFailure
    case unknown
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
