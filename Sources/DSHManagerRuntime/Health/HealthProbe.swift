import DSHManagerCore
import Foundation

public struct HealthHTTPResponse: Sendable, Hashable {
    public let statusCode: Int
    public let headers: [String: String]
    public let url: URL?

    public init(statusCode: Int, headers: [String: String], url: URL? = nil) {
        self.statusCode = statusCode
        self.headers = headers
        self.url = url
    }

    func header(_ name: String) -> String? {
        let lowered = name.lowercased()
        return headers.first(where: { $0.key.lowercased() == lowered })?.value
    }
}

public protocol HealthRequestPerforming: Sendable {
    func perform(_ request: URLRequest) async throws -> HealthHTTPResponse
}

public protocol APIHealthProbing: Sendable {
    func probe(ready: ReadyURL) async -> APICapability
}

public struct HealthProbeConfiguration: Sendable, Hashable {
    public let requestTimeout: TimeInterval
    public let retryInterval: Duration
    public let degradedFailureThreshold: Int
    public let enableAPIEnhancement: Bool

    public init(requestTimeout: TimeInterval = 2,
                retryInterval: Duration = .seconds(2),
                degradedFailureThreshold: Int = 3,
                enableAPIEnhancement: Bool = true) {
        self.requestTimeout = max(0.1, requestTimeout)
        self.retryInterval = retryInterval
        self.degradedFailureThreshold = max(1, degradedFailureThreshold)
        self.enableAPIEnhancement = enableAPIEnhancement
    }
}

public actor HealthProbe: HealthProbing {
    private struct Observation {
        let id: UUID
        var task: Task<HealthReport, Error>
    }

    private let readyEvidence: any ReadyEvidenceProviding
    private let transport: any HealthRequestPerforming
    private let apiProbe: (any APIHealthProbing)?
    private let configuration: HealthProbeConfiguration
    private let clock: any SupervisorClock
    private var observations: [InstanceID: Observation] = [:]
    private var consecutiveFailures: [InstanceID: Int] = [:]
    private var lastReports: [InstanceID: HealthReport] = [:]

    public init(readyEvidence: any ReadyEvidenceProviding,
                transport: any HealthRequestPerforming = LiveHealthRequestPerformer(),
                apiProbe: (any APIHealthProbing)? = nil,
                configuration: HealthProbeConfiguration = HealthProbeConfiguration(),
                clock: any SupervisorClock = SystemSupervisorClock()) {
        self.readyEvidence = readyEvidence
        self.transport = transport
        self.apiProbe = apiProbe ?? LiveAPIHealthProbe(transport: transport)
        self.configuration = configuration
        self.clock = clock
    }

    public func probe(handle: ProcessHandle, readyURL: URL?, startupToken: String?) async -> HealthReport {
        let now = Date()
        guard await readyEvidence.isAlive(handle) else {
            return record(HealthReport(readyURL: ReadyURLParserValidation.sanitizeForReport(readyURL),
                                       hasCurrentReadyLog: false,
                                       httpStatus: nil,
                                       cookiePresent: false,
                                       apiCapability: .notProbed,
                                       latency: nil,
                                       probedAt: now,
                                       failureReason: "process_not_alive"),
                          instanceID: handle.instanceID,
                          healthy: false)
        }
        guard let evidence = await readyEvidence.readyEvidence(for: handle),
              evidence.launchID == handle.launchID,
              let token = startupToken,
              Self.constantTimeEqual(token, evidence.startupToken),
              let supplied = ReadyURLParserValidation.sanitizeForReport(readyURL),
              supplied == evidence.cleanURL else {
            return record(HealthReport(readyURL: ReadyURLParserValidation.sanitizeForReport(readyURL),
                                       hasCurrentReadyLog: false,
                                       httpStatus: nil,
                                       cookiePresent: false,
                                       apiCapability: .notProbed,
                                       latency: nil,
                                       probedAt: now,
                                       failureReason: "current_ready_evidence_mismatch"),
                          instanceID: handle.instanceID,
                          healthy: false)
        }

        var request = URLRequest(url: evidence.authenticationURL,
                                 cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: configuration.requestTimeout)
        request.httpMethod = "GET"
        request.setValue("text/html", forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        let started = ContinuousClock.now
        do {
            let response = try await transport.perform(request)
            let latency = Self.seconds(from: started.duration(to: ContinuousClock.now))
            guard response.statusCode == 303 else {
                return record(HealthReport(readyURL: evidence.cleanURL,
                                           hasCurrentReadyLog: true,
                                           httpStatus: response.statusCode,
                                           cookiePresent: false,
                                           apiCapability: .notProbed,
                                           latency: .seconds(latency),
                                           probedAt: Date(),
                                           failureReason: "http_303_required"),
                              instanceID: handle.instanceID,
                              healthy: false)
            }
            guard HealthProbe.hasValidSignedCookie(response.header("Set-Cookie")) else {
                return record(HealthReport(readyURL: evidence.cleanURL,
                                           hasCurrentReadyLog: true,
                                           httpStatus: 303,
                                           cookiePresent: false,
                                           apiCapability: .notProbed,
                                           latency: .seconds(latency),
                                           probedAt: Date(),
                                           failureReason: "set_cookie_missing_or_invalid"),
                              instanceID: handle.instanceID,
                              healthy: false)
            }
            let capability: APICapability
            if configuration.enableAPIEnhancement, let apiProbe {
                capability = await apiProbe.probe(ready: evidence)
            } else {
                capability = .notProbed
            }
            return record(HealthReport(readyURL: evidence.cleanURL,
                                       hasCurrentReadyLog: true,
                                       httpStatus: 303,
                                       cookiePresent: true,
                                       apiCapability: capability,
                                       latency: .seconds(latency),
                                       probedAt: Date()),
                          instanceID: handle.instanceID,
                          healthy: true)
        } catch {
            return record(HealthReport(readyURL: evidence.cleanURL,
                                       hasCurrentReadyLog: true,
                                       httpStatus: nil,
                                       cookiePresent: false,
                                       apiCapability: .notProbed,
                                       latency: .seconds(Self.seconds(from: started.duration(to: ContinuousClock.now))),
                                       probedAt: Date(),
                                       failureReason: "authentication_request_failed"),
                          instanceID: handle.instanceID,
                          healthy: false)
        }
    }

    public func observe(handle: ProcessHandle, readyURL: URL, startupToken: String, timeout: Duration) async throws -> HealthReport {
        if let existing = observations[handle.instanceID] { return try await existing.task.value }
        let observationID = UUID()
        let task = Task {
            let deadline = self.clock.now().advanced(by: timeout)
            while true {
                try Task.checkCancellation()
                let report = await self.probe(handle: handle, readyURL: readyURL, startupToken: startupToken)
                if report.coreReadyEvidenceSatisfied { return report }
                guard await self.readyEvidence.isAlive(handle) else {
                    throw Self.healthError("health.process_exited", "The process exited before readiness was confirmed.")
                }
                guard self.clock.now() < deadline else {
                    throw Self.healthError("health.observation_timeout", "The readiness observation window expired.")
                }
                try await self.clock.sleep(for: self.configuration.retryInterval)
            }
        }
        observations[handle.instanceID] = Observation(id: observationID, task: task)
        defer {
            if observations[handle.instanceID]?.id == observationID {
                observations[handle.instanceID] = nil
            }
        }
        return try await task.value
    }

    public func cancelObservation(instanceID: InstanceID) async {
        guard let observation = observations.removeValue(forKey: instanceID) else { return }
        observation.task.cancel()
    }

    public func state(for instanceID: InstanceID) -> HealthState {
        guard let report = lastReports[instanceID] else { return .unknown }
        if report.coreReadyEvidenceSatisfied, let url = report.readyURL {
            return .ready(HealthSnapshot(readyURL: url,
                                         httpStatus: report.httpStatus ?? 0,
                                         cookiePresent: report.cookiePresent,
                                         apiCapability: report.apiCapability,
                                         latency: report.latency,
                                         verifiedAt: report.probedAt,
                                         observedAt: report.probedAt))
        }
        if (consecutiveFailures[instanceID] ?? 0) >= configuration.degradedFailureThreshold {
            return .degraded(.authentication(report.failureReason ?? "authentication_failed"))
        }
        return .checking(.authenticating)
    }

    private func record(_ report: HealthReport, instanceID: InstanceID, healthy: Bool) -> HealthReport {
        lastReports[instanceID] = report
        consecutiveFailures[instanceID] = healthy ? 0 : (consecutiveFailures[instanceID] ?? 0) + 1
        return report
    }

    static func hasValidSignedCookie(_ header: String?) -> Bool {
        guard let header, !header.isEmpty else { return false }
        let separator = try? NSRegularExpression(pattern: #",(?=\s*[^=;,\s]+=)"#)
        let range = NSRange(header.startIndex..., in: header)
        let candidates = separator.flatMap { regex in
            regex.stringByReplacingMatches(in: header, range: range, withTemplate: "\n")
                .components(separatedBy: "\n")
        } ?? [header]
        let valuePattern = #"^[^=;,\s]+=v[0-9]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\s*;"#
        let maxAgePattern = #"(?i)max-age\s*=\s*[1-9][0-9]*\s*;"#
        return candidates.contains { candidate in
            let lowered = candidate.lowercased()
            return lowered.contains("httponly")
                && lowered.contains("samesite=strict")
                && lowered.contains("path=/")
                && candidate.range(of: valuePattern, options: .regularExpression) != nil
                && candidate.range(of: maxAgePattern, options: .regularExpression) != nil
        }
    }

    private static func constantTimeEqual(_ lhs: String, _ rhs: String) -> Bool {
        let left = Array(lhs.utf8)
        let right = Array(rhs.utf8)
        guard left.count == right.count else { return false }
        var difference: UInt8 = 0
        for index in left.indices { difference |= left[index] ^ right[index] }
        return difference == 0
    }

    private static func seconds(from duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    private static func healthError(_ code: String, _ message: String) -> HealthError {
        HealthError(code: code,
                    message: message,
                    diagnosticContext: DiagnosticContext(operation: "health.observe", errorCategory: code),
                    isRetryable: code == "health.observation_timeout",
                    userImpact: "Readiness was not confirmed; the process was not marked failed by health probing.",
                    recoveryActions: [.retry, .viewLogs])
    }
}
