import DSHManagerCore
import Foundation

public enum AccessibilityLabels {
    public static func stateTitle(_ state: DisplayState) -> String {
        switch state {
        case .stopped: return "已停止"
        case .starting: return "启动中"
        case .ready: return "就绪"
        case .busy: return "忙碌"
        case .degraded: return "降级"
        case .updating: return "更新中"
        case .stopping: return "停止中"
        case .recovering: return "恢复中"
        case .failed: return "失败"
        case .unconfirmed: return "状态未确认"
        }
    }

    public static func status(instanceName: String,
                              state: DisplayState,
                              exactVersion: String?,
                              taskEvidence: TaskEvidence?) -> String {
        var parts = [instanceName, stateTitle(state)]
        if let exactVersion, !exactVersion.isEmpty {
            parts.append("精确版本 \(exactVersion)")
        }
        if let taskEvidence {
            parts.append(task(taskEvidence))
        }
        return parts.joined(separator: "，")
    }

    public static func task(_ evidence: TaskEvidence) -> String {
        switch evidence.source {
        case .unsupported:
            return "任务状态未确认（官方无查询 API）"
        case .officialAPI:
            switch evidence.coverage {
            case .none: return "任务状态未确认（无有效证据）"
            case .partial: return "任务证据不完整"
            case .complete: return "任务证据完整，观测于 \(AccessibilityFormats.date(evidence.observedAt))"
            }
        }
    }

    public static func freshness(summary: String,
                                 observedAt: Date?,
                                 missingSources: [EvidenceSource]) -> String {
        var parts = [summary]
        if let observedAt {
            parts.append("观测于 \(AccessibilityFormats.date(observedAt))")
        }
        if !missingSources.isEmpty {
            parts.append("缺失来源：\(missingSources.map(source).joined(separator: "、"))")
        }
        return parts.joined(separator: "，")
    }

    public static func backupProtection(backupID: BackupID,
                                        exactVersion: String?,
                                        scope: [BackupScope],
                                        totalBytes: Int64,
                                        integrity: String,
                                        manifestHash: String,
                                        credentialsEncrypted: Bool,
                                        permissionsValidated: Bool?,
                                        createdAt: Date,
                                        restoreEligibility: String) -> String {
        var parts = ["备份 \(backupID.rawValue)"]
        if let exactVersion, !exactVersion.isEmpty {
            parts.append("精确版本 \(exactVersion)")
        }
        parts.append("范围 \(scope.map(backupScope).joined(separator: "、"))")
        parts.append("大小 \(AccessibilityFormats.bytes(totalBytes))")
        parts.append("完整性 \(integrity)")
        parts.append("完整性哈希 \(manifestHash)")
        parts.append(scope.contains(.credentials)
                     ? (credentialsEncrypted ? "凭据已加密" : "凭据未加密")
                     : "不包含凭据")
        if let permissionsValidated {
            parts.append(permissionsValidated ? "权限已验证" : "权限验证失败")
        } else {
            parts.append("权限未验证")
        }
        parts.append("创建于 \(AccessibilityFormats.date(createdAt))")
        parts.append("恢复资格 \(restoreEligibility)")
        return parts.joined(separator: "，")
    }

    public static func generation(generationID: String,
                                  exactVersion: String?,
                                  role: String,
                                  activatedAt: Date?,
                                  nodeVersion: String?,
                                  nodeABI: String?,
                                  backupCount: Int) -> String {
        var parts = ["世代 \(generationID)"]
        if let exactVersion, !exactVersion.isEmpty {
            parts.append("精确版本 \(exactVersion)")
        } else {
            parts.append("元数据缺失")
        }
        parts.append(role)
        if let activatedAt {
            parts.append("激活于 \(AccessibilityFormats.date(activatedAt))")
        }
        if let nodeVersion {
            parts.append("Node \(nodeVersion)")
            if let nodeABI { parts.append("ABI \(nodeABI)") }
        }
        parts.append("关联 \(backupCount) 个备份")
        return parts.joined(separator: "，")
    }

    public static func disabledAction(_ action: String, reason: String) -> String {
        "\(action)不可用，\(reason)"
    }

    public static func source(_ source: EvidenceSource) -> String {
        switch source {
        case .processSupervisor: return "进程监督"
        case .healthProbe: return "健康探测"
        case .instanceStore: return "实例存储"
        case .registry: return "Registry"
        case .taskActivityUnsupported: return "任务活动（不支持）"
        case .storage: return "存储"
        case .backup: return "备份"
        case .updateCoordinator: return "更新协调"
        case .unknown: return "未知来源"
        }
    }

    public static func backupScope(_ scope: BackupScope) -> String {
        switch scope {
        case .dshHome: return "DSH_HOME"
        case .agentsHome: return "AGENTS_HOME"
        case .profile: return "Profile"
        case .sessions: return "Sessions"
        case .storages: return "Storages"
        case .attachments: return "附件"
        case .credentials: return "凭据"
        case .environment: return "环境"
        case .managerMetadata: return "Manager 元数据"
        }
    }
}

public enum AccessibilityFormats {
    public static func date(_ date: Date) -> String {
        date.formatted(.dateTime.month(.abbreviated).day().year().hour().minute().second())
    }

    public static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, count), countStyle: .file)
    }
}
