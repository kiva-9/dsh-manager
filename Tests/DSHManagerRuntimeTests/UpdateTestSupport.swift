import Foundation
import DSHManagerCore
import DSHManagerStorage
@testable import DSHManagerRuntime

enum WS06Fixtures {
    static let oldVersion = SemanticVersion(major: 1, minor: 0, patch: 0)
    static let newVersion = SemanticVersion(major: 2, minor: 0, patch: 0)

    static func candidate(version: SemanticVersion = newVersion) -> RegistryCandidate {
        RegistryCandidate(packageName: RegistryConfiguration.dshPackageName,
                          channel: .exact(version),
                          version: version,
                          registry: RegistryProvenance(
                            packumentURL: URL(string: "https://registry.example.test/packument")!,
                            tarballURL: URL(string: "https://registry.example.test/package-\(version.description).tgz")!,
                            integrity: "sha512-\(version.description)",
                            shasum: String(repeating: "a", count: 40),
                            fetchedAt: Date(timeIntervalSince1970: 1_700_000_000),
                            source: .official),
                          engines: EngineRequirements(nodeRange: ">=20.0.0"),
                          platform: PlatformRequirements(os: "darwin", architectures: ["arm64"]),
                          declaredFamilyVersion: version,
                          resolvedAt: Date(timeIntervalSince1970: 1_700_000_000))
    }

    static func prepared(version: SemanticVersion = newVersion,
                         compatible: Bool = true) -> PreparedRelease {
        let candidate = candidate(version: version)
        return PreparedRelease(
            candidate: candidate,
            lockfile: LockfileDescriptor(lockfileHash: "lock-\(version.description)",
                                         nodeVersion: SemanticVersion(major: 20, minor: 0, patch: 0),
                                         nodeABI: "115",
                                         npmVersion: SemanticVersion(major: 10, minor: 0, patch: 0),
                                         dependencies: [],
                                         optionalDependencySetHash: "optional-\(version.description)",
                                         scriptSetHash: "scripts-\(version.description)",
                                         generatedAt: Date(timeIntervalSince1970: 1_700_000_000)),
            familyVersion: version,
            optionalDependencySetHash: "optional-\(version.description)",
            lifecycleScripts: [],
            upgradeGuideEntries: [],
            compatibility: CompatibilityReport(isCompatible: compatible,
                                               requiresBackup: true,
                                               hasIrreversibleMigrations: false,
                                               issues: compatible ? [] : ["fixture incompatibility"],
                                               evaluatedAt: Date(timeIntervalSince1970: 1_700_000_000)),
            preparedAt: Date(timeIntervalSince1970: 1_700_000_000))
    }

    static func resolved(_ prepared: PreparedRelease) -> ResolvedRelease {
        ResolvedRelease(prepared: prepared,
                        installKey: InstallCacheKey("install-\(prepared.candidate.version.description)"),
                        generationManifestHash: "manifest-\(prepared.candidate.version.description)")
    }

    static func node(_ root: AbsolutePath) -> NodeRuntimeIdentity {
        NodeRuntimeIdentity(id: "node-fixture",
                            version: SemanticVersion(major: 20, minor: 0, patch: 0),
                            abi: "115",
                            os: "darwin",
                            arch: "arm64",
                            downloadURL: URL(string: "https://node.example.test/node.tar.gz")!,
                            sha256: String(repeating: "b", count: 64),
                            signatureStatus: .adHocSigned,
                            directory: root.appending("runtimes/node") ?? root)
    }

    static func runtime(id: RuntimeGenerationID,
                        instanceID: InstanceID,
                        root: AbsolutePath,
                        prepared: PreparedRelease) -> RuntimeGeneration {
        let directory = (root.appending("generations") ?? root).appending(id.rawValue) ?? root
        return RuntimeGeneration(id: id,
                                 instanceID: instanceID,
                                 release: resolved(prepared),
                                 node: node(root),
                                 installKey: resolved(prepared).installKey,
                                 directory: directory,
                                 manifestHash: "runtime-\(id.rawValue)",
                                 state: .verified,
                                 createdAt: Date(timeIntervalSince1970: 1_700_000_000))
    }

    static func data(id: DataGenerationID,
                     instanceID: InstanceID,
                     root: AbsolutePath,
                     parentID: DataGenerationID? = nil) -> DataGeneration {
        let directory = (root.appending("data-generations") ?? root).appending(id.rawValue) ?? root
        return DataGeneration(id: id,
                              instanceID: instanceID,
                              parentID: parentID,
                              directory: directory,
                              dshHome: directory.appending("dsh-home") ?? directory,
                              agentsHome: directory.appending("agents-home") ?? directory,
                              manifestHash: "data-\(id.rawValue)",
                              state: .verified,
                              createdAt: Date(timeIntervalSince1970: 1_700_000_000))
    }

    static func activation(id: ActivationID,
                           instanceID: InstanceID,
                           runtimeID: RuntimeGenerationID,
                           dataID: DataGenerationID) -> ActivationRecord {
        ActivationRecord(id: id,
                         instanceID: instanceID,
                         runtimeGenerationID: runtimeID,
                         dataGenerationID: dataID,
                         manifestHash: "activation-\(id.rawValue)",
                         createdAt: Date(timeIntervalSince1970: 1_700_000_000),
                         activatedAt: Date(timeIntervalSince1970: 1_700_000_001))
    }

    static func instance(id: InstanceID = "instance", root: AbsolutePath, current: ActivationID? = nil) -> Instance {
        let directory = (root.appending("instances") ?? root).appending(id.rawValue) ?? root
        return Instance(id: id,
                        displayName: "Fixture Instance",
                        profileName: "fixture-profile",
                        dshHome: directory.appending("data/dsh-home") ?? directory,
                        agentsHome: directory.appending("data/agents-home") ?? directory,
                        portPolicy: .automatic,
                        launchArguments: [],
                        autoStart: false,
                        desiredChannel: .exact(newVersion),
                        currentActivationID: current,
                        previousActivationID: nil,
                        sharedRoots: [],
                        revision: 1,
                        createdAt: Date(timeIntervalSince1970: 1_700_000_000),
                        updatedAt: Date(timeIntervalSince1970: 1_700_000_000))
    }

    static func process(_ activation: ActivationRecord,
                        runtime: RuntimeGeneration,
                        data: DataGeneration,
                        pid: Int32 = 101) -> ProcessHandle {
        ProcessHandle(instanceID: activation.instanceID,
                      launchID: LaunchID("launch-\(activation.id.rawValue)"),
                      activationID: activation.id,
                      runtimeGenerationID: runtime.id,
                      dataGenerationID: data.id,
                      pid: pid,
                      processGroupID: pid,
                      processStartTime: 1234,
                      executableIdentity: "fixture-node",
                      startedAt: Date(timeIntervalSince1970: 1_700_000_002))
    }

    static func backup(id: BackupID = "backup",
                       instanceID: InstanceID = "instance",
                       kind: BackupKind = .manual,
                       root: AbsolutePath? = nil) -> Backup {
        Backup(id: id,
               instanceID: instanceID,
               kind: kind,
               sourceGenerationID: "runtime-old",
               scope: BackupCoordinator.updateScope,
               manifestPath: (root ?? AbsolutePath("/tmp/ws06")!).appending("backups/\(id.rawValue)/manifest.json") ?? AbsolutePath("/tmp/ws06/backup.json")!,
               manifestHash: "backup-manifest-\(id.rawValue)",
               totalBytes: 1024,
               credentialsEncrypted: true,
               state: .complete,
               createdAt: Date(timeIntervalSince1970: 1_700_000_000),
               expiresAt: nil)
    }

    static func manifest(_ backup: Backup) -> BackupManifest {
        BackupManifest(backupID: backup.id,
                       manifestHash: backup.manifestHash,
                       fileCount: 1,
                       totalBytes: backup.totalBytes,
                       credentialsEncrypted: true,
                       permissionsValidated: true,
                       verifiedAt: Date())
    }

    static func smoke(_ runtime: RuntimeGeneration, _ data: DataGeneration, passed: Bool = true) -> SmokeReport {
        SmokeReport(generationID: runtime.id,
                    dataGenerationID: data.id,
                    versionPassed: passed,
                    helpPassed: passed,
                    webPassed: passed,
                    nativePassed: passed,
                    testedAt: Date(),
                    diagnostics: passed ? [] : ["fixture smoke failure"])
    }

    static func health(ready: Bool = true) -> HealthReport {
        HealthReport(readyURL: ready ? URL(string: "http://127.0.0.1:1234/?token=fixture")! : nil,
                     hasCurrentReadyLog: ready,
                     httpStatus: ready ? 303 : nil,
                     cookiePresent: ready,
                     apiCapability: .notProbed,
                     latency: nil,
                     probedAt: Date(),
                     failureReason: ready ? nil : "fixture health failure")
    }

    static func confirmation(valid: Bool = true) -> InstallConfirmation {
        InstallConfirmation(confirmsStopInstance: valid,
                            acknowledgesTaskStateUnknown: valid,
                            acknowledgesDataMigration: valid,
                            acknowledgesRollbackLimits: valid,
                            confirmedAt: Date())
    }

    static func names(_ phases: [UpdatePhase]) -> [String] {
        phases.map(\.serializedName)
    }
}
