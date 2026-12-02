import Foundation

public struct ManagerRelease: Sendable, Codable, Hashable, Identifiable {
    public let id: String
    public let version: SemanticVersion
    public let build: String?
    public let assetURL: URL
    public let sha256: String
    public let sizeBytes: Int64
    public let releaseNotes: String
    public let publishedAt: Date
    public let source: String

    public init(id: String,
                version: SemanticVersion,
                build: String?,
                assetURL: URL,
                sha256: String,
                sizeBytes: Int64,
                releaseNotes: String,
                publishedAt: Date,
                source: String) {
        self.id = id
        self.version = version
        self.build = build
        self.assetURL = assetURL
        self.sha256 = sha256
        self.sizeBytes = sizeBytes
        self.releaseNotes = releaseNotes
        self.publishedAt = publishedAt
        self.source = source
    }
}

public struct ManagerUpdateStaged: Sendable, Codable, Hashable {
    public let release: ManagerRelease
    public let archiveURL: URL
    public let appURL: URL
    public let verifiedAt: Date

    public init(release: ManagerRelease, archiveURL: URL, appURL: URL, verifiedAt: Date) {
        self.release = release
        self.archiveURL = archiveURL
        self.appURL = appURL
        self.verifiedAt = verifiedAt
    }
}

public struct ManagerUpdateInstallResult: Sendable, Codable, Hashable {
    public let appURL: URL
    public let backupAppURL: URL?
    public let installedAt: Date
    public let requiresRelaunch: Bool

    public init(appURL: URL, backupAppURL: URL?, installedAt: Date, requiresRelaunch: Bool) {
        self.appURL = appURL
        self.backupAppURL = backupAppURL
        self.installedAt = installedAt
        self.requiresRelaunch = requiresRelaunch
    }
}

public struct ManagerUpdateFailure: Error, Sendable, Codable, Hashable, CustomStringConvertible {
    public let code: String
    public let message: String
    public let isRetryable: Bool

    public init(code: String, message: String, isRetryable: Bool) {
        self.code = code
        self.message = message
        self.isRetryable = isRetryable
    }

    public var description: String { message }
}

public enum ManagerUpdateCheckResult: Sendable, Codable, Hashable {
    case upToDate
    case available(ManagerRelease)
}
