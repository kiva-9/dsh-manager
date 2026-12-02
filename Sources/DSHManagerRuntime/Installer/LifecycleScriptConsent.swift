import DSHManagerCore
import Foundation

public struct LifecycleScriptApproval: Sendable, Codable, Hashable {
    public let releaseKey: String
    public let scriptSetHash: String
    public let scripts: [LifecycleScriptDescriptor]
    public let approvedAt: Date
    public let acknowledgedSameUserRisk: Bool

    public init(releaseKey: String,
                scriptSetHash: String,
                scripts: [LifecycleScriptDescriptor],
                approvedAt: Date,
                acknowledgedSameUserRisk: Bool) {
        self.releaseKey = releaseKey
        self.scriptSetHash = scriptSetHash
        self.scripts = scripts
        self.approvedAt = approvedAt
        self.acknowledgedSameUserRisk = acknowledgedSameUserRisk
    }
}

public actor LifecycleScriptConsent {
    private var approvals: [String: LifecycleScriptApproval] = [:]

    public init() {}

    public func approve(_ scripts: [LifecycleScriptDescriptor],
                        releaseKey: String,
                        understandsSameUserRisk: Bool,
                        at date: Date = Date()) throws -> LifecycleScriptApproval {
        guard understandsSameUserRisk else {
            throw InstallerSupport.error("install.script_risk_ack_required", "Lifecycle scripts require explicit acknowledgment that they run with the current user's permissions.")
        }
        let normalized = Self.normalized(scripts)
        let hash = InstallerSupport.scriptSetHash(normalized)
        let approval = LifecycleScriptApproval(releaseKey: releaseKey,
                                               scriptSetHash: hash,
                                               scripts: normalized,
                                               approvedAt: date,
                                               acknowledgedSameUserRisk: true)
        approvals[releaseKey] = approval
        return approval
    }

    public func isApproved(_ scripts: [LifecycleScriptDescriptor], releaseKey: String) -> Bool {
        guard let approval = approvals[releaseKey] else { return false }
        return approval.acknowledgedSameUserRisk
            && approval.scriptSetHash == InstallerSupport.scriptSetHash(Self.normalized(scripts))
    }

    public func approval(for releaseKey: String) -> LifecycleScriptApproval? {
        approvals[releaseKey]
    }

    public func revoke(releaseKey: String) {
        approvals[releaseKey] = nil
    }

    private static func normalized(_ scripts: [LifecycleScriptDescriptor]) -> [LifecycleScriptDescriptor] {
        scripts.map {
            LifecycleScriptDescriptor(packageName: $0.packageName,
                                      scriptName: $0.scriptName,
                                      entryFile: $0.entryFile,
                                      command: $0.command,
                                      contentHash: $0.contentHash,
                                      auditDecision: .approved)
        }.sorted { $0.packageName == $1.packageName ? $0.scriptName < $1.scriptName : $0.packageName < $1.packageName }
    }
}
