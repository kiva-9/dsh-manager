import Foundation
import XCTest
import DSHManagerCore
@testable import DSHManagerStorage

final class TemporaryRoot: @unchecked Sendable {
    let root: AbsolutePath

    init() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("dsh-storage-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        self.root = AbsolutePath(url.path)!
    }

    func path(_ components: String...) -> AbsolutePath {
        components.reduce(root) { $0.appending($1)! }
    }

    func file(_ components: String, contents: Data) throws -> URL {
        let path = components.split(separator: "/").map(String.init).reduce(root) { $0.appending($1)! }
        try FileManager.default.createDirectory(at: path.url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try contents.write(to: path.url)
        return path.url
    }

    deinit {
        try? FileManager.default.removeItem(at: root.url)
    }
}

extension Error {
    var dshCode: String {
        if let error = self as? any DomainError { return error.code }
        return String(describing: self)
    }
}

actor FakeKeychain: KeychainStoring {
    private var values: [KeychainDescriptor: Data] = [:]
    private var failReads = false
    private var failWrites = false

    func setFailReads(_ value: Bool) { failReads = value }
    func setFailWrites(_ value: Bool) { failWrites = value }
    func replace(_ data: Data, for descriptor: KeychainDescriptor) { values[descriptor] = data }

    func read(_ descriptor: KeychainDescriptor) async throws -> Data? {
        if failReads { throw NSError(domain: "FakeKeychain", code: 1) }
        return values[descriptor]
    }

    func write(_ data: Data, for descriptor: KeychainDescriptor) async throws {
        if failWrites { throw NSError(domain: "FakeKeychain", code: 2) }
        values[descriptor] = data
    }

    func delete(_ descriptor: KeychainDescriptor) async throws {
        values[descriptor] = nil
    }
}

enum Fixtures {
    static func candidate(version: SemanticVersion = SemanticVersion(major: 1, minor: 2, patch: 3)) -> RegistryCandidate {
        RegistryCandidate(packageName: "@deepseek-ai/dsh",
                          channel: .exact(version),
                          version: version,
                          registry: RegistryProvenance(packumentURL: URL(string: "https://registry.example.test/packument")!,
                                                        tarballURL: URL(string: "https://registry.example.test/package.tgz")!,
                                                        integrity: "sha512-test",
                                                        shasum: String(repeating: "a", count: 40),
                                                        fetchedAt: Date(timeIntervalSince1970: 1_700_000_000),
                                                        source: .official),
                          engines: EngineRequirements(nodeRange: "*"),
                          platform: PlatformRequirements(os: "darwin", architectures: ["arm64"]),
                          declaredFamilyVersion: version,
                          resolvedAt: Date(timeIntervalSince1970: 1_700_000_000))
    }

    static func prepared(version: SemanticVersion = SemanticVersion(major: 1, minor: 2, patch: 3)) -> PreparedRelease {
        let candidate = candidate(version: version)
        return PreparedRelease(candidate: candidate,
                               lockfile: LockfileDescriptor(lockfileHash: "lockfile",
                                                             nodeVersion: SemanticVersion(major: 20, minor: 0, patch: 0),
                                                             nodeABI: "115",
                                                             npmVersion: SemanticVersion(major: 10, minor: 0, patch: 0),
                                                             dependencies: [],
                                                             optionalDependencySetHash: "optional",
                                                             scriptSetHash: "scripts",
                                                             generatedAt: Date(timeIntervalSince1970: 1_700_000_000)),
                               familyVersion: version,
                               optionalDependencySetHash: "optional",
                               lifecycleScripts: [],
                               upgradeGuideEntries: [],
                               compatibility: CompatibilityReport(isCompatible: true,
                                                                  requiresBackup: false,
                                                                  hasIrreversibleMigrations: false,
                                                                  issues: [],
                                                                  evaluatedAt: Date(timeIntervalSince1970: 1_700_000_000)),
                               preparedAt: Date(timeIntervalSince1970: 1_700_000_000))
    }

    static func runtime(id: RuntimeGenerationID = "runtime",
                        instanceID: InstanceID = "instance",
                        directory: AbsolutePath,
                        state: RuntimeGenerationState = .staging) -> RuntimeGeneration {
        let prepared = prepared()
        let release = ResolvedRelease(prepared: prepared,
                                      installKey: "install",
                                      generationManifestHash: "release-manifest")
        let node = NodeRuntimeIdentity(id: "node",
                                       version: SemanticVersion(major: 20, minor: 0, patch: 0),
                                       abi: "115",
                                       os: "darwin",
                                       arch: "arm64",
                                       downloadURL: URL(string: "https://node.example.test/node")!,
                                       sha256: String(repeating: "b", count: 64),
                                       signatureStatus: .httpsAndSha256Only,
                                       directory: directory)
        return RuntimeGeneration(id: id,
                                 instanceID: instanceID,
                                 release: release,
                                 node: node,
                                 installKey: "install",
                                 directory: directory,
                                 manifestHash: "",
                                 state: state,
                                 createdAt: Date(timeIntervalSince1970: 1_700_000_000))
    }

    static func data(id: DataGenerationID = "data",
                     instanceID: InstanceID = "instance",
                     directory: AbsolutePath,
                     parentID: DataGenerationID? = nil,
                     state: DataGenerationState = .preparing) -> DataGeneration {
        DataGeneration(id: id,
                       instanceID: instanceID,
                       parentID: parentID,
                       directory: directory,
                       dshHome: directory.appending("dsh-home")!,
                       agentsHome: directory.appending("agents-home")!,
                       manifestHash: "",
                       state: state,
                       createdAt: Date(timeIntervalSince1970: 1_700_000_000))
    }

    static func draft(root: AbsolutePath,
                      instanceID: InstanceID? = nil) -> InstanceDraft {
        let instances = root.appending("instances")!
        let base = instanceID.map { instances.appending($0.rawValue)! } ?? instances.appending("instance")!
        return InstanceDraft(displayName: "Test Instance",
                             profileName: "test-profile",
                             dshHome: base.appending(relative: RelativePath(validating: "data/dsh-home")!),
                             agentsHome: base.appending(relative: RelativePath(validating: "data/agents-home")!),
                             portPolicy: .automatic,
                             launchArguments: [],
                             autoStart: false,
                             desiredChannel: .exact(SemanticVersion(major: 1, minor: 2, patch: 3)))
    }

    static func logEvent(id: LogEventID = "event",
                         instanceID: InstanceID? = "instance",
                         message: String = "hello",
                         metadata: [String: String] = [:],
                         level: LogLevel = .info,
                         source: LogSource = .manager,
                         timestamp: Date = Date(timeIntervalSince1970: 1_700_000_000)) -> LogEvent {
        LogEvent(id: id,
                 timestamp: timestamp,
                 instanceID: instanceID,
                 generationID: nil,
                 transactionID: nil,
                 source: source,
                 level: level,
                 message: message,
                 metadata: metadata,
                 redactionVersion: 0)
    }

    static func transaction(id: UpdateTransactionID = "transaction",
                            instanceID: InstanceID = "instance",
                            phase: UpdatePhase,
                            from: ActivationID? = "old",
                            target: ActivationID? = "new",
                            backupID: BackupID? = nil,
                            journalPath: AbsolutePath) -> UpdateTransaction {
        UpdateTransaction(id: id,
                          instanceID: instanceID,
                          fromActivationID: from,
                          target: prepared(),
                          targetGenerationID: "runtime",
                          targetDataGenerationID: "data",
                          targetActivationID: target,
                          phase: phase,
                          backupID: backupID,
                          journalPath: journalPath,
                          progress: TransactionProgress(currentStep: phase.serializedName),
                          confirmation: nil,
                          createdAt: Date(timeIntervalSince1970: 1_700_000_000),
                          updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
                          completedAt: nil)
    }
}
