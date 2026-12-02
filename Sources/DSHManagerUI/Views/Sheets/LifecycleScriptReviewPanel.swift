import AppKit
import DSHManagerCore

@MainActor
enum LifecycleScriptReviewPanel {
    static func confirm(_ prepared: PreparedRelease) async -> Bool {
        let alert = NSAlert()
        alert.messageText = "运行 DSH 安装脚本？"
        alert.informativeText = "已检查 \(prepared.candidate.packageName) \(prepared.candidate.version) 的安装树。以下 \(prepared.lifecycleScripts.count) 个脚本将以当前 macOS 用户权限运行，可以读写该用户可访问的文件。"
        alert.alertStyle = .warning
        let cancel = alert.addButton(withTitle: "取消")
        cancel.keyEquivalent = "\r"
        let approve = alert.addButton(withTitle: "同意并运行脚本")
        approve.keyEquivalent = ""
        let scroll = NSTextView.scrollableTextView()
        scroll.frame = NSRect(x: 0, y: 0, width: 540, height: 200)
        if let details = scroll.documentView as? NSTextView {
            details.isEditable = false
            details.isRichText = false
            details.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            details.string = prepared.lifecycleScripts.map {
                "\($0.packageName)  \($0.scriptName)\n\($0.command ?? $0.entryFile.rawValue)\nSHA-256  \($0.contentHash)"
            }.joined(separator: "\n\n")
        }
        alert.accessoryView = scroll
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            return await alert.beginSheetModal(for: window) == .alertSecondButtonReturn
        }
        return alert.runModal() == .alertSecondButtonReturn
    }
}
