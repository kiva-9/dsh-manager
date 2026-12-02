import Foundation

public enum RuntimeSignatureStatus: String, Sendable, Codable, Hashable {
    case httpsAndSha256Only
    case adHocSigned
    case developerIDSigned
    case unverified
}

public struct NodeRuntimeIdentity: Sendable, Codable, Hashable, Identifiable {
    public let id: NodeRuntimeID
    public let version: SemanticVersion
    public let abi: String
    public let os: String
    public let arch: String
    public let downloadURL: URL
    public let sha256: String
    public let signatureStatus: RuntimeSignatureStatus
    public let directory: AbsolutePath

    public init(id: NodeRuntimeID,
                version: SemanticVersion,
                abi: String,
                os: String,
                arch: String,
                downloadURL: URL,
                sha256: String,
                signatureStatus: RuntimeSignatureStatus,
                directory: AbsolutePath) {
        self.id = id
        self.version = version
        self.abi = abi
        self.os = os
        self.arch = arch
        self.downloadURL = downloadURL
        self.sha256 = sha256
        self.signatureStatus = signatureStatus
        self.directory = directory
    }
}

public struct NodeRelease: Sendable, Codable, Hashable {
    public let version: SemanticVersion
    public let downloadURL: URL
    public let sha256: String
    public let isLTS: Bool
    public let ltsName: String?
    public let resolvedAt: Date

    public init(version: SemanticVersion,
                downloadURL: URL,
                sha256: String,
                isLTS: Bool,
                ltsName: String?,
                resolvedAt: Date) {
        self.version = version
        self.downloadURL = downloadURL
        self.sha256 = sha256
        self.isLTS = isLTS
        self.ltsName = ltsName
        self.resolvedAt = resolvedAt
    }
}

public enum NodeSelectionPolicy: Sendable, Codable, Hashable {
    case latestCompatible
    case latestLTSCompatible
    case exact(SemanticVersion)
}

public enum RuntimeGenerationState: String, Sendable, Codable, Hashable {
    case staging
    case verified
    case active
    case retained
    case quarantined
}

public enum DataGenerationState: String, Sendable, Codable, Hashable {
    case preparing
    case verified
    case active
    case retained
    case quarantined
}

public struct RuntimeGeneration: Sendable, Codable, Hashable, Identifiable {
    public let id: RuntimeGenerationID
    public let instanceID: InstanceID
    public let release: ResolvedRelease
    public let node: NodeRuntimeIdentity
    public let installKey: InstallCacheKey
    public let directory: AbsolutePath
    public let manifestHash: String
    public let state: RuntimeGenerationState
    public let createdAt: Date

    public init(id: RuntimeGenerationID,
                instanceID: InstanceID,
                release: ResolvedRelease,
                node: NodeRuntimeIdentity,
                installKey: InstallCacheKey,
                directory: AbsolutePath,
                manifestHash: String,
                state: RuntimeGenerationState,
                createdAt: Date) {
        self.id = id
        self.instanceID = instanceID
        self.release = release
        self.node = node
        self.installKey = installKey
        self.directory = directory
        self.manifestHash = manifestHash
        self.state = state
        self.createdAt = createdAt
    }
}

public struct DataGeneration: Sendable, Codable, Hashable, Identifiable {
    public let id: DataGenerationID
    public let instanceID: InstanceID
    public let parentID: DataGenerationID?
    public let directory: AbsolutePath
    public let dshHome: AbsolutePath
    public let agentsHome: AbsolutePath
    public let manifestHash: String
    public let state: DataGenerationState
    public let createdAt: Date

    public init(id: DataGenerationID,
                instanceID: InstanceID,
                parentID: DataGenerationID?,
                directory: AbsolutePath,
                dshHome: AbsolutePath,
                agentsHome: AbsolutePath,
                manifestHash: String,
                state: DataGenerationState,
                createdAt: Date) {
        self.id = id
        self.instanceID = instanceID
        self.parentID = parentID
        self.directory = directory
        self.dshHome = dshHome
        self.agentsHome = agentsHome
        self.manifestHash = manifestHash
        self.state = state
        self.createdAt = createdAt
    }
}

public struct ActivationRecord: Sendable, Codable, Hashable, Identifiable {
    public let id: ActivationID
    public let instanceID: InstanceID
    public let runtimeGenerationID: RuntimeGenerationID
    public let dataGenerationID: DataGenerationID
    public let manifestHash: String
    public let createdAt: Date
    public let activatedAt: Date?

    public init(id: ActivationID,
                instanceID: InstanceID,
                runtimeGenerationID: RuntimeGenerationID,
                dataGenerationID: DataGenerationID,
                manifestHash: String,
                createdAt: Date,
                activatedAt: Date?) {
        self.id = id
        self.instanceID = instanceID
        self.runtimeGenerationID = runtimeGenerationID
        self.dataGenerationID = dataGenerationID
        self.manifestHash = manifestHash
        self.createdAt = createdAt
        self.activatedAt = activatedAt
    }
}

public struct StagedInstall: Sendable, Codable, Hashable {
    public let resolvedRelease: ResolvedRelease
    public let lockfile: LockfileDescriptor
    public let scriptAudit: [LifecycleScriptDescriptor]
    public let stagingDirectory: AbsolutePath
    public let cacheKey: InstallCacheKey
    public let preparedAt: Date

    public init(resolvedRelease: ResolvedRelease,
                lockfile: LockfileDescriptor,
                scriptAudit: [LifecycleScriptDescriptor],
                stagingDirectory: AbsolutePath,
                cacheKey: InstallCacheKey,
                preparedAt: Date) {
        self.resolvedRelease = resolvedRelease
        self.lockfile = lockfile
        self.scriptAudit = scriptAudit
        self.stagingDirectory = stagingDirectory
        self.cacheKey = cacheKey
        self.preparedAt = preparedAt
    }
}

public struct SmokeReport: Sendable, Codable, Hashable {
    public let generationID: RuntimeGenerationID
    public let dataGenerationID: DataGenerationID
    public let versionPassed: Bool
    public let helpPassed: Bool
    public let webPassed: Bool
    public let nativePassed: Bool
    public let testedAt: Date
    public let diagnostics: [String]

    public init(generationID: RuntimeGenerationID,
                dataGenerationID: DataGenerationID,
                versionPassed: Bool,
                helpPassed: Bool,
                webPassed: Bool,
                nativePassed: Bool,
                testedAt: Date,
                diagnostics: [String]) {
        self.generationID = generationID
        self.dataGenerationID = dataGenerationID
        self.versionPassed = versionPassed
        self.helpPassed = helpPassed
        self.webPassed = webPassed
        self.nativePassed = nativePassed
        self.testedAt = testedAt
        self.diagnostics = diagnostics
    }

    public var passed: Bool { versionPassed && helpPassed && webPassed && nativePassed }
}
