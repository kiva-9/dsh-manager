import Foundation

public enum DisplayStateProjection {
    public static func project(_ state: InstanceStateProjection,
                                recovery: RecoveryReason? = nil,
                                taskActivity: TaskActivityObservation? = nil,
                                now: Date = Date()) -> DisplayState {
        if let recovery {
            return .recovering(recovery)
        }

        switch state.update {
        case .recoveryRequired(let reason):
            return .recovering(reason)
        case .rollingBack:
            return .recovering(.rollbackInProgress)
        default:
            if state.update.isActive {
                return .updating(state.update)
            }
        }

        if case .exited(let exit) = state.process, !exit.isExpected {
            return .failed(exit.failure)
        }

        let requiredSources = requiredSources(for: state.process)
        guard state.evidence.isFresh(requiredSources: requiredSources, at: now) else {
            return .unconfirmed(unconfirmedReason(for: state))
        }

        switch state.process {
        case .stopping(let request):
            return .stopping(request)
        case .starting:
            return .starting
        case .running:
            switch state.health {
            case .checking:
                return .starting
            case .degraded(let reason):
                return .degraded(reason)
            case .ready:
                if let taskActivity, isConfirmedBusy(taskActivity, at: now) {
                    if case .busy(let evidence) = taskActivity { return .busy(evidence) }
                }
                return .ready
            case .unknown:
                return .unconfirmed("health_source_unknown")
            }
        case .stopped, .exited:
            return .stopped
        case .unknown:
            return .unconfirmed("process_identity_unknown")
        }
    }

    private static func requiredSources(for process: ProcessLiveness) -> Set<EvidenceSource> {
        switch process {
        case .stopped, .exited:
            return [.processSupervisor]
        default:
            return [.processSupervisor, .healthProbe]
        }
    }

    private static func isConfirmedBusy(_ observation: TaskActivityObservation, at now: Date) -> Bool {
        guard case .busy(let evidence) = observation else { return false }
        guard evidence.source == .officialAPI,
              evidence.coverage == .complete,
              !evidence.reasonCode.isEmpty,
              let expiresAt = evidence.expiresAt,
              now < expiresAt else { return false }
        return true
    }

    private static func unconfirmedReason(for state: InstanceStateProjection) -> String {
        if let reason = state.evidence.unconfirmedReason { return reason }
        return "stale_or_incomplete_evidence"
    }
}
