import Foundation

public protocol ManagerUpdateServicing: Sendable {
    func currentVersion() -> SemanticVersion?
    func check(forceRefresh: Bool) async throws -> ManagerUpdateCheckResult
    func download(_ release: ManagerRelease) async throws -> ManagerUpdateStaged
    func install(_ staged: ManagerUpdateStaged) async throws -> ManagerUpdateInstallResult
}
