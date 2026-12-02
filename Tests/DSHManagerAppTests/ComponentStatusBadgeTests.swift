import DSHManagerCore
import XCTest
@testable import DSHManagerUI

final class ComponentStatusBadgeTests: XCTestCase {
    func testEveryDisplayStateHasTextAndShape() {
        let failure = ProcessFailure(kind: .startupFailure,
                                     exitCode: 1,
                                     signal: nil,
                                     stopReason: nil,
                                     diagnosticPath: nil,
                                     isExpected: false,
                                     occurredAt: Date(timeIntervalSince1970: 1))
        let stop = StopRequest(reason: .userRequested, requestedAt: Date(timeIntervalSince1970: 1))
        let states: [DisplayState] = [
            .stopped, .starting, .ready, .busy(.unsupported(observedAt: Date())),
            .degraded(.apiCapability("unavailable")), .updating(.checking), .stopping(stop),
            .recovering(.rollbackInProgress), .failed(failure), .unconfirmed("stale")
        ]

        for state in states {
            let presentation = StatusBadgePresentation.make(state: state)
            XCTAssertFalse(presentation.title.isEmpty, "Missing text for \(state)")
            XCTAssertFalse(presentation.symbolName.isEmpty, "Missing shape for \(state)")
            XCTAssertFalse(presentation.accessibilityLabel.isEmpty, "Missing VoiceOver label for \(state)")
        }
    }

    func testReadyAndUnconfirmedUseDistinctShapesAndLabels() {
        let ready = StatusBadgePresentation.make(state: .ready)
        let unknown = StatusBadgePresentation.make(state: .unconfirmed("stale"))
        XCTAssertEqual(ready.title, "就绪")
        XCTAssertEqual(ready.symbolName, "checkmark.circle.fill")
        XCTAssertEqual(unknown.title, "状态未确认")
        XCTAssertEqual(unknown.symbolName, "questionmark.circle.fill")
        XCTAssertNotEqual(ready.kind, unknown.kind)
    }

    func testLifecycleStatesDoNotClaimReady() {
        XCTAssertEqual(StatusBadgePresentation.make(state: .starting).title, "启动中")
        XCTAssertEqual(StatusBadgePresentation.make(state: .updating(.checking)).title, "更新中")
        XCTAssertEqual(StatusBadgePresentation.make(state: .recovering(.rollbackInProgress)).title, "恢复中")
    }
}
