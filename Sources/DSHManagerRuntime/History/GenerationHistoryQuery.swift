import Foundation
import DSHManagerCore
import DSHManagerStorage

public enum GenerationHistoryRole: String, Codable, Sendable, Hashable, CaseIterable {
    case current
    case previous
    case running
    case recovering
    case protected
    case retained
    case rollbackPoint
    case historical
}

public struct GenerationHistoryEntry: Sendable, Codable, Hashable, Identifiable {
    public let id: String
    public let record: GenerationRecord
    public let roles: Set<GenerationHistoryRole>
    public let state: String?
    public let exactVersion: String?
    public let nodeVersion: String?
    public let nodeABI: String?
    public let runtimeGenerationID: RuntimeGenerationID?
    public let dataGenerationID: DataGenerationID?

    public init(record: GenerationRecord,
                roles: Set<GenerationHistoryRole>,
                state: String?,
                exactVersion: String?,
                nodeVersion: String?,
                nodeABI: String?,
                runtimeGenerationID: RuntimeGenerationID?,
                dataGenerationID: DataGenerationID?) {
        self.id = record.kind.rawValue + ":" + record.id
        self.record = record
        self.roles = roles
        self.state = state
        self.exactVersion = exactVersion
        self.nodeVersion = nodeVersion
        self.nodeABI = nodeABI
        self.runtimeGenerationID = runtimeGenerationID
        self.dataGenerationID = dataGenerationID
    }
}

public enum HistoryQueryError: Error, Sendable, LocalizedError {
    case instanceNotFound(InstanceID)
    case generationNotFound(GenerationKind, String)
    case invalidManifest(GenerationKind, String)
    case unresolvedActivationReference(ActivationID)

    public var errorDescription: String? {
        switch self {
        case .instanceNotFound:
            return "The requested instance does not exist."
        case .generationNotFound:
            return "The requested generation does not exist."
        case .invalidManifest:
            return "A generation manifest is invalid or unreadable."
        case .unresolvedActivationReference:
            return "A protected activation reference cannot be resolved."
        }
    }
}

public struct GenerationHistoryQuery: Sendable {
    private let instanceStore: InstanceStoring
    private let contextProvider: @Sendable (InstanceID) async -> RetentionContext

    public init(instanceStore: InstanceStoring,
                contextProvider: @escaping @Sendable (InstanceID) async -> RetentionContext = { _ in
                    RetentionContext(minimumRollbackPoints: 0)
                }) {
        self.instanceStore = instanceStore
        self.contextProvider = contextProvider
    }

    public func history(instanceID: InstanceID?) async throws -> [GenerationHistoryEntry] {
        let ids: [InstanceID]
        if let instanceID {
            ids = [instanceID]
        } else {
            ids = try await instanceStore.snapshot().map(\.id)
        }
        var entries: [GenerationHistoryEntry] = []
        for id in ids {
            entries.append(contentsOf: try await historyForInstance(id))
        }
        return entries.sorted { lhs, rhs in
            if lhs.record.instanceID == rhs.record.instanceID {
                if lhs.record.kind == rhs.record.kind {
                    if lhs.record.createdAt == rhs.record.createdAt { return lhs.id < rhs.id }
                    return lhs.record.createdAt < rhs.record.createdAt
                }
                return lhs.record.kind.rawValue < rhs.record.kind.rawValue
            }
            return lhs.record.instanceID.rawValue < rhs.record.instanceID.rawValue
        }
    }

    public func historyForInstance(_ instanceID: InstanceID) async throws -> [GenerationHistoryEntry] {
        guard let instance = try await instanceStore.instance(id: instanceID) else {
            throw HistoryQueryError.instanceNotFound(instanceID)
        }
        let records = try await instanceStore.generations(instanceID: instanceID)
        let providedContext = await contextProvider(instanceID)
        let context = RetentionContext(
            currentActivationID: providedContext.currentActivationID ?? instance.currentActivationID,
            previousActivationID: providedContext.previousActivationID ?? instance.previousActivationID,
            runningActivationIDs: providedContext.runningActivationIDs,
            recoveringActivationIDs: providedContext.recoveringActivationIDs,
            protectedRuntimeGenerationIDs: providedContext.protectedRuntimeGenerationIDs,
            protectedDataGenerationIDs: providedContext.protectedDataGenerationIDs,
            protectedBackupIDs: providedContext.protectedBackupIDs,
            minimumRollbackPoints: providedContext.minimumRollbackPoints
        )
        let decoder = JSONDecoder()
        var activationLinks: [ActivationID: (runtime: RuntimeGenerationID, data: DataGenerationID)] = [:]
        var details: [String: EntryDetails] = [:]

        for record in records {
            let key = record.kind.rawValue + ":" + record.id
            let data = try Data(contentsOf: record.manifestPath.url)
            switch record.kind {
            case .activation:
                let manifest = try decoder.decode(ActivationManifest.self, from: data)
                activationLinks[manifest.activation.id] = (manifest.activation.runtimeGenerationID,
                                                           manifest.activation.dataGenerationID)
                details[key] = EntryDetails(state: nil,
                                            exactVersion: nil,
                                            nodeVersion: nil,
                                            nodeABI: nil,
                                            runtimeGenerationID: manifest.activation.runtimeGenerationID,
                                            dataGenerationID: manifest.activation.dataGenerationID)
            case .runtime:
                let manifest = try decoder.decode(RuntimeGenerationManifest.self, from: data)
                let generation = manifest.generation
                details[key] = EntryDetails(state: generation.state.rawValue,
                                            exactVersion: generation.release.prepared.candidate.version.description,
                                            nodeVersion: generation.node.version.description,
                                            nodeABI: generation.node.abi,
                                            runtimeGenerationID: generation.id,
                                            dataGenerationID: nil)
            case .data:
                let manifest = try decoder.decode(DataGenerationManifest.self, from: data)
                let generation = manifest.generation
                details[key] = EntryDetails(state: generation.state.rawValue,
                                            exactVersion: nil,
                                            nodeVersion: nil,
                                            nodeABI: nil,
                                            runtimeGenerationID: nil,
                                            dataGenerationID: generation.id)
            }
        }

        let protectedActivations = protectedActivationIDs(activations: records, context: context)
        var requiredActivationIDs = context.runningActivationIDs.union(context.recoveringActivationIDs)
        if let current = context.currentActivationID { requiredActivationIDs.insert(current) }
        if let previous = context.previousActivationID { requiredActivationIDs.insert(previous) }
        for id in requiredActivationIDs
            where !records.contains(where: { $0.kind == .activation && $0.id == id.rawValue }) {
            throw HistoryQueryError.unresolvedActivationReference(id)
        }
        return try records.map { record in
            let key = record.kind.rawValue + ":" + record.id
            guard let detail = details[key] else {
                throw HistoryQueryError.invalidManifest(record.kind, record.id)
            }
            var roles = baseRoles(for: record, context: context)
            if detail.state == "retained" { roles.insert(.retained) }
            if record.kind == .activation {
                let activationID = ActivationID(record.id)
                if instance.currentActivationID == activationID { roles.insert(.current) }
                if instance.previousActivationID == activationID { roles.insert(.previous) }
                if context.runningActivationIDs.contains(activationID) { roles.insert(.running) }
                if context.recoveringActivationIDs.contains(activationID) { roles.insert(.recovering) }
                if protectedActivations.contains(activationID) { roles.insert(.rollbackPoint) }
            } else {
                for (activationID, link) in activationLinks {
                    let referencesGeneration: Bool
                    if record.kind == .runtime {
                        referencesGeneration = link.runtime == RuntimeGenerationID(record.id)
                    } else {
                        referencesGeneration = link.data == DataGenerationID(record.id)
                    }
                    guard referencesGeneration else { continue }
                    if instance.currentActivationID == activationID { roles.insert(.current) }
                    if instance.previousActivationID == activationID { roles.insert(.previous) }
                    if context.runningActivationIDs.contains(activationID) { roles.insert(.running) }
                    if context.recoveringActivationIDs.contains(activationID) { roles.insert(.recovering) }
                    if protectedActivations.contains(activationID) { roles.insert(.rollbackPoint) }
                }
            }
            if roles.isEmpty { roles.insert(.historical) }
            return GenerationHistoryEntry(record: record,
                                          roles: roles,
                                          state: detail.state,
                                          exactVersion: detail.exactVersion,
                                          nodeVersion: detail.nodeVersion,
                                          nodeABI: detail.nodeABI,
                                          runtimeGenerationID: detail.runtimeGenerationID,
                                          dataGenerationID: detail.dataGenerationID)
        }
    }

    private func baseRoles(for record: GenerationRecord, context: RetentionContext) -> Set<GenerationHistoryRole> {
        var roles: Set<GenerationHistoryRole> = []
        if record.isProtected { roles.insert(.protected) }
        if record.kind == .runtime, context.protectedRuntimeGenerationIDs.contains(RuntimeGenerationID(record.id)) {
            roles.insert(.protected)
        }
        if record.kind == .data, context.protectedDataGenerationIDs.contains(DataGenerationID(record.id)) {
            roles.insert(.protected)
        }
        return roles
    }

    private func protectedActivationIDs(activations records: [GenerationRecord],
                                        context: RetentionContext) -> Set<ActivationID> {
        var protected = context.runningActivationIDs.union(context.recoveringActivationIDs)
        if let current = context.currentActivationID { protected.insert(current) }
        if let previous = context.previousActivationID { protected.insert(previous) }
        let ordered = records.filter { $0.kind == .activation }.sorted { lhs, rhs in
            let left = lhs.activatedAt ?? lhs.createdAt
            let right = rhs.activatedAt ?? rhs.createdAt
            if left == right { return lhs.id < rhs.id }
            return left > right
        }
        var count = 0
        for record in ordered {
            let id = ActivationID(record.id)
            guard !protected.contains(id), count < context.minimumRollbackPoints else { continue }
            protected.insert(id)
            count += 1
        }
        return protected
    }

    private struct EntryDetails {
        let state: String?
        let exactVersion: String?
        let nodeVersion: String?
        let nodeABI: String?
        let runtimeGenerationID: RuntimeGenerationID?
        let dataGenerationID: DataGenerationID?
    }
}
