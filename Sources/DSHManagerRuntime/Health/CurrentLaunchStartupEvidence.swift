import DSHManagerCore
import Foundation

/// Snapshots read once. Update and recovery may start observing before the broker delivers its ready line.
public struct CurrentLaunchStartupEvidence: StartupEvidenceProviding {
    private let readyEvidence: any ReadyEvidenceProviding
    private let timeout: Duration
    private let clock: any SupervisorClock

    public init(readyEvidence: any ReadyEvidenceProviding, timeout: Duration = .seconds(60),
                clock: any SupervisorClock = SystemSupervisorClock()) {
        self.readyEvidence = readyEvidence
        self.timeout = timeout
        self.clock = clock
    }

    public func current(for handle: ProcessHandle) async -> ReadyURL? {
        guard let ready = await readyEvidence.readyEvidence(for: handle),
              ready.launchID == handle.launchID else { return nil }
        return ready
    }

    public func evidence(for handle: ProcessHandle) async throws -> StartupEvidence {
        let deadline = clock.now().advanced(by: timeout)
        while true {
            try Task.checkCancellation()
            if let ready = await current(for: handle) {
                return StartupEvidence(readyURL: ready.cleanURL, startupToken: ready.startupToken)
            }
            guard clock.now() < deadline, await readyEvidence.isAlive(handle) else {
                throw UpdateOperationError(code: "health.ready_evidence_missing", message: "The current launch has no authoritative ready URL.")
            }
            try await clock.sleep(for: .milliseconds(200))
        }
    }

    @MainActor
    public func openWeb(for handle: ProcessHandle, health: any HealthProbing, using opener: any WebURLOpening) async throws {
        if let ready = await current(for: handle) {
            let report = await health.probe(handle: handle, readyURL: ready.cleanURL, startupToken: ready.startupToken)
            if report.coreReadyEvidenceSatisfied, report.readyURL == ready.cleanURL,
               await current(for: handle) == ready {
                try await opener.open(ready.authenticationURL)
                return
            }
        }
        throw WebError(code: "web.not_ready", message: "The current launch has no verified Web session.",
                       diagnosticContext: .empty, isRetryable: true,
                       userImpact: "The browser could not be opened.", recoveryActions: [.retry])
    }
}
