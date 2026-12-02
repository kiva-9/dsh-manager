import Foundation

public enum RecoveryAction: String, Codable, Hashable, Sendable, CaseIterable {
    case retry
    case openWeb
    case repairPermissions
    case installNode
    case restoreBackup
    case exportDiagnostics
    case contactSupportWithDiagnostics
    case selectOtherChannel
    case refreshRegistry
    case freeSpace
    case reduceBackupScope
    case unlockKeychain
    case restartInstance
    case viewLogs
    case closeOtherManager
    case manualRecovery
}

public struct DiagnosticContext: Sendable, Codable, Hashable {
    public let operation: String
    public let instanceID: InstanceID?
    public let transactionID: UpdateTransactionID?
    public let redactedPath: AbsolutePath?
    public let errorCategory: String
    public let underlyingErrorDescription: String?

    public init(operation: String,
                instanceID: InstanceID? = nil,
                transactionID: UpdateTransactionID? = nil,
                redactedPath: AbsolutePath? = nil,
                errorCategory: String,
                underlyingErrorDescription: String? = nil) {
        self.operation = operation
        self.instanceID = instanceID
        self.transactionID = transactionID
        self.redactedPath = redactedPath
        self.errorCategory = errorCategory
        self.underlyingErrorDescription = underlyingErrorDescription
    }

    public static let empty = DiagnosticContext(operation: "", errorCategory: "none")
}

public protocol DomainError: Error, Sendable, Codable, Hashable {
    var code: String { get }
    var message: String { get }
    var diagnosticContext: DiagnosticContext { get }
    var isRetryable: Bool { get }
    var userImpact: String { get }
    var recoveryActions: [RecoveryAction] { get }
}

public protocol ErrorService: Sendable, Hashable {}

public enum RegistryErrorService: ErrorService {}
public enum IntegrityErrorService: ErrorService {}
public enum NodeRuntimeErrorService: ErrorService {}
public enum InstallErrorService: ErrorService {}
public enum ProcessErrorService: ErrorService {}
public enum HealthErrorService: ErrorService {}
public enum StorageErrorService: ErrorService {}
public enum LockErrorService: ErrorService {}
public enum BackupErrorService: ErrorService {}
public enum UpdateErrorService: ErrorService {}
public enum KeychainErrorService: ErrorService {}
public enum WebErrorService: ErrorService {}
public enum ValidationErrorService: ErrorService {}

public struct ServiceError<Service: ErrorService>: DomainError {
    public let code: String
    public let message: String
    public let diagnosticContext: DiagnosticContext
    public let isRetryable: Bool
    public let userImpact: String
    public let recoveryActions: [RecoveryAction]

    public init(code: String,
                message: String,
                diagnosticContext: DiagnosticContext = .empty,
                isRetryable: Bool = false,
                userImpact: String,
                recoveryActions: [RecoveryAction]) {
        self.code = code
        self.message = message
        self.diagnosticContext = diagnosticContext
        self.isRetryable = isRetryable
        self.userImpact = userImpact
        self.recoveryActions = recoveryActions
    }
}

public typealias RegistryError = ServiceError<RegistryErrorService>
public typealias IntegrityError = ServiceError<IntegrityErrorService>
public typealias NodeRuntimeError = ServiceError<NodeRuntimeErrorService>
public typealias InstallError = ServiceError<InstallErrorService>
public typealias ProcessError = ServiceError<ProcessErrorService>
public typealias HealthError = ServiceError<HealthErrorService>
public typealias StorageError = ServiceError<StorageErrorService>
public typealias LockError = ServiceError<LockErrorService>
public typealias BackupError = ServiceError<BackupErrorService>
public typealias UpdateError = ServiceError<UpdateErrorService>
public typealias KeychainError = ServiceError<KeychainErrorService>
public typealias WebError = ServiceError<WebErrorService>
public typealias ValidationError = ServiceError<ValidationErrorService>

public enum DSHManagerError: DomainError {
    case registry(RegistryError)
    case integrity(IntegrityError)
    case node(NodeRuntimeError)
    case installation(InstallError)
    case process(ProcessError)
    case health(HealthError)
    case storage(StorageError)
    case lock(LockError)
    case backup(BackupError)
    case update(UpdateError)
    case keychain(KeychainError)
    case web(WebError)
    case validation(ValidationError)
    case cancellation

    public var code: String {
        switch self {
        case .registry(let error): return error.code
        case .integrity(let error): return error.code
        case .node(let error): return error.code
        case .installation(let error): return error.code
        case .process(let error): return error.code
        case .health(let error): return error.code
        case .storage(let error): return error.code
        case .lock(let error): return error.code
        case .backup(let error): return error.code
        case .update(let error): return error.code
        case .keychain(let error): return error.code
        case .web(let error): return error.code
        case .validation(let error): return error.code
        case .cancellation: return "manager.cancelled"
        }
    }

    public var message: String {
        switch self {
        case .registry(let error): return error.message
        case .integrity(let error): return error.message
        case .node(let error): return error.message
        case .installation(let error): return error.message
        case .process(let error): return error.message
        case .health(let error): return error.message
        case .storage(let error): return error.message
        case .lock(let error): return error.message
        case .backup(let error): return error.message
        case .update(let error): return error.message
        case .keychain(let error): return error.message
        case .web(let error): return error.message
        case .validation(let error): return error.message
        case .cancellation: return "The operation was cancelled."
        }
    }

    public var diagnosticContext: DiagnosticContext {
        switch self {
        case .registry(let error): return error.diagnosticContext
        case .integrity(let error): return error.diagnosticContext
        case .node(let error): return error.diagnosticContext
        case .installation(let error): return error.diagnosticContext
        case .process(let error): return error.diagnosticContext
        case .health(let error): return error.diagnosticContext
        case .storage(let error): return error.diagnosticContext
        case .lock(let error): return error.diagnosticContext
        case .backup(let error): return error.diagnosticContext
        case .update(let error): return error.diagnosticContext
        case .keychain(let error): return error.diagnosticContext
        case .web(let error): return error.diagnosticContext
        case .validation(let error): return error.diagnosticContext
        case .cancellation: return .empty
        }
    }

    public var isRetryable: Bool {
        switch self {
        case .registry(let error): return error.isRetryable
        case .integrity(let error): return error.isRetryable
        case .node(let error): return error.isRetryable
        case .installation(let error): return error.isRetryable
        case .process(let error): return error.isRetryable
        case .health(let error): return error.isRetryable
        case .storage(let error): return error.isRetryable
        case .lock(let error): return error.isRetryable
        case .backup(let error): return error.isRetryable
        case .update(let error): return error.isRetryable
        case .keychain(let error): return error.isRetryable
        case .web(let error): return error.isRetryable
        case .validation(let error): return error.isRetryable
        case .cancellation: return true
        }
    }

    public var userImpact: String {
        switch self {
        case .registry(let error): return error.userImpact
        case .integrity(let error): return error.userImpact
        case .node(let error): return error.userImpact
        case .installation(let error): return error.userImpact
        case .process(let error): return error.userImpact
        case .health(let error): return error.userImpact
        case .storage(let error): return error.userImpact
        case .lock(let error): return error.userImpact
        case .backup(let error): return error.userImpact
        case .update(let error): return error.userImpact
        case .keychain(let error): return error.userImpact
        case .web(let error): return error.userImpact
        case .validation(let error): return error.userImpact
        case .cancellation: return "The operation stopped without changing managed state."
        }
    }

    public var recoveryActions: [RecoveryAction] {
        switch self {
        case .registry(let error): return error.recoveryActions
        case .integrity(let error): return error.recoveryActions
        case .node(let error): return error.recoveryActions
        case .installation(let error): return error.recoveryActions
        case .process(let error): return error.recoveryActions
        case .health(let error): return error.recoveryActions
        case .storage(let error): return error.recoveryActions
        case .lock(let error): return error.recoveryActions
        case .backup(let error): return error.recoveryActions
        case .update(let error): return error.recoveryActions
        case .keychain(let error): return error.recoveryActions
        case .web(let error): return error.recoveryActions
        case .validation(let error): return error.recoveryActions
        case .cancellation: return [.retry]
        }
    }
}
