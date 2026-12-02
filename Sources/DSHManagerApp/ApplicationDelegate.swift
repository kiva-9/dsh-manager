import AppKit
import DSHManagerCore
import Foundation

@MainActor
public final class ApplicationDelegate: NSObject, NSApplicationDelegate {
    public typealias ConfirmQuit = @MainActor ([String]) async -> QuitChoice
    public typealias CompleteTermination = @MainActor (Bool) -> Void
    private let model: AppModel
    private let services: any AppModelServicing
    private let confirm: ConfirmQuit
    private let complete: CompleteTermination
    private var pendingTermination = false
    public private(set) var lastPlan: QuitPlan?

    public init(model: AppModel,
                services: any AppModelServicing,
                confirm: @escaping ConfirmQuit = ApplicationDelegate.showQuitConfirmation,
                complete: @escaping CompleteTermination = { NSApp.reply(toApplicationShouldTerminate: $0) }) {
        self.model = model
        self.services = services
        self.confirm = confirm
        self.complete = complete
        super.init()
    }

    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !pendingTermination else { return .terminateLater }
        pendingTermination = true
        Task { [weak self] in
            guard let self else { return }
            defer { pendingTermination = false }
            do {
                let running = try await services.runningInstanceIDs()
                let names = model.snapshot.rows.filter { running.contains($0.id) }.map(\.instance.displayName)
                let choice: QuitChoice
                if running.isEmpty { choice = .keepRunning }
                else { choice = await confirm(names) }
                let policy = QuitPolicy(runningInstanceIDs: { try await self.services.runningInstanceIDs() })
                let plan = try await policy.plan(choice: running.isEmpty ? .keepRunning : choice, observedInstanceIDs: running)
                switch plan {
                case .cancelled:
                    complete(false)
                case .terminate, .detachThenTerminate:
                    await services.detachAll()
                    model.stop()
                    complete(true)
                case .stopThenTerminate(let ids):
                    var failed = false
                    for id in ids {
                        do { _ = try await services.stop(instanceID: id, policy: .graceful(timeout: .seconds(10))) }
                        catch { failed = true; model.report("实例停止未确认；已断开 Manager 控制连接，未发送强制终止。") }
                    }
                    await services.detachAll()
                    model.stop()
                    if failed { model.report("Manager 已退出；部分实例可能仍在运行，请重新打开 Manager 检查。") }
                    complete(true)
                }
                lastPlan = plan
            } catch {
                await services.detachAll()
                model.report("无法确认实例状态；已保持 DSH 运行并退出 Manager。")
                complete(true)
            }
        }
        return .terminateLater
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            for window in sender.windows where window.identifier?.rawValue == "manager" || window.canBecomeMain {
                window.makeKeyAndOrderFront(nil)
            }
        }
        sender.activate(ignoringOtherApps: true)
        return true
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }

    public static func showQuitConfirmation(_ instanceNames: [String]) async -> QuitChoice {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "退出 DSH Manager？"
        let scope = instanceNames.isEmpty ? "运行中实例的范围尚未确认。" : "当前运行实例：\(instanceNames.joined(separator: "、"))。"
        alert.informativeText = "\(scope)\n任务状态未确认（官方无查询 API）。选择“停止实例”可能中断任务；“保持运行”只断开 Manager 控制连接，不终止 DSH。关闭窗口不会退出 Manager。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "退出并保持运行")
        alert.addButton(withTitle: "退出并停止实例")
        alert.buttons[2].hasDestructiveAction = true
        alert.buttons[0].keyEquivalent = "\r"
        alert.buttons[1].keyEquivalent = ""
        alert.buttons[2].keyEquivalent = ""
        let parent = NSApp.keyWindow ?? NSApp.windows.first { $0.canBecomeMain } ?? NSApp.windows.first
        let response: NSApplication.ModalResponse
        if let parent { response = await alert.beginSheetModal(for: parent) }
        else { response = alert.runModal() }
        switch response {
        case .alertSecondButtonReturn: return .keepRunning
        case .alertThirdButtonReturn: return .stopInstances
        default: return .cancel
        }
    }
}
