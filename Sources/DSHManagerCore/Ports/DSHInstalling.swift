import Foundation

public protocol DSHInstalling: Sendable {
    func prepare(candidate: RegistryCandidate,
                 node: NodeRuntimeIdentity,
                 progress: @escaping @Sendable (InstallProgress) -> Void) async throws -> PreparedRelease
    func stage(prepared: PreparedRelease,
               node: NodeRuntimeIdentity,
               progress: @Sendable (InstallProgress) -> Void) async throws -> StagedInstall
    func publish(_ staged: StagedInstall) async throws -> RuntimeGeneration
    func smokeTest(_ generation: RuntimeGeneration, dataGeneration: DataGeneration) async throws -> SmokeReport
    func quarantine(_ generation: RuntimeGeneration, reason: InstallError) async
}

/// Only a foreground installation action installs a reviewer for its own task.
public enum LifecycleScriptReview {
    @TaskLocal public static var request: (@Sendable (PreparedRelease) async -> Bool)?
}
