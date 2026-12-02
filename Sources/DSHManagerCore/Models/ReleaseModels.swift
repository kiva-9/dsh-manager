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
