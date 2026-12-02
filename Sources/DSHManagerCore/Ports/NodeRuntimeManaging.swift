import Foundation

public protocol NodeRuntimeManaging: Sendable {
    func selectNode(for requirements: EngineRequirements, policy: NodeSelectionPolicy) async throws -> NodeRelease
    func ensureInstalled(_ release: NodeRelease) async throws -> NodeRuntimeIdentity
    func installedRuntimes() async throws -> [NodeRuntimeIdentity]
    func prune(protectedRuntimeIDs: Set<NodeRuntimeID>) async throws -> PruneReport
}
