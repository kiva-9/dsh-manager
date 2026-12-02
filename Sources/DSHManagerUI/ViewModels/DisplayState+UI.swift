import DSHManagerCore
import Foundation

extension DisplayState {
    public var label: String {
        switch self {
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

    public var symbol: String {
        switch self {
        case .stopped: return "pause.circle.fill"
        case .starting: return "arrow.triangle.2.circlepath"
        case .ready: return "checkmark.circle.fill"
        case .busy: return "bolt.horizontal.circle.fill"
        case .degraded: return "exclamationmark.triangle.fill"
        case .updating: return "arrow.down.circle.fill"
        case .stopping: return "pause.circle.fill"
        case .recovering: return "arrow.uturn.backward.circle.fill"
        case .failed: return "xmark.octagon.fill"
        case .unconfirmed: return "questionmark.circle.fill"
        }
    }

    public var needsAttention: Bool {
        switch self {
        case .degraded, .updating, .stopping, .recovering, .failed, .unconfirmed: return true
        case .busy, .starting: return true
        case .stopped, .ready: return false
        }
    }

    public var isRunning: Bool {
        switch self {
        case .starting, .ready, .busy, .degraded, .updating, .stopping, .recovering: return true
        case .failed, .stopped, .unconfirmed: return false
        }
    }

    public var isStopped: Bool { if case .stopped = self { return true }; return false }
}

extension ProcessLiveness {
    public var isRunning: Bool {
        switch self {
        case .starting, .running, .stopping: return true
        case .stopped, .exited, .unknown: return false
        }
    }
}

extension TaskState {
    public var evidence: TaskEvidence {
        guard case .unknown(let evidence) = self else { return .unsupported(observedAt: .distantPast) }
        return evidence
    }

    public var label: String { "未确认（官方无查询 API）" }
    public var accessibilityLabel: String {
        "任务状态未确认，来源 \(evidence.source.rawValue)，观测于 \(Self.dateFormatter.string(from: evidence.observedAt))"
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()
}

extension UpdatePhase {
    public var displayLabel: String {
        switch self {
        case .idle: return "空闲"
        case .checking: return "正在检查"
        case .updateAvailable: return "有可用版本"
        case .downloading: return "正在下载"
        case .verifying: return "正在校验"
        case .stagingInstall: return "正在暂存安装"
        case .ready: return "已就绪，等待激活"
        case .preflight: return "正在预检"
        case .deferred(let reason): return "已延期：\(reason.uiLabel)"
        case .stopping: return "正在停止实例"
        case .backingUp: return "正在备份"
        case .preparingData: return "正在准备数据世代"
        case .smokeTesting: return "正在 smoke 测试"
        case .switching: return "正在切换，不可取消"
        case .restarting: return "正在重启"
        case .healthObserving: return "正在观察健康"
        case .committed(_, let kind): return kind == .updated ? "已提交更新" : "已恢复上一代"
        case .rollingBack: return "正在回滚"
        case .retryableError: return "可重试失败"
        case .recoveryRequired: return "需要手动恢复"
        }
    }
}

extension UpdatePhase {
    public var isUserCancellable: Bool {
        switch self {
        case .ready, .preflight, .deferred, .stopping, .backingUp, .preparingData, .smokeTesting: return true
        case .switching, .restarting, .healthObserving, .rollingBack, .recoveryRequired: return false
        default: return false
        }
    }
}

extension DeferReason {
    public var uiLabel: String {
        switch self {
        case .taskStateUnknown: return "任务状态未知"
        case .insufficientSpace: return "空间不足"
        case .permissionDenied: return "权限不足"
        case .compatibility: return "兼容性阻塞"
        case .lockContention: return "锁被占用"
        case .instanceRunning: return "实例仍在运行"
        case .backupUnavailable: return "备份不可用"
        case .confirmationRequired: return "需要显式确认"
        }
    }
}
