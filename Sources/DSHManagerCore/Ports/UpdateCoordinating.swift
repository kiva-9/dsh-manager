import Foundation

public protocol UpdateCoordinating: Sendable {
    func check(instanceID: InstanceID, channel: SourceChannel, forceRefresh: Bool) async throws -> UpdateAvailability
    func prepare(instanceID: InstanceID, target: RegistryCandidate) async throws -> UpdateTransaction
    func install(_ transactionID: UpdateTransactionID, confirmation: InstallConfirmation) async throws -> UpdateTransaction
    func cancel(_ transactionID: UpdateTransactionID) async throws -> UpdateTransaction
    func rollback(_ transactionID: UpdateTransactionID, mode: RollbackMode) async throws -> UpdateTransaction
    func activateHistorical(_ activationID: ActivationID, confirmation: InstallConfirmation) async throws -> UpdateTransaction
    func history(instanceID: InstanceID?) async throws -> [UpdateTransaction]
    func recoverInterruptedTransactions() async throws -> [RecoveryReport]
}
