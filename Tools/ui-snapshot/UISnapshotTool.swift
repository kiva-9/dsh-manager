import AppKit
import DSHManagerCore
import DSHManagerUI
import SwiftUI

@MainActor
@main
struct UISnapshotTool {
    static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let output = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "artifacts/acceptance/visual", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

        let date = Date(timeIntervalSince1970: 1_797_500_236)
        let alpha = "0.17.0-alpha.9"
        let next = "0.17.0-alpha.10"
        let channels = [ChannelDescriptor(id: "alpha", name: "alpha", resolvedVersion: SemanticVersion(next)!, resolvedAt: date),
                        ChannelDescriptor(id: "rc", name: "rc", resolvedVersion: SemanticVersion("0.16.0-rc.3")!, resolvedAt: date)]
        let history = [InstalledVersionRow(id: alpha, version: alpha, installedAt: date, isCurrent: true),
                       InstalledVersionRow(id: "prior", version: "0.17.0-alpha.8",
                                           installedAt: date.addingTimeInterval(-3 * 86_400), isCurrent: false)]
        let backups = [BackupRow(id: "example", version: history.last?.version, createdAt: date)]
        let sources = [MigrationRow(id: "a", name: "日常使用", path: "~/Library/Application Support/DSH/instances/work",
                                    version: alpha, lastUsed: date),
                       MigrationRow(id: "b", name: "旧版数据", path: "~/Library/Application Support/DSH/instances/archive",
                                    version: "0.16.0-rc.3", lastUsed: date.addingTimeInterval(-18 * 86_400))]
        let settings = SettingsState(channel: "alpha", channels: channels, historyLimit: 3, autoStart: true,
                                     launchStatus: .enabled, managerVersion: "2.0.0", managerUpdate: .unchecked,
                                     notificationStatus: "已允许 DSH 更新提醒")
        let eventData: [(LogLevel, String)] = [
            (.info, "DSH 后台服务已启动"),
            (.info, "Web 界面已就绪"),
            (.info, "已检查官方 npm 渠道 alpha"),
            (.notice, "已准备更新至 0.17.0-alpha.10"),
        ]
        let logs = eventData.enumerated().map { offset, line in
            LogEvent(id: LogEventID(rawValue: "sample-\(offset)"), timestamp: date.addingTimeInterval(Double(offset) * 2),
                     instanceID: nil, generationID: nil, transactionID: nil, source: .manager,
                     level: line.0, message: line.1, metadata: [:], redactionVersion: 1)
        }
        let noAction: @MainActor (ManagerAction) -> Void = { _ in }
        for scheme in [ColorScheme.light, .dark] {
            let appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)!
            app.appearance = appearance
            func draw<Content: View>(_ name: String, _ content: Content, size: NSSize? = nil) throws {
                try capture(content, named: name, size: size, scheme: scheme, appearance: appearance, output: output)
            }
            try draw("menu", MenuPopover(state: MenuState(service: .running, currentVersion: alpha, channel: "alpha",
                                                          channels: channels, latestVersion: next, release: .prepared(downgrade: false)),
                                         perform: noAction))
            try draw("install", MenuPopover(state: MenuState(service: .notInstalled, channels: channels,
                                                             latestVersion: next), perform: noAction))
            try draw("versions", VersionsView(versions: history, hasBackups: true, perform: noAction),
                     size: NSSize(width: 480, height: 250))
            try draw("logs", LogsView(events: logs, perform: noAction), size: NSSize(width: 640, height: 375))
            try draw("settings", SettingsView(state: settings, canRestore: true, canInstallManagerUpdate: false, perform: noAction),
                     size: NSSize(width: 470, height: 490))
            try draw("recovery", RecoveryView(backups: backups, perform: noAction), size: NSSize(width: 470, height: 225))
            try draw("migration", MigrationView(candidates: sources, perform: noAction), size: NSSize(width: 490, height: 280))
        }
    }

    private static func capture<Content: View>(_ content: Content, named name: String, size: NSSize?,
                                               scheme: ColorScheme, appearance: NSAppearance, output: URL) throws {
        let view = content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.colorScheme, scheme)
        let hosting = NSHostingView(rootView: view)
        hosting.appearance = appearance
        let target = size ?? hosting.fittingSize
        let frame = NSRect(origin: .zero, size: target)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = appearance
        hosting.frame = frame
        window.contentView = hosting
        window.orderFront(nil)
        hosting.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { throw CocoaError(.fileWriteUnknown) }
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        let filename = "\(name)-\(scheme == .light ? "light" : "dark").png"
        let url = output.appendingPathComponent(filename)
        try data.write(to: url, options: .atomic)
        print(url.path)
        window.orderOut(nil)
    }
}
