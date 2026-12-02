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
