import Foundation
import DSHManagerCore
import DSHManagerStorage

final class HistoryTemporaryRoot {
    let url: URL

    init() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("dsh-history-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        self.url = url
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }
}

enum HistoryModelFixtures {
    static func instance(id: InstanceID = InstanceID(UUID().uuidString),
                         current: ActivationID? = nil,
                         previous: ActivationID? = nil) -> Instance {
        Instance(id: id,
                 displayName: "Fixture \(id.rawValue)",
                 profileName: "fixture-profile",
                 dshHome: AbsolutePath("/tmp/fixture-dsh-home")!,
                 agentsHome: AbsolutePath("/tmp/fixture-agents-home")!,
                 portPolicy: .automatic,
                 launchArguments: [],
                 autoStart: false,
                 desiredChannel: .npmDistTag(name: "fixture-channel"),
                 currentActivationID: current,
                 previousActivationID: previous,
                 sharedRoots: [],
                 revision: 1,
                 createdAt: Date(timeIntervalSince1970: 1_700_000_000),
                 updatedAt: Date(timeIntervalSince1970: 1_700_000_000))
    }

    static func preparedRelease(version: SemanticVersion) -> PreparedRelease {
        let candidate = RegistryCandidate(
            packageName: "@deepseek-ai/dsh",
            channel: .exact(version),
            version: version,
            registry: RegistryProvenance(
                packumentURL: URL(string: "https://registry.example.invalid/packument")!,
                tarballURL: URL(string: "https://registry.example.invalid/dsh.tgz")!,
                integrity: "sha512-fixture",
                shasum: String(repeating: "a", count: 40),
                fetchedAt: Date(timeIntervalSince1970: 1_700_000_000),
                source: .official
            ),
            engines: EngineRequirements(nodeRange: ">=1.0.0"),
            platform: PlatformRequirements(os: "macos", architectures: ["arm64"]),
            declaredFamilyVersion: version,
            resolvedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let lockfile = LockfileDescriptor(
            lockfileHash: String(repeating: "b", count: 64),
            nodeVersion: version,
            nodeABI: "fixture-abi",
            npmVersion: version,
            dependencies: [],
            optionalDependencySetHash: String(repeating: "c", count: 64),
            scriptSetHash: String(repeating: "d", count: 64),
            generatedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        return PreparedRelease(
            candidate: candidate,
            lockfile: lockfile,
            familyVersion: version,
            optionalDependencySetHash: lockfile.optionalDependencySetHash,
            lifecycleScripts: [],
            upgradeGuideEntries: [],
            compatibility: CompatibilityReport(isCompatible: true,
                                               requiresBackup: false,
                                               hasIrreversibleMigrations: false,
                                               issues: [],
                                               evaluatedAt: Date(timeIntervalSince1970: 1_700_000_000)),
            preparedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
    }

    static func runtimeGeneration(id: RuntimeGenerationID,
                                  instanceID: InstanceID,
                                  version: SemanticVersion,
                                  directory: AbsolutePath,
                                  state: RuntimeGenerationState = .retained) -> RuntimeGeneration {
        let prepared = preparedRelease(version: version)
        let release = ResolvedRelease(prepared: prepared,
                                      installKey: InstallCacheKey("fixture-\(id.rawValue)"),
                                      generationManifestHash: String(repeating: "e", count: 64))
        let node = NodeRuntimeIdentity(
            id: NodeRuntimeID("node-\(id.rawValue)"),
            version: version,
            abi: "fixture-abi",
            os: "macos",
            arch: "arm64",
            downloadURL: URL(string: "https://node.example.invalid/node.tar.gz")!,
            sha256: String(repeating: "f", count: 64),
            signatureStatus: .httpsAndSha256Only,
            directory: directory
        )
        return RuntimeGeneration(id: id,
                                 instanceID: instanceID,
                                 release: release,
                                 node: node,
                                 installKey: release.installKey,
                                 directory: directory,
                                 manifestHash: String(repeating: "1", count: 64),
                                 state: state,
                                 createdAt: Date(timeIntervalSince1970: 1_700_000_000))
    }

    static func dataGeneration(id: DataGenerationID,
                               instanceID: InstanceID,
                               directory: AbsolutePath,
                               state: DataGenerationState = .retained,
                               parentID: DataGenerationID? = nil) -> DataGeneration {
        DataGeneration(id: id,
                       instanceID: instanceID,
                       parentID: parentID,
                       directory: directory,
                       dshHome: directory.appending("dsh-home") ?? directory,
                       agentsHome: directory.appending("agents-home") ?? directory,
                       manifestHash: String(repeating: "2", count: 64),
                       state: state,
                       createdAt: Date(timeIntervalSince1970: 1_700_000_000))
    }

    static func activation(id: ActivationID,
                           instanceID: InstanceID,
                           runtimeID: RuntimeGenerationID,
                           dataID: DataGenerationID,
                           activatedAt: Date? = nil) -> ActivationRecord {
        ActivationRecord(id: id,
                         instanceID: instanceID,
                         runtimeGenerationID: runtimeID,
                         dataGenerationID: dataID,
                         manifestHash: String(repeating: "3", count: 64),
                         createdAt: Date(timeIntervalSince1970: 1_700_000_000),
                         activatedAt: activatedAt)
    }

    static func backup(id: BackupID = BackupID(UUID().uuidString),
                       instanceID: InstanceID,
                       state: BackupState = .complete,
                       sourceGenerationID: RuntimeGenerationID? = nil,
                       credentialsEncrypted: Bool = true,
                       totalBytes: Int64 = 10) -> Backup {
        Backup(id: id,
               instanceID: instanceID,
               kind: .manual,
               sourceGenerationID: sourceGenerationID,
               scope: [.dshHome, .credentials],
               manifestPath: AbsolutePath("/tmp/fixture-backup-manifest.json")!,
               manifestHash: String(repeating: "4", count: 64),
               totalBytes: totalBytes,
               credentialsEncrypted: credentialsEncrypted,
               state: state,
               createdAt: Date(timeIntervalSince1970: 1_700_000_000),
               expiresAt: nil)
    }

    static func backupManifest(for backup: Backup) -> BackupManifest {
        BackupManifest(backupID: backup.id,
                       manifestHash: backup.manifestHash,
                       fileCount: 1,
                       totalBytes: backup.totalBytes,
                       credentialsEncrypted: backup.credentialsEncrypted,
                       permissionsValidated: true,
                       verifiedAt: Date(timeIntervalSince1970: 1_700_000_100))
    }

    static func transaction(id: UpdateTransactionID,
                            instanceID: InstanceID,
                            phase: UpdatePhase,
                            targetGenerationID: RuntimeGenerationID? = nil,
                            targetDataGenerationID: DataGenerationID? = nil,
                            targetActivationID: ActivationID? = nil,
                            backupID: BackupID? = nil) -> UpdateTransaction {
        UpdateTransaction(
            id: id,
            instanceID: instanceID,
            fromActivationID: nil,
            target: preparedRelease(version: SemanticVersion(major: 1, minor: 2, patch: 3)),
            targetGenerationID: targetGenerationID,
            targetDataGenerationID: targetDataGenerationID,
            targetActivationID: targetActivationID,
            phase: phase,
            backupID: backupID,
            journalPath: AbsolutePath("/tmp/fixture-journal.json")!,
            progress: TransactionProgress(currentStep: "fixture"),
            confirmation: nil,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            updatedAt: Date(timeIntervalSince1970: 1_700_000_100),
            completedAt: nil
        )
    }
}
