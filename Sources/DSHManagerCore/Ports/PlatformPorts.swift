import Foundation

public protocol FileLocking: Sendable {
    func acquire(_ descriptor: LockDescriptor, mode: LockMode) async throws -> FileLease
    func release(_ lease: FileLease) async
}

public protocol AtomicFileWriting: Sendable {
    func writeAtomically<T: Encodable & Sendable>(_ value: T, to url: URL, permissions: FilePermissions) async throws
    func replaceSymlink(_ target: RelativePath, at url: URL) async throws
}

public protocol KeychainStoring: Sendable {
    func read(_ descriptor: KeychainDescriptor) async throws -> Data?
    func write(_ data: Data, for descriptor: KeychainDescriptor) async throws
    func delete(_ descriptor: KeychainDescriptor) async throws
}

public protocol LaunchAtLoginManaging: Sendable {
    func currentStatus() async -> LaunchAtLoginStatus
    func register() async throws -> LaunchAtLoginStatus
    func unregister() async throws
}
