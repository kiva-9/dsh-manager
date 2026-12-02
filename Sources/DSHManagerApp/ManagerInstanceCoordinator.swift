import AppKit
import DSHManagerCore
import DSHManagerStorage
import Foundation

public enum ManagerAcquisition: Sendable, Equatable {
    case acquired
    case activatedExisting
}

@MainActor
public final class ManagerInstanceCoordinator {
    public static let activationNotification = Notification.Name("DSH Manager.activate-existing-window")
    private let acquire: @Sendable (AbsolutePath) async throws -> ManagerLease?
    private let activateExisting: @MainActor () -> Void
    private let postActivation: @MainActor (String) -> Void
    private var lease: ManagerLease?

    public init(acquire: @escaping @Sendable (AbsolutePath) async throws -> ManagerLease?,
                activateExisting: @escaping @MainActor () -> Void = ManagerInstanceCoordinator.activateWindows,
                postActivation: @escaping @MainActor (String) -> Void = ManagerInstanceCoordinator.postActivation) {
        self.acquire = acquire
        self.activateExisting = activateExisting
        self.postActivation = postActivation
    }

    public func start(managerRoot: AbsolutePath) async throws -> ManagerAcquisition {
        if let acquired = try await acquire(managerRoot) {
            lease = acquired
            DistributedNotificationCenter.default().addObserver(self,
                selector: #selector(activate),
                name: Self.activationNotification,
                object: managerRoot.rawValue)
            return .acquired
        }
        postActivation(managerRoot.rawValue)
        return .activatedExisting
    }

    public func release() async {
        DistributedNotificationCenter.default().removeObserver(self)
        await lease?.release()
        lease = nil
    }

    @objc private func activate(_ note: Notification) {
        activateExisting()
    }

    public static func postActivation(_ managerRoot: String) {
        DistributedNotificationCenter.default().postNotificationName(activationNotification, object: managerRoot, userInfo: nil, deliverImmediately: true)
    }

    public static func activateWindows() {
        for window in NSApp.windows where window.canBecomeMain {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
    }
}

public enum QuitChoice: Sendable, Equatable {
    case cancel
    case keepRunning
    case stopInstances
}

public enum QuitPlan: Sendable, Equatable {
    case terminate
    case stopThenTerminate(instanceIDs: [InstanceID])
    case detachThenTerminate(instanceIDs: [InstanceID])
    case cancelled
}

public struct QuitPolicy: Sendable {
    public var runningInstanceIDs: @Sendable () async throws -> [InstanceID]
    public init(runningInstanceIDs: @escaping @Sendable () async throws -> [InstanceID]) {
        self.runningInstanceIDs = runningInstanceIDs
    }

    public func plan(choice: QuitChoice, observedInstanceIDs: [InstanceID]? = nil) async throws -> QuitPlan {
        let running = if let observedInstanceIDs { observedInstanceIDs } else { try await runningInstanceIDs() }
        guard !running.isEmpty else { return choice == .cancel ? .cancelled : .terminate }
        switch choice {
        case .cancel: return .cancelled
        case .keepRunning: return .detachThenTerminate(instanceIDs: running)
        case .stopInstances: return .stopThenTerminate(instanceIDs: running)
        }
    }
}
