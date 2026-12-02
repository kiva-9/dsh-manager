import DSHManagerCore
import DSHManagerRuntime
import DSHManagerStorage
import Foundation

public protocol InstanceInstallerFactoring: Sendable {
    func makeInstaller(instanceID: InstanceID) -> any DSHInstalling
}

public struct LiveInstanceInstallerFactory: InstanceInstallerFactoring {
    let managerRoot: AbsolutePath
    let registryConfiguration: RegistryConfiguration
    public init(managerRoot: AbsolutePath, registryConfiguration: RegistryConfiguration = .official) {
        self.managerRoot = managerRoot
        self.registryConfiguration = registryConfiguration
    }
    public func makeInstaller(instanceID: InstanceID) -> any DSHInstalling {
        DSHInstaller(instanceID: instanceID, managerRoot: managerRoot, registryConfiguration: registryConfiguration)
    }
}

/// Recovery never installs or publishes; it delegates smoke/quarantine using the generation's real owner.
public struct RecoveryDSHInstaller: DSHInstalling {
    let factory: any InstanceInstallerFactoring
    public init(factory: any InstanceInstallerFactoring) { self.factory = factory }
    public func prepare(candidate: RegistryCandidate, node: NodeRuntimeIdentity,
                        progress: @escaping @Sendable (InstallProgress) -> Void) async throws -> PreparedRelease {
        throw UpdateOperationError(code: "app.recovery_install_forbidden", message: "Recovery cannot prepare a new installation.")
    }
    public func stage(prepared: PreparedRelease, node: NodeRuntimeIdentity,
                      progress: @Sendable (InstallProgress) -> Void) async throws -> StagedInstall {
        throw UpdateOperationError(code: "app.recovery_install_forbidden", message: "Recovery cannot stage a new installation.")
    }
    public func publish(_ staged: StagedInstall) async throws -> RuntimeGeneration {
        throw UpdateOperationError(code: "app.recovery_install_forbidden", message: "Recovery cannot publish a new generation.")
    }
    public func smokeTest(_ generation: RuntimeGeneration, dataGeneration: DataGeneration) async throws -> SmokeReport {
        try await factory.makeInstaller(instanceID: generation.instanceID).smokeTest(generation, dataGeneration: dataGeneration)
    }
    public func quarantine(_ generation: RuntimeGeneration, reason: InstallError) async {
        await factory.makeInstaller(instanceID: generation.instanceID).quarantine(generation, reason: reason)
    }
}

/// Binds the instance-scoped installer at coordinator construction, preserving generation ownership.
public actor InstanceUpdateCoordinator: UpdateCoordinating {
    private let transactionOwner: @Sendable (UpdateTransactionID) async throws -> InstanceID?
    private let activationOwner: @Sendable (ActivationID) async throws -> InstanceID
    private let factory: @Sendable (InstanceID) -> any UpdateCoordinating
    private let readHistory: @Sendable (InstanceID?) async throws -> [UpdateTransaction]
    private let recover: @Sendable () async throws -> [RecoveryReport]
    private var coordinators: [InstanceID: any UpdateCoordinating] = [:]

    public init(transactionOwner: @escaping @Sendable (UpdateTransactionID) async throws -> InstanceID?,
                activationOwner: @escaping @Sendable (ActivationID) async throws -> InstanceID,
                factory: @escaping @Sendable (InstanceID) -> any UpdateCoordinating,
                readHistory: @escaping @Sendable (InstanceID?) async throws -> [UpdateTransaction],
                recover: @escaping @Sendable () async throws -> [RecoveryReport]) {
        self.transactionOwner = transactionOwner
        self.activationOwner = activationOwner
        self.factory = factory
        self.readHistory = readHistory
        self.recover = recover
    }
    private func coordinator(_ id: InstanceID) -> any UpdateCoordinating {
        if let coordinator = coordinators[id] { return coordinator }
        let coordinator = factory(id)
        coordinators[id] = coordinator
        return coordinator
    }
    public func check(instanceID: InstanceID, channel: SourceChannel, forceRefresh: Bool) async throws -> UpdateAvailability {
        try await coordinator(instanceID).check(instanceID: instanceID, channel: channel, forceRefresh: forceRefresh)
    }
    public func prepare(instanceID: InstanceID, target: RegistryCandidate) async throws -> UpdateTransaction {
        try await coordinator(instanceID).prepare(instanceID: instanceID, target: target)
    }
    public func install(_ transactionID: UpdateTransactionID, confirmation: InstallConfirmation) async throws -> UpdateTransaction {
        try await owningCoordinator(transactionID).install(transactionID, confirmation: confirmation)
    }
    public func cancel(_ transactionID: UpdateTransactionID) async throws -> UpdateTransaction {
        try await owningCoordinator(transactionID).cancel(transactionID)
    }
    public func rollback(_ transactionID: UpdateTransactionID, mode: RollbackMode) async throws -> UpdateTransaction {
        try await owningCoordinator(transactionID).rollback(transactionID, mode: mode)
    }
    public func activateHistorical(_ activationID: ActivationID, confirmation: InstallConfirmation) async throws -> UpdateTransaction {
        let id = try await activationOwner(activationID)
        return try await coordinator(id).activateHistorical(activationID, confirmation: confirmation)
    }
    public func history(instanceID: InstanceID?) async throws -> [UpdateTransaction] {
        try await readHistory(instanceID)
    }
    public func recoverInterruptedTransactions() async throws -> [RecoveryReport] {
        try await recover()
    }
    private func owningCoordinator(_ transactionID: UpdateTransactionID) async throws -> any UpdateCoordinating {
        guard let id = try await transactionOwner(transactionID) else {
            throw UpdateOperationError(code: "app.update_instance_unbound", message: "The update transaction could not be found.")
        }
        return coordinator(id)
    }
}

public struct AppDiagnosticExporter: DiagnosticExporting {
    let builder: DiagnosticPackBuilder
    public init(builder: DiagnosticPackBuilder) { self.builder = builder }
    public func export(_ request: DiagnosticExportRequest) async throws -> DiagnosticExportReport {
        try await builder.export(request)
    }
}
