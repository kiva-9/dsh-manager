import Foundation
import ServiceManagement
import DSHManagerCore

public enum SMAppServiceManagerError: Error, LocalizedError, Sendable {
    case registerFailed(status: Int)
    case unregisterFailed(status: Int)

    public var errorDescription: String? {
        switch self {
        case .registerFailed:
            return "SMAppService registration failed."
        case .unregisterFailed:
            return "SMAppService unregistration failed."
        }
    }

    var diagnosticCode: String {
        switch self {
        case .registerFailed: return "launch_at_login.register_failed"
        case .unregisterFailed: return "launch_at_login.unregister_failed"
        }
    }
}

public actor SMAppServiceManager: LaunchAtLoginManaging {
    private enum Action {
        case register
        case unregister
    }

    private let enabled: Bool
    private let statusProvider: @Sendable () -> SMAppService.Status
    private let registerAction: @Sendable () throws -> Void
    private let unregisterAction: @Sendable () throws -> Void

    public init(
        enabled: Bool = true,
        statusProvider: @escaping @Sendable () -> SMAppService.Status = { SMAppService.mainApp.status },
        registerAction: @escaping @Sendable () throws -> Void = { try SMAppService.mainApp.register() },
        unregisterAction: @escaping @Sendable () throws -> Void = { try SMAppService.mainApp.unregister() }
    ) {
        self.enabled = enabled
        self.statusProvider = statusProvider
        self.registerAction = registerAction
        self.unregisterAction = unregisterAction
    }

    public func currentStatus() async -> LaunchAtLoginStatus {
        enabled ? Self.map(statusProvider()) : .unsupported
    }

    public func register() async throws -> LaunchAtLoginStatus {
        guard enabled else { return .unsupported }
        do {
            try registerAction()
        } catch {
            throw Self.map(error, action: .register)
        }
        return Self.map(statusProvider())
    }

    public func unregister() async throws {
        guard enabled else { return }
        let status = statusProvider()
        if status == .notRegistered || status == .notFound { return }
        do {
            try unregisterAction()
        } catch {
            throw Self.map(error, action: .unregister)
        }
    }

    static func map(_ status: SMAppService.Status) -> LaunchAtLoginStatus {
        switch status {
        case .enabled: return .enabled
        case .requiresApproval: return .requiresApproval
        // macOS can report .notFound before a packaged application is first registered.
        case .notRegistered, .notFound: return .disabled
        @unknown default: return .unsupported
        }
    }

    private static func map(
        _ error: any Error,
        action: Action
    ) -> SMAppServiceManagerError {
        let nsError = error as NSError
        switch action {
        case .register:
            return .registerFailed(status: nsError.code)
        case .unregister:
            return .unregisterFailed(status: nsError.code)
        }
    }
}
