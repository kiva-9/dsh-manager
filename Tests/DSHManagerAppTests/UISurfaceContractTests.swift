import DSHManagerCore
import XCTest

@testable import DSHManagerUI

final class UISurfaceContractTests: XCTestCase {
    @MainActor
    func testSidebarRouteOrderIsFixed() {
        XCTAssertEqual(ManagerRoute.allCases.map(\.rawValue),
                       ["overview", "instances", "versions", "logs", "maintenance", "settings"])
    }

    @MainActor
    func testUnconfirmedStatusHasTextShapeAndAccessibilityLabel() {
        let presentation = StatusBadgePresentation.make(state: .unconfirmed("missing_source"))
        XCTAssertEqual(presentation.title, "状态未确认")
        XCTAssertFalse(presentation.symbolName.isEmpty)
        XCTAssertTrue(presentation.accessibilityLabel.contains("状态未确认"))
    }

    @MainActor
    func testMissingFreshnessDoesClaimRealtime() {
        let presentation = FreshnessPresentation.make(observedAt: nil,
                                                      expiresAt: nil,
                                                      coverage: .none,
                                                      missingSources: [.healthProbe],
                                                      now: Date())
        XCTAssertEqual(presentation.state, .missing)
        XCTAssertTrue(presentation.title.contains("来源不可用"))
        XCTAssertTrue(presentation.accessibilityLabel.contains("健康探测"))
    }

    @MainActor
    func testBackupAccessibilityLabelIncludesScopeIntegrityAndEligibility() {
        let label = AccessibilityLabels.backupProtection(
            backupID: "backup-1",
            exactVersion: "1.2.3-beta.4",
            scope: [.dshHome, .credentials],
            totalBytes: 1024,
            integrity: "已验证",
            manifestHash: "abc123",
            credentialsEncrypted: true,
            permissionsValidated: true,
            createdAt: Date(timeIntervalSince1970: 1),
            restoreEligibility: "可恢复")
        XCTAssertTrue(label.contains("DSH_HOME"))
        XCTAssertTrue(label.contains("凭据"))
        XCTAssertTrue(label.contains("已验证"))
        XCTAssertTrue(label.contains("可恢复"))
        XCTAssertTrue(label.contains("1.2.3-beta.4"))
    }

    @MainActor
    func testTaskRiskRequestsHaveStableUniqueIdentity() {
        let first = TaskRiskRequest(kind: .activatePrepared("transaction"),
                                    objectName: "Instance",
                                    currentVersion: "1.0.0",
                                    targetVersion: "2.0.0",
                                    impact: "impact")
        let second = TaskRiskRequest(kind: .activatePrepared("transaction"),
                                     objectName: "Instance",
                                     currentVersion: "1.0.0",
                                     targetVersion: "2.0.0",
                                     impact: "impact")
        XCTAssertNotEqual(first.id, second.id)
    }
}
