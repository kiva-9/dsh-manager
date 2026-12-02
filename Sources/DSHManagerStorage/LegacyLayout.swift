import Darwin
import Foundation
import DSHManagerCore

// Read-only descriptions of the 1.x on-disk layout.
struct LegacyLayout {
    struct Source: Equatable {
        let candidate: LegacyDataCandidate
        let homes: EnvironmentTree.Homes
        let profile: String
        let settings: EnvironmentSettings
        let programID: String?
    }

    struct Survey {
        let status: LegacyMigrationStatus
        let sources: [Source]
    }

    private struct Instance: Decodable {
        let id: String
        let displayName: String
        let profileName: String
        let dshHome: AbsolutePath
        let agentsHome: AbsolutePath
        let autoStart: Bool
        let desiredChannel: SourceChannel
        let currentActivationID: String?
        let updatedAt: Date

        var settings: EnvironmentSettings {
            if case .npmDistTag(let name) = desiredChannel, EnvironmentStore.validChannel(name) {
                return EnvironmentSettings(channel: name, autoStart: autoStart)
            }
            return EnvironmentSettings(autoStart: autoStart)
        }
    }

    private struct Activation: Codable {
        let id: String
        let instanceID: String
        let runtimeGenerationID: String
        let dataGenerationID: String
        var manifestHash: String
        let createdAt: Date
        let activatedAt: Date?
    }

    private struct ActivationManifest: Decodable {
        let schemaVersion: Int
        let activation: Activation
    }

    private struct ActivationHash: Encodable { let activation: Activation }

    private struct DataRecord: Codable {
        let id: String
        let instanceID: String
        let parentID: String?
        let directory: AbsolutePath
        let dshHome: AbsolutePath
        let agentsHome: AbsolutePath
        var manifestHash: String
        let state: String
        let createdAt: Date
    }

    private struct FileEntry: Codable {
        let path: RelativePath
        let sha256: String
        let size: Int64
        let mode: UInt16
    }

    private struct DataManifest: Decodable {
        let schemaVersion: Int
        let generation: DataRecord
        let files: [FileEntry]
    }

    private struct DataHash: Encodable {
        let generation: DataRecord
        let files: [FileEntry]
    }

    private struct DataSource {
        let directory: AbsolutePath
        let homes: EnvironmentTree.Homes
        let record: DataRecord?
    }

    private struct ProgramRelease: Decodable {
        struct Prepared: Decodable { let candidate: RegistryCandidate }
        let prepared: Prepared
        let installKey: String
        let generationManifestHash: String
    }

    private struct ProgramManifest: Decodable {
        struct Record: Decodable {
            let id: String
            let directory: AbsolutePath
            let node: NodeRuntimeIdentity
            let release: ProgramRelease
            let manifestHash: String
            let state: String
        }
        let schemaVersion: Int
        let generation: Record
        let files: [FileEntry]
    }

    private struct Receipt: Decodable {
        let schemaVersion: Int
        let release: ProgramRelease
        let node: NodeRuntimeIdentity
        let cliRelativePath: RelativePath
        let createdAt: Date
    }

    private struct Package: Decodable {
        let name: String
        let version: String
        let cli: String

        private enum CodingKeys: String, CodingKey { case name, version, bin }

        init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            name = try values.decode(String.self, forKey: .name)
            version = try values.decode(String.self, forKey: .version)
            if let string = try? values.decode(String.self, forKey: .bin) {
                cli = string
            } else {
                let bins = try values.decode([String: String].self, forKey: .bin)
                cli = bins["dsh"] ?? ""
            }
        }
    }

    let root: AbsolutePath

    static func identityKey(_ id: String) -> String {
        UUID(uuidString: id)?.uuidString ?? id
    }

    func survey() throws -> Survey {
        let directory = root.appending("instances")!
        let dataRoot = root.appending("data-generations")!
        var instances: [String: (record: Instance, directory: AbsolutePath)] = [:]
        var records: [String: DataSource] = [:]
        var uncertain = false
        for name in try ManagedFiles.children(of: directory) {
            guard ManagedFiles.component(name) else { uncertain = true; continue }
            let instanceRoot = directory.appending(name)!
            guard (try? ManagedFiles.directory(instanceRoot)) == true,
                  let record = try? ManagedFiles.read(Instance.self, from: instanceRoot.appending("instance.json")!),
                  Self.identityKey(record.id) == Self.identityKey(name), EnvironmentMarker.validProfile(record.profileName),
                  instances[Self.identityKey(record.id)] == nil else {
                uncertain = true
                continue
            }
            instances[Self.identityKey(record.id)] = (record, instanceRoot)
        }
        for name in try ManagedFiles.children(of: dataRoot) {
            guard ManagedFiles.component(name) else { uncertain = true; continue }
            let data = dataRoot.appending(name)!
            guard (try? ManagedFiles.directory(data)) == true else { uncertain = true; continue }
            let homes = EnvironmentTree.Homes(dsh: data.appending("dsh-home")!, agents: data.appending("agents-home")!)
            guard (try? ManagedFiles.directory(homes.dsh)) == true, (try? ManagedFiles.directory(homes.agents)) == true else {
                uncertain = true
                continue
            }
            let record = try? verifiedData(at: data, homes: homes)
            if record == nil { uncertain = true }
            let id = Self.identityKey(name)
            if records[id] != nil { uncertain = true; continue }
            records[id] = DataSource(directory: data, homes: homes, record: record)
        }

        var ranked: [(source: Source, current: Bool)] = []
        for (instance, instanceRoot) in instances.values.sorted(by: { $0.record.id < $1.record.id }) {
            let link = instanceRoot.appending("current")!
            let pointedID = try pointer(at: link, prefix: "../../activations/")
            let ids = [pointedID, instance.currentActivationID].compactMap { $0 }
            var inspected = Set<String>()
            var hasValidatedCurrent = false
            for id in ids where inspected.insert(Self.identityKey(id)).inserted {
                guard let activation = try? activation(id, belongsTo: instance.id),
                      let data = records[Self.identityKey(activation.dataGenerationID)],
                      data.record.map({ Self.identityKey($0.instanceID) }) == Self.identityKey(instance.id) else {
                    continue
                }
                let current = Self.identityKey(id) == pointedID.map(Self.identityKey)
                    && Self.identityKey(id) == instance.currentActivationID.map(Self.identityKey)
                hasValidatedCurrent = hasValidatedCurrent || current
                let source = source(data: data, instance: instance, profile: instance.profileName,
                                    programID: activation.runtimeGenerationID,
                                    date: activation.activatedAt ?? activation.createdAt)
                ranked.append((source, current))
            }
            if !hasValidatedCurrent {
                if try !ids.isEmpty || ManagedFiles.metadata(link) != nil { uncertain = true }
                guard let data = try directData(of: instance) else {
                    if !hasManagedHomePaths(instance) { uncertain = true }
                    continue
                }
                if !ranked.contains(where: { $0.source.homes == data.homes && $0.source.profile == instance.profileName }) {
                    ranked.append((source(data: data, instance: instance, profile: instance.profileName, programID: nil,
                                          date: instance.updatedAt), false))
                    uncertain = true
                }
            }
        }
        let current = ranked.filter(\.current).map(\.source)
        for data in records.values.sorted(by: { $0.directory < $1.directory }) {
            guard !ranked.contains(where: { $0.source.homes == data.homes }) else { continue }
            let owner = data.record.map { Self.identityKey($0.instanceID) }
            let instance = owner.flatMap { instances[$0]?.record }
            if !current.contains(where: { owner == ownerID(for: $0, in: records) }) {
                uncertain = true
            }
            let profiles = try instance.map { [$0.profileName] } ?? recoverableProfiles(in: data.homes.dsh)
            for profile in profiles {
                ranked.append((source(data: data, instance: instance, profile: profile, programID: nil,
                                      date: data.record?.createdAt), false))
            }
        }
        let sorted = ranked.sorted {
            if $0.current != $1.current { return $0.current && !$1.current }
            let lhs = $0.source.candidate, rhs = $1.source.candidate
            if lhs.lastUsed != rhs.lastUsed { return (lhs.lastUsed ?? .distantPast) > (rhs.lastUsed ?? .distantPast) }
            return lhs.id < rhs.id
        }
        var seen = Set<String>()
        let sources = sorted.map(\.source).filter { seen.insert($0.candidate.id).inserted }
        if current.count == 1, !uncertain { return Survey(status: .automatic(current[0].candidate), sources: sources) }
        if !sources.isEmpty { return Survey(status: .choose(sources.map(\.candidate)), sources: sources) }
        if uncertain {
            throw ManagedFiles.failure("legacy_unreadable", "Old DSH data was found, but its source could not be safely identified.", root)
        }
        return Survey(status: .fresh, sources: [])
    }

    private func verifiedData(at directory: AbsolutePath, homes: EnvironmentTree.Homes) throws -> DataRecord? {
        guard let manifest = try ManagedFiles.read(DataManifest.self, from: directory.appending("manifest.json")!),
              manifest.schemaVersion == 1, Self.identityKey(manifest.generation.id) == Self.identityKey(directory.lastPathComponent),
              ManagedFiles.sameLocation(manifest.generation.directory, directory),
              ManagedFiles.sameLocation(manifest.generation.dshHome, homes.dsh),
              ManagedFiles.sameLocation(manifest.generation.agentsHome, homes.agents),
              ["verified", "active", "retained"].contains(manifest.generation.state) else { return nil }
        var normalized = manifest.generation
        normalized.manifestHash = ""
        guard try StorageSupport.sha256(DataHash(generation: normalized, files: manifest.files)) == manifest.generation.manifestHash else {
            return nil
        }
        return manifest.generation
    }

    private func activation(_ id: String, belongsTo instanceID: String) throws -> Activation? {
        guard ManagedFiles.component(id), let directory = root.appending("activations")?.appending(id),
              try ManagedFiles.isRealDescendant(directory, of: root, finalType: S_IFDIR),
              let manifest = try ManagedFiles.read(ActivationManifest.self, from: directory.appending("manifest.json")!),
              manifest.schemaVersion == 1, Self.identityKey(manifest.activation.id) == Self.identityKey(id),
              Self.identityKey(manifest.activation.instanceID) == Self.identityKey(instanceID),
              ManagedFiles.component(manifest.activation.runtimeGenerationID),
              ManagedFiles.component(manifest.activation.dataGenerationID),
              try pointer(at: directory.appending("runtime")!, prefix: "../../generations/").map(Self.identityKey) == Self.identityKey(manifest.activation.runtimeGenerationID),
              try pointer(at: directory.appending("data")!, prefix: "../../data-generations/").map(Self.identityKey) == Self.identityKey(manifest.activation.dataGenerationID) else { return nil }
        var normalized = manifest.activation
        normalized.manifestHash = ""
        guard try StorageSupport.sha256(ActivationHash(activation: normalized)) == manifest.activation.manifestHash else {
            return nil
        }
        return manifest.activation
    }

    private func pointer(at path: AbsolutePath, prefix: String) throws -> String? {
        guard let info = try ManagedFiles.metadata(path), info.st_mode & S_IFMT == S_IFLNK else { return nil }
        let target = try FileManager.default.destinationOfSymbolicLink(atPath: path.rawValue)
        guard target.hasPrefix(prefix) else { return nil }
        let id = String(target.dropFirst(prefix.count))
        return ManagedFiles.component(id) ? id : nil
    }

    private func directData(of instance: Instance) throws -> DataSource? {
        for name in ["instances", "data-generations"] {
            let base = root.appending(name)!
            guard let data = try ManagedFiles.managedDirectory(instance.dshHome, under: base),
                  let agents = try ManagedFiles.managedDirectory(instance.agentsHome, under: base),
                  data != agents, !data.rawValue.hasPrefix(agents.rawValue + "/"),
                  !agents.rawValue.hasPrefix(data.rawValue + "/") else { continue }
            let container = AbsolutePath(data.url.deletingLastPathComponent().path)!
            return DataSource(directory: container, homes: .init(dsh: data, agents: agents), record: nil)
        }
        return nil
    }

    private func hasManagedHomePaths(_ instance: Instance) -> Bool {
        ["instances", "data-generations"].contains { name in
            let prefix = root.appending(name)!.rawValue + "/"
            return instance.dshHome.rawValue.hasPrefix(prefix) && instance.agentsHome.rawValue.hasPrefix(prefix)
        }
    }

    private func source(data: DataSource, instance: Instance?, profile: String, programID: String?, date: Date?) -> Source {
        let base = instance?.displayName ?? "Recovered DSH data"
        let name = (instance == nil && profile != "web") ? "\(base) • \(profile)" : base
        let id = StorageSupport.sha256(Data([data.homes.dsh.rawValue, data.homes.agents.rawValue, profile]
            .joined(separator: "\0").utf8))
        let version = programID.flatMap { try? programManifest(id: $0).generation.release.prepared.candidate.version.description }
        return Source(candidate: LegacyDataCandidate(id: id, displayName: name, location: data.directory,
                                                     version: version, lastUsed: date),
                      homes: data.homes, profile: profile, settings: instance?.settings ?? EnvironmentSettings(),
                      programID: programID)
    }

    private func ownerID(for source: Source, in records: [String: DataSource]) -> String? {
        records.values.first(where: { $0.homes == source.homes })?.record.map { Self.identityKey($0.instanceID) }
    }

    private func recoverableProfiles(in home: AbsolutePath) throws -> [String] {
        let profiles = home.appending("profiles")!
        let names = try ManagedFiles.children(of: profiles).filter { name in
            EnvironmentMarker.validProfile(name) && (try? ManagedFiles.directory(profiles.appending(name)!)) == true
        }
        return names.isEmpty ? ["web"] : names
    }

    func verifiedProgram(id: String) throws -> InstalledVersion {
        let manifest = try programManifest(id: id, verifyHash: true)
        let record = manifest.generation
        let candidate = record.release.prepared.candidate
        let directory = root.appending("generations")!.appending(id)!
        let package = directory.appending(relative: RelativePath("prefix/node_modules/@deepseek-ai/dsh")!)
        let packageFile = package.appending("package.json")!
        let receiptPath = RelativePath("install-receipt.json")!
        let allowedRegistry: (URL) -> Bool = { $0.scheme == "https" && $0.host == "registry.npmjs.org" && ($0.port == nil || $0.port == 443) }
        guard candidate.packageName == "@deepseek-ai/dsh", candidate.registry.source == .official,
              allowedRegistry(candidate.registry.packumentURL), allowedRegistry(candidate.registry.tarballURL),
              try ManagedFiles.isRealDescendant(packageFile, of: directory, finalType: S_IFREG),
              let packageJSON = try ManagedFiles.read(Package.self, from: packageFile),
              packageJSON.name == candidate.packageName, packageJSON.version == candidate.version.description,
              let bin = RelativePath(packageJSON.cli), !bin.rawValue.isEmpty,
              let receipt = try ManagedFiles.read(Receipt.self, from: directory.appending(relative: receiptPath)),
              receipt.schemaVersion == 1, receipt.node == record.node,
              receipt.release.prepared.candidate == candidate, receipt.release.installKey == record.release.installKey,
              receipt.release.generationManifestHash == record.release.generationManifestHash else {
            throw ManagedFiles.failure("legacy_program_unverified", "The old official DSH installation could not be verified.", directory)
        }
        let cli = RelativePath("prefix/" + receipt.cliRelativePath.rawValue)!
        let cliPath = directory.appending(relative: cli)
        guard cliPath == package.appending(relative: bin),
              let nodeDirectory = try ManagedFiles.managedDirectory(record.node.directory, under: root),
              let nodePath = nodeDirectory.appending("bin")?.appending("node"),
              try ManagedFiles.isRealDescendant(cliPath, of: package, finalType: S_IFREG),
              try ManagedFiles.isRealDescendant(nodePath, of: root, finalType: S_IFREG),
              FileManager.default.isExecutableFile(atPath: nodePath.rawValue),
              manifest.files.contains(where: { $0.path == cli }),
              manifest.files.contains(where: { $0.path == receiptPath }),
              manifest.files.contains(where: { directory.appending(relative: $0.path) == packageFile }) else {
            throw ManagedFiles.failure("legacy_program_unverified", "The old official DSH executable could not be verified.", directory)
        }
        for entry in manifest.files {
            let path = directory.appending(relative: entry.path)
            guard try ManagedFiles.isRealDescendant(path, of: directory, finalType: S_IFREG),
                  let info = try ManagedFiles.metadata(path), info.st_size == entry.size,
                  info.st_mode & 0o777 == entry.mode, try StorageSupport.sha256(ManagedFiles.readFile(path)) == entry.sha256 else {
                throw ManagedFiles.failure("legacy_program_unverified", "A file in the old DSH installation could not be verified.", path)
            }
        }
        let node = NodeRuntimeIdentity(id: record.node.id, version: record.node.version, abi: record.node.abi,
                                       os: record.node.os, arch: record.node.arch, downloadURL: record.node.downloadURL,
                                       sha256: record.node.sha256, signatureStatus: record.node.signatureStatus,
                                       directory: nodeDirectory)
        return InstalledVersion(id: candidate.version.description, release: candidate, node: node,
                                directory: directory, cliRelativePath: cli, installedAt: receipt.createdAt)
    }

    private func programManifest(id: String, verifyHash: Bool = false) throws -> ProgramManifest {
        guard ManagedFiles.component(id), let directory = root.appending("generations")?.appending(id),
              try ManagedFiles.isRealDescendant(directory, of: root, finalType: S_IFDIR) else {
            throw ManagedFiles.failure("legacy_program_unverified", "The old DSH program directory could not be verified.", root)
        }
        let bytes = try ManagedFiles.readFile(directory.appending("manifest.json")!)
        let manifest = try StorageSupport.jsonDecoder.decode(ProgramManifest.self, from: bytes)
        guard manifest.schemaVersion == 1, Self.identityKey(manifest.generation.id) == Self.identityKey(id),
              ManagedFiles.sameLocation(manifest.generation.directory, directory),
              ["verified", "active", "retained"].contains(manifest.generation.state),
              !verifyHash || programManifestHashMatches(bytes, storedHash: manifest.generation.manifestHash) else {
            throw ManagedFiles.failure("legacy_program_unverified", "The old DSH program record could not be verified.", directory)
        }
        return manifest
    }

    private func programManifestHashMatches(_ bytes: Data, storedHash: String) -> Bool {
        // 1.x hashed the sorted JSON without its outer schemaVersion field and
        // with the hash field empty. Keep the old numeric encodings verbatim.
        let schemaField = Data(",\"schemaVersion\":1}".utf8)
        let hashField = Data("\"manifestHash\":\"\(storedHash)\"".utf8)
        guard storedHash.utf8.count == 64, bytes.suffix(schemaField.count) == schemaField else { return false }
        var payload = Data(bytes.dropLast(schemaField.count))
        payload.append(0x7D)
        guard let field = payload.range(of: hashField), payload[field.upperBound...].range(of: hashField) == nil else { return false }
        payload.replaceSubrange(field, with: Data("\"manifestHash\":\"\"".utf8))
        return StorageSupport.sha256(payload) == storedHash
    }
}
