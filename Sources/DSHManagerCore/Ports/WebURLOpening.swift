import Foundation

@MainActor
public protocol WebURLOpening: AnyObject, Sendable {
    func open(_ url: URL) async throws
}
