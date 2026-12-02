import DSHManagerCore
import DSHManagerStorage
import Foundation

public actor DSHInstaller: DSHInstalling {
    private struct PreparedContext: Sendable {
        let node: NodeRuntimeIdentity
        let workspace: NpmWorkspace
        let resolution: LockfileResolution
        let tree: InstalledTree
    }

    private struct StagedContext: Sendable {
        let node: NodeRuntimeIdentity
        let receipt: InstallReceipt
        let stagingDirectory: AbsolutePath
    }

    private let instanceID: InstanceID
    private let managerRoot: AbsolutePath
    private let registryConfiguration: RegistryConfiguration
    private let runner: NpmCommandRunner
    private let resolver: LockfileResolver
    private let ciInstaller: NpmCiInstaller
    private let rebuildRunner: NpmRebuildRunner
    private let receiptWriter: InstallReceiptWriter
    private let smokeRunner: InstallerSmokeRunner
    private let auditor: LifecycleScriptAuditor
    private let upgradeGuideReader: UpgradeGuideReader
    private let consent: LifecycleScriptConsent
    private let generations: GenerationStore
    private let clock: @Sendable () -> Date
    private var preparedContexts: [String: PreparedContext] = [:]
    private var stagedContexts: [InstallCacheKey: StagedContext] = [:]

    public init(instanceID: InstanceID,
                managerRoot: AbsolutePath,
                registryConfiguration: RegistryConfiguration = .official,
                consent: LifecycleScriptConsent = LifecycleScriptConsent(),
                runner: NpmCommandRunner = NpmCommandRunner(),
                smokeRunner: InstallerSmokeRunner = InstallerSmokeRunner(),
                clock: @escaping @Sendable () -> Date = Date.init) {
        self.instanceID = instanceID
        self.managerRoot = managerRoot
        self.registryConfiguration = registryConfiguration
        self.runner = runner
        self.resolver = LockfileResolver(runner: runner, registryConfiguration: registryConfiguration, clock: clock)
        self.auditor = LifecycleScriptAuditor()
        self.ciInstaller = NpmCiInstaller(runner: runner)
        self.rebuildRunner = NpmRebuildRunner(runner: runner, auditor: auditor)
        self.receiptWriter = InstallReceiptWriter(clock: clock)
        self.smokeRunner = smokeRunner
        self.upgradeGuideReader = UpgradeGuideReader()
        self.consent = consent
        let instanceStore = InstanceStore(root: managerRoot)
        self.generations = GenerationStore(root: managerRoot, instanceStore: instanceStore)
        self.clock = clock
    }

    public func prepare(candidate: RegistryCandidate,
                        node: NodeRuntimeIdentity,
                        progress: @escaping @Sendable (InstallProgress) -> Void) async throws -> PreparedRelease {
        try RegistrySupport.validatePackageName(candidate.packageName)
        try InstallerSupport.validateNode(node, candidate: candidate)
        progress(InstallProgress(phase: .resolving, message: "Resolving the exact npm lockfile in an isolated workspace."))
        let stagingRoot = managerRoot.appending("staging")!.appending(UUID().uuidString)!
        try InstallerSupport.ensurePrivateDirectory(stagingRoot)
        let workspace = try NpmWorkspace(root: stagingRoot, sharedCache: managerRoot.appending("npm-cache"))
        let resolution = try await resolver.resolve(candidate: candidate,
                                                     node: node,
                                                     workspace: workspace,
                                                     npmCLI: Self.npmCLI(for: node))
        progress(InstallProgress(phase: .npmInstalling, message: "Running isolated npm ci with scripts disabled."))
        let tree = try await ciInstaller.install(prepared: PreparedRelease(
            candidate: candidate,
            lockfile: resolution.descriptor,
            familyVersion: candidate.declaredFamilyVersion ?? candidate.version,
            optionalDependencySetHash: resolution.descriptor.optionalDependencySetHash,
            lifecycleScripts: [],
            upgradeGuideEntries: [],
            compatibility: CompatibilityReport(isCompatible: true, requiresBackup: false, hasIrreversibleMigrations: false, issues: [], evaluatedAt: clock()),
            preparedAt: clock()),
            resolution: resolution,
            node: node,
            workspace: workspace,
            npmCLI: Self.npmCLI(for: node),
            registryURL: candidate.registry.packumentURL.deletingLastPathComponent())
        let scripts = try auditor.discloseInstalledTree(prefix: workspace.prefix, resolution: resolution, node: node)
        let scriptHash = InstallerSupport.scriptSetHash(scripts)
        let finalResolution = LockfileResolution(descriptor: Self.replacing(resolution.descriptor, scriptSetHash: scriptHash),
                                                  lockfileURL: resolution.lockfileURL,
                                                  packageJSONURL: resolution.packageJSONURL,
                                                  packages: resolution.packages)
        let guide = try upgradeGuideReader.readInstalled(at: tree.dshPackageDirectory, version: candidate.version, now: clock())
        let prepared = PreparedRelease(candidate: candidate,
                                       lockfile: finalResolution.descriptor,
                                       familyVersion: candidate.declaredFamilyVersion ?? candidate.version,
                                       optionalDependencySetHash: finalResolution.descriptor.optionalDependencySetHash,
                                       lifecycleScripts: scripts,
                                       upgradeGuideEntries: guide.entries,
                                       compatibility: guide.compatibility,
                                       preparedAt: clock())
        preparedContexts[prepared.installIdentity.cacheKeyValue] = PreparedContext(node: node,
                                                                                  workspace: workspace,
                                                                                  resolution: finalResolution,
                                                                                  tree: tree)
        progress(InstallProgress(phase: .verifying, message: "The exact release and lifecycle script set are prepared."))
        return prepared
    }

    public func approveLifecycleScripts(for prepared: PreparedRelease,
                                        understandsSameUserRisk: Bool,
                                        at date: Date? = nil) async throws -> LifecycleScriptApproval {
        try await consent.approve(prepared.lifecycleScripts,
                                  releaseKey: InstallerSupport.installKey(for: prepared).rawValue,
                                  understandsSameUserRisk: understandsSameUserRisk,
                                  at: date ?? clock())
    }

    public func stage(prepared: PreparedRelease,
                      node: NodeRuntimeIdentity,
                      progress: @Sendable (InstallProgress) -> Void) async throws -> StagedInstall {
        let key = prepared.installIdentity.cacheKeyValue
        guard let context = preparedContexts[key], context.node == node else {
            throw InstallerSupport.error("install.prepare_context_missing", "The release must be prepared in this installer before staging.")
        }
        let releaseKey = InstallerSupport.installKey(for: prepared).rawValue
        if !prepared.lifecycleScripts.isEmpty,
           !(await consent.isApproved(prepared.lifecycleScripts, releaseKey: releaseKey)) {
            guard let review = LifecycleScriptReview.request else {
                throw InstallerSupport.error("install.script_consent_required", "The exact lifecycle script set has not been approved.")
            }
            guard await review(prepared) else {
                throw InstallerSupport.error("install.script_consent_declined", "The user declined to run this release's lifecycle scripts.")
            }
            try Task.checkCancellation()
            _ = try await approveLifecycleScripts(for: prepared, understandsSameUserRisk: true)
        }
        let approvedPrepared = prepared.recordingScriptApprovals
        let approvedScripts = approvedPrepared.lifecycleScripts
        progress(InstallProgress(phase: .scripting, message: "Running the approved npm lifecycle scripts in foreground order."))
        let nativeInventory = try await rebuildRunner.rebuild(prepared: approvedPrepared,
                                                               resolution: context.resolution,
                                                               node: node,
                                                               workspace: context.workspace,
                                                               npmCLI: Self.npmCLI(for: node))
        progress(InstallProgress(phase: .nativeAuditing, message: "Writing the immutable install receipt and native inventory."))
        let stagingDirectory = context.workspace.root.appending("generation")!
        if FileManager.default.fileExists(atPath: stagingDirectory.url.path) {
            try FileManager.default.removeItem(at: stagingDirectory.url)
        }
        try InstallerSupport.ensurePrivateDirectory(stagingDirectory)
        let stagedPrefix = stagingDirectory.url.appendingPathComponent("prefix")
        try FileManager.default.copyItem(at: context.workspace.prefix.url, to: stagedPrefix)
        let written = try await receiptWriter.write(prepared: approvedPrepared,
                                                     node: node,
                                                     resolution: context.resolution,
                                                     tree: context.tree,
                                                     nativeInventory: nativeInventory,
                                                     stagingDirectory: stagingDirectory)
        let staged = StagedInstall(resolvedRelease: written.resolvedRelease,
                                   lockfile: context.resolution.descriptor,
                                   scriptAudit: approvedScripts,
                                   stagingDirectory: stagingDirectory,
                                   cacheKey: written.resolvedRelease.installKey,
                                   preparedAt: clock())
        stagedContexts[staged.cacheKey] = StagedContext(node: node,
                                                        receipt: written.receipt,
                                                        stagingDirectory: stagingDirectory)
        progress(InstallProgress(phase: .staged, message: "The candidate is staged and ready for smoke testing."))
        return staged
    }

    public func publish(_ staged: StagedInstall) async throws -> RuntimeGeneration {
        let context: StagedContext
        if let existing = stagedContexts[staged.cacheKey] {
            context = existing
        } else {
            let stagingRoot = managerRoot.appending("staging")!
            guard staged.stagingDirectory.rawValue == stagingRoot.rawValue
                    || staged.stagingDirectory.rawValue.hasPrefix(stagingRoot.rawValue + "/") else {
                throw InstallerSupport.error("install.staged_path_rejected", "The staged install directory is outside the managed staging root.")
            }
            let receipt = try receiptWriter.read(from: staged.stagingDirectory)
            context = StagedContext(node: receipt.node,
                                    receipt: receipt,
                                    stagingDirectory: staged.stagingDirectory)
        }
        guard context.stagingDirectory == staged.stagingDirectory,
              context.receipt.release == staged.resolvedRelease,
              context.receipt.lockfile == staged.lockfile,
              context.receipt.cacheKey == staged.cacheKey,
              InstallerSupport.scriptSetHash(context.receipt.scripts) == InstallerSupport.scriptSetHash(staged.scriptAudit) else {
            throw InstallerSupport.error("install.staged_mismatch", "The staged install does not match its verified receipt.")
        }
        let generationID = RuntimeGenerationID(UUID().uuidString)
        let generationsRoot = managerRoot.appending("generations")!
        try InstallerSupport.ensurePrivateDirectory(generationsRoot)
        let generationDirectory = generationsRoot.appending(generationID.rawValue)!
        guard !FileManager.default.fileExists(atPath: generationDirectory.url.path) else {
            throw InstallerSupport.error("install.generation_exists", "The candidate generation directory already exists.")
        }
        do {
            try FileManager.default.copyItem(at: staged.stagingDirectory.url, to: generationDirectory.url)
            _ = try receiptWriter.read(from: generationDirectory)
            let files = try InstallReceiptWriter.enumerateRegularFiles(in: generationDirectory)
            let generation = RuntimeGeneration(id: generationID,
                                               instanceID: instanceID,
                                               release: staged.resolvedRelease,
                                               node: context.node,
                                               installKey: staged.cacheKey,
                                               directory: generationDirectory,
                                               manifestHash: "",
                                               state: .staging,
                                               createdAt: clock())
            return try await generations.publishRuntime(generation, files: files)
        } catch {
            let manifest = generationDirectory.url.appendingPathComponent("manifest.json")
            if FileManager.default.fileExists(atPath: manifest.path) {
                try? quarantineDirectory(generationDirectory, id: generationID)
            } else {
                try? FileManager.default.removeItem(at: generationDirectory.url)
            }
            throw error
        }
    }

    public func smokeTest(_ generation: RuntimeGeneration, dataGeneration: DataGeneration) async throws -> SmokeReport {
        try await smokeRunner.run(generation: generation, dataGeneration: dataGeneration)
    }

    public func quarantine(_ generation: RuntimeGeneration, reason: InstallError) async {
        guard FileManager.default.fileExists(atPath: generation.directory.url.path) else { return }
        try? quarantineDirectory(generation.directory, id: generation.id)
    }

    private func quarantineDirectory(_ directory: AbsolutePath, id: RuntimeGenerationID) throws {
        let quarantine = managerRoot.appending("quarantine")!
        try InstallerSupport.ensurePrivateDirectory(quarantine)
        let destination = quarantine.appending(id.rawValue + "-" + UUID().uuidString)!
        try FileManager.default.moveItem(at: directory.url, to: destination.url)
    }

    private static func npmCLI(for node: NodeRuntimeIdentity) -> URL {
        node.directory.url.appendingPathComponent("lib/node_modules/npm/bin/npm-cli.js")
    }

    private static func replacing(_ descriptor: LockfileDescriptor,
                                  scriptSetHash: String) -> LockfileDescriptor {
        LockfileDescriptor(lockfileHash: descriptor.lockfileHash,
                           nodeVersion: descriptor.nodeVersion,
                           nodeABI: descriptor.nodeABI,
                           npmVersion: descriptor.npmVersion,
                           dependencies: descriptor.dependencies,
                           optionalDependencySetHash: descriptor.optionalDependencySetHash,
                           scriptSetHash: scriptSetHash,
                           generatedAt: descriptor.generatedAt)
    }
}
