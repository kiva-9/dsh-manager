import Foundation
import DSHManagerCore

public enum AutoStartRestoreAction: String, Sendable, Codable, Hashable {
    case adopted
    case started
    case alreadyRestored
    case skippedAutoStartDisabled
    case skippedMissingActivation
    case failed
}

public struct AutoStartRestoreResult: Sendable, Codable, Hashable {
    public let instanceID: InstanceID
    public let action: AutoStartRestoreAction
    public let errorCode: String?

    public init(instanceID: InstanceID, action: AutoStartRestoreAction, errorCode: String? = nil) {
        self.instanceID = instanceID
        self.action = action
        self.errorCode = errorCode
    }
}

public enum AutoStartRestoreError: Error, Sendable {
    case activationNotFound
    case ambiguousActivation
    case invalidActivation
}

public actor AutoStartRestorer {
    public typealias ActivationReader = @Sendable (Instance) async throws -> ActivationRecord?

    private let store: any InstanceStoring
    private let supervisor: any ProcessSupervising
    private let activationReader: ActivationReader
    private var completedInstanceIDs = Set<InstanceID>()
    private var inFlightInstanceIDs = Set<InstanceID>()

    public init(store: any InstanceStoring, supervisor: any ProcessSupervising) {
        self.store = store
        self.supervisor = supervisor
        self.activationReader = StoreAutoStartActivationReader(store: store).read
    }

    public init(
        store: any InstanceStoring,
        supervisor: any ProcessSupervising,
        activationReader: @escaping ActivationReader
    ) {
        self.store = store
        self.supervisor = supervisor
        self.activationReader = activationReader
    }

    public func preserveStoppedAfterRecovery(_ instances: [InstanceID]) {
        completedInstanceIDs.formUnion(instances)
    }

    public func restore() async throws -> [AutoStartRestoreResult] {
        let instances = try await store.snapshot().sorted { $0.id.rawValue < $1.id.rawValue }
        var results: [AutoStartRestoreResult] = []
        for instance in instances {
            results.append(await restore(instance))
        }
        return results
    }

    private func restore(_ instance: Instance) async -> AutoStartRestoreResult {
        guard instance.autoStart else {
            return AutoStartRestoreResult(instanceID: instance.id, action: .skippedAutoStartDisabled)
        }
        if completedInstanceIDs.contains(instance.id) || inFlightInstanceIDs.contains(instance.id) {
            return AutoStartRestoreResult(instanceID: instance.id, action: .alreadyRestored)
        }

        inFlightInstanceIDs.insert(instance.id)
        defer { inFlightInstanceIDs.remove(instance.id) }

        do {
            if try await supervisor.adopt(instanceID: instance.id) != nil {
                completedInstanceIDs.insert(instance.id)
                return AutoStartRestoreResult(instanceID: instance.id, action: .adopted)
            }

            guard instance.currentActivationID != nil else {
                return AutoStartRestoreResult(instanceID: instance.id, action: .skippedMissingActivation)
            }
            guard let activation = try await activationReader(instance) else {
                throw AutoStartRestoreError.activationNotFound
            }
            guard activation.instanceID == instance.id,
                  activation.id == instance.currentActivationID else {
                throw AutoStartRestoreError.invalidActivation
            }

            _ = try await supervisor.start(
                instance: instance,
                activation: activation,
                options: Self.launchOptions(for: instance)
            )
            completedInstanceIDs.insert(instance.id)
            return AutoStartRestoreResult(instanceID: instance.id, action: .started)
        } catch {
            return AutoStartRestoreResult(
                instanceID: instance.id,
                action: .failed,
                errorCode: Self.errorCode(for: error)
            )
        }
    }

    private static func launchOptions(for instance: Instance) -> LaunchOptions {
        let requestedPort: UInt16?
        if case .fixed(let port) = instance.portPolicy {
            requestedPort = port
        } else {
            requestedPort = nil
        }
        return LaunchOptions(requestedPort: requestedPort, noOpen: true)
    }

    private static func errorCode(for error: any Error) -> String {
        switch error {
        case let error as AutoStartRestoreError:
            switch error {
            case .activationNotFound: return "autostart.activation_not_found"
            case .ambiguousActivation: return "autostart.activation_ambiguous"
            case .invalidActivation: return "autostart.activation_invalid"
            }
        case let error as any DomainError:
            return error.code
        default:
            return "autostart.operation_failed"
        }
    }
}

private struct StoreAutoStartActivationReader {
    let store: any InstanceStoring

    func read(_ instance: Instance) async throws -> ActivationRecord? {
        guard let activationID = instance.currentActivationID else { return nil }
        let records = try await store.generations(instanceID: instance.id)
        let matches = records.filter {
            $0.kind == .activation && $0.id == activationID.rawValue && $0.instanceID == instance.id
        }
        guard matches.count == 1 else {
            if matches.isEmpty { return nil }
            throw AutoStartRestoreError.ambiguousActivation
        }

        let data = try Data(contentsOf: matches[0].manifestPath.url)
        let activation = try JSONDecoder().decode(ActivationRecord.self, from: data)
        guard activation.id == activationID, activation.instanceID == instance.id else {
            throw AutoStartRestoreError.invalidActivation
        }
        return activation
    }
}
