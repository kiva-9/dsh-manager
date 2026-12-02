import Foundation

public enum SourceChannel: Sendable, Codable, Hashable {
    case npmDistTag(name: String)
    case exact(SemanticVersion)
}

public struct ChannelDescriptor: Sendable, Codable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let resolvedVersion: SemanticVersion
    public let resolvedAt: Date

    public init(id: String, name: String, resolvedVersion: SemanticVersion, resolvedAt: Date) {
        self.id = id
        self.name = name
        self.resolvedVersion = resolvedVersion
        self.resolvedAt = resolvedAt
    }

}

public enum RegistrySource: Sendable, Codable, Hashable {
    case official
    case approvedMirror(name: String)
}

public struct RegistryProvenance: Sendable, Codable, Hashable {
    public let packumentURL: URL
    public let tarballURL: URL
    public let integrity: String
    public let shasum: String
    public let etag: String?
    public let lastModified: String?
    public let fetchedAt: Date
    public let source: RegistrySource

    public init(packumentURL: URL,
                tarballURL: URL,
                integrity: String,
                shasum: String,
                etag: String? = nil,
                lastModified: String? = nil,
                fetchedAt: Date,
                source: RegistrySource) {
        self.packumentURL = packumentURL
        self.tarballURL = tarballURL
        self.integrity = integrity
        self.shasum = shasum
        self.etag = etag
        self.lastModified = lastModified
        self.fetchedAt = fetchedAt
        self.source = source
    }
}

public struct EngineRequirements: Sendable, Codable, Hashable {
    public let nodeRange: String

    public init(nodeRange: String) {
        self.nodeRange = nodeRange
    }
}

public struct PlatformRequirements: Sendable, Codable, Hashable {
    public let os: String
    public let architectures: [String]
    public let libc: String?

    public init(os: String, architectures: [String], libc: String? = nil) {
        self.os = os
        self.architectures = architectures
        self.libc = libc
    }
}

public struct LockfileDependency: Sendable, Codable, Hashable {
    public let name: String
    public let version: SemanticVersion
    public let integrity: String?
    public let isOptional: Bool

    public init(name: String, version: SemanticVersion, integrity: String? = nil, isOptional: Bool = false) {
        self.name = name
        self.version = version
        self.integrity = integrity
        self.isOptional = isOptional
    }
}

public struct LockfileDescriptor: Sendable, Codable, Hashable {
    public let lockfileHash: String
    public let nodeVersion: SemanticVersion
    public let nodeABI: String
    public let npmVersion: SemanticVersion
    public let dependencies: [LockfileDependency]
    public let optionalDependencySetHash: String
    public let scriptSetHash: String
    public let generatedAt: Date

    public init(lockfileHash: String,
                nodeVersion: SemanticVersion,
                nodeABI: String,
                npmVersion: SemanticVersion,
                dependencies: [LockfileDependency],
                optionalDependencySetHash: String,
                scriptSetHash: String,
                generatedAt: Date) {
        self.lockfileHash = lockfileHash
        self.nodeVersion = nodeVersion
        self.nodeABI = nodeABI
        self.npmVersion = npmVersion
        self.dependencies = dependencies
        self.optionalDependencySetHash = optionalDependencySetHash
        self.scriptSetHash = scriptSetHash
        self.generatedAt = generatedAt
    }
}

public enum LifecycleScriptAuditDecision: Sendable, Codable, Hashable {
    case approved
    case pendingConsent
    case rejected(reason: String)
}

public struct LifecycleScriptDescriptor: Sendable, Codable, Hashable {
    public let packageName: String
    public let scriptName: String
    public let entryFile: RelativePath
    public let command: String?
    public let contentHash: String
    public let auditDecision: LifecycleScriptAuditDecision

    public init(packageName: String,
                scriptName: String,
                entryFile: RelativePath,
                command: String? = nil,
                contentHash: String,
                auditDecision: LifecycleScriptAuditDecision) {
        self.packageName = packageName
        self.scriptName = scriptName
        self.entryFile = entryFile
        self.command = command
        self.contentHash = contentHash
        self.auditDecision = auditDecision
    }
}

extension LifecycleScriptDescriptor {
    public var recordingApproval: Self {
        guard auditDecision == .pendingConsent else { return self }
        return Self(packageName: packageName, scriptName: scriptName, entryFile: entryFile,
                    command: command, contentHash: contentHash, auditDecision: .approved)
    }
}

public enum UpgradeRisk: String, Sendable, Codable, Hashable {
    case none
    case reviewRequired
    case backupRequired
    case irreversible
}

public struct UpgradeGuideEntry: Sendable, Codable, Hashable {
    public let title: String
    public let summary: String
    public let sourcePath: RelativePath
    public let contentHash: String
    public let risk: UpgradeRisk

    public init(title: String,
                summary: String,
                sourcePath: RelativePath,
                contentHash: String,
                risk: UpgradeRisk) {
        self.title = title
        self.summary = summary
        self.sourcePath = sourcePath
        self.contentHash = contentHash
        self.risk = risk
    }
}

public struct CompatibilityReport: Sendable, Codable, Hashable {
    public let isCompatible: Bool
    public let requiresBackup: Bool
    public let hasIrreversibleMigrations: Bool
    public let issues: [String]
    public let evaluatedAt: Date

    public init(isCompatible: Bool,
                requiresBackup: Bool,
                hasIrreversibleMigrations: Bool,
                issues: [String],
                evaluatedAt: Date) {
        self.isCompatible = isCompatible
        self.requiresBackup = requiresBackup
        self.hasIrreversibleMigrations = hasIrreversibleMigrations
        self.issues = issues
        self.evaluatedAt = evaluatedAt
    }
}

public struct RegistryCandidate: Sendable, Codable, Hashable {
    public let packageName: String
    public let channel: SourceChannel
    public let version: SemanticVersion
    public let registry: RegistryProvenance
    public let engines: EngineRequirements
    public let platform: PlatformRequirements
    public let declaredFamilyVersion: SemanticVersion?
    public let resolvedAt: Date

    public init(packageName: String,
                channel: SourceChannel,
                version: SemanticVersion,
                registry: RegistryProvenance,
                engines: EngineRequirements,
                platform: PlatformRequirements,
                declaredFamilyVersion: SemanticVersion?,
                resolvedAt: Date) {
        self.packageName = packageName
        self.channel = channel
        self.version = version
        self.registry = registry
        self.engines = engines
        self.platform = platform
        self.declaredFamilyVersion = declaredFamilyVersion
        self.resolvedAt = resolvedAt
    }

    /// Metadata refreshes may change HTTP cache validators and observation times.
    public func describesSameRelease(as other: Self) -> Bool {
        packageName == other.packageName && channel == other.channel && version == other.version
            && registry.source == other.registry.source && registry.packumentURL == other.registry.packumentURL && registry.tarballURL == other.registry.tarballURL
            && registry.integrity == other.registry.integrity && registry.shasum == other.registry.shasum
            && engines == other.engines && platform == other.platform && declaredFamilyVersion == other.declaredFamilyVersion
    }
}

public struct PreparedRelease: Sendable, Codable, Hashable {
    public let candidate: RegistryCandidate
    public let lockfile: LockfileDescriptor
    public let familyVersion: SemanticVersion
    public let optionalDependencySetHash: String
    public let lifecycleScripts: [LifecycleScriptDescriptor]
    public let upgradeGuideEntries: [UpgradeGuideEntry]
    public let compatibility: CompatibilityReport
    public let preparedAt: Date

    public init(candidate: RegistryCandidate,
                lockfile: LockfileDescriptor,
                familyVersion: SemanticVersion,
                optionalDependencySetHash: String,
                lifecycleScripts: [LifecycleScriptDescriptor],
                upgradeGuideEntries: [UpgradeGuideEntry],
                compatibility: CompatibilityReport,
                preparedAt: Date) {
        self.candidate = candidate
        self.lockfile = lockfile
        self.familyVersion = familyVersion
        self.optionalDependencySetHash = optionalDependencySetHash
        self.lifecycleScripts = lifecycleScripts
        self.upgradeGuideEntries = upgradeGuideEntries
        self.compatibility = compatibility
        self.preparedAt = preparedAt
    }

    public var recordingScriptApprovals: Self {
        Self(candidate: candidate, lockfile: lockfile, familyVersion: familyVersion,
             optionalDependencySetHash: optionalDependencySetHash,
             lifecycleScripts: lifecycleScripts.map(\.recordingApproval), upgradeGuideEntries: upgradeGuideEntries,
             compatibility: compatibility, preparedAt: preparedAt)
    }

    public var installIdentity: InstallIdentity {
        InstallIdentity(packageName: candidate.packageName,
                        version: candidate.version,
                        lockfileHash: lockfile.lockfileHash,
                        nodeVersion: lockfile.nodeVersion,
                        nodeABI: lockfile.nodeABI,
                        os: candidate.platform.os,
                        architectures: candidate.platform.architectures.sorted(),
                        optionalSetHash: optionalDependencySetHash,
                        scriptSetHash: lockfile.scriptSetHash)
    }
}

public struct ResolvedRelease: Sendable, Codable, Hashable {
    public let prepared: PreparedRelease
    public let installKey: InstallCacheKey
    public let generationManifestHash: String

    public init(prepared: PreparedRelease, installKey: InstallCacheKey, generationManifestHash: String) {
        self.prepared = prepared
        self.installKey = installKey
        self.generationManifestHash = generationManifestHash
    }

    public var installIdentity: InstallIdentity { prepared.installIdentity }
}

public struct InstallIdentity: Sendable, Codable, Hashable {
    public let packageName: String
    public let version: SemanticVersion
    public let lockfileHash: String
    public let nodeVersion: SemanticVersion
    public let nodeABI: String
    public let os: String
    public let architectures: [String]
    public let optionalSetHash: String
    public let scriptSetHash: String

    public init(packageName: String,
                version: SemanticVersion,
                lockfileHash: String,
                nodeVersion: SemanticVersion,
                nodeABI: String,
                os: String,
                architectures: [String],
                optionalSetHash: String,
                scriptSetHash: String) {
        self.packageName = packageName
        self.version = version
        self.lockfileHash = lockfileHash
        self.nodeVersion = nodeVersion
        self.nodeABI = nodeABI
        self.os = os
        self.architectures = architectures
        self.optionalSetHash = optionalSetHash
        self.scriptSetHash = scriptSetHash
    }

    public var cacheKeyValue: String {
        let fields = [packageName, version.description, lockfileHash, nodeVersion.description, nodeABI,
                      os, architectures.joined(separator: ","), optionalSetHash, scriptSetHash]
        return fields.map { "\($0.utf8.count):\($0)" }.joined(separator: "|")
    }
}
