import AppKit
import DSHManagerCore
import DSHManagerStorage
import DSHManagerUI
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class ApplicationDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let model = AppModel()
    private var statusItem: NSStatusItem?
    private let popover = NSPopover()
    private var windows: [ManagerWindow: NSWindow] = [:]
    private var logsTask: Task<Void, Never>?
    private var startupInProgress = false
    private var confirming = false
    private var finishing = false
    private var acquired = false
    private lazy var coordinator = ManagerInstanceCoordinator(acquire: Self.acquireLease, activateExisting: { [weak self] in
        self?.reveal()
    })

    func applicationDidFinishLaunching(_ notification: Notification) {
        makeMainMenu()
        makeStatusItem()
        model.migrated = { [weak self] in
            self?.windows[.migration]?.close()
            self?.reveal()
        }
        model.relaunch = { [weak self] url in await self?.relaunch(at: url) }
        Task { await start() }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        Task { await model.refreshSystemSettings() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        reveal()
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if !finishing && (startupInProgress || model.isBusy) {
            model.report("请等待当前操作完成后退出。")
            revealPopover()
            return .terminateCancel
        }
        return .terminateNow
    }

    @objc private func quitManager() {
        guard !finishing else { return }
        guard !startupInProgress, !model.isBusy else {
            model.report("请等待当前操作完成后退出。")
            revealPopover()
            return
        }
        finishing = true
        Task {
            await model.detach()
            await coordinator.release()
            NSApp.terminate(nil)
        }
    }

    private func start() async {
        guard !startupInProgress else { return }
        startupInProgress = true
        defer { startupInProgress = false }
        do {
            let (root, isolated) = try Self.managerRoot()
            if !acquired {
                guard try await coordinator.start(managerRoot: root) == .acquired else {
                    finishing = true
                    NSApp.terminate(nil)
                    return
                }
                guard let lease = coordinator.lease else { throw CocoaError(.fileLocking) }
                acquired = true
                let graph = CompositionRoot(helper: Self.helperExecutable, lease: lease,
                                            allowsSystemIntegration: !isolated && Bundle.main.bundleURL.pathExtension == "app",
                                            reveal: { [weak self] in self?.reveal() })
                model.connect(graph)
            }
            await model.bootstrap()
            if [.migrationRequired, .unavailable, .notInstalled, .attention].contains(model.service) { reveal() }
        } catch {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "DSH Manager 无法打开"
            alert.informativeText = "无法取得本地状态目录的使用权。请检查目录权限后重试。"
            alert.addButton(withTitle: "退出")
            alert.runModal()
            finishing = true
            NSApp.terminate(nil)
        }
    }

    private func makeStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: ManagerMark.symbol, accessibilityDescription: "DSH Manager")?
            .withSymbolConfiguration(.init(pointSize: 16, weight: .medium))
        item.button?.image?.isTemplate = true
        item.button?.setAccessibilityLabel("DSH Manager")
        item.button?.toolTip = "DSH Manager"
        item.button?.action = #selector(togglePopover)
        item.button?.target = self
        statusItem = item

        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: MenuContent(model: model, perform: dispatch))
    }

    private func makeMainMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let application = NSMenu(title: "DSH Manager")
        application.addItem(withTitle: "设置…", action: #selector(openSettings), keyEquivalent: ",").target = self
        application.addItem(.separator())
        application.addItem(withTitle: "退出 DSH Manager", action: #selector(quitManager), keyEquivalent: "q").target = self
        appItem.submenu = application
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: "编辑")
        edit.addItem(withTitle: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)
        NSApp.mainMenu = main
    }

    @objc private func openSettings() { show(.settings) }

    @objc private func togglePopover() {
        if popover.isShown { popover.performClose(nil) }
        else { revealPopover() }
    }

    private func reveal() {
        if model.service == .migrationRequired { show(.migration) }
        else { revealPopover() }
    }

    private func revealPopover() {
        guard let button = statusItem?.button else { return }
        if !popover.isShown {
            NSApp.activate(ignoringOtherApps: true)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
        popover.contentViewController?.view.window?.makeKey()
    }

    private func dispatch(_ action: ManagerAction) {
        switch action {
        case .showWindow(let window):
            show(window)
        case .quit:
            quitManager()
        case .loginItems:
            SMAppService.openSystemSettingsLoginItems()
        case .exportDiagnostics:
            Task { await exportDiagnostics() }
        case .retryStartup:
            Task { await start() }
        default:
            Task { await run(action) }
        }
    }

    private func run(_ action: ManagerAction) async {
        guard !finishing, !confirming else { return }
        let prepared = model.snapshot?.preparedVersion
        let confirmation = OperationConfirmation.forAction(action, menu: model.menu, targetVersion: prepared?.exactVersion.description)
        if let confirmation {
            confirming = true
            defer { confirming = false }
            guard await confirm(confirmation) else { return }
            await model.perform(action, preparedID: prepared?.id)
        } else {
            if case .applyUpdate = action { return }
            await model.perform(action)
        }
        if case .open = action, model.notice == nil { popover.performClose(nil) }
    }

    private func confirm(_ confirmation: OperationConfirmation) async -> Bool {
        let window = NSApp.keyWindow.flatMap { key in windows.values.contains(key) ? key : nil }
        popover.performClose(nil)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = confirmation.title
        alert.informativeText = confirmation.explanation
        let continueButton = alert.addButton(withTitle: confirmation.button)
        continueButton.hasDestructiveAction = true
        continueButton.keyEquivalent = ""
        alert.addButton(withTitle: "取消").keyEquivalent = "\r"
        if let window { return await alert.beginSheetModal(for: window) == .alertFirstButtonReturn }
        NSApp.activate(ignoringOtherApps: true)
        let accepted = alert.runModal() == .alertFirstButtonReturn
        DispatchQueue.main.async { [weak self] in self?.revealPopover() }
        return accepted
    }

    private func show(_ page: ManagerWindow) {
        guard !finishing else { return }
        popover.performClose(nil)
        let window = windows[page] ?? makeWindow(page)
        if window.isMiniaturized { window.deminiaturize(nil) }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        if page == .settings { Task { await model.refreshSystemSettings() } }
        if page == .logs, logsTask == nil {
            logsTask = Task { [weak self] in
                while !Task.isCancelled {
                    guard let self else { return }
                    await model.refreshLogs()
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                }
            }
        }
    }

    func windowWillClose(_ notification: Notification) {
        let closing = notification.object as? NSWindow
        if closing == windows[.logs] {
            logsTask?.cancel()
            logsTask = nil
        }
    }

    private func makeWindow(_ page: ManagerWindow) -> NSWindow {
        let size: NSSize = switch page {
        case .versions: NSSize(width: 480, height: 250)
        case .logs: NSSize(width: 640, height: 375)
        case .settings: NSSize(width: 470, height: 490)
        case .recovery: NSSize(width: 470, height: 225)
        case .migration: NSSize(width: 490, height: 280)
        }
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = page.title
        window.identifier = NSUserInterfaceItemIdentifier("dsh-\(page.rawValue)")
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentMinSize = NSSize(width: page == .logs ? 520 : 415, height: 220)
        let hosting = NSHostingController(rootView: AuxiliaryContent(page: page, model: model, perform: dispatch))
        hosting.sizingOptions = []
        window.contentViewController = hosting
        window.setContentSize(size)
        window.center()
        windows[page] = window
        return window
    }

    private func exportDiagnostics() async {
        let report = await model.diagnosticReport()
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "DSH-Diagnostics.txt"
        let response: NSApplication.ModalResponse
        if let window = windows[.logs], window.isVisible {
            response = await panel.beginSheetModal(for: window)
        } else {
            response = await panel.begin()
        }
        guard response == .OK, let url = panel.url else { return }
        do { try report.write(to: url, atomically: true, encoding: .utf8) }
        catch { model.report("诊断导出失败。请检查保存位置的权限。") }
    }

    private func relaunch(at url: URL) async {
        finishing = true
        await model.detach()
        await coordinator.release()
        let options = NSWorkspace.OpenConfiguration()
        options.createsNewApplicationInstance = true
        options.activates = true
        options.environment = ProcessInfo.processInfo.environment.filter {
            ["DSHMANAGER_STATE_ROOT", "DSHMANAGER_HELPER_PATH"].contains($0.key)
        }
        do {
            _ = try await NSWorkspace.shared.openApplication(at: url, configuration: options)
        } catch {
            let alert = NSAlert()
            alert.messageText = "Manager 更新已安装"
            alert.informativeText = "请退出后，在 Finder 中重新打开 DSH Manager。"
            alert.addButton(withTitle: "退出")
            alert.runModal()
        }
        NSApp.terminate(nil)
    }

    private nonisolated static func acquireLease(_ root: AbsolutePath) async throws -> ManagerLease? {
        do { return try await ManagerLease.acquire(managerRoot: root, owner: "DSH Manager") }
        catch let error as any DomainError where error.code == "lock.contention" { return nil }
    }

    private static func managerRoot() throws -> (AbsolutePath, Bool) {
        if let override = ProcessInfo.processInfo.environment["DSHMANAGER_STATE_ROOT"] {
            guard let path = AbsolutePath(validating: override), path.rawValue != "/" else {
                throw CocoaError(.fileReadInvalidFileName)
            }
            return (path, true)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let identity = Bundle.main.bundleIdentifier ?? "com.dshmanager.app"
        let url = base.appendingPathComponent(identity).appendingPathComponent("State")
        return (AbsolutePath(validating: url.path)!, false)
    }

    private static var helperExecutable: AbsolutePath {
        if let override = ProcessInfo.processInfo.environment["DSHMANAGER_HELPER_PATH"],
           let path = AbsolutePath(validating: override) { return path }
        let path = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/DSHNodeHelper").standardizedFileURL.path
        if Bundle.main.bundleURL.pathExtension == "app" { return AbsolutePath(path)! }
        let sibling = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
            .appendingPathComponent("DSHNodeHelper").standardizedFileURL.path
        return AbsolutePath(sibling)!
    }
}

private struct MenuContent: View {
    let model: AppModel
    let perform: @MainActor (ManagerAction) -> Void

    var body: some View { MenuPopover(state: model.menu, perform: perform) }
}

private struct AuxiliaryContent: View {
    let page: ManagerWindow
    let model: AppModel
    let perform: @MainActor (ManagerAction) -> Void

    var body: some View {
        VStack(spacing: 0) {
            if let notice = model.menu.notice {
                NoticeBanner(text: notice) { perform(.dismissNotice) }
                    .padding([.top, .horizontal], 12)
            }
            if let activity = model.activity, [.versions, .recovery].contains(page) {
                HStack {
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                    Text(activity).font(.callout).foregroundStyle(.secondary)
                    Spacer()
                }
                .padding([.top, .horizontal], 12)
            }
            switch page {
            case .versions:
                VersionsView(versions: model.versions, hasBackups: !model.backups.isEmpty, busy: model.isBusy, perform: perform)
            case .logs:
                LogsView(events: model.logs, perform: perform)
            case .settings:
                SettingsView(state: model.settings, canRestore: !model.backups.isEmpty,
                             canInstallManagerUpdate: model.canInstallManagerUpdate, perform: perform)
            case .recovery:
                RecoveryView(backups: model.backups, busy: model.isBusy, perform: perform)
            case .migration:
                MigrationView(candidates: model.migrationRows, activity: model.activity, perform: perform)
            }
        }
    }
}
