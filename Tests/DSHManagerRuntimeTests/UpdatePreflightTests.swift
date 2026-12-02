import Foundation
import XCTest
import DSHManagerCore
@testable import DSHManagerRuntime

final class UpdatePreflightTests: XCTestCase {
    func testRunningInstanceDefersWhenUnknownTaskRiskIsNotConfirmed() {
        let context = makeContext(processRunning: true, confirmation: nil)
        let result = UpdatePreflight().evaluate(context)
        XCTAssertEqual(result, .deferred(.taskStateUnknown))
    }

    func testExplicitConfirmationApprovesUnknownTaskRisk() {
        let context = makeContext(processRunning: true, confirmation: WS06Fixtures.confirmation())
        XCTAssertEqual(UpdatePreflight().evaluate(context), .approved)
    }

    func testSpaceAndCompatibilityFailClosed() {
        let space = makeContext(processRunning: false,
                                confirmation: WS06Fixtures.confirmation(),
                                availableBytes: 10,
                                requiredBytes: 11)
        XCTAssertEqual(UpdatePreflight().evaluate(space), .deferred(.insufficientSpace(requiredBytes: 11, availableBytes: 10)))
        let compatibility = makeContext(processRunning: false,
                                        confirmation: WS06Fixtures.confirmation(),
                                        target: WS06Fixtures.resolved(WS06Fixtures.prepared(compatible: false)))
        XCTAssertEqual(UpdatePreflight().evaluate(compatibility), .deferred(.compatibility))
    }

    private func makeContext(processRunning: Bool,
                             confirmation: InstallConfirmation?,
                             availableBytes: Int64 = 1024,
                             requiredBytes: Int64 = 1024,
                             target: ResolvedRelease = WS06Fixtures.resolved(WS06Fixtures.prepared())) -> UpdatePreflightContext {
        let root = AbsolutePath("/tmp/ws06-preflight")!
        return UpdatePreflightContext(instance: WS06Fixtures.instance(root: root),
                                      target: target,
                                      expectedRevision: 1,
                                      confirmation: confirmation,
                                      taskEvidence: .unsupported(observedAt: Date()),
                                      processRunning: processRunning,
                                      portAvailable: true,
                                      availableBytes: availableBytes,
                                      requiredBytes: requiredBytes)
    }
}
