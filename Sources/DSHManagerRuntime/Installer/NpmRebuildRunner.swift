import DSHManagerCore
import Foundation

public struct NpmRebuildRunner: Sendable {
    private let runner: NpmCommandRunner
    private let auditor: LifecycleScriptAuditor

    public init(runner: NpmCommandRunner = NpmCommandRunner(),
                auditor: LifecycleScriptAuditor = LifecycleScriptAuditor()) {
        self.runner = runner
        self.auditor = auditor
    }

    public func rebuild(prepared: PreparedRelease,
                        resolution: LockfileResolution,
                        node: NodeRuntimeIdentity,
                        workspace: NpmWorkspace,
                        npmCLI: URL) async throws -> NativeCodeSignatureInventory {
        // The user may spend time reviewing the disclosure; recheck its digest before npm executes it.
        _ = try auditor.auditInstalledTree(prefix: workspace.prefix, resolution: resolution, node: node,
                                           expectedScripts: prepared.lifecycleScripts)
        let before = try NativeCodeSignatureAuditor.capture(root: workspace.prefix)
        _ = try await runner.runChecked(workspace.command(node: node,
                                                          npmCLI: npmCLI,
                                                          arguments: ["rebuild", "--foreground-scripts", "--offline", "--no-audit", "--no-fund", "--loglevel=error"],
                                                          workingDirectory: workspace.prefix,
                                                          timeout: 900))
        _ = try auditor.auditInstalledTree(prefix: workspace.prefix,
                                           resolution: resolution,
                                           node: node,
                                           expectedScripts: prepared.lifecycleScripts)
        let afterScripts = try NativeCodeSignatureAuditor.capture(root: workspace.prefix)
        let beforePaths = Set(before.records.map(\.path))
        let allowedNewPaths = Set(afterScripts.records.map(\.path)).subtracting(beforePaths)
        try afterScripts.assertNoUnreviewedChanges(before: before, allowedNewPaths: allowedNewPaths)
        return try NativeCodeSignatureAuditor.auditAndSign(root: workspace.prefix)
    }
}
