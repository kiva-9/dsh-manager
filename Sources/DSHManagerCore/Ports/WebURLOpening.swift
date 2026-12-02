import Foundation

@MainActor
public protocol WebURLOpening: AnyObject {
    func open(_ url: URL) async throws
}
