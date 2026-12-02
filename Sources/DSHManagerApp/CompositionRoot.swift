import DSHManagerCore
import DSHManagerPlatform
import DSHManagerRuntime
import DSHManagerStorage
import Foundation

@MainActor
struct CompositionRoot {
    let runtime: DSHRuntime
    let managerUpdates: ManagerUpdateService
    let launchAtLogin: SMAppServiceManager
    let notifications: LiveNotificationCenter
    let browser = SystemBrowserOpener()

    init(helper: AbsolutePath, lease: ManagerLease, allowsSystemIntegration: Bool,
         reveal: @escaping @MainActor () -> Void) {
        let root = lease.managerRoot
        runtime = DSHRuntime(root: root, helperExecutable: helper, keychain: KeychainStore(), managerLease: lease)
        managerUpdates = ManagerUpdateService(stateRoot: root.appending("manager-updates")!)
        launchAtLogin = SMAppServiceManager(enabled: allowsSystemIntegration)
        notifications = LiveNotificationCenter(enabled: allowsSystemIntegration, reveal: reveal)
    }
}
