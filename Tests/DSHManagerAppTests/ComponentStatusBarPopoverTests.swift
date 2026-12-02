import DSHManagerCore
import XCTest
@testable import DSHManagerUI

final class ComponentStatusBarPopoverTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    func testEmptyLoadingAndErrorSummariesAreExplicit() {
        let empty = StatusBarSummary.make(model: StatusBarPopoverModel(instances: [], observedAt: nil), now: now)
        let loading = StatusBarSummary.make(model: StatusBarPopoverModel(instances: [], observedAt: nil, isLoading: true), now: now)
        let error = StatusBarSummary.make(model: StatusBarPopoverModel(instances: [], observedAt: nil, errorMessage: "disk unavailable"), now: now)
        XCTAssertEqual(empty.kind, .empty)
        XCTAssertEqual(loading.kind, .loading)
        XCTAssertEqual(error.kind, .error)
    }

    func testAllFreshReadyInstancesUseEvidenceBasedSuccessCopy() {
        let model = StatusBarPopoverModel(instances: [makeInstance(id: "a", state: .ready),
                                                       makeInstance(id: "b", state: .ready)],
                                          observedAt: now)
        let summary = StatusBarSummary.make(model: model, now: now)
        XCTAssertEqual(summary.kind, .ready)
        XCTAssertEqual(summary.title, "所有实例均已就绪")
        XCTAssertEqual(summary.state, .ready)
    }

    func testFailureTakesPriorityOverReadyInstances() {
        let model = StatusBarPopoverModel(instances: [makeInstance(id: "a", state: .ready),
                                                       makeInstance(id: "b", state: .failed(makeFailure()))],
                                          observedAt: now)
        let summary = StatusBarSummary.make(model: model, now: now)
        XCTAssertEqual(summary.kind, .attention)
        XCTAssertEqual(summary.attentionCount, 1)
        XCTAssertEqual(summary.title, "1 个实例需关注")
        if case .failed? = summary.state {} else { XCTFail("Expected failed aggregate state") }
    }

    func testStaleReadySnapshotIsNotPresentedAsLive() {
        let model = StatusBarPopoverModel(instances: [makeInstance(id: "a",
                                                                  state: .ready,
                                                                  observedAt: now.addingTimeInterval(-100),
                                                                  expiresAt: now.addingTimeInterval(-1))],
                                          observedAt: now.addingTimeInterval(-100),
                                          expiresAt: now.addingTimeInterval(-1))
        let summary = StatusBarSummary.make(model: model, now: now)
        XCTAssertEqual(summary.kind, .attention)
        XCTAssertTrue(summary.hasStaleData)
        XCTAssertEqual(summary.state, .unconfirmed("stale_or_incomplete_evidence"))
    }

    func testHighFrequencyActionsExposeDisabledReasons() {
        let ready = makeInstance(id: "a", state: .ready)
        XCTAssertFalse(ready.start.isEnabled)
        XCTAssertNotNil(ready.start.disabledReason)
        XCTAssertTrue(ready.stop.isEnabled)
        XCTAssertTrue(ready.openWeb.isEnabled)

        let unknown = makeInstance(id: "b", state: .unconfirmed("stale"))
        XCTAssertFalse(unknown.start.isEnabled)
        XCTAssertFalse(unknown.stop.isEnabled)
        XCTAssertFalse(unknown.openWeb.isEnabled)
        XCTAssertTrue(unknown.start.disabledReason?.contains("状态未确认") == true)
    }

    private func makeInstance(id: String,
                              state: DisplayState,
                              observedAt: Date? = Date(timeIntervalSince1970: 1_700_000_000),
                              expiresAt: Date? = nil) -> StatusBarInstance {
        StatusBarInstance(id: InstanceID(id),
                          displayName: "Instance \(id)",
                          state: state,
                          exactVersion: "1.2.3-beta.4",
                          taskEvidence: .unsupported(observedAt: observedAt ?? Date(timeIntervalSince1970: 1)),
                          observedAt: observedAt,
                          expiresAt: expiresAt)
    }

    private func makeFailure() -> ProcessFailure {
        ProcessFailure(kind: .startupFailure,
                       exitCode: 1,
                       signal: nil,
                       stopReason: nil,
                       diagnosticPath: nil,
                       isExpected: false,
                       occurredAt: Date(timeIntervalSince1970: 1))
    }
}
