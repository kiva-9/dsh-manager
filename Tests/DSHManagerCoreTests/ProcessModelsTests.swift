import Foundation
import Testing
@testable import DSHManagerCore

@Suite("ProcessModels")
struct ProcessModelsTests {
    @Test("MVP task state has only unknown evidence")
    func mvpTaskStateIsUnknown() {
        let evidence = TaskEvidence.unsupported(observedAt: Fixtures.now)
        let state = TaskState.unknown(evidence)
        if case .unknown(let stored) = state {
            #expect(stored.source == .unsupported)
            #expect(stored.coverage == .none)
            #expect(stored.expiresAt == nil)
            #expect(stored.reasonCode == "task_api_unsupported")
        } else {
            Issue.record("MVP TaskState must be unknown")
        }
    }

    @Test("Ready and future busy are orthogonal and expressible")
    func readyAndBusyAreOrthogonal() throws {
        let ready = try Fixtures.projection()
        #expect(DisplayStateProjection.project(ready, now: Fixtures.now) == .ready)

        let busyEvidence = TaskEvidence(
            source: .officialAPI,
            observedAt: Fixtures.now,
            expiresAt: Fixtures.now.addingTimeInterval(30),
            coverage: .complete,
            reasonCode: "active_task"
        )
        let busy = DisplayStateProjection.project(
            ready,
            taskActivity: .busy(busyEvidence),
            now: Fixtures.now
        )
        #expect(busy == .busy(busyEvidence))
        #expect(DisplayState.busy(busyEvidence) == busy)
    }

    @Test("Unsupported or stale task evidence never produces busy")
    func unsupportedTaskEvidenceNeverProducesBusy() throws {
        let ready = try Fixtures.projection()
        let unsupported = TaskEvidence.unsupported(observedAt: Fixtures.now)
        let expired = TaskEvidence(
            source: .officialAPI,
            observedAt: Fixtures.now.addingTimeInterval(-100),
            expiresAt: Fixtures.now.addingTimeInterval(-1),
            coverage: .complete,
            reasonCode: "active_task"
        )
        #expect(DisplayStateProjection.project(ready, taskActivity: .busy(unsupported), now: Fixtures.now) == .ready)
        #expect(DisplayStateProjection.project(ready, taskActivity: .busy(expired), now: Fixtures.now) == .ready)
    }

    @Test("Failed is produced only by real unexpected exit or startup failure")
    func failedRequiresRealExit() throws {
        let stopped = try Fixtures.projection(process: .stopped(.userRequested))
        let unknown = try Fixtures.projection(process: .unknown)
        let running = try Fixtures.projection(process: .running)
        let expectedExit = try Fixtures.projection(process: .exited(Fixtures.processExit(expected: true)))
        let unexpectedExit = try Fixtures.projection(process: .exited(Fixtures.processExit(exitCode: 17)))
        let startupFailure = try Fixtures.projection(process: .exited(Fixtures.processExit(kind: .startupFailure, exitCode: 1)))

        #expect(DisplayStateProjection.project(stopped, now: Fixtures.now) == .stopped)
        #expect(DisplayStateProjection.project(unknown, now: Fixtures.now) == .unconfirmed("process_identity_unknown"))
        #expect(DisplayStateProjection.project(running, now: Fixtures.now) == .ready)
        #expect(DisplayStateProjection.project(expectedExit, now: Fixtures.now) == .stopped)
        #expect(DisplayStateProjection.project(unexpectedExit, now: Fixtures.now) == .failed(Fixtures.processExit(exitCode: 17).failure))
        #expect(DisplayStateProjection.project(startupFailure, now: Fixtures.now) == .failed(Fixtures.processExit(kind: .startupFailure, exitCode: 1).failure))
    }

    @Test("API probe failure does not revoke core ready evidence")
    func apiFailureDoesNotChangeReady() throws {
        let snapshot = try Fixtures.healthSnapshot(api: .unavailable(reason: "remote.mux unavailable"))
        let state = try Fixtures.projection(health: .ready(snapshot))
        #expect(snapshot.httpStatus == 303)
        #expect(snapshot.cookiePresent)
        #expect(DisplayStateProjection.project(state, now: Fixtures.now) == .ready)
    }

    @Test("Process metrics retain real units and sampling time")
    func processMetrics() {
        let metrics = ProcessMetrics(
            instanceID: "instance",
            sampledAt: Fixtures.now,
            uptime: .seconds(42),
            cpuUsage: 12.5,
            residentMemoryBytes: 1_048_576,
            threadCount: 8
        )
        #expect(metrics.uptime == .seconds(42))
        #expect(metrics.residentMemoryBytes == 1_048_576)
        #expect(metrics.sampledAt == Fixtures.now)
    }
}
