import Foundation

public protocol RegistryClient: Sendable {
    func availableChannels(packageName: String, forceRefresh: Bool) async throws -> [ChannelDescriptor]
    func resolve(_ channel: SourceChannel, packageName: String, forceRefresh: Bool) async throws -> RegistryCandidate
    func refreshMetadata(for version: SemanticVersion, packageName: String, forceRefresh: Bool) async throws -> RegistryCandidate
    func invalidateMetadataCache() async
}
