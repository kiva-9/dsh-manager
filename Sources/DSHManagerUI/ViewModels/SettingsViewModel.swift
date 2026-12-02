import AppKit
import DSHManagerCore
import Foundation
import Observation

public enum ManagerUpdateUIState: Equatable, Sendable {
    case idle
    case checking
    case upToDate
    case available(ManagerRelease)
    case downloading(ManagerRelease)
    case ready(ManagerUpdateStaged)
    case installing(ManagerRelease)
    case installed(ManagerUpdateInstallResult)
    case failed(ManagerUpdateFailure)
}

@MainActor
@Observable
public final class SettingsViewModel {
    private let services: ManagerServices
    public var settings = ManagerSettings()
    public private(set) var savedSettings = ManagerSettings()
    public private(set) var loadState: UILoadState = .idle
    public private(set) var saveState: UILoadState = .idle
    public private(set) var launchAtLoginStatus: LaunchAtLoginStatus?
    public private(set) var registryChannels: [ChannelDescriptor] = []
    public private(set) var lastSavedAt: Date?
    public private(set) var registryCheckedAt: Date?
    public private(set) var managerUpdateState: ManagerUpdateUIState = .idle
    public private(set) var managerUpdateCheckedAt: Date?
    public var searchText = ""

    public init(services: ManagerServices) {
        self.services = services
    }

    public var hasChanges: Bool { settings != savedSettings }
    public var managerVersion: ManagerVersionInfo { services.managerVersion }
    public var validationMessages: [String] {
        var messages: [String] = []
        if settings.minimumBackupCount < 0 { messages.append("最少备份数不能小于 0。") }
        if let maximum = settings.maximumBackupCount, maximum < settings.minimumBackupCount {
            messages.append("最多备份数不能小于最少备份数。")
        }
        if settings.logRetentionDays <= 0 { messages.append("日志保留天数必须大于 0。") }
        if settings.liveLogBufferLimit < 100 { messages.append("实时日志缓冲不能小于 100 条。") }
        if let port = settings.defaultPortPolicy.fixedPort, port == 0 { messages.append("固定端口不能为 0。") }
        return messages
    }

    public func load() async {
        loadState = .loading
        do {
            if let store = services.settingsStore {
                let loaded = try await store.load()
                settings = loaded
                savedSettings = loaded
                loadState = .loaded
            } else {
                settings = ManagerSettings()
                savedSettings = ManagerSettings()
                loadState = .degraded(UIError(code: "settings.source_unavailable",
                                              problem: "设置存储来源未注入。",
                                              impact: "当前只显示安全默认值，未读取本机自定义设置。",
                                              nextStep: "在组合根注入 ManagerSettingsStoring 后重新读取。",
                                              isRetryable: false))
            }
            if let launchAtLogin = services.launchAtLogin {
                launchAtLoginStatus = await launchAtLogin.currentStatus()
            }
        } catch {
            loadState = .failed(UIError(error, operation: "读取设置"))
        }
    }

    public func save() async {
        guard hasChanges else { return }
        guard let store = services.settingsStore else {
            saveState = .failed(UIError(code: "settings.source_unavailable",
                                        problem: "设置存储来源未注入。",
                                        impact: "设置未保存，输入已保留。",
                                        nextStep: "在组合根注入 ManagerSettingsStoring 后重试。",
                                        isRetryable: false))
            return
        }
        guard validationMessages.isEmpty else {
            saveState = .failed(UIError(code: "settings.validation_failed",
                                        problem: validationMessages.joined(separator: " "),
                                        impact: "设置未保存，输入已保留。",
                                        nextStep: "修正标记的字段后再次保存。",
                                        isRetryable: false))
            return
        }
        saveState = .loading
        do {
            try await store.save(settings)
            savedSettings = settings
            lastSavedAt = services.now()
            saveState = .loaded
        } catch {
            saveState = .failed(UIError(error, operation: "保存设置"))
        }
    }

    public func restoreDefaults() {
        settings = ManagerSettings()
    }

    public func setLaunchAtLogin(enabled: Bool) async {
        guard let launchAtLogin = services.launchAtLogin else {
            launchAtLoginStatus = .unsupported
            return
        }
        let previous = settings.openManagerAtLogin
        settings.openManagerAtLogin = enabled
        do {
            if enabled {
                launchAtLoginStatus = try await launchAtLogin.register()
            } else {
                try await launchAtLogin.unregister()
                launchAtLoginStatus = await launchAtLogin.currentStatus()
            }
            if launchAtLoginStatus == .requiresApproval {
                settings.openManagerAtLogin = previous
            }
        } catch {
            settings.openManagerAtLogin = previous
            launchAtLoginStatus = await launchAtLogin.currentStatus()
            saveState = .failed(UIError(error, operation: "更改登录时启动"))
        }
    }

    public func checkRegistry() async {
        guard let packageName = services.registryPackageName else {
            saveState = .failed(UIError(code: "registry.package_unavailable",
                                        problem: "Registry 包名来源未注入。",
                                        impact: "未检查任何动态渠道。",
                                        nextStep: "在组合根注入官方 Registry 包名。",
                                        isRetryable: false))
            return
        }
        saveState = .loading
        defer { if saveState == .loading { saveState = .idle } }
        do {
            registryChannels = try await services.registry.availableChannels(packageName: packageName, forceRefresh: true)
            registryCheckedAt = services.now()
        } catch {
            saveState = .failed(UIError(error, operation: "检查 DSH Registry"))
        }
    }

    public func checkManagerUpdate() async {
        guard let service = services.managerUpdates else {
            managerUpdateState = .failed(ManagerUpdateFailure(code: "manager_update.service_missing",
                                                               message: "Manager 更新服务未注入。",
                                                               isRetryable: false))
            return
        }
        managerUpdateState = .checking
        do {
            let result = try await service.check(forceRefresh: true)
            managerUpdateCheckedAt = services.now()
            switch result {
            case .upToDate:
                managerUpdateState = .upToDate
            case .available(let release):
                managerUpdateState = .available(release)
            }
        } catch let error as ManagerUpdateFailure {
            managerUpdateState = .failed(error)
        } catch {
            managerUpdateState = .failed(ManagerUpdateFailure(code: "manager_update.check_failed",
                                                               message: error.localizedDescription,
                                                               isRetryable: true))
        }
    }

    public func downloadManagerUpdate() async {
        guard case .available(let release) = managerUpdateState,
              let service = services.managerUpdates else { return }
        managerUpdateState = .downloading(release)
        do {
            let staged = try await service.download(release)
            managerUpdateState = .ready(staged)
        } catch let error as ManagerUpdateFailure {
            managerUpdateState = .failed(error)
        } catch {
            managerUpdateState = .failed(ManagerUpdateFailure(code: "manager_update.download_failed",
                                                               message: error.localizedDescription,
                                                               isRetryable: true))
        }
    }

    public func installManagerUpdate() async {
        guard case .ready(let staged) = managerUpdateState,
              let service = services.managerUpdates else { return }
        managerUpdateState = .installing(staged.release)
        do {
            let result = try await service.install(staged)
            managerUpdateState = .installed(result)
            relaunchManager(at: result.appURL)
        } catch let error as ManagerUpdateFailure {
            managerUpdateState = .failed(error)
        } catch {
            managerUpdateState = .failed(ManagerUpdateFailure(code: "manager_update.install_failed",
                                                               message: error.localizedDescription,
                                                               isRetryable: true))
        }
    }

    private func relaunchManager(at url: URL) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, _ in
            Task { @MainActor in NSApp.terminate(nil) }
        }
    }

    public func exportDiagnostics() async -> URL? {
        guard let diagnostics = services.diagnostics else { return nil }
        saveState = .loading
        defer { if saveState == .loading { saveState = .idle } }
        do {
            return try await diagnostics.export(DiagnosticExportRequest(includeLogs: true, includeUserData: false)).url
        } catch {
            saveState = .failed(UIError(error, operation: "导出脱敏诊断"))
            return nil
        }
    }
}

private extension PortPolicy {
    var fixedPort: UInt16? {
        if case .fixed(let port) = self { return port }
        return nil
    }
}
