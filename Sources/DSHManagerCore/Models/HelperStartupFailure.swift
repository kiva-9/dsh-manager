/// Stable, non-sensitive failure stages returned in the broker exit status.
public enum HelperStartupFailure: Int32, Sendable {
    case arguments = 64
    case bootstrap
    case child
    case identity
    case bootID
    case receipt
    case controlSocket
    case writerLeaseContended
    case writerLeaseUnavailable

    public var diagnosticCode: String {
        switch self {
        case .arguments: "process.helper_arguments_invalid"
        case .bootstrap: "process.helper_bootstrap_failed"
        case .child: "process.helper_child_launch_failed"
        case .identity: "process.helper_child_identity_unavailable"
        case .bootID: "process.helper_boot_id_unavailable"
        case .receipt: "process.helper_receipt_write_failed"
        case .writerLeaseContended: "lock.contention"
        case .writerLeaseUnavailable: "process.writer_lease_unavailable"
        case .controlSocket: "process.helper_control_socket_failed"
        }
    }
}
