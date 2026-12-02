import Foundation

public enum LockMode: Sendable, Codable, Hashable {
    case shared
    case exclusive
}

public struct LockDescriptor: Sendable, Codable, Hashable {
    public let path: AbsolutePath
    public let key: String
    public let owner: String?

    public init(path: AbsolutePath, key: String, owner: String? = nil) {
        self.path = path
        self.key = key
        self.owner = owner
    }
}

public struct FileLease: Sendable, Codable, Hashable {
    public let id: FileLeaseID
    public let descriptor: LockDescriptor
    public let mode: LockMode
    public let acquiredAt: Date

    public init(id: FileLeaseID, descriptor: LockDescriptor, mode: LockMode, acquiredAt: Date) {
        self.id = id
        self.descriptor = descriptor
        self.mode = mode
        self.acquiredAt = acquiredAt
    }
}

public struct FilePermissions: Sendable, Codable, Hashable {
    public let mode: UInt16

    public init(mode: UInt16) {
        self.mode = mode
    }

    public static let privateFile = FilePermissions(mode: 0o600)
    public static let privateDirectory = FilePermissions(mode: 0o700)
    public static let executable = FilePermissions(mode: 0o700)
}

public struct KeychainDescriptor: Sendable, Codable, Hashable {
    public let service: String
    public let account: String
    public let accessGroup: String?

    public init(service: String, account: String, accessGroup: String? = nil) {
        self.service = service
        self.account = account
        self.accessGroup = accessGroup
    }
}

public enum LaunchAtLoginStatus: Sendable, Codable, Hashable {
    case enabled
    case disabled
    case requiresApproval
    case unsupported
}

public enum ManagerNotificationKind: String, Sendable, Codable, Hashable {
    case updateAvailable
    case installComplete
    case failure
    case recoveryRequired
}

public struct ManagerNotification: Sendable, Codable, Hashable {
    public let id: String
    public let instanceID: InstanceID?
    public let kind: ManagerNotificationKind
    public let title: String
    public let body: String

    public init(id: String, instanceID: InstanceID?, kind: ManagerNotificationKind, title: String, body: String) {
        self.id = id
        self.instanceID = instanceID
        self.kind = kind
        self.title = title
        self.body = body
    }
}

public struct DiagnosticExportRequest: Sendable, Codable, Hashable {
    public let instanceID: InstanceID?
    public let transactionID: UpdateTransactionID?
    public let includeLogs: Bool
    public let includeUserData: Bool

    public init(instanceID: InstanceID? = nil,
                transactionID: UpdateTransactionID? = nil,
                includeLogs: Bool = true,
                includeUserData: Bool = false) {
        self.instanceID = instanceID
        self.transactionID = transactionID
        self.includeLogs = includeLogs
        self.includeUserData = includeUserData
    }
}

public struct DiagnosticExportReport: Sendable, Codable, Hashable {
    public let url: URL
    public let createdAt: Date
    public let redactionVersion: Int
    public let includesCredentials: Bool

    public init(url: URL, createdAt: Date, redactionVersion: Int, includesCredentials: Bool = false) {
        self.url = url
        self.createdAt = createdAt
        self.redactionVersion = redactionVersion
        self.includesCredentials = includesCredentials
    }
}
