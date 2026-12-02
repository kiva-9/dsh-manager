import DSHManagerCore
import Foundation

public actor RecoveryBootstrap {
    public typealias Recover = @Sendable () async throws -> [RecoveryReport]
    private let recover: Recover
    private var inFlight: Task<[RecoveryReport], Error>?

    public init(recover: @escaping Recover) { self.recover = recover }

    /// One reconciliation runs at a time. Concurrent callers await the same result.
    public func recover() async throws -> [RecoveryReport] {
        if let inFlight { return try await inFlight.value }
        let task = Task { try await recover() }
        inFlight = task
        defer { inFlight = nil }
        return try await task.value
    }
}
