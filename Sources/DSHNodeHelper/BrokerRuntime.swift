import DSHManagerCore
import DSHManagerStorage
import Darwin
import Foundation

struct BrokerConfiguration: Sendable {
    var managerRoot: AbsolutePath
    var configuredDSHHome: AbsolutePath
    var configuredAgentsHome: AbsolutePath
    var socketPath: AbsolutePath
    var recordPath: AbsolutePath
    var bootstrapFD: Int32
    var launchID: LaunchID
    var instanceID: InstanceID
    var activationID: ActivationID
    var runtimeGenerationID: RuntimeGenerationID
    var dataGenerationID: DataGenerationID
    var nodePath: AbsolutePath
    var dshCLIPath: AbsolutePath
    var dshHome: AbsolutePath
    var agentsHome: AbsolutePath
    var profile: String
    var host: String
    var port: UInt16
    var noOpen: Bool
    var trustedHosts: [String]
    var tokenKeychainRef: String?
}

enum BrokerCommandLine {
    static func parse(_ arguments: [String]) throws -> BrokerConfiguration {
        var values: [String: String] = [:]
        var trustedHosts: [String] = []
        var noOpen = true
        var index = 0
        let valueOptions: Set<String> = [
            "--manager-root", "--configured-dsh-home", "--configured-agents-home",
            "--socket", "--record", "--bootstrap-fd", "--launch-id", "--instance-id",
            "--activation-id", "--runtime-generation-id", "--data-generation-id", "--node",
            "--dsh-cli", "--dsh-home", "--agents-home", "--profile", "--host", "--port",
            "--token-keychain-ref", "--trusted-host"
        ]
        while index < arguments.count {
            let argument = arguments[index]
            if argument == "--no-open" {
                noOpen = true
                index += 1
                continue
            }
            guard valueOptions.contains(argument), index + 1 < arguments.count else {
                throw BrokerConfigurationError.invalidArguments
            }
            let value = arguments[index + 1]
            if argument == "--trusted-host" {
                trustedHosts.append(value)
            } else {
                guard values[argument] == nil else { throw BrokerConfigurationError.invalidArguments }
                values[argument] = value
            }
            index += 2
        }

        func path(_ key: String) throws -> AbsolutePath {
            guard let value = values[key], let result = AbsolutePath(validating: value) else {
                throw BrokerConfigurationError.invalidArguments
            }
            return result
        }
        func id(_ key: String) throws -> String {
            guard let value = values[key], !value.isEmpty else { throw BrokerConfigurationError.invalidArguments }
            return value
        }
        guard let fdValue = values["--bootstrap-fd"], let fd = Int32(fdValue), fd > 2,
              let portValue = values["--port"], let port = UInt16(portValue) else {
            throw BrokerConfigurationError.invalidArguments
        }
        let profile = try id("--profile")
        try InstanceProfilePolicy.validate(profile)
        let host = try id("--host")
        guard LaunchArgumentPolicy.isLoopbackLiteral(host) else { throw BrokerConfigurationError.invalidArguments }
        let typedHosts = try LaunchArgumentPolicy.parse(trustedHosts.flatMap { ["--trusted-host", $0] })
        _ = try LaunchArgumentPolicy.validate(typedHosts)

        return BrokerConfiguration(managerRoot: try path("--manager-root"),
                                   configuredDSHHome: try path("--configured-dsh-home"),
                                   configuredAgentsHome: try path("--configured-agents-home"),
                                   socketPath: try path("--socket"),
                                   recordPath: try path("--record"),
                                   bootstrapFD: fd,
                                   launchID: LaunchID(rawValue: try id("--launch-id")),
                                   instanceID: InstanceID(rawValue: try id("--instance-id")),
                                   activationID: ActivationID(rawValue: try id("--activation-id")),
                                   runtimeGenerationID: RuntimeGenerationID(rawValue: try id("--runtime-generation-id")),
                                   dataGenerationID: DataGenerationID(rawValue: try id("--data-generation-id")),
                                   nodePath: try path("--node"),
                                   dshCLIPath: try path("--dsh-cli"),
                                   dshHome: try path("--dsh-home"),
                                   agentsHome: try path("--agents-home"),
                                   profile: profile,
                                   host: host,
                                   port: port,
                                   noOpen: noOpen,
                                   trustedHosts: trustedHosts,
                                   tokenKeychainRef: values["--token-keychain-ref"])
    }
}

enum BrokerConfigurationError: Error, Sendable {
    case invalidArguments
    case bootstrapCredentialInvalid
    case bootIDUnavailable
    case childIdentityUnavailable
    case writerLeaseUnavailable
    case writerLeaseContended
}

actor BrokerRuntime {
    // Held through detach and Manager restarts. Its close-on-exec descriptors never enter DSH.
    private let writerLease: SharedRootLease
    private let configuration: BrokerConfiguration
    private let credential: ControlCredential
    private let logChannel: LogChannel
    private let recordStore: LaunchRecordStore
    private let stopController: StopController
    private var server: ControlServer?
    private var childPID: Int32
    private var finishing = false

    init(configuration: BrokerConfiguration) async throws {
        self.configuration = configuration
        guard let bootID = ProcessIdentity.currentBootID() else {
            throw BrokerConfigurationError.bootIDUnavailable
        }
        let token = try Self.readBootstrapToken(fd: configuration.bootstrapFD)
        _ = close(configuration.bootstrapFD)
        guard token.count == 32 else { throw BrokerConfigurationError.bootstrapCredentialInvalid }
        do {
            writerLease = try await SharedRootLockRegistry(managerRoot: configuration.managerRoot).acquire(
                roots: [configuration.configuredDSHHome, configuration.configuredAgentsHome,
                        configuration.dshHome, configuration.agentsHome],
                profileName: configuration.profile)
        } catch let error as LockError where error.code == "lock.contention" {
            throw BrokerConfigurationError.writerLeaseContended
        } catch {
            throw BrokerConfigurationError.writerLeaseUnavailable
        }
        self.credential = ControlCredential(token: token, launchID: configuration.launchID.rawValue)
        let logChannel = LogChannel()
        self.logChannel = logChannel
        self.stopController = StopController()

        var arguments = [configuration.dshCLIPath.rawValue,
                         "--profile", configuration.profile,
                         "--host", configuration.host,
                         "--port", String(configuration.port)]
        if configuration.noOpen { arguments.append("--no-open") }
        for host in configuration.trustedHosts { arguments.append("--trusted-host=\(host)") }

        var environment = ChildEnvironment.sanitized(ProcessInfo.processInfo.environment)
        environment["HOME"] = configuration.dshHome.url.deletingLastPathComponent().path
        environment["PATH"] = configuration.nodePath.url.deletingLastPathComponent().path + ":/usr/bin:/bin"
        environment["DSH_HOME"] = configuration.dshHome.rawValue
        environment["DSH_AGENTS_HOME"] = configuration.agentsHome.rawValue
        environment["DSH_PROFILE"] = configuration.profile
        let child = try ChildLauncher.launch(ChildLaunchSpec(executable: configuration.nodePath,
                                                             arguments: arguments,
                                                             environment: environment,
                                                             workingDirectory: configuration.dshHome,
                                                             logChannel: logChannel))
        guard let identity = child.identity else {
            throw BrokerConfigurationError.childIdentityUnavailable
        }
        self.childPID = child.pid
        let now = Date()
        let record = LaunchRecord(protocolVersion: BrokerProtocol.version,
                                  instanceID: configuration.instanceID,
                                  launchID: configuration.launchID,
                                  activationID: configuration.activationID,
                                  runtimeGenerationID: configuration.runtimeGenerationID,
                                  dataGenerationID: configuration.dataGenerationID,
                                  bootID: bootID,
                                  supervisor: ProcessIdentity.capture(pid: getpid()),
                                  child: identity,
                                  executablePath: configuration.nodePath,
                                  profile: configuration.profile,
                                  requestedPort: configuration.port,
                                  controlSocketPath: configuration.socketPath,
                                  tokenKeychainRef: configuration.tokenKeychainRef,
                                  createdAt: now,
                                  lastValidatedAt: now,
                                  detachedAt: nil,
                                  adoptedAt: nil,
                                  state: .running,
                                  stop: nil,
                                  exit: nil)
        self.recordStore = try LaunchRecordStore(record: record, path: configuration.recordPath)
    }

    func start() throws {
        guard server == nil else { return }
        let server = try ControlServer(path: configuration.socketPath,
                                       credential: credential,
                                       logChannel: logChannel,
                                       handler: { [weak self] request in
            guard let self else {
                return ControlResponse.failure(protocolVersion: BrokerProtocol.version,
                                                requestID: request.requestID,
                                                code: "helper_unavailable",
                                                message: "The helper is unavailable.")
            }
            return await self.handle(request)
        }, onDisconnect: { [weak self] in
            await self?.controlDisconnected()
        })
        self.server = server
        server.start()
        Task.detached { [weak self] in
            await self?.monitorChild()
        }
    }

    private func handle(_ request: AuthenticatedRequest) async -> ControlResponse {
        do {
            let record = await recordStore.current()
            switch request.command.operation {
            case .status:
                return ControlResponse(protocolVersion: BrokerProtocol.version,
                                       requestID: request.requestID,
                                       ok: true,
                                       record: record)
            case .adopt:
                guard request.command.expectedLaunchID == record.launchID.rawValue else {
                    return failure(requestID: request.requestID, code: "launch_mismatch")
                }
                guard record.exit == nil, record.state != .stopped, record.state != .exited else {
                    return failure(requestID: request.requestID, code: "child_not_running")
                }
                guard let current = ProcessIdentity.capture(pid: record.child.pid),
                      current.matches(record.child),
                      ProcessIdentity.currentBootID() == record.bootID else {
                    return failure(requestID: request.requestID, code: "identity_mismatch")
                }
                let adopted = try await recordStore.update { record in
                    record.lastValidatedAt = Date()
                    record.adoptedAt = Date()
                    if record.state == .detached { record.state = .running }
                }
                return ControlResponse(protocolVersion: BrokerProtocol.version,
                                       requestID: request.requestID,
                                       ok: true,
                                       record: adopted)
            case .detach:
                let detached = try await recordStore.update { record in
                    record.detachedAt = Date()
                    if record.state == .running || record.state == .detached {
                        record.state = .detached
                    }
                }
                return ControlResponse(protocolVersion: BrokerProtocol.version,
                                       requestID: request.requestID,
                                       ok: true,
                                       record: detached)
            case .stop:
                return await performStop(request: request, force: false)
            case .forceStop:
                return await performStop(request: request, force: true)
            case .subscribeLogs:
                return failure(requestID: request.requestID, code: "invalid_command")
            }
        } catch {
            return failure(requestID: request.requestID, code: "helper_state_error")
        }
    }

    private func performStop(request: AuthenticatedRequest, force: Bool) async -> ControlResponse {
        guard let reason = request.command.reason else {
            return failure(requestID: request.requestID, code: "invalid_command")
        }
        do {
            _ = try await recordStore.update { record in
                record.state = .stopping
                record.stop = record.stop ?? StopEvidence(reason: reason,
                                                           termSentAt: nil,
                                                           graceDeadline: nil,
                                                           killSentAt: nil,
                                                           outcomeCode: nil,
                                                           residualProcesses: [])
                record.stop?.reason = reason
            }
            let record = await recordStore.current()
            let result: StopResult
            if force {
                result = try await stopController.forceStop(record: record, reason: reason)
            } else {
                result = try await stopController.stop(record: record, reason: reason)
            }
            let updated = try await recordStore.update { record in
                record.stop = result.evidence
                record.stop?.residualProcesses = result.residualProcesses
                if record.exit == nil && record.state != .exited {
                    switch result.outcome {
                    case .stopped: record.state = .stopped
                    case .timedOut: record.state = .stopTimedOut
                    case .identityMismatch, .recoveryRequired: record.state = .stopping
                    }
                }
            }
            return ControlResponse(protocolVersion: BrokerProtocol.version,
                                   requestID: request.requestID,
                                   ok: true,
                                   record: updated)
        } catch {
            return failure(requestID: request.requestID, code: "stop_failed")
        }
    }

    private func controlDisconnected() async {
        guard !finishing else { return }
        do {
            _ = try await recordStore.update { record in
                record.detachedAt = Date()
                if record.state == .running || record.state == .detached {
                    record.state = .detached
                }
            }
        } catch {
            return
        }
    }

    private func monitorChild() async {
        while !finishing {
            if let status = ChildLauncher.pollExit(pid: childPID) {
                try? await Task.sleep(for: .milliseconds(250))
                let record = await recordStore.current()
                // A plugin may leave a writer in the same process group when Node exits.
                // Keep the lease until that group drains, including throughout a graceful stop.
                while Darwin.kill(-record.child.pgid, 0) == 0 || errno != ESRCH {
                    try? await Task.sleep(for: .milliseconds(250))
                }
                let reason = record.stop?.reason
                let expected = reason != nil
                let exit = ProcessExit(kind: status.didExitNormally ? .normal : .signal,
                                       exitCode: status.didExitNormally ? status.exitCode : 0,
                                       signal: status.didExitNormally ? nil : status.signal,
                                       reason: reason,
                                       diagnosticPath: nil,
                                       exitedAt: Date(),
                                       isExpected: expected)
                await writerLease.release()
                _ = try? await recordStore.update { record in
                    record.state = .exited
                    record.exit = exit
                }
                await finishHelper()
                return
            }
            do {
                try await Task.sleep(for: .milliseconds(150))
            } catch {
                return
            }
        }
    }

    private func finishHelper() async {
        guard !finishing else { return }
        finishing = true
        server?.shutdown()
        await logChannel.finish()
        _ = unlink(configuration.socketPath.rawValue)
        exit(0)
    }

    private func failure(requestID: UInt64, code: String) -> ControlResponse {
        ControlResponse.failure(protocolVersion: BrokerProtocol.version,
                                requestID: requestID,
                                code: code,
                                message: "The control request was rejected.")
    }

    private static func readBootstrapToken(fd: Int32) throws -> Data {
        var data = Data()
        var byte: UInt8 = 0
        while data.count < 32 {
            let count = read(fd, &byte, 1)
            if count == 1 {
                data.append(byte)
                continue
            }
            if count == 0 { break }
            if errno == EINTR { continue }
            throw BrokerConfigurationError.bootstrapCredentialInvalid
        }
        return data
    }
}
