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

public protocol TaskActivityProbe: Sendable {
    func evidence(for instanceID: InstanceID) async -> TaskEvidence
}

@MainActor
public protocol NotificationCenter: AnyObject {
    func requestAuthorization() async throws -> Bool
    func notify(_ notification: ManagerNotification) async
    func removeDeliveredNotifications(instanceID: InstanceID?) async
}

public typealias ManagerNotificationCenter = NotificationCenter

public protocol DiagnosticExporting: Sendable {
    func export(_ request: DiagnosticExportRequest) async throws -> DiagnosticExportReport
}
