import Foundation

/// Socket and pipe system calls may wait indefinitely. Keep them off Swift's cooperative executor.
package func withBlockingIO<Value: Sendable, Failure: Error>(
    _ operation: @escaping @Sendable () throws(Failure) -> Value
) async throws(Failure) -> Value {
    let result: Result<Value, Failure> = await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .utility).async {
            continuation.resume(returning: Result(catching: operation))
        }
    }
    return try result.get()
}
