import DSHManagerCore
import Foundation
import XCTest
@testable import DSHManagerRuntime

final class LifecycleScriptConsentTests: XCTestCase {
    func testConsentIsBoundToExactScriptSet() async throws {
        let consent = LifecycleScriptConsent()
        let script = LifecycleScriptDescriptor(packageName: "@deepseek-ai/dsh",
                                               scriptName: "install",
                                               entryFile: RelativePath("package.json")!,
                                               contentHash: String(repeating: "a", count: 64),
                                               auditDecision: .pendingConsent)
        let approval = try await consent.approve([script], releaseKey: "release", understandsSameUserRisk: true)
        XCTAssertEqual(approval.scriptSetHash, InstallerSupport.scriptSetHash([script]))
        let approved = await consent.isApproved([script], releaseKey: "release")
        XCTAssertTrue(approved)

        let changed = LifecycleScriptDescriptor(packageName: script.packageName,
                                                scriptName: script.scriptName,
                                                entryFile: script.entryFile,
                                                contentHash: String(repeating: "b", count: 64),
                                                auditDecision: .pendingConsent)
        let changedApproval = await consent.isApproved([changed], releaseKey: "release")
        XCTAssertFalse(changedApproval)
        await consent.revoke(releaseKey: "release")
        let revoked = await consent.isApproved([script], releaseKey: "release")
        XCTAssertFalse(revoked)
    }

    func testSameUserRiskAcknowledgmentIsRequired() async throws {
        let consent = LifecycleScriptConsent()
        do {
            _ = try await consent.approve([], releaseKey: "release", understandsSameUserRisk: false)
            XCTFail("Risk acknowledgment must be required")
        } catch {
            XCTAssertEqual(installerCode(error), "install.script_risk_ack_required")
        }
    }
}
