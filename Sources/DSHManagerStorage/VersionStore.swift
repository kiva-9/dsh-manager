import Darwin
import Foundation
import DSHManagerCore

public struct InstalledVersion: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let release: RegistryCandidate
    public let node: NodeRuntimeIdentity
    public let directory: AbsolutePath
    public let cliRelativePath: RelativePath
    public let installedAt: Date

    public init(id: String, release: RegistryCandidate, node: NodeRuntimeIdentity, directory: AbsolutePath,
                cliRelativePath: RelativePath, installedAt: Date) {
        self.id = id
        self.release = release
        self.node = node
        self.directory = directory
        self.cliRelativePath = cliRelativePath
        self.installedAt = installedAt
    }

    public var exactVersion: SemanticVersion { release.version }
    public var executable: AbsolutePath { directory.appending(relative: cliRelativePath) }
    public var nodeExecutable: AbsolutePath { node.directory.appending(relative: RelativePath("bin/node")!) }
}

public struct VersionSwitch: Codable, Hashable, Sendable {
    public let previousID: String?
    public let targetID: String
    public let backupID: BackupID?
    public let restartOnRecovery: Bool

    public init(previousID: String?, targetID: String, backupID: BackupID?, restartOnRecovery: Bool) {
        self.previousID = previousID
        self.targetID = targetID
        self.backupID = backupID
        self.restartOnRecovery = restartOnRecovery
    }
}

public actor VersionStore {
    private struct State: Codable {
        var currentID: String?
        var pending: VersionSwitch?
        var confirmed: Set<String> = []
    }

    public nonisolated let versionsDirectory: AbsolutePath
    private let root: AbsolutePath
    private let stateDirectory: AbsolutePath
    private let stateFile: AbsolutePath

    public init(root: AbsolutePath) {
        self.root = root
        versionsDirectory = root.appending("versions")!
        stateDirectory = root.appending("state")!
        stateFile = stateDirectory.appending("versions.json")!
    }

    public func current() throws -> InstalledVersion? {
        try loadState()?.currentID.map(readVersion)
    }

    public func needsInitialSelection() throws -> Bool {
        try loadState() == nil
    }

    /// Includes a prepared release until it is used or cleaned up.
    public func installed() throws -> [InstalledVersion] {
        try installedVersions()
    }

    /// A candidate becomes history only after the runtime confirms readiness.
    public func history() throws -> [InstalledVersion] {
        let confirmed = try loadState()?.confirmed ?? []
        return try installedVersions().filter { confirmed.contains($0.id) }
    }

    public func version(id: String) throws -> InstalledVersion {
        try readVersion(id)
    }

    public func publish(_ version: InstalledVersion, from stagedDirectory: AbsolutePath) throws -> InstalledVersion {
        let lock = try mutationLock()
        defer { lock.unlockAndClose() }
        let destination = try versionDirectory(version.id)
        let staging = root.appending("staging")!
        guard version.id == version.exactVersion.description, version.directory == destination,
              try ManagedFiles.isRealDescendant(stagedDirectory, of: staging, finalType: S_IFDIR) else {
            throw ManagedFiles.failure("invalid_version_path", "The program publication path or identity is invalid.", destination)
        }
        if try ManagedFiles.directory(destination) {
            let existing = try readVersion(version.id)
            guard existing.release.describesSameRelease(as: version.release)
                    || (existing.release.packageName == version.release.packageName
                        && existing.release.registry.integrity == version.release.registry.integrity
                        && existing.release.registry.tarballURL == version.release.registry.tarballURL) else {
                throw ManagedFiles.failure("version_conflict", "The exact version is already installed with different registry metadata.", destination)
            }
            return existing
        }
        try validateProgram(version, at: stagedDirectory)
        try AtomicFileWriter.writeJSON(version, to: stagedDirectory.appending("version.json")!.url)
        try ManagedFiles.publish(stagedDirectory, to: destination)
        return try readVersion(version.id)
    }

    /// Register a verified 1.x program without moving or deleting its original installation.
    @discardableResult
    public func reuseLegacy(_ version: InstalledVersion) throws -> InstalledVersion {
        let lock = try mutationLock()
        defer { lock.unlockAndClose() }
        if let state = try loadState() {
            guard let currentID = state.currentID else {
                throw ManagedFiles.failure("version_already_initialized", "The current program selection has already been initialized.", stateFile)
            }
            return try readVersion(currentID)
        }
        guard try isLegacyProgram(version.directory) else {
            throw ManagedFiles.failure("invalid_version_path", "The old program is outside Manager storage.", version.directory)
        }
        try validateProgram(version, at: version.directory)
        let destination = try versionDirectory(version.id)
        if try ManagedFiles.directory(destination) {
            let existing = try readVersion(version.id)
            guard existing.release.version == version.release.version,
                  existing.release.registry.integrity == version.release.registry.integrity else {
                throw ManagedFiles.failure("version_conflict", "The old program differs from the installed version.", destination)
            }
        } else {
            let staging = versionsDirectory.appending(".legacy-" + UUID().uuidString)!
            try ManagedFiles.directory(staging, create: true)
            defer { try? FileManager.default.removeItem(at: staging.url) }
            try AtomicFileWriter.writeJSON(version, to: staging.appending("version.json")!.url)
            try ManagedFiles.publish(staging, to: destination)
        }
        try save(State(currentID: version.id, confirmed: [version.id]))
        return try readVersion(version.id)
    }

    public func select(_ id: String?) throws {
        let lock = try mutationLock()
        defer { lock.unlockAndClose() }
        var state = try loadState() ?? State()
        if let id { _ = try readVersion(id) }
        if let pending = state.pending, id != pending.previousID, id != pending.targetID {
            throw ManagedFiles.failure("switch_in_progress", "A different program switch still needs recovery.", stateFile)
        }
        state.currentID = id
        if state.pending == nil, let id { state.confirmed.insert(id) }
        try save(state)
    }

    public func pendingSwitch() throws -> VersionSwitch? {
        try loadState()?.pending
    }

    public func recordSwitch(_ transaction: VersionSwitch?) throws {
        let lock = try mutationLock()
        defer { lock.unlockAndClose() }
        var state = try loadState() ?? State()
        if let transaction {
            guard state.currentID == transaction.previousID,
                  state.pending == nil || state.pending == transaction,
                  transaction.previousID == nil || transaction.backupID != nil else {
                throw ManagedFiles.failure("switch_conflict", "The program switch lacks a checkpoint or conflicts with the selected program.", stateFile)
            }
            _ = try readVersion(transaction.targetID)
        }
        state.pending = transaction
        try save(state)
    }

    public func confirmSelection() throws {
        let lock = try mutationLock()
        defer { lock.unlockAndClose() }
        guard var state = try loadState(), let id = state.currentID,
              let pending = state.pending, pending.targetID == id else {
            throw ManagedFiles.failure("switch_not_selected", "There is no selected program switch to confirm.", stateFile)
        }
        state.confirmed.insert(id)
        state.pending = nil
        try save(state)
    }

    public func prune(retaining: Int, protecting: Set<String> = []) throws {
        let lock = try mutationLock()
        defer { lock.unlockAndClose() }
        guard (0...20).contains(retaining) else {
            throw ManagedFiles.failure("invalid_retention", "The program history limit is out of range.", stateFile)
        }
        var state = try loadState() ?? State()
        let versions = try installedVersions()
        let history = versions.filter { $0.id != state.currentID && state.confirmed.contains($0.id) }
        let keep = protecting.union(history.prefix(retaining).map(\.id))
            .union([state.currentID, state.pending?.previousID, state.pending?.targetID].compactMap { $0 })
        let removals = versions.filter { !keep.contains($0.id) }
        let priorHistory = state.confirmed
        state.confirmed.subtract(removals.map(\.id))
        if state.confirmed != priorHistory { try save(state) }
        for version in removals {
            // Always remove the dedicated record directory. A 1.x install might
            // still be needed by the original Manager and is never reclaimed.
            let directory = try versionDirectory(version.id)
            let trash = versionsDirectory.appending(".prune-" + UUID().uuidString)!
            try ManagedFiles.publish(directory, to: trash)
            try? FileManager.default.removeItem(at: trash.url)
        }
    }

    private func installedVersions() throws -> [InstalledVersion] {
        guard try ManagedFiles.directory(root) else { return [] }
        return try ManagedFiles.children(of: versionsDirectory)
            .filter { !$0.hasPrefix(".") }
            .map(readVersion)
            .sorted {
                if $0.installedAt == $1.installedAt { return $0.id < $1.id }
                return $0.installedAt > $1.installedAt
            }
    }

    private func readVersion(_ id: String) throws -> InstalledVersion {
        let directory = try versionDirectory(id)
        guard try ManagedFiles.directory(root), try ManagedFiles.directory(versionsDirectory),
              try ManagedFiles.directory(directory),
              let version = try ManagedFiles.read(InstalledVersion.self, from: directory.appending("version.json")!),
              version.id == id, version.id == version.exactVersion.description,
              try version.directory == directory || isLegacyProgram(version.directory) else {
            throw ManagedFiles.failure("version_not_found", "The installed program is missing or invalid.", directory)
        }
        try validateProgram(version, at: version.directory)
        return version
    }

    private func validateProgram(_ version: InstalledVersion, at directory: AbsolutePath) throws {
        guard version.release.packageName == "@deepseek-ai/dsh", version.release.registry.source == .official,
              try ManagedFiles.isRealDescendant(directory.appending(relative: version.cliRelativePath), of: directory, finalType: S_IFREG),
              try ManagedFiles.isRealDescendant(version.nodeExecutable, of: root, finalType: S_IFREG),
              FileManager.default.isExecutableFile(atPath: version.nodeExecutable.rawValue) else {
            throw ManagedFiles.failure("version_unavailable", "The official DSH program or its managed Node runtime is unavailable.", directory)
        }
    }

    private func isLegacyProgram(_ directory: AbsolutePath) throws -> Bool {
        let legacy = root.appending("generations")!
        return try directory.url.deletingLastPathComponent().path == legacy.rawValue
            && ManagedFiles.isRealDescendant(directory, of: root, finalType: S_IFDIR)
    }

    private func versionDirectory(_ id: String) throws -> AbsolutePath {
        guard let version = SemanticVersion(id), version.description == id, let directory = versionsDirectory.appending(id) else {
            throw ManagedFiles.failure("invalid_version", "The program version identifier is invalid.", versionsDirectory)
        }
        return directory
    }

    private func loadState() throws -> State? {
        guard try ManagedFiles.directory(root), try ManagedFiles.directory(stateDirectory) else { return nil }
        return try ManagedFiles.read(State.self, from: stateFile)
    }

    private func save(_ state: State) throws {
        try AtomicFileWriter.writeJSON(state, to: stateFile.url)
    }

    private func mutationLock() throws -> FileLock {
        try ManagedFiles.directory(root, create: true)
        try ManagedFiles.directory(stateDirectory, create: true)
        try ManagedFiles.directory(versionsDirectory, create: true)
        return try FileLock(path: stateDirectory.appending("versions.lock")!, mode: .exclusive, owner: "DSH version store")
    }
}
