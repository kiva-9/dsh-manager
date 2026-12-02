import DSHManagerCore
import Darwin
import Foundation

protocol BrokerClock: Sendable {
    func now() -> ContinuousClock.Instant
    func sleep(until deadline: ContinuousClock.Instant) async throws
}

struct SystemBrokerClock: BrokerClock {
    func now() -> ContinuousClock.Instant { ContinuousClock.now }

    func sleep(until deadline: ContinuousClock.Instant) async throws {
        try await ContinuousClock().sleep(until: deadline)
    }
}

protocol GroupSignalSending: Sendable {
    func send(_ signal: Int32, toProcessGroup pgid: Int32) throws
}

struct LiveGroupSignalSender: GroupSignalSending {
    func send(_ signal: Int32, toProcessGroup pgid: Int32) throws {
        guard pgid > 1, pgid != getpgrp() else { throw StopControllerError.unsafeProcessGroup }
        guard signal == SIGTERM || signal == SIGKILL else { throw StopControllerError.unsupportedSignal }
        if kill(-pgid, signal) != 0 {
            let code = errno
            if code == ESRCH { throw StopControllerError.groupAlreadyExited }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
    }
}

enum StopOutcome: String, Codable, Sendable, Hashable {
    case stopped
    case timedOut
    case identityMismatch
    case recoveryRequired
}

struct StopResult: Sendable, Hashable {
    var outcome: StopOutcome
    var evidence: StopEvidence
    var residualProcesses: [ProcessIdentity]
}

enum StopControllerError: Error, Sendable {
    case unsafeProcessGroup
    case unsupportedSignal
    case groupAlreadyExited
    case identityMismatch
    case bootIDMismatch
}

actor StopController {
    private let inspector: ProcessInspecting
    private let signalSender: GroupSignalSending
    private let clock: BrokerClock
    private let pollInterval: Duration
    private var termSentAt: ContinuousClock.Instant?
    private var termSentDate: Date?
    private var killSentDate: Date?

    init(inspector: ProcessInspecting = LiveProcessInspector(),
         signalSender: GroupSignalSending = LiveGroupSignalSender(),
         clock: BrokerClock = SystemBrokerClock(),
         pollInterval: Duration = .milliseconds(150)) {
        self.inspector = inspector
        self.signalSender = signalSender
        self.clock = clock
        self.pollInterval = pollInterval
    }

    func stop(record: LaunchRecord,
              reason: StoppedReason,
              gracePeriod: Duration = .seconds(10)) async throws -> StopResult {
        var evidence = record.stop ?? StopEvidence(reason: reason,
                                                   termSentAt: termSentDate,
                                                   graceDeadline: nil,
                                                   killSentAt: killSentDate,
                                                   outcomeCode: nil,
                                                   residualProcesses: [])
        evidence.reason = reason
        let validation = validateGroup(record)
        switch validation {
        case .absent:
            evidence.outcomeCode = StopOutcome.stopped.rawValue
            return StopResult(outcome: .stopped, evidence: evidence, residualProcesses: [])
        case .mismatch:
            evidence.outcomeCode = StopOutcome.identityMismatch.rawValue
            return StopResult(outcome: .identityMismatch, evidence: evidence, residualProcesses: [])
        case .valid:
            break
        }

        if termSentAt == nil {
            do {
                try signalSender.send(SIGTERM, toProcessGroup: record.child.pgid)
            } catch StopControllerError.groupAlreadyExited {
                evidence.outcomeCode = StopOutcome.stopped.rawValue
                return StopResult(outcome: .stopped, evidence: evidence, residualProcesses: [])
            }
            termSentAt = clock.now()
            termSentDate = Date()
            evidence.termSentAt = termSentDate
        }
        let deadline = termSentAt!.advanced(by: gracePeriod)
        evidence.graceDeadline = Date().addingTimeInterval(Double(gracePeriod.components.seconds) + Double(gracePeriod.components.attoseconds) / 1e18)

        while true {
            try Task.checkCancellation()
            let now = clock.now()
            let members = inspector.groupMembers(pgid: record.child.pgid,
                                                 sid: record.child.sid,
                                                 notBefore: record.child.startTime)
            if members.isEmpty {
                evidence.outcomeCode = StopOutcome.stopped.rawValue
                evidence.residualProcesses = []
                return StopResult(outcome: .stopped, evidence: evidence, residualProcesses: [])
            }
            if now >= deadline {
                evidence.outcomeCode = StopOutcome.timedOut.rawValue
                evidence.residualProcesses = members
                return StopResult(outcome: .timedOut, evidence: evidence, residualProcesses: members)
            }
            let nextPoll = now.advanced(by: pollInterval)
            try await clock.sleep(until: min(nextPoll, deadline))
        }
    }

    func forceStop(record: LaunchRecord, reason: StoppedReason) async throws -> StopResult {
        var evidence = record.stop ?? StopEvidence(reason: reason,
                                                   termSentAt: termSentDate,
                                                   graceDeadline: nil,
                                                   killSentAt: killSentDate,
                                                   outcomeCode: nil,
                                                   residualProcesses: [])
        evidence.reason = reason
        let validation = validateGroup(record)
        switch validation {
        case .absent:
            evidence.outcomeCode = StopOutcome.stopped.rawValue
            return StopResult(outcome: .stopped, evidence: evidence, residualProcesses: [])
        case .mismatch:
            evidence.outcomeCode = StopOutcome.identityMismatch.rawValue
            return StopResult(outcome: .identityMismatch, evidence: evidence, residualProcesses: [])
        case .valid:
            break
        }

        do {
            try signalSender.send(SIGKILL, toProcessGroup: record.child.pgid)
        } catch StopControllerError.groupAlreadyExited {
            evidence.outcomeCode = StopOutcome.stopped.rawValue
            return StopResult(outcome: .stopped, evidence: evidence, residualProcesses: [])
        }
        killSentDate = Date()
        evidence.killSentAt = killSentDate
        let deadline = clock.now().advanced(by: .seconds(2))
        while true {
            try Task.checkCancellation()
            let members = inspector.groupMembers(pgid: record.child.pgid,
                                                 sid: record.child.sid,
                                                 notBefore: record.child.startTime)
            if members.isEmpty {
                evidence.outcomeCode = StopOutcome.stopped.rawValue
                evidence.residualProcesses = []
                return StopResult(outcome: .stopped, evidence: evidence, residualProcesses: [])
            }
            if clock.now() >= deadline {
                evidence.outcomeCode = StopOutcome.recoveryRequired.rawValue
                evidence.residualProcesses = members
                return StopResult(outcome: .recoveryRequired, evidence: evidence, residualProcesses: members)
            }
            try await clock.sleep(until: min(clock.now().advanced(by: pollInterval), deadline))
        }
    }

    private enum GroupValidation {
        case absent
        case valid
        case mismatch
    }

    private func validateGroup(_ record: LaunchRecord) -> GroupValidation {
        guard let bootID = inspector.bootID(), bootID == record.bootID else {
            return .mismatch
        }
        if let leader = inspector.identity(for: record.child.pid) {
            guard leader.matches(record.child) else { return .mismatch }
        }
        let members = inspector.groupMembers(pgid: record.child.pgid,
                                             sid: record.child.sid,
                                             notBefore: record.child.startTime)
        if members.isEmpty { return .absent }
        if let leader = inspector.identity(for: record.child.pid), !leader.matches(record.child) {
            return .mismatch
        }
        return .valid
    }
}
