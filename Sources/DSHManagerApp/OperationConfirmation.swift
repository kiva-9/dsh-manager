import DSHManagerUI

struct OperationConfirmation {
    let title: String
    let explanation: String
    let button: String

    private static let saveWork = "Manager 无法确认 DSH 是否还有任务。请先在 DSH 中保存工作。"
    private static let unknownCompatibility = "无法确认所选版本能否读取当前数据。Manager 会先备份，必要时可从「恢复数据」选择对应备份。"

    static func forAction(_ action: ManagerAction, menu: MenuState, targetVersion: String?) -> Self? {
        switch action {
        case .stop:
            return Self(title: "停止 DSH？", explanation: saveWork, button: "停止 DSH")
        case .restart:
            return Self(title: "重启 DSH？", explanation: saveWork, button: "重启 DSH")
        case .applyUpdate:
            guard let version = targetVersion,
                  case .prepared(let downgrade) = menu.release else { return nil }
            let text = downgrade ? unknownCompatibility : "DSH 将短暂停止。Manager 会备份并继续使用当前数据。"
            return Self(title: downgrade ? "切换到 DSH \(version)？" : "更新到 DSH \(version)？",
                        explanation: "\(saveWork)\n\n\(text)", button: downgrade ? "切换版本" : "应用更新")
        case .switchVersion(let version):
            return Self(title: "切换到 DSH \(version.version)？",
                        explanation: "\(saveWork)\n\n\(unknownCompatibility)", button: "切换版本")
        case .restoreBackup(let backup):
            let date = backup.createdAt.formatted(date: .abbreviated, time: .shortened)
            return Self(title: "恢复 \(date) 的备份？",
                        explanation: "\(saveWork)\n\nManager 会先备份当前数据，再恢复所选备份。建议选择与当前 DSH 版本相符的备份。",
                        button: "恢复数据")
        case .recoverDSH:
            return Self(title: "恢复 DSH？",
                        explanation: "\(saveWork)\n\nManager 会核验进程，并尽可能恢复更新前的程序和数据。",
                        button: "恢复 DSH")
        case .installManagerUpdate:
            return Self(title: "安装 DSH Manager 更新？",
                        explanation: "Manager 会安装已验证的应用并重新打开。", button: "安装并重新打开")
        default:
            return nil
        }
    }
}
