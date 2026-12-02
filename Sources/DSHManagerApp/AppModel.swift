import DSHManagerCore
import DSHManagerPlatform
import DSHManagerRuntime
import DSHManagerStorage
import DSHManagerUI
import Foundation
import Observation

@MainActor
@Observable
final class AppModel {
    private var graph: CompositionRoot?
    private(set) var snapshot: DSHRuntimeSnapshot?
    private(set) var activity: String?
    private(set) var notice: String?
    private(set) var logs: [LogEvent] = []
    private var unavailable = false
    private var checking = false
    private var preparing = false
    private var launchStatus: LaunchAtLoginStatus = .unsupported
    private var notificationPermission: NotificationPermission = .notRequested
    private var notifiedVersion: String?
    private var notifiedProblem: String?
    private var dismissedProblem: String?
    private var managerRelease: ManagerRelease?
    private var stagedManager: ManagerUpdateStaged?
    private var managerUpdate: ManagerReleaseDisplay = .unchecked
    private var statusLoop: Task<Void, Never>?
    private var updateLoop: Task<Void, Never>?

    var migrated: () -> Void = {}
    var relaunch: (URL) async -> Void = { _ in }

    var menu: MenuState {
        MenuState(service: service, currentVersion: snapshot?.current?.exactVersion.description,
                  channel: snapshot?.settings.channel ?? "alpha", channels: snapshot?.channels ?? [],
                  latestVersion: snapshot?.latestVersion?.description, release: checking && !preparing ? .checking : releaseDisplay,
                  activity: activity ?? (checking && service == .notInstalled ? "正在检查可用版本…" : nil),
                  notice: notice ?? visibleAttentionMessage, recoveryPending: snapshot?.recoveryPending == true && service == .attention)
    }

    var service: ServiceDisplay {
        guard let snapshot else { return unavailable ? .unavailable : .loading }
        if !migrationRows.isEmpty { return .migrationRequired }
        if snapshot.recoveryPending, case .needsAttention = snapshot.service { return .attention }
        if unavailable { return .unavailable }
        if case .needsAttention = snapshot.service { return .attention }
        guard snapshot.current != nil else { return .notInstalled }
        switch snapshot.service {
        case .running: return .running
        case .stopped: return .stopped
        case .starting: return .starting
        case .needsAttention: return .attention
        }
    }

    var versions: [InstalledVersionRow] {
        guard let snapshot else { return [] }
        return snapshot.history.sorted {
            if $0.id == snapshot.current?.id { return $1.id != snapshot.current?.id }
            if $1.id == snapshot.current?.id { return false }
            return $0.installedAt > $1.installedAt
        }.map {
            InstalledVersionRow(id: $0.id, version: $0.exactVersion.description, installedAt: $0.installedAt,
                                isCurrent: $0.id == snapshot.current?.id)
        }
    }

    var backups: [BackupRow] {
        (snapshot?.backups ?? []).sorted { $0.createdAt > $1.createdAt }.map {
            BackupRow(id: $0.id, version: $0.version?.description, createdAt: $0.createdAt)
        }
    }

    var migrationRows: [MigrationRow] {
        let candidates: [LegacyDataCandidate]
        switch snapshot?.migration {
        case .choose(let source): candidates = source
        case .automatic(let source): candidates = [source]
        default: return []
        }
        return candidates.map {
            MigrationRow(id: $0.id, name: $0.displayName, path: $0.location.rawValue,
                         version: $0.version, lastUsed: $0.lastUsed)
        }
    }

    var settings: SettingsState {
        SettingsState(channel: menu.channel, channels: menu.channels,
                      historyLimit: snapshot?.settings.historicalVersionLimit ?? 3,
                      autoStart: snapshot?.settings.autoStart ?? true, launchStatus: launchStatus,
                      managerVersion: graph?.managerUpdates.currentVersion()?.description,
                      managerUpdate: managerUpdate, busy: activity != nil,
                      notificationStatus: notificationText)
    }

    var canInstallManagerUpdate: Bool {
        snapshot?.service == .stopped && migrationRows.isEmpty && !preparing
    }

    var isBusy: Bool {
        if case .working = managerUpdate { return true }
        return activity != nil
    }

    func connect(_ graph: CompositionRoot) {
        self.graph = graph
    }

    func bootstrap() async {
        guard let graph, activity == nil else { return }
        unavailable = false
        activity = "正在检查 DSH 环境…"
        notice = nil
        do {
            snapshot = try await graph.runtime.bootstrap()
        } catch {
            unavailable = true
            snapshot = try? await graph.runtime.snapshot()
            report(error, operation: "启动检查")
        }
        activity = nil
        await refreshSystemSettings()
        if statusLoop == nil {
            statusLoop = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                    guard let self else { return }
                    if activity == nil { await refresh() }
                }
            }
        }
        if updateLoop == nil {
            updateLoop = Task { [weak self] in
                while !Task.isCancelled {
                    guard self != nil else { return }
                    await self?.discoverUpdates(automatic: true)
                    do { try await Task.sleep(for: .seconds(6 * 60 * 60)) } catch { return }
                }
            }
        }
    }

    func refreshSystemSettings() async {
        guard let graph else { return }
        launchStatus = await graph.launchAtLogin.currentStatus()
        notificationPermission = await graph.notifications.permission()
    }

    func refreshLogs() async {
        guard let runtime = graph?.runtime else { return }
        do {
            let recent = try await runtime.recentLogs()
            if recent != logs { logs = recent }
        } catch {
            report(error, operation: "读取日志")
        }
    }

    func detach() async {
        statusLoop?.cancel()
        updateLoop?.cancel()
        await graph?.runtime.detach()
    }

    func report(_ message: String) {
        notice = message
    }

    func perform(_ action: ManagerAction, preparedID: String? = nil) async {
        if case .dismissNotice = action {
            if notice == nil { dismissedProblem = attentionMessage }
            notice = nil
            return
        }
        guard let graph else { return }
        let runtime = graph.runtime
        switch action {
        case .retryStartup:
            await bootstrap()
        case .migrate(let id):
            let succeeded = await work("正在复制 DSH 数据…", operation: "迁移数据") {
                try await runtime.migrate(selection: id)
            }
            if succeeded {
                migrated()
                await discoverUpdates(automatic: true)
            }
        case .install:
            if await work("正在安装 Node.js 和 DSH…", operation: "安装 DSH", {
                try await runtime.install(channel: self.menu.channel)
            }), notificationPermission == .notRequested {
                notificationPermission = await graph.notifications.requestPermission()
            }
        case .chooseChannel(let channel):
            if await work("正在保存渠道…", operation: "更改渠道", { try await runtime.setChannel(channel) }) {
                await discoverUpdates(automatic: false)
            }
        case .open:
            notice = nil
            do { try await runtime.openInBrowser(using: graph.browser) }
            catch { report(error, operation: "打开 DSH") }
        case .start:
            _ = await work("正在启动 DSH…", operation: "启动 DSH") { try await runtime.start() }
        case .stop:
            _ = await work("正在停止 DSH…", operation: "停止 DSH") { try await runtime.stop() }
        case .restart:
            _ = await work("正在重启 DSH…", operation: "重启 DSH") { try await runtime.restart() }
        case .checkUpdates:
            await discoverUpdates(automatic: false)
        case .prepareUpdate:
            await prepareUpdate(manually: true)
        case .applyUpdate:
            _ = await work("正在应用 DSH 更新…", operation: "应用更新") { try await runtime.applyPreparedUpdate(expectedID: preparedID) }
        case .switchVersion(let version):
            _ = await work("正在切换 DSH 版本…", operation: "切换版本") { try await runtime.switchVersion(id: version.id) }
        case .restoreBackup(let backup):
            _ = await work("正在恢复 DSH 数据…", operation: "恢复数据") { try await runtime.restoreBackup(id: backup.id) }
        case .recoverDSH:
            if await work("正在恢复 DSH…", operation: "恢复 DSH", { try await runtime.recoverInterruptedOperation() }) {
                unavailable = false
            }
        case .historyLimit(let count):
            _ = await work("正在更新版本保留设置…", operation: "保存设置") { try await runtime.setHistoryLimit(count) }
        case .autoStart(let enabled):
            _ = await work("正在保存启动设置…", operation: "保存设置") { try await runtime.setAutoStart(enabled) }
        case .launchAtLogin(let enabled):
            _ = await work("正在修改登录项…", operation: "修改登录项") {
                if enabled { _ = try await graph.launchAtLogin.register() }
                else { try await graph.launchAtLogin.unregister() }
                await self.refreshSystemSettings()
            }
        case .requestNotifications:
            notificationPermission = await graph.notifications.requestPermission()
            if notificationPermission == .enabled { await notifyOfNewVersion() }
        case .checkManagerUpdate:
            await checkManagerUpdate(using: graph.managerUpdates)
        case .downloadManagerUpdate:
            await downloadManagerUpdate(using: graph.managerUpdates)
        case .installManagerUpdate:
            await installManagerUpdate(using: graph)
        case .dismissNotice, .showWindow, .loginItems, .exportDiagnostics, .quit:
            break
        }
    }

    func diagnosticReport() async -> String {
        await refreshLogs()
        let now = Date().formatted(.iso8601)
        let redactor = SecretRedactor()
        let overview = ["DSH Manager \(settings.managerVersion ?? "—")",
                        "macOS \(ProcessInfo.processInfo.operatingSystemVersionString)",
                        "采集时间 \(now)",
                        "DSH \(menu.currentVersion ?? "—") · \(menu.channel) · \(service.label)"]
        let rows = logs.compactMap { event -> String? in
            let message = redactor.redact(event.message)
            guard redactor.scan(message).isEmpty else { return nil }
            return "[\(event.timestamp.formatted(.iso8601))] [\(event.level.rawValue)] \(message)"
        }
        return (overview + ["", "最近日志"] + rows).joined(separator: "\n") + "\n"
    }

    private var attentionMessage: String? {
        guard case .needsAttention(let message) = snapshot?.service else { return nil }
        return Self.displayMessage(message)
    }

    private var visibleAttentionMessage: String? {
        let problem = attentionMessage
        return problem == dismissedProblem ? nil : problem
    }

    private var releaseDisplay: ReleaseDisplay {
        if preparing { return .preparing }
        if let previous = snapshot?.current?.exactVersion,
           let next = snapshot?.preparedVersion?.exactVersion {
            return .prepared(downgrade: next < previous)
        }
        guard let latest = snapshot?.latestVersion, let current = snapshot?.current?.exactVersion else { return .unchecked }
        if latest.description == current.description { return .current }
        if latest < current { return .olderChannelVersion }
        return .available
    }

    private var notificationText: String? {
        switch notificationPermission {
        case .notRequested: nil
        case .enabled: "已允许 DSH 更新提醒"
        case .disabled: "通知已关闭，可在系统设置中更改。"
        case .unavailable: "当前运行环境不支持系统通知。"
        }
    }

    private func refresh() async {
        guard let graph else { return }
        do {
            snapshot = try await graph.runtime.snapshot()
            if let attentionMessage {
                if notifiedProblem != attentionMessage {
                    notifiedProblem = attentionMessage
                    await graph.notifications.notify(id: "dsh-recovery", title: "DSH 需要检查",
                                                     body: "从菜单栏查看 DSH 状态和日志。")
                }
            } else {
                notifiedProblem = nil
                dismissedProblem = nil
            }
        } catch {
            if snapshot == nil { unavailable = true }
            report(error, operation: "读取 DSH 状态")
        }
    }

    private func work(_ message: String, operation: String, _ execute: () async throws -> Void) async -> Bool {
        guard activity == nil else { return false }
        activity = message
        notice = nil
        defer { activity = nil }
        do {
            try await execute()
            await refresh()
            return true
        } catch {
            await refresh()
            report(error, operation: operation)
            return false
        }
    }

    private func discoverUpdates(automatic: Bool) async {
        guard let runtime = graph?.runtime, !checking, activity == nil, snapshot != nil, migrationRows.isEmpty else { return }
        checking = true
        defer { checking = false }
        if !automatic { notice = nil }
        do {
            _ = try await runtime.checkForUpdates()
            await refresh()
            await notifyOfNewVersion()
            if releaseDisplay == .available, snapshot?.recoveryPending != true { await prepareUpdate(manually: false) }
            if !automatic, releaseDisplay == .current { notice = "DSH 已是当前渠道的最新版本。" }
            if menu.latestVersion == nil && service == .notInstalled {
                notice = "当前渠道无可用版本。请选择另一个官方渠道。"
            }
        } catch {
            if !automatic || service == .notInstalled { report(error, operation: "检查 DSH 版本") }
        }
    }

    private func prepareUpdate(manually: Bool) async {
        guard let runtime = graph?.runtime, !preparing, activity == nil,
              releaseDisplay == .available || manually && releaseDisplay == .olderChannelVersion else { return }
        preparing = true
        if manually { notice = nil }
        defer { preparing = false }
        do {
            _ = try await runtime.prepareUpdate()
            await refresh()
        } catch {
            if manually { report(error, operation: "准备 DSH 更新") }
        }
    }

    private func notifyOfNewVersion() async {
        guard let graph, notificationPermission == .enabled,
              let latest = snapshot?.latestVersion, let current = snapshot?.current?.exactVersion,
              latest > current, notifiedVersion != latest.description else { return }
        notifiedVersion = latest.description
        await graph.notifications.notify(id: "dsh-update-\(latest.description)", title: "发现 DSH 更新",
                                         body: "版本 \(latest.description) 已发布，可在菜单栏查看。")
    }

    private func checkManagerUpdate(using updater: ManagerUpdateService) async {
        guard !isBusy else { return }
        managerUpdate = .working("正在检查…")
        notice = nil
        do {
            switch try await updater.check(forceRefresh: true) {
            case .upToDate:
                managerRelease = nil
                managerUpdate = .current
            case .available(let release):
                managerRelease = release
                managerUpdate = .available(release.version.description)
            }
        } catch {
            updateFailed(error, operation: "检查 Manager 更新")
        }
    }

    private func downloadManagerUpdate(using updater: ManagerUpdateService) async {
        guard !isBusy, let release = managerRelease else { return }
        managerUpdate = .working("正在下载并验证…")
        notice = nil
        do {
            stagedManager = try await updater.download(release)
            managerUpdate = .ready(release.version.description)
        } catch {
            updateFailed(error, operation: "下载 Manager 更新")
        }
    }

    private func installManagerUpdate(using graph: CompositionRoot) async {
        guard !isBusy, canInstallManagerUpdate, let stagedManager else { return }
        managerUpdate = .working("正在安装 Manager 更新…")
        activity = "正在安装 Manager 更新…"
        defer { activity = nil }
        notice = nil
        do {
            try await graph.runtime.prepareForManagerUpdate()
            let result: ManagerUpdateInstallResult
            do {
                result = try await graph.managerUpdates.install(stagedManager)
            } catch {
                await graph.runtime.cancelManagerUpdatePreparation()
                throw error
            }
            await relaunch(result.appURL)
        } catch {
            updateFailed(error, operation: "安装 Manager 更新")
        }
    }

    private func updateFailed(_ error: any Error, operation: String) {
        report(error, operation: operation)
        managerUpdate = .failed(notice ?? operation)
    }

    private func report(_ error: any Error, operation: String) {
        let detail: String
        if let failure = error as? ManagerUpdateFailure { detail = failure.message }
        else if let failure = error as? any DomainError { detail = failure.message }
        else { detail = error.localizedDescription }
        let clean = Self.displayMessage(detail)
        notice = clean.isEmpty ? "\(operation)失败。请查看日志。" : "\(operation)失败。\(clean)"
    }

    private static func displayMessage(_ message: String) -> String {
        NotificationSanitizer.sanitize(title: "DSH Manager", body: SecretRedactor().redact(message)).body
    }
}
