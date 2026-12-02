import Foundation

public enum PortPolicy: Sendable, Codable, Hashable {
    case automatic
    case fixed(port: UInt16)

    public var isValid: Bool {
        switch self {
        case .automatic: return true
        case .fixed(let port): return port > 0
        }
    }
}

public enum AllowedLaunchArgument: Sendable, Codable, Hashable {
    case trustedHost(loopbackLiteral: String)
}

public enum SharedRootKind: String, Sendable, Codable, Hashable {
    case dshHome
    case agentsHome
    case profile
}

public struct SharedRootWarning: Sendable, Codable, Hashable {
    public let kind: SharedRootKind
    public let path: AbsolutePath
    public let sharedWith: [InstanceID]
    public let risk: String
    public let acknowledged: Bool

    public init(kind: SharedRootKind,
                path: AbsolutePath,
                sharedWith: [InstanceID],
                risk: String,
                acknowledged: Bool) {
        self.kind = kind
        self.path = path
        self.sharedWith = sharedWith
        self.risk = risk
        self.acknowledged = acknowledged
    }
}

public struct Instance: Sendable, Codable, Hashable, Identifiable {
    public let id: InstanceID
    public let displayName: String
    public let profileName: String
    public let dshHome: AbsolutePath
    public let agentsHome: AbsolutePath
    public let portPolicy: PortPolicy
    public let launchArguments: [AllowedLaunchArgument]
    public let autoStart: Bool
    public let desiredChannel: SourceChannel
    public let currentActivationID: ActivationID?
    public let previousActivationID: ActivationID?
    public let sharedRoots: [SharedRootWarning]
    public let revision: Int
    public let createdAt: Date
    public let updatedAt: Date

    public init(id: InstanceID,
                displayName: String,
                profileName: String,
                dshHome: AbsolutePath,
                agentsHome: AbsolutePath,
                portPolicy: PortPolicy,
                launchArguments: [AllowedLaunchArgument],
                autoStart: Bool,
                desiredChannel: SourceChannel,
                currentActivationID: ActivationID?,
                previousActivationID: ActivationID?,
                sharedRoots: [SharedRootWarning],
                revision: Int,
                createdAt: Date,
                updatedAt: Date) {
        self.id = id
        self.displayName = displayName
        self.profileName = profileName
        self.dshHome = dshHome
        self.agentsHome = agentsHome
        self.portPolicy = portPolicy
        self.launchArguments = launchArguments
        self.autoStart = autoStart
        self.desiredChannel = desiredChannel
        self.currentActivationID = currentActivationID
        self.previousActivationID = previousActivationID
        self.sharedRoots = sharedRoots
        self.revision = revision
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public struct InstanceDraft: Sendable, Codable, Hashable {
    public let displayName: String
    public let profileName: String
    public let dshHome: AbsolutePath
    public let agentsHome: AbsolutePath
    public let portPolicy: PortPolicy
    public let launchArguments: [AllowedLaunchArgument]
    public let autoStart: Bool
    public let desiredChannel: SourceChannel
    public let sharedRoots: [SharedRootWarning]

    public init(displayName: String,
                profileName: String,
                dshHome: AbsolutePath,
                agentsHome: AbsolutePath,
                portPolicy: PortPolicy,
                launchArguments: [AllowedLaunchArgument],
                autoStart: Bool,
                desiredChannel: SourceChannel,
                sharedRoots: [SharedRootWarning] = []) {
        self.displayName = displayName
        self.profileName = profileName
        self.dshHome = dshHome
        self.agentsHome = agentsHome
        self.portPolicy = portPolicy
        self.launchArguments = launchArguments
        self.autoStart = autoStart
        self.desiredChannel = desiredChannel
        self.sharedRoots = sharedRoots
    }
}

public struct InstancePatch: Sendable, Codable, Hashable {
    public let displayName: String?
    public let profileName: String?
    public let portPolicy: PortPolicy?
    public let launchArguments: [AllowedLaunchArgument]?
    public let autoStart: Bool?
    public let desiredChannel: SourceChannel?
    public let sharedRoots: [SharedRootWarning]?

    public init(displayName: String? = nil,
                profileName: String? = nil,
                portPolicy: PortPolicy? = nil,
                launchArguments: [AllowedLaunchArgument]? = nil,
                autoStart: Bool? = nil,
                desiredChannel: SourceChannel? = nil,
                sharedRoots: [SharedRootWarning]? = nil) {
        self.displayName = displayName
        self.profileName = profileName
        self.portPolicy = portPolicy
        self.launchArguments = launchArguments
        self.autoStart = autoStart
        self.desiredChannel = desiredChannel
        self.sharedRoots = sharedRoots
    }
}

public enum InstanceDeletionPolicy: Sendable, Codable, Hashable {
    case tombstoneRetainData
    case exportBackupThenTombstone
}

public struct DeletionReport: Sendable, Codable, Hashable {
    public let instanceID: InstanceID
    public let policy: InstanceDeletionPolicy
    public let dataRetained: Bool
    public let backupID: BackupID?
    public let tombstonePath: AbsolutePath
    public let deletedAt: Date

    public init(instanceID: InstanceID,
                policy: InstanceDeletionPolicy,
                dataRetained: Bool,
                backupID: BackupID?,
                tombstonePath: AbsolutePath,
                deletedAt: Date) {
        self.instanceID = instanceID
        self.policy = policy
        self.dataRetained = dataRetained
        self.backupID = backupID
        self.tombstonePath = tombstonePath
        self.deletedAt = deletedAt
    }
}

public enum GenerationKind: String, Sendable, Codable, Hashable {
    case runtime
    case data
    case activation
}

public struct ProcessReference: Sendable, Codable, Hashable {
    public let instanceID: InstanceID
    public let launchID: LaunchID
    public let pid: Int32
    public let observedAt: Date

    public init(instanceID: InstanceID, launchID: LaunchID, pid: Int32, observedAt: Date) {
        self.instanceID = instanceID
        self.launchID = launchID
        self.pid = pid
        self.observedAt = observedAt
    }
}

public struct GenerationRecord: Sendable, Codable, Hashable {
    public let id: String
    public let kind: GenerationKind
    public let instanceID: InstanceID
    public let manifestPath: AbsolutePath
    public let createdAt: Date
    public let activatedAt: Date?
    public let isProtected: Bool
    public let processReferences: [ProcessReference]
    public let backupIDs: [BackupID]

    public init(id: String,
                kind: GenerationKind,
                instanceID: InstanceID,
                manifestPath: AbsolutePath,
                createdAt: Date,
                activatedAt: Date?,
                isProtected: Bool,
                processReferences: [ProcessReference],
                backupIDs: [BackupID]) {
        self.id = id
        self.kind = kind
        self.instanceID = instanceID
        self.manifestPath = manifestPath
        self.createdAt = createdAt
        self.activatedAt = activatedAt
        self.isProtected = isProtected
        self.processReferences = processReferences
        self.backupIDs = backupIDs
    }
}

public enum InstanceProfilePolicy {
    public static func validate(_ name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed == name, name != ".", name != "..",
              !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains), trimmed.lowercased() != "desktop", !trimmed.contains("/"), !trimmed.contains("\\") else {
            throw DSHManagerError.validation(ValidationError(
                code: "instance.invalid_profile",
                message: "The profile name is empty, reserved, or contains a path separator.",
                diagnosticContext: DiagnosticContext(operation: "instance.validateProfile", errorCategory: "validation"),
                userImpact: "The instance cannot be created or started with this profile.",
                recoveryActions: [.retry]
            ))
        }
    }
}
