import Foundation

public struct UpdateStateMachine: Sendable, Codable, Hashable {
    public private(set) var phase: UpdatePhase
    public private(set) var history: [UpdatePhase]
    public private(set) var stagingInstallCount: Int

    public init(phase: UpdatePhase = .idle, history: [UpdatePhase] = []) {
        self.phase = phase
        self.history = history
        var count = history.filter { if case .stagingInstall = $0 { return true }; return false }.count
        if case .stagingInstall = phase, history.last != phase { count += 1 }
        self.stagingInstallCount = count
    }

    public init(restoring phase: UpdatePhase, history: [UpdatePhase] = []) {
        self.init(phase: phase, history: history)
    }

    public func canTransition(to next: UpdatePhase) -> Bool {
        do {
            try validateTransition(from: phase, to: next, stagingInstallCount: stagingInstallCount)
            return true
        } catch {
            return false
        }
    }

    @discardableResult
    public mutating func transition(to next: UpdatePhase) throws -> UpdatePhase {
        try validateTransition(from: phase, to: next, stagingInstallCount: stagingInstallCount)
        if case .stagingInstall = next { stagingInstallCount += 1 }
        history.append(next)
        phase = next
        return next
    }

    private func validateTransition(from current: UpdatePhase,
                                    to next: UpdatePhase,
                                    stagingInstallCount: Int) throws {
        let allowed: Bool
        switch (current, next) {
        case (.idle, .checking):
            allowed = true
        case (.checking, .updateAvailable):
            allowed = true
        case (.checking, .retryableError), (.checking, .idle):
            allowed = true
        case (.updateAvailable(let currentCandidate), .downloading(let nextCandidate)):
            allowed = currentCandidate == nextCandidate
        case (.updateAvailable, .retryableError), (.updateAvailable, .idle):
            allowed = true
        case (.downloading(let currentCandidate), .verifying(let nextCandidate)):
            allowed = currentCandidate == nextCandidate
        case (.downloading, .retryableError):
            allowed = true
        case (.verifying(let candidate), .stagingInstall(let prepared)):
            allowed = stagingInstallCount == 0 && prepared.candidate == candidate
        case (.verifying, .retryableError):
            allowed = true
        case (.stagingInstall(let prepared), .ready(let resolved)):
            allowed = resolved.prepared == prepared.recordingScriptApprovals
                && resolved.prepared.lifecycleScripts.allSatisfy { $0.auditDecision == .approved }
        case (.stagingInstall, .retryableError):
            allowed = true
        case (.ready(let current), .preflight(let next)):
            allowed = current == next
        case (.ready, .retryableError), (.ready, .idle):
            allowed = true
        case (.preflight, .deferred), (.preflight, .stopping), (.preflight, .ready), (.preflight, .idle):
            allowed = true
        case (.deferred, .preflight), (.deferred, .ready), (.deferred, .idle):
            allowed = true
        case (.retryableError, .checking), (.retryableError, .ready), (.retryableError, .idle):
            allowed = true
        case (.stopping, .backingUp), (.stopping, .ready), (.stopping, .recoveryRequired):
            allowed = true
        case (.backingUp, .preparingData), (.backingUp, .ready):
            allowed = true
        case (.preparingData, .smokeTesting), (.preparingData, .ready):
            allowed = true
        case (.smokeTesting(let activation), .switching(_, let newActivation)):
            allowed = activation == newActivation
        case (.smokeTesting, .ready):
            allowed = true
        case (.switching(_, let new), .restarting(let activation)):
            allowed = new == activation
        case (.switching(let old, let new), .rollingBack(let plan)):
            allowed = old == plan.oldActivationID && new == plan.newActivationID
        case (.switching, .recoveryRequired):
            allowed = true
        case (.restarting(let current), .healthObserving(let next)):
            allowed = current == next
        case (.restarting(let activation), .rollingBack(let plan)):
            allowed = activation == plan.newActivationID
        case (.restarting, .recoveryRequired):
            allowed = true
        case (.healthObserving(let current), .committed(let activation, let kind)):
            allowed = current == activation && kind == .updated
        case (.healthObserving(let activation), .rollingBack(let plan)):
            allowed = activation == plan.newActivationID
        case (.healthObserving, .recoveryRequired):
            allowed = true
        case (.rollingBack(let plan), .committed(let activation, let kind)):
            allowed = kind == .restoredPrevious && plan.oldActivationID == activation
        case (.rollingBack, .recoveryRequired):
            allowed = true
        case (.committed, .idle):
            allowed = true
        default:
            allowed = false
        }

        guard allowed else {
            throw DSHManagerError.update(UpdateError.invalidTransition(from: current, to: next))
        }
    }
}

extension UpdatePhase {
    public var serializedName: String {
        switch self {
        case .idle: return "IDLE"
        case .checking: return "CHECKING"
        case .updateAvailable: return "UPDATE_AVAILABLE"
        case .downloading: return "DOWNLOADING"
        case .verifying: return "VERIFYING"
        case .stagingInstall: return "STAGING_INSTALL"
        case .ready: return "READY"
        case .preflight: return "PREFLIGHT"
        case .deferred: return "DEFERRED"
        case .stopping: return "STOPPING"
        case .backingUp: return "BACKING_UP"
        case .preparingData: return "PREPARING_DATA"
        case .smokeTesting: return "SMOKE_TESTING"
        case .switching: return "SWITCHING"
        case .restarting: return "RESTARTING"
        case .healthObserving: return "HEALTH_OBSERVING"
        case .committed: return "COMMITTED"
        case .rollingBack: return "ROLLING_BACK"
        case .retryableError: return "RETRYABLE_ERROR"
        case .recoveryRequired: return "RECOVERY_REQUIRED"
        }
    }

    public var isActive: Bool {
        switch self {
        case .idle, .committed, .recoveryRequired: return false
        default: return true
        }
    }
}

extension ServiceError where Service == UpdateErrorService {
    public static func invalidTransition(from current: UpdatePhase, to next: UpdatePhase) -> UpdateError {
        UpdateError(code: "update.illegal_transition",
                    message: "Cannot transition update transaction from \(current.serializedName) to \(next.serializedName).",
                    diagnosticContext: DiagnosticContext(
                        operation: "update.transition",
                        errorCategory: "state_machine",
                        underlyingErrorDescription: "\(current.serializedName) -> \(next.serializedName)"
                    ),
                    isRetryable: false,
                    userImpact: "The update transaction was not changed.",
                    recoveryActions: [.exportDiagnostics, .manualRecovery])
    }
}
