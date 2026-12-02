import CryptoKit
import DSHManagerCore
import DSHManagerRuntime
import DSHManagerStorage
import Foundation

enum InstallCommand {
    private static let faults = ["none", "sri", "family", "node", "native", "smoke"]

    static func run(options: CLIOptions, writer: JSONLWriter) async throws -> Int32 {
        let fault = options.value("fault") ?? "none"
        guard faults.contains(fault) else {
            throw SmokeError("install.fault_invalid", "The requested install fault is not supported.", exitCode: 2)
        }
        let root = try TemporaryRoot(explicitPath: options.value("root"), keepRoot: options.flag("keep-root"))
        defer { root.cleanup() }
        let managerRoot = root.path.appending("manager")!
        try makePrivateDirectory(managerRoot)
        let configuration = try RegistryCommand.registryConfiguration(options: options)
        let registry = DSHManagerRuntime.RegistryClient(configuration: configuration)
        let packageName = RegistryConfiguration.dshPackageName
        let selection = try await resolveCandidate(options: options, registry: registry, packageName: packageName, writer: writer)
        let candidate = try applyingFault(fault, to: selection.candidate)

        writer.emit(InstallResolution(packageName: candidate.packageName, channel: selection.label,
                                      exactVersion: candidate.version.description, resolvedAt: candidate.resolvedAt,
                                      integrityPrefix: String(candidate.registry.integrity.prefix(24)), nodeRange: candidate.engines.nodeRange,
                                      source: RegistryCommand.sourceName(candidate.registry.packumentURL),
                                      fault: fault, fixture: false), event: "install-resolved")

        let instanceStore = InstanceStore(root: managerRoot)
        let now = Date()
        let instance = try await instanceStore.create(InstanceDraft(
            displayName: "Smoke install", profileName: "smoke",
            dshHome: root.path.appending("instance-dsh-home")!, agentsHome: root.path.appending("instance-agents-home")!,
            portPolicy: .automatic, launchArguments: [.trustedHost(loopbackLiteral: "127.0.0.1")],
            autoStart: false, desiredChannel: candidate.channel, sharedRoots: []))
        _ = now

        let nodeManager = NodeRuntimeManager(runtimesDirectory: managerRoot.appending("runtimes")!.appending("node")!,
                                             downloadsDirectory: managerRoot.appending("downloads")!,
                                             indexClient: NodeReleaseIndexClient(),
                                             configuration: NodeRuntimeConfiguration(platform: NodePlatform(os: "darwin", architecture: "arm64")))
        let nodeRelease = try await nodeManager.selectNode(for: candidate.engines, policy: .latestLTSCompatible)
        let node = try await nodeManager.ensureInstalled(nodeRelease)
        writer.emit(InstallNodeEvidence(node: node, selectionPolicy: "latestLTSCompatible", fixture: false),
                    event: "install-node", testId: "T05")

        let installer = DSHManagerRuntime.DSHInstaller(instanceID: instance.id, managerRoot: managerRoot,
                                                       registryConfiguration: configuration)
        let progress: @Sendable (InstallProgress) -> Void = { [writer] value in
            writer.emit(value, event: "install-progress")
        }
        let prepared = try await installer.prepare(candidate: candidate, node: node, progress: progress)
        writer.emit(InstallPreparedEvidence(prepared: prepared, node: node), event: "install-prepared", testId: "T08")

        guard prepared.lifecycleScripts.isEmpty || options.flag("approve-scripts") else {
            throw SmokeError("install.script_consent_required",
                             "The exact lifecycle script set was disclosed but not approved; rerun with --approve-scripts to accept same-user code execution.",
                             exitCode: 3)
        }
        if !prepared.lifecycleScripts.isEmpty {
            _ = try await installer.approveLifecycleScripts(for: prepared, understandsSameUserRisk: true)
        }
        let staged = try await installer.stage(prepared: prepared, node: node, progress: progress)
        if fault == "native" {
            try await corruptNativeInventory(staged.stagingDirectory)
        }
        let generation = try await installer.publish(staged)
        let receipt = try InstallReceiptWriter().read(from: generation.directory)
        let dataGeneration: DataGeneration
        do {
            dataGeneration = try await makeDataGeneration(managerRoot: managerRoot, instanceStore: instanceStore,
                                                          instanceID: instance.id)
            if fault == "smoke" {
                let cliURL = generation.directory.appending("prefix")!.url
                    .appendingPathComponent(receipt.cliRelativePath.rawValue)
                try FileManager.default.removeItem(at: cliURL)
            }
            let smoke = try await installer.smokeTest(generation, dataGeneration: dataGeneration)
            let artifacts = try await writeArtifacts(options: options, writer: writer, generation: generation,
                                                     receipt: receipt, smoke: smoke)
            let result = InstallResult(status: "PASS", packageName: candidate.packageName, channel: selection.label,
                                       exactVersion: candidate.version.description, installKey: generation.installKey,
                                       generationID: generation.id, generationDirectory: generation.directory,
                                       generationManifestHash: generation.manifestHash, node: node,
                                       dependencyCount: receipt.lockfile.dependencies.count,
                                       lifecycleScriptCount: receipt.scripts.count,
                                       nativeArtifactCount: receipt.nativeInventory.records.count,
                                       smoke: smoke, artifactDirectory: artifacts, temporaryRootRetained: root.isRetained,
                                       fault: fault, fixture: false)
            writer.emit(result, event: "install-result", testId: "T06")
            try writer.throwIfFailed()
            return 0
        } catch {
            await installer.quarantine(generation, reason: error as? InstallError ?? InstallError(
                code: "install.smoke_failed", message: "The installed generation failed smoke verification.",
                diagnosticContext: .empty, isRetryable: false,
                userImpact: "The candidate generation was quarantined.", recoveryActions: [.viewLogs, .retry]))
            throw error
        }
    }

    private static func resolveCandidate(options: CLIOptions, registry: DSHManagerRuntime.RegistryClient,
                                         packageName: String, writer: JSONLWriter) async throws -> (label: String, candidate: RegistryCandidate) {
        if let releasePath = options.value("release") {
            guard options.value("channel") == nil, options.value("exact") == nil else {
                throw SmokeError("install.selection_conflict", "--release cannot be combined with --channel or --exact.", exitCode: 2)
            }
            let url = URL(fileURLWithPath: releasePath)
            let data = try Data(contentsOf: url)
            let version: SemanticVersion
            if let release = try? JSONDecoder().decode(ResolvedRelease.self, from: data) {
                version = release.prepared.candidate.version
            } else if let candidate = try? JSONDecoder().decode(RegistryCandidate.self, from: data) {
                version = candidate.version
            } else {
                throw SmokeError("install.release_invalid", "The release file is not a RegistryCandidate or ResolvedRelease.", exitCode: 2)
            }
            let candidate = try await registry.refreshMetadata(for: version, packageName: packageName, forceRefresh: true)
            writer.emit(ReleaseInputEvidence(sha256: try FileHasher.sha256(url), exactVersion: version.description,
                                             revalidated: true), event: "install-release-input")
            return (version.description, candidate)
        }
        if let exact = options.value("exact") {
            guard options.value("channel") == nil else {
                throw SmokeError("install.selection_conflict", "Choose either --channel or --exact, not both.", exitCode: 2)
            }
            guard let version = SemanticVersion(exact) else {
                throw SmokeError("install.exact_invalid", "The exact version is not valid semver.", exitCode: 2)
            }
            let candidate = try await registry.refreshMetadata(for: version, packageName: packageName, forceRefresh: true)
            return (version.description, candidate)
        }
        if let channel = options.value("channel") {
            let candidate = try await registry.resolve(.npmDistTag(name: channel), packageName: packageName, forceRefresh: true)
            return (channel, candidate)
        }
        let channels = try await registry.availableChannels(packageName: packageName, forceRefresh: true)
        guard let channel = channels.first else { throw SmokeError("install.no_channels", "The Registry returned no dist-tags.") }
        let candidate = try await registry.resolve(.npmDistTag(name: channel.name), packageName: packageName, forceRefresh: true)
        return (channel.name, candidate)
    }

    private static func applyingFault(_ fault: String, to candidate: RegistryCandidate) throws -> RegistryCandidate {
        switch fault {
        case "sri":
            let wrong = Data(SHA512.hash(data: Data("deliberate-sri-fault".utf8))).base64EncodedString()
            let registry = RegistryProvenance(packumentURL: candidate.registry.packumentURL,
                                               tarballURL: candidate.registry.tarballURL,
                                               integrity: "sha512-" + wrong, shasum: candidate.registry.shasum,
                                               etag: candidate.registry.etag, lastModified: candidate.registry.lastModified,
                                               fetchedAt: candidate.registry.fetchedAt, source: candidate.registry.source)
            return RegistryCandidate(packageName: candidate.packageName, channel: candidate.channel, version: candidate.version,
                                     registry: registry, engines: candidate.engines, platform: candidate.platform,
                                     declaredFamilyVersion: candidate.declaredFamilyVersion, resolvedAt: candidate.resolvedAt)
        case "family":
            let wrongVersion = candidate.version == SemanticVersion(major: 0, minor: 0, patch: 0)
                ? SemanticVersion(major: 0, minor: 0, patch: 1) : SemanticVersion(major: 0, minor: 0, patch: 0)
            return RegistryCandidate(packageName: candidate.packageName, channel: candidate.channel, version: candidate.version,
                                     registry: candidate.registry, engines: candidate.engines, platform: candidate.platform,
                                     declaredFamilyVersion: wrongVersion, resolvedAt: candidate.resolvedAt)
        case "node":
            return RegistryCandidate(packageName: candidate.packageName, channel: candidate.channel, version: candidate.version,
                                     registry: candidate.registry, engines: EngineRequirements(nodeRange: ">=0.0.0-0 <0.0.0-0"),
                                     platform: candidate.platform, declaredFamilyVersion: candidate.declaredFamilyVersion,
                                     resolvedAt: candidate.resolvedAt)
        default:
            return candidate
        }
    }

    private static func makeDataGeneration(managerRoot: AbsolutePath, instanceStore: InstanceStore,
                                           instanceID: InstanceID) async throws -> DataGeneration {
        let id = DataGenerationID(UUID().uuidString)
        let directory = managerRoot.appending("data-generations")!.appending(id.rawValue)!
        try makePrivateDirectory(directory.appending("dsh-home")!)
        try makePrivateDirectory(directory.appending("agents-home")!)
        let candidate = DataGeneration(id: id, instanceID: instanceID, parentID: nil, directory: directory,
                                       dshHome: directory.appending("dsh-home")!, agentsHome: directory.appending("agents-home")!,
                                       manifestHash: "", state: .preparing, createdAt: Date())
        let store = GenerationStore(root: managerRoot, instanceStore: instanceStore)
        return try await store.publishData(candidate)
    }

    private static func corruptNativeInventory(_ directory: AbsolutePath) async throws {
        let url = directory.url.appendingPathComponent("native-code-signatures.json")
        var object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        guard object != nil else { throw SmokeError("install.native_fixture_invalid", "The native inventory fixture is invalid.") }
        object?["inventoryHash"] = String(repeating: "0", count: 64)
        let data = try JSONSerialization.data(withJSONObject: object!, options: [.sortedKeys])
        try await AtomicFileWriter().writeAtomically(data, to: url, permissions: .privateFile)
    }

    private static func writeArtifacts(options: CLIOptions, writer: JSONLWriter, generation: RuntimeGeneration,
                                       receipt: InstallReceipt, smoke: SmokeReport) async throws -> AbsolutePath? {
        guard let output = options.value("out") else { return nil }
        let directory = URL(fileURLWithPath: output).deletingLastPathComponent()
            .appendingPathComponent(writer.runId, isDirectory: true)
        try makePrivateDirectory(AbsolutePath(validating: directory.path)!)
        let path = AbsolutePath(validating: directory.path)!
        let writer = AtomicFileWriter()
        try await writer.writeAtomically(receipt.lockfile, to: directory.appendingPathComponent("lockfile.json"), permissions: .privateFile)
        try await writer.writeAtomically(receipt.scripts, to: directory.appendingPathComponent("scripts.json"), permissions: .privateFile)
        try await writer.writeAtomically(receipt.nativeInventory, to: directory.appendingPathComponent("native-inventory.json"), permissions: .privateFile)
        try await writer.writeAtomically(smoke, to: directory.appendingPathComponent("smoke.json"), permissions: .privateFile)
        try await writer.writeAtomically(receipt, to: directory.appendingPathComponent("install-receipt.json"), permissions: .privateFile)
        try await writer.writeAtomically(generation, to: directory.appendingPathComponent("generation.json"), permissions: .privateFile)
        return path
    }

    private static func makePrivateDirectory(_ path: AbsolutePath) throws {
        try FileManager.default.createDirectory(at: path.url, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path.url.path)
    }
}

private struct InstallResolution: Encodable {
    let packageName: String
    let channel: String
    let exactVersion: String
    let resolvedAt: Date
    let integrityPrefix: String
    let nodeRange: String
    let source: String
    let fault: String
    let fixture: Bool
}

private struct ReleaseInputEvidence: Encodable {
    let sha256: String
    let exactVersion: String
    let revalidated: Bool
}

private struct InstallNodeEvidence: Encodable {
    let node: NodeRuntimeIdentity
    let selectionPolicy: String
    let fixture: Bool
}

private struct InstallPreparedEvidence: Encodable {
    let exactVersion: String
    let lockfileHash: String
    let npmVersion: SemanticVersion
    let dependencyCount: Int
    let optionalDependencySetHash: String
    let scriptSetHash: String
    let scripts: [LifecycleScriptDescriptor]
    let upgradeGuideEntryCount: Int
    let compatibility: CompatibilityReport
    let preparedAt: Date

    init(prepared: PreparedRelease, node: NodeRuntimeIdentity) {
        exactVersion = prepared.candidate.version.description
        lockfileHash = prepared.lockfile.lockfileHash
        npmVersion = prepared.lockfile.npmVersion
        dependencyCount = prepared.lockfile.dependencies.count
        optionalDependencySetHash = prepared.optionalDependencySetHash
        scriptSetHash = prepared.lockfile.scriptSetHash
        scripts = prepared.lifecycleScripts
        upgradeGuideEntryCount = prepared.upgradeGuideEntries.count
        compatibility = prepared.compatibility
        preparedAt = prepared.preparedAt
        _ = node
    }
}

private struct InstallResult: Encodable {
    let status: String
    let packageName: String
    let channel: String
    let exactVersion: String
    let installKey: InstallCacheKey
    let generationID: RuntimeGenerationID
    let generationDirectory: AbsolutePath
    let generationManifestHash: String
    let node: NodeRuntimeIdentity
    let dependencyCount: Int
    let lifecycleScriptCount: Int
    let nativeArtifactCount: Int
    let smoke: SmokeReport
    let artifactDirectory: AbsolutePath?
    let temporaryRootRetained: Bool
    let fault: String
    let fixture: Bool
}
