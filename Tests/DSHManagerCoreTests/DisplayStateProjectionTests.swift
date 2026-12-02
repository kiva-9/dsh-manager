import Foundation
import Testing
@testable import DSHManagerCore

@Suite("DisplayStateProjection")
struct DisplayStateProjectionTests {
    @Test("Recovery has the highest display priority")
    func recoveryPriority() throws {
        let failed = try Fixtures.projection(process: .exited(Fixtures.processExit(exitCode: 1)))
        let updating = try Fixtures.projection(
            process: .exited(Fixtures.processExit(exitCode: 1)),
            update: .checking
        )
        let state = DisplayStateProjection.project(updating, recovery: .restoreInProgress, now: Fixtures.now)
        #expect(state == .recovering(.restoreInProgress))
        #expect(DisplayStateProjection.project(failed, recovery: .manualIntervention("test"), now: Fixtures.now) == .recovering(.manualIntervention("test")))
    }

    @Test("Updating and real failure outrank transient process states")
    func updatingAndFailurePriority() throws {
        let failedProcess: ProcessLiveness = .exited(Fixtures.processExit(exitCode: 1))
        let updating = try Fixtures.projection(process: failedProcess, update: .downloading(try Fixtures.candidate()))
        #expect(DisplayStateProjection.project(updating, now: Fixtures.now) == .updating(updating.update))

        let stopping = try Fixtures.projection(process: .stopping(StopRequest(reason: .userRequested, requestedAt: Fixtures.now)))
        #expect(DisplayStateProjection.project(stopping, now: Fixtures.now) == .stopping(StopRequest(reason: .userRequested, requestedAt: Fixtures.now)))

        let failed = try Fixtures.projection(process: .stopping(StopRequest(reason: .userRequested, requestedAt: Fixtures.now)))
        let realFailure = try Fixtures.projection(process: failedProcess)
        #expect(DisplayStateProjection.project(realFailure, now: Fixtures.now) == .failed(Fixtures.processExit(exitCode: 1).failure))
        #expect(DisplayStateProjection.project(failed, now: Fixtures.now) == .stopping(StopRequest(reason: .userRequested, requestedAt: Fixtures.now)))
    }

    @Test("Starting outranks degraded and degraded outranks ready")
    func processAndHealthPriority() throws {
        let starting = try Fixtures.projection(process: .starting, health: .degraded(.authentication("not yet authenticated")))
        #expect(DisplayStateProjection.project(starting, now: Fixtures.now) == .starting)

        let checking = try Fixtures.projection(process: .running, health: .checking(.authenticating))
        #expect(DisplayStateProjection.project(checking, now: Fixtures.now) == .starting)

        let degraded = try Fixtures.projection(health: .degraded(.plugin("failed to load")))
        #expect(DisplayStateProjection.project(degraded, now: Fixtures.now) == .degraded(.plugin("failed to load")))
    }

    @Test("Stale or missing evidence becomes unconfirmed unless a higher-priority fact exists")
    func freshnessGating() throws {
        let stale = EvidenceFreshness(sources: [
            EvidenceSourceStatus(source: .processSupervisor, observedAt: Fixtures.now, expiresAt: Fixtures.now.addingTimeInterval(-1), coverage: .complete),
            EvidenceSourceStatus(source: .healthProbe, observedAt: Fixtures.now, expiresAt: Fixtures.now.addingTimeInterval(-1), coverage: .complete)
        ])
        let state = try Fixtures.projection(evidence: stale)
        #expect(DisplayStateProjection.project(state, now: Fixtures.now) == .unconfirmed("stale_or_incomplete_evidence"))

        let updating = try Fixtures.projection(update: .checking, evidence: stale)
        #expect(DisplayStateProjection.project(updating, now: Fixtures.now) == .updating(.checking))

        let failed = try Fixtures.projection(process: .exited(Fixtures.processExit(exitCode: 2)), evidence: stale)
        #expect(DisplayStateProjection.project(failed, now: Fixtures.now) == .failed(Fixtures.processExit(exitCode: 2).failure))
    }

    @Test("Stopped requires only fresh process evidence")
    func stoppedFreshness() throws {
        let evidence = EvidenceFreshness(sources: [
            EvidenceSourceStatus(source: .processSupervisor, observedAt: Fixtures.now, expiresAt: Fixtures.now.addingTimeInterval(30), coverage: .complete)
        ])
        let stopped = try Fixtures.projection(process: .stopped(.userRequested), evidence: evidence)
        #expect(DisplayStateProjection.project(stopped, now: Fixtures.now) == .stopped)
    }

    @Test("Rolling back and recovery-required phases project as recovering")
    func updateRecoveryProjection() throws {
        let plan = RollbackPlan(
            oldActivationID: "old",
            newActivationID: "new",
            retainedDataGenerationID: "data",
            backupID: nil,
            reason: "test"
        )
        let rollingBack = try Fixtures.projection(update: .rollingBack(plan))
        let recoveryRequired = try Fixtures.projection(update: .recoveryRequired(.manifestMismatch))
        #expect(DisplayStateProjection.project(rollingBack, now: Fixtures.now) == .recovering(.rollbackInProgress))
        #expect(DisplayStateProjection.project(recoveryRequired, now: Fixtures.now) == .recovering(.manifestMismatch))
    }
}
