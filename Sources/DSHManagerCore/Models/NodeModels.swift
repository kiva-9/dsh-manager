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
