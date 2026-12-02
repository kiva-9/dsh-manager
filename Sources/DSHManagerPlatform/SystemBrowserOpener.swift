import AppKit
import DSHManagerCore

@MainActor
public final class SystemBrowserOpener: WebURLOpening {
    private let openURL: @MainActor (URL) -> Bool

    public init(openURL: @escaping @MainActor (URL) -> Bool = { NSWorkspace.shared.open($0) }) {
        self.openURL = openURL
    }

    public func open(_ url: URL) async throws {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            throw WebError(code: "web.invalid_url",
                           message: "The ready URL is not an HTTP(S) URL.",
                           diagnosticContext: .empty,
                           isRetryable: false,
                           userImpact: "No browser was opened.",
                           recoveryActions: [.viewLogs, .retry])
        }
        guard openURL(url) else {
            throw WebError(code: "web.open_failed",
                           message: "The system browser could not open the ready URL.",
                           diagnosticContext: .empty,
                           isRetryable: true,
                           userImpact: "The running instance was not changed.",
                           recoveryActions: [.retry, .viewLogs])
        }
    }
}
