import DSHManagerCore
import XCTest
@testable import DSHManagerUI

final class ThemeAccessibilityLabelsTests: XCTestCase {
    func testStatusLabelIncludesVersionAndUnknownTaskEvidence() {
        let evidence = TaskEvidence.unsupported(observedAt: Date(timeIntervalSince1970: 1_700_000_000))
        let label = AccessibilityLabels.status(instanceName: "Research",
                                               state: .ready,
                                               exactVersion: "1.2.3-beta.4",
                                               taskEvidence: evidence)
        XCTAssertTrue(label.contains("Research"))
        XCTAssertTrue(label.contains("就绪"))
        XCTAssertTrue(label.contains("1.2.3-beta.4"))
        XCTAssertTrue(label.contains("任务状态未确认"))
        XCTAssertTrue(label.contains("官方无查询 API"))
        XCTAssertFalse(label.contains("0 个任务"))
    }

    func testGenerationLabelIncludesRelationshipAndBackupCount() {
        let label = AccessibilityLabels.generation(
            generationID: "generation-7",
            exactVersion: "2.0.0-rc.2",
            role: "当前世代",
            activatedAt: Date(timeIntervalSince1970: 1_700_000_100),
            nodeVersion: "22.11.0",
            nodeABI: "127",
            backupCount: 2
        )
        XCTAssertTrue(label.contains("世代 generation-7"))
        XCTAssertTrue(label.contains("2.0.0-rc.2"))
        XCTAssertTrue(label.contains("当前世代"))
        XCTAssertTrue(label.contains("Node 22.11.0"))
        XCTAssertTrue(label.contains("ABI 127"))
        XCTAssertTrue(label.contains("关联 2 个备份"))
    }

    func testDisabledActionLabelStatesReason() {
        let label = AccessibilityLabels.disabledAction("停止实例", reason: "任务状态未确认")
        XCTAssertEqual(label, "停止实例不可用，任务状态未确认")
    }
}
