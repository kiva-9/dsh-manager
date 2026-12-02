import DSHManagerCore
import XCTest
@testable import DSHManagerUI

final class ComponentFreshnessLabelTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    func testFreshPartialStaleAndMissingAreDistinct() {
        let fresh = FreshnessPresentation.make(observedAt: now.addingTimeInterval(-10),
                                               expiresAt: now.addingTimeInterval(10),
                                               coverage: .complete,
                                               missingSources: [],
                                               now: now)
        let partial = FreshnessPresentation.make(observedAt: now.addingTimeInterval(-10),
                                                 expiresAt: nil,
                                                 coverage: .partial,
                                                 missingSources: [.storage],
                                                 now: now)
        let stale = FreshnessPresentation.make(observedAt: now.addingTimeInterval(-100),
                                               expiresAt: now.addingTimeInterval(-1),
                                               coverage: .complete,
                                               missingSources: [],
                                               now: now)
        let missing = FreshnessPresentation.make(observedAt: nil,
                                                 expiresAt: nil,
                                                 coverage: .none,
                                                 missingSources: [.processSupervisor],
                                                 now: now)

        XCTAssertEqual(fresh.state, .fresh)
        XCTAssertEqual(partial.state, .partial)
        XCTAssertEqual(stale.state, .stale)
        XCTAssertEqual(missing.state, .missing)
        XCTAssertTrue(stale.accessibilityLabel.contains("数据陈旧"))
        XCTAssertTrue(missing.accessibilityLabel.contains("进程监督"))
    }

    func testUnsupportedTaskSourceDoesNotMakeProcessEvidencePartial() {
        let evidence = EvidenceFreshness(sources: [
            EvidenceSourceStatus(source: .processSupervisor,
                                 observedAt: now.addingTimeInterval(-5),
                                 coverage: .complete),
            EvidenceSourceStatus(source: .healthProbe,
                                 observedAt: now.addingTimeInterval(-5),
                                 coverage: .complete),
            EvidenceSourceStatus(source: .taskActivityUnsupported,
                                 observedAt: now.addingTimeInterval(-5),
                                 coverage: .none,
                                 failureReason: "task_api_unsupported")
        ])
        let presentation = FreshnessPresentation.make(evidence: evidence, now: now)
        XCTAssertEqual(presentation.state, .fresh)
        XCTAssertFalse(presentation.missingSources.contains(.taskActivityUnsupported))
    }

    func testExpiredRequiredSourceIsReported() {
        let evidence = EvidenceFreshness(sources: [
            EvidenceSourceStatus(source: .processSupervisor,
                                 observedAt: now.addingTimeInterval(-100),
                                 expiresAt: now.addingTimeInterval(-1),
                                 coverage: .complete),
            EvidenceSourceStatus(source: .healthProbe,
                                 observedAt: now.addingTimeInterval(-1),
                                 coverage: .complete)
        ])
        let presentation = FreshnessPresentation.make(evidence: evidence,
                                                       requiredSources: [.processSupervisor, .healthProbe],
                                                       now: now)
        XCTAssertEqual(presentation.state, .stale)
    }
}
