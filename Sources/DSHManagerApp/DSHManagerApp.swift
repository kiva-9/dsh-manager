import AppKit
import DSHManagerCore
import DSHManagerRuntime
import DSHManagerStorage
import DSHManagerUI
import SwiftUI

@main
public struct DSHManagerApp: App {
    @NSApplicationDelegateAdaptor(ManagerSceneDelegate.self) private var sceneDelegate
    private var bootstrap: AppBootstrap { sceneDelegate.bootstrap }

    public init() {}

    public var body: some Scene {
        WindowGroup("DSH Manager", id: "manager") {
            if let model = bootstrap.uiModel {
                ManagerRootView(model: model)
            } else {
                ProgressView("正在初始化 DSH Manager…")
                    .frame(minWidth: 980, minHeight: 640)
            }
        }
        .defaultSize(width: 1280, height: 800)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("新建实例") {
                    bootstrap.uiModel?.route = .instances
                    bootstrap.uiModel?.isNewInstanceSheetPresented = true
                }.keyboardShortcut("n")
            }
            CommandGroup(after: .newItem) {
                Button("检查可用版本") { Task { await bootstrap.model.checkUpdates() } }.keyboardShortcut("u")
                Button("导出脱敏诊断") { Task { await bootstrap.model.exportDiagnostics(instanceID: nil) } }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
            }
        }
        Settings {
            if let model = bootstrap.uiModel {
                SettingsView(app: model)
            } else {
                ProgressView("正在初始化设置…")
            }
        }
        MenuBarExtra("DSH Manager", systemImage: "record.3") {
            StatusBarPopover(model: bootstrap.model)
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
private final class ManagerSceneDelegate: NSObject, NSApplicationDelegate {
    let bootstrap = AppBootstrap()

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        bootstrap.applicationDelegate?.applicationShouldTerminate(sender) ?? .terminateNow
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        bootstrap.applicationDelegate?.applicationShouldHandleReopen(sender, hasVisibleWindows: flag) ?? true
    }
}

@MainActor
@Observable
public final class AppBootstrap {
    public let model: AppModel
    public private(set) var uiModel: AppViewModel?
    private let coordinator: ManagerInstanceCoordinator
    fileprivate var applicationDelegate: ApplicationDelegate?
    private var services: (any AppModelServicing)?
    private var automaticUpdates: AutomaticUpdateService?

    public init() {
        let managerRoot = Self.defaultManagerRoot()
        coordinator = ManagerInstanceCoordinator(acquire: Self.acquireLease)
        model = AppModel(services: StartupUnavailableServices())
        NSApplication.shared.setActivationPolicy(.accessory)
        Task { [weak self] in await self?.start(managerRoot: managerRoot) }
    }

    private func start(managerRoot: AbsolutePath) async {
        do {
            let acquisition = try await coordinator.start(managerRoot: managerRoot)
            guard acquisition == .acquired else {
                NSApp.terminate(nil)
                return
            }
            let root = try CompositionRoot.make(managerRoot: managerRoot, helperExecutable: Self.helperExecutable())
            let services = LiveAppModelServices(root: root)
            let liveModel = AppModel(services: services,
                                     processEvents: root.processEvents,
                                     logEvents: root.logEvents)
            model.replaceWith(liveModel)
            self.services = services
            let managerServices = Self.managerServices(root: root, appServices: services)
            let uiModel = AppViewModel(services: managerServices)
            self.uiModel = uiModel
            await uiModel.load()
            let automatic = AutomaticUpdateService(services: managerServices, notifications: root.notifications)
            self.automaticUpdates = automatic
            Task { await automatic.start() }
            Task { await uiModel.settings.checkManagerUpdate() }
            let delegate = ApplicationDelegate(model: model, services: services)
            applicationDelegate = delegate
            await model.start()
            if await root.launchAtLogin.currentStatus() == .requiresApproval {
                model.report("开机自启需要在系统设置中批准；Manager 未将其显示为已启用。")
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "DSH Manager 无法启动"
            alert.informativeText = "无法取得 Manager 全局锁或初始化本地服务。未启动或停止任何 DSH 实例。请检查状态目录权限后重试。"
            alert.addButton(withTitle: "退出")
            alert.runModal()
            NSApp.terminate(nil)
        }
    }

    public static func managerServices(root: CompositionRoot, appServices: LiveAppModelServices) -> ManagerServices {
        ManagerServices(
            instances: root.instances,
            deleteInstance: InstanceDeletionService(instances: root.instances, supervisor: root.supervisor,
                backups: root.backups, archive: StorageUpdateTransactionArchive(root: root.managerRoot)).delete,
            supervisor: root.supervisor,
            health: root.health,
            updates: root.updates,
            backups: root.backups,
            registry: root.registry,
            nodes: root.nodes,
            installer: RecoveryDSHInstaller(factory: root.installerFactory),
            logs: root.logs,
            taskActivity: UnsupportedTaskActivityProbe(),
            launchAtLogin: root.launchAtLogin,
            diagnostics: root.diagnostics,
            openInstanceWeb: appServices.openWeb(instanceID:),
            states: LiveInstanceStateReader(root: root),
            settingsStore: JSONManagerSettingsStore(managerRoot: root.managerRoot),
            creation: LiveInstanceCreationCoordinator(managerRoot: root.managerRoot,
                                              instances: root.instances,
                                              factory: root.installerFactory,
                                              generations: root.generations),
            verification: GenerationVerificationAdapter(generations: root.generations),
            cacheCleaning: CacheCleaningAdapter(nodes: root.nodes),
            logEvents: root.logEvents,
            registryPackageName: "@deepseek-ai/dsh",
            managerVersion: ManagerVersionInfo(
                version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
                architecture: "arm64",
                source: "应用 Bundle"),
            managerUpdates: root.managerUpdates)
    }

    private static func acquireLease(_ root: AbsolutePath) async throws -> ManagerLease? {
        do { return try await ManagerLease.acquire(managerRoot: root, owner: "DSH Manager") }
        catch let error as any DomainError where error.code == "lock.contention" { return nil }
    }

    static func defaultManagerRoot() -> AbsolutePath {
        if let override = ProcessInfo.processInfo.environment["DSHMANAGER_STATE_ROOT"],
           let path = AbsolutePath(validating: override) { return path }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let identity = Bundle.main.bundleIdentifier ?? "com.dshmanager.app"
        return AbsolutePath(validating: base.appendingPathComponent(identity).appendingPathComponent("State").path)!
    }

    static func helperExecutable() -> AbsolutePath {
        if let override = ProcessInfo.processInfo.environment["DSHMANAGER_HELPER_PATH"],
           let path = AbsolutePath(validating: override) { return path }
        let bundled = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers/DSHNodeHelper").standardizedFileURL.path
        if FileManager.default.isExecutableFile(atPath: bundled), let path = AbsolutePath(validating: bundled) { return path }
        let siblingURL = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
            .appendingPathComponent("DSHNodeHelper").standardizedFileURL.path
        return AbsolutePath(validating: siblingURL) ?? AbsolutePath("/usr/local/bin/DSHNodeHelper")!
    }
}

/// Allows AppBootstrap to expose a stable observable identity before the lease and services exist.
@MainActor
public struct StartupUnavailableServices: AppModelServicing {
    public init() {}
    public func snapshot() async throws -> AppSnapshot { throw CancellationError() }
    public func start(instanceID: InstanceID) async throws {}
    public func stop(instanceID: InstanceID, policy: StopPolicy) async throws {}
    public func restart(instanceID: InstanceID) async throws {}
    public func openWeb(instanceID: InstanceID) async throws {}
    public func recover() async throws -> [RecoveryReport] { [] }
    public func runningInstanceIDs() async throws -> [InstanceID] { [] }
    public func detachAll() async {}
    public func exportDiagnostics(instanceID: InstanceID?) async throws -> DiagnosticExportReport { throw CancellationError() }
}
