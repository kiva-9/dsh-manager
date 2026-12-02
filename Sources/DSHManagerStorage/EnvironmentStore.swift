import Darwin
import Foundation
import DSHManagerCore

public struct FixedEnvironment: Sendable, Hashable {
    public let root: AbsolutePath
    public let profile: String

    public init(root: AbsolutePath, profile: String = "web") {
        self.root = root
        self.profile = profile
    }

    public var dshHome: AbsolutePath { root.appending("dsh-home")! }
    public var agentsHome: AbsolutePath { root.appending("agents-home")! }
}

public struct EnvironmentSettings: Codable, Sendable, Hashable {
    public var channel: String
    public var autoStart: Bool
    public var historicalVersionLimit: Int
    public var manualStopBootID: String?

    public init(channel: String = "alpha", autoStart: Bool = true, historicalVersionLimit: Int = 3,
                manualStopBootID: String? = nil) {
        self.channel = channel
        self.autoStart = autoStart
        self.historicalVersionLimit = historicalVersionLimit
        self.manualStopBootID = manualStopBootID
    }
}

public struct LegacyDataCandidate: Sendable, Hashable, Identifiable {
    public let id: String
    public let displayName: String
    public let location: AbsolutePath
    public let version: String?
    public let lastUsed: Date?
}

public enum LegacyMigrationStatus: Sendable, Equatable {
    case ready
    case fresh
    case automatic(LegacyDataCandidate)
    case choose([LegacyDataCandidate])
}

struct EnvironmentMarker: Codable, Sendable {
    let schemaVersion: Int
    let id: UUID
    let profile: String
    let legacyProgramID: String?
    let legacySelectionID: String?
    let initialSettings: EnvironmentSettings

    func write(to root: AbsolutePath) throws {
        try AtomicFileWriter.writeJSON(self, to: root.appending("environment.json")!.url)
    }

    static func load(from root: AbsolutePath) throws -> Self? {
        guard try ManagedFiles.directory(root) else { return nil }
        let path = root.appending("environment.json")!
        guard let marker = try ManagedFiles.read(Self.self, from: path), marker.schemaVersion == 1,
              validProfile(marker.profile), try ManagedFiles.directory(root.appending("dsh-home")!),
              try ManagedFiles.directory(root.appending("agents-home")!) else {
            throw ManagedFiles.failure("incomplete_environment", "The fixed data environment could not be verified.", root)
        }
        return marker
    }

    static func validProfile(_ profile: String) -> Bool {
        ManagedFiles.component(profile) && profile == profile.trimmingCharacters(in: .whitespacesAndNewlines)
            && profile.caseInsensitiveCompare("desktop") != .orderedSame
    }
}

public actor EnvironmentStore {
    public nonisolated let environment: FixedEnvironment
    private let root: AbsolutePath
    private let stateDirectory: AbsolutePath
    private let preferences: AbsolutePath

    public init(root: AbsolutePath) {
        self.root = root
        environment = FixedEnvironment(root: root.appending("environment")!)
        stateDirectory = root.appending("state")!
        preferences = stateDirectory.appending("preferences.json")!
    }

    public func migrationStatus() throws -> LegacyMigrationStatus {
        guard try ManagedFiles.directory(root) else { return .fresh }
        if try EnvironmentMarker.load(from: environment.root) != nil { return .ready }
        return try LegacyLayout(root: root).survey().status
    }

    public func initialize(selection: String? = nil) throws -> FixedEnvironment {
        let lock = try mutationLock()
        defer { lock.unlockAndClose() }
        if let marker = try EnvironmentMarker.load(from: environment.root) {
            guard selection == nil || selection == marker.legacySelectionID else {
                throw ManagedFiles.failure("environment_exists", "A fixed data environment already exists.", environment.root)
            }
            return FixedEnvironment(root: environment.root, profile: marker.profile)
        }
        let legacy = LegacyLayout(root: root)
        let survey = try legacy.survey()
        let source: LegacyLayout.Source?
        if let selection {
            guard let selected = survey.sources.first(where: { $0.candidate.id == selection }) else {
                throw ManagedFiles.failure("migration_source_unavailable", "The selected old data environment is no longer available.", root)
            }
            source = selected
        } else {
            switch survey.status {
            case .fresh: source = nil
            case .automatic(let candidate): source = survey.sources.first { $0.candidate.id == candidate.id }
            case .choose, .ready:
                throw ManagedFiles.failure("migration_choice_required", "Choose an old data environment before continuing.", root)
            }
        }

        try legacy.verifyQuiescent()
        let stage = root.appending(".environment-" + UUID().uuidString)!
        try ManagedFiles.directory(stage, create: true)
        defer { try? FileManager.default.removeItem(at: stage.url) }
        let staged = FixedEnvironment(root: stage, profile: source?.profile ?? "web")
        if let source {
            let tree = try EnvironmentTree(snapshotOf: source.homes)
            try tree.copy(into: staged)
            try legacy.verifyQuiescent()
            guard try tree.unchanged(), try legacy.survey().sources.contains(where: { $0 == source }) else {
                throw ManagedFiles.failure("migration_source_changed", "Old DSH data changed while it was being copied.", source.candidate.location)
            }
        } else {
            try ManagedFiles.directory(staged.dshHome, create: true)
            try ManagedFiles.directory(staged.agentsHome, create: true)
        }
        let marker = EnvironmentMarker(schemaVersion: 1, id: UUID(), profile: staged.profile,
                                       legacyProgramID: source?.programID, legacySelectionID: source?.candidate.id,
                                       initialSettings: source?.settings ?? EnvironmentSettings())
        try marker.write(to: stage)
        try ManagedFiles.publish(stage, to: environment.root)
        return FixedEnvironment(root: environment.root, profile: marker.profile)
    }

    public func importableLegacyVersion() throws -> InstalledVersion? {
        guard try ManagedFiles.directory(root),
              let marker = try EnvironmentMarker.load(from: environment.root),
              let programID = marker.legacyProgramID else { return nil }
        return try? LegacyLayout(root: root).verifiedProgram(id: programID)
    }

    public func settings() throws -> EnvironmentSettings {
        guard try ManagedFiles.directory(root) else { return EnvironmentSettings() }
        if try ManagedFiles.directory(stateDirectory),
           let settings = try ManagedFiles.read(EnvironmentSettings.self, from: preferences) { return settings }
        return try EnvironmentMarker.load(from: environment.root)?.initialSettings ?? EnvironmentSettings()
    }

    public func saveSettings(_ settings: EnvironmentSettings) throws {
        let lock = try mutationLock()
        defer { lock.unlockAndClose() }
        guard Self.validChannel(settings.channel), (0...20).contains(settings.historicalVersionLimit) else {
            throw ManagedFiles.failure("invalid_preferences", "The update channel or history limit is invalid.", preferences)
        }
        try AtomicFileWriter.writeJSON(settings, to: preferences.url)
    }

    static func validChannel(_ channel: String) -> Bool {
        !channel.isEmpty && channel.count <= 200 &&
            channel.unicodeScalars.allSatisfy { CharacterSet.urlPathAllowed.contains($0) && $0.isASCII && $0 != "/" }
    }

    private func mutationLock() throws -> FileLock {
        try ManagedFiles.directory(root, create: true)
        try ManagedFiles.directory(stateDirectory, create: true)
        return try FileLock(path: stateDirectory.appending("environment.lock")!, mode: .exclusive, owner: "DSH environment store")
    }
}
