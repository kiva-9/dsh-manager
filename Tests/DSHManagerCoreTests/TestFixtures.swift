import Foundation
import Testing
@testable import DSHManagerCore

enum Fixtures {
    static let now = Date(timeIntervalSince1970: 1_000_000)

    static func version(_ raw: String) throws -> SemanticVersion {
        try #require(SemanticVersion(raw))
    }

    static func path(_ raw: String) throws -> AbsolutePath {
        try #require(AbsolutePath(validating: raw))
    }

    static func relativePath(_ raw: String) throws -> RelativePath {
        try #require(RelativePath(validating: raw))
    }

    static func candidate(channel: SourceChannel? = nil) throws -> RegistryCandidate {
        let version = try version("1.2.3")
        return RegistryCandidate(
            packageName: "@deepseek-ai/dsh",
            channel: channel ?? .npmDistTag(name: "latest"),
            version: version,
            registry: RegistryProvenance(
                packumentURL: try #require(URL(string: "https://registry.npmjs.org/@deepseek-ai%2fdsh")),
                tarballURL: try #require(URL(string: "https://registry.npmjs.org/@deepseek-ai/dsh/-/dsh-1.2.3.tgz")),
                integrity: "sha512-test-integrity",
                shasum: "test-shasum",
                fetchedAt: now,
                source: .official
            ),
            engines: EngineRequirements(nodeRange: "^20.0.0 || >=22.0.0"),
            platform: PlatformRequirements(os: "macos", architectures: ["arm64"]),
            declaredFamilyVersion: version,
            resolvedAt: now
        )
    }

    static func prepared(candidate: RegistryCandidate? = nil) throws -> PreparedRelease {
        let resolvedCandidate = try candidate ?? self.candidate()
        return PreparedRelease(
            candidate: resolvedCandidate,
            lockfile: LockfileDescriptor(
                lockfileHash: "lockfile-hash",
                nodeVersion: try version("22.1.0"),
                nodeABI: "127",
                npmVersion: try version("10.5.0"),
                dependencies: [],
                optionalDependencySetHash: "optional-set-hash",
                scriptSetHash: "script-set-hash",
                generatedAt: now
            ),
            familyVersion: resolvedCandidate.version,
            optionalDependencySetHash: "optional-set-hash",
            lifecycleScripts: [],
            upgradeGuideEntries: [UpgradeGuideEntry(
                title: "Migration",
                summary: "Review data migration requirements.",
                sourcePath: try relativePath("docs/upgrade-guide/README.md"),
                contentHash: "guide-hash",
                risk: .backupRequired
            )],
            compatibility: CompatibilityReport(
                isCompatible: true,
                requiresBackup: true,
                hasIrreversibleMigrations: false,
                issues: [],
                evaluatedAt: now
            ),
            preparedAt: now
        )
    }

    static func resolved(prepared: PreparedRelease? = nil) throws -> ResolvedRelease {
        ResolvedRelease(
            prepared: try prepared ?? self.prepared(),
            installKey: "install-cache-key",
            generationManifestHash: "generation-manifest-hash"
        )
    }

    static func node() throws -> NodeRuntimeIdentity {
        NodeRuntimeIdentity(
            id: "node-runtime",
            version: try version("22.1.0"),
            abi: "127",
            os: "macos",
            arch: "arm64",
            downloadURL: try #require(URL(string: "https://nodejs.org/dist/v22.1.0/node-v22.1.0-darwin-arm64.tar.gz")),
            sha256: "node-sha256",
            signatureStatus: .httpsAndSha256Only,
            directory: try path("/tmp/dsh-manager-tests/node")
        )
    }

    static func runtimeGeneration() throws -> RuntimeGeneration {
        let resolved = try resolved()
        return RuntimeGeneration(
            id: "runtime-generation",
            instanceID: "instance",
            release: resolved,
            node: try node(),
            installKey: resolved.installKey,
            directory: try path("/tmp/dsh-manager-tests/generations/runtime"),
            manifestHash: "runtime-manifest",
            state: .active,
            createdAt: now
        )
    }

    static func dataGeneration() throws -> DataGeneration {
        DataGeneration(
            id: "data-generation",
            instanceID: "instance",
            parentID: nil,
            directory: try path("/tmp/dsh-manager-tests/data-generations/data"),
            dshHome: try path("/tmp/dsh-manager-tests/data-generations/data/dsh-home"),
            agentsHome: try path("/tmp/dsh-manager-tests/data-generations/data/agents-home"),
            manifestHash: "data-manifest",
            state: .active,
            createdAt: now
        )
    }

    static func activation(runtimeID: RuntimeGenerationID = "runtime-generation",
                           dataID: DataGenerationID = "data-generation") throws -> ActivationRecord {
        ActivationRecord(
            id: "activation",
            instanceID: "instance",
            runtimeGenerationID: runtimeID,
            dataGenerationID: dataID,
            manifestHash: "activation-manifest",
            createdAt: now,
            activatedAt: now
        )
    }

    static func instance() throws -> Instance {
        Instance(
            id: "instance",
            displayName: "Test Instance",
            profileName: "work",
            dshHome: try path("/tmp/dsh-manager-tests/instance/dsh-home"),
            agentsHome: try path("/tmp/dsh-manager-tests/instance/agents-home"),
            portPolicy: .automatic,
            launchArguments: [.trustedHost(loopbackLiteral: "127.0.0.1")],
            autoStart: false,
            desiredChannel: .npmDistTag(name: "latest"),
            currentActivationID: "activation",
            previousActivationID: nil,
            sharedRoots: [],
            revision: 1,
            createdAt: now,
            updatedAt: now
        )
    }

    static func healthSnapshot(api: APICapability = .available) throws -> HealthSnapshot {
        HealthSnapshot(
            readyURL: try #require(URL(string: "http://127.0.0.1:3080/")),
            httpStatus: 303,
            cookiePresent: true,
            apiCapability: api,
            latency: .milliseconds(12),
            verifiedAt: now,
            observedAt: now
        )
    }

    static func freshEvidence(now: Date = Fixtures.now) -> EvidenceFreshness {
        EvidenceFreshness(sources: [
            EvidenceSourceStatus(source: .processSupervisor, observedAt: now, expiresAt: now.addingTimeInterval(60), coverage: .complete),
            EvidenceSourceStatus(source: .healthProbe, observedAt: now, expiresAt: now.addingTimeInterval(60), coverage: .complete)
        ])
    }

    static func projection(process: ProcessLiveness = .running,
                           health: HealthState? = nil,
                           update: UpdatePhase = .idle,
                           evidence: EvidenceFreshness? = nil,
                           now: Date = Fixtures.now) throws -> InstanceStateProjection {
        let resolvedHealth = try health ?? .ready(try healthSnapshot())
        return InstanceStateProjection(
            instanceID: "instance",
            process: process,
            health: resolvedHealth,
            task: .unknown(.unsupported(observedAt: now)),
            update: update,
            evidence: evidence ?? freshEvidence(now: now),
            storage: nil,
            observedAt: now
        )
    }

    static func processExit(kind: ProcessExitKind = .normal,
                            exitCode: Int32 = 1,
                            signal: Int32? = nil,
                            expected: Bool = false) -> ProcessExit {
        ProcessExit(kind: kind,
                    exitCode: exitCode,
                    signal: signal,
                    reason: expected ? .userRequested : nil,
                    diagnosticPath: nil,
                    exitedAt: now,
                    isExpected: expected)
    }

    static func backup(id: BackupID = "backup", createdAt: Date = now, state: BackupState = .complete) throws -> Backup {
        Backup(
            id: id,
            instanceID: "instance",
            kind: .manual,
            sourceGenerationID: "runtime-generation",
            scope: [.dshHome, .agentsHome],
            manifestPath: try path("/tmp/dsh-manager-tests/backups/\(id.rawValue)/manifest.json"),
            manifestHash: "backup-manifest-\(id.rawValue)",
            totalBytes: 100,
            credentialsEncrypted: true,
            state: state,
            createdAt: createdAt,
            expiresAt: nil
        )
    }
}
