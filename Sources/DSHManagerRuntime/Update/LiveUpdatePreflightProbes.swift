import DSHManagerCore
import Foundation
import Network

public struct AppBackupSizing: BackupSizing {
    let generations: any GenerationStoring
    public init(generations: any GenerationStoring) { self.generations = generations }

    public func estimatedBytes(instanceID: InstanceID, scope: [BackupScope]) async throws -> Int64 {
        guard let activation = try await generations.currentActivation(instanceID: instanceID) else {
            throw UpdateOperationError(code: "app.backup_instance_missing", message: "The instance has no current data generation.")
        }
        let data = try await generations.data(id: activation.dataGenerationID)
        // Profile, credentials and business directories are all inside the active DSH home.
        var paths = scope.contains(where: { $0 != .agentsHome && $0 != .managerMetadata }) ? [data.dshHome] : []
        if scope.contains(.agentsHome) { paths.append(data.agentsHome) }
        return try await Task.detached {
            try paths.reduce(Int64(0)) { total, path in
                guard let enumerator = FileManager.default.enumerator(at: path.url, includingPropertiesForKeys: [.fileSizeKey]) else {
                    throw UpdateOperationError(code: "app.backup_size_unavailable", message: "The backup size cannot be verified.")
                }
                var sum = total
                for case let url as URL in enumerator {
                    let values = try url.resourceValues(forKeys: [.fileSizeKey])
                    sum += Int64(values.fileSize ?? 0)
                }
                return sum
            }
        }.value
    }
}

public struct AppPortChecker: UpdatePortChecking {
    public init() {}
    public func isAvailable(_ instance: Instance) async -> Bool {
        guard case .fixed(let port) = instance.portPolicy else { return true }
        do {
            let listener = try NWListener(using: .tcp, on: NWEndpoint.Port(rawValue: port)!)
            let available: Bool = await withCheckedContinuation { continuation in
                listener.stateUpdateHandler = { state in
                    switch state {
                    case .ready: listener.cancel(); continuation.resume(returning: true)
                    case .failed: continuation.resume(returning: false)
                    default: break
                    }
                }
                listener.start(queue: .global())
            }
            return available
        } catch { return false }
    }
}
