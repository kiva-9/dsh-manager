import DSHManagerCore
import Foundation

public struct InstallerSmokeConfiguration: Sendable, Hashable {
    public let commandTimeout: TimeInterval
    public let startupTimeout: TimeInterval
    public let requestTimeout: TimeInterval
    public let stopGrace: TimeInterval

    public init(commandTimeout: TimeInterval = 30,
                startupTimeout: TimeInterval = 120,
                requestTimeout: TimeInterval = 2,
                stopGrace: TimeInterval = 10) {
        self.commandTimeout = max(1, commandTimeout)
        self.startupTimeout = max(1, startupTimeout)
        self.requestTimeout = max(1, requestTimeout)
        self.stopGrace = max(0, stopGrace)
    }

    public static let `default` = InstallerSmokeConfiguration()
}

public struct WebSmokeEvidence: Sendable, Hashable {
    public let readyLogObserved: Bool
    public let authenticationStatus: Int
    public let signedCookiePresent: Bool
    public let stoppedCleanly: Bool

    public var passed: Bool {
        readyLogObserved && authenticationStatus == 303 && signedCookiePresent && stoppedCleanly
    }
}

public protocol WebSmokeProbing: Sendable {
    func probe(generation: RuntimeGeneration,
               dataGeneration: DataGeneration,
               node: NodeRuntimeIdentity,
               cliExecutableURL: URL) async throws -> WebSmokeEvidence
}

public struct InstallerSmokeRunner: Sendable {
    private let commandRunner: NpmCommandRunner
    private let webProber: any WebSmokeProbing
    private let configuration: InstallerSmokeConfiguration
    private let clock: @Sendable () -> Date

    public init(commandRunner: NpmCommandRunner = NpmCommandRunner(),
                webProber: any WebSmokeProbing = LiveWebSmokeProber(),
                configuration: InstallerSmokeConfiguration = .default,
                clock: @escaping @Sendable () -> Date = Date.init) {
        self.commandRunner = commandRunner
        self.webProber = webProber
        self.configuration = configuration
        self.clock = clock
    }

    public func run(generation: RuntimeGeneration, dataGeneration: DataGeneration) async throws -> SmokeReport {
        let prefix = generation.directory.appending("prefix")!
        let receiptURL = generation.directory.url.appendingPathComponent("install-receipt.json")
        guard FileManager.default.fileExists(atPath: receiptURL.path) else {
            throw InstallerSupport.error("install.smoke_receipt_missing", "The runtime generation has no install receipt.")
        }
        let receipt = try InstallReceiptWriter().read(from: generation.directory)
        let cliURL = prefix.url.appendingPathComponent(receipt.cliRelativePath.rawValue)
        guard FileManager.default.fileExists(atPath: cliURL.path) else {
            throw InstallerSupport.error("install.smoke_cli_missing", "The runtime generation CLI is missing.")
        }
        let temporaryRoot = AbsolutePath(validating: FileManager.default.temporaryDirectory
            .appendingPathComponent("dsh-installer-smoke-" + UUID().uuidString).path)!
        try InstallerSupport.ensurePrivateDirectory(temporaryRoot)
        defer { try? FileManager.default.removeItem(at: temporaryRoot.url) }

        let version = try await runCommand(node: generation.node,
                                           cliURL: cliURL,
                                           arguments: ["--version"],
                                           dataGeneration: dataGeneration,
                                           temporaryRoot: temporaryRoot)
        guard version.succeeded,
              version.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == generation.release.prepared.candidate.version.description else {
            throw InstallerSupport.error("install.smoke_version_failed", "The installed DSH CLI did not report the exact candidate version.")
        }
        let help = try await runCommand(node: generation.node,
                                        cliURL: cliURL,
                                        arguments: ["--help"],
                                        dataGeneration: dataGeneration,
                                        temporaryRoot: temporaryRoot)
        guard help.succeeded, !help.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw InstallerSupport.error("install.smoke_help_failed", "The installed DSH CLI help smoke failed.")
        }
        let nativePassed = try verifyNativeInventory(generation: generation, receipt: receipt, prefix: prefix)
        guard nativePassed else {
            throw InstallerSupport.error("install.smoke_native_failed", "The installed native inventory no longer matches its receipt.")
        }
        let web = try await webProber.probe(generation: generation,
                                            dataGeneration: dataGeneration,
                                            node: generation.node,
                                            cliExecutableURL: cliURL)
        guard web.passed else {
            throw InstallerSupport.error("install.smoke_web_failed", "The temporary DSH Web smoke did not satisfy ready-log plus 303 Set-Cookie evidence.")
        }
        return SmokeReport(generationID: generation.id,
                           dataGenerationID: dataGeneration.id,
                           versionPassed: true,
                           helpPassed: true,
                           webPassed: true,
                           nativePassed: true,
                           testedAt: clock(),
                           diagnostics: ["version", "help", "native inventory", "ready log + 303 Set-Cookie"])
    }

    private func runCommand(node: NodeRuntimeIdentity,
                            cliURL: URL,
                            arguments: [String],
                            dataGeneration: DataGeneration,
                            temporaryRoot: AbsolutePath) async throws -> NpmCommandResult {
        let environment = [
            "PATH": node.directory.url.appendingPathComponent("bin").path + ":/usr/bin:/bin",
            "HOME": temporaryRoot.url.path,
            "TMPDIR": temporaryRoot.url.path,
            "LANG": "C",
            "LC_ALL": "C",
            "DSH_HOME": dataGeneration.dshHome.url.path,
            "DSH_AGENTS_HOME": dataGeneration.agentsHome.url.path,
            "NO_COLOR": "1"
        ]
        let command = NpmCommand(executableURL: node.directory.url.appendingPathComponent("bin/node"),
                                 arguments: [cliURL.path] + arguments,
                                 workingDirectory: temporaryRoot.url,
                                 environment: environment,
                                 outputDirectory: temporaryRoot.url,
                                 timeout: configuration.commandTimeout)
        return try await commandRunner.run(command)
    }

    private func verifyNativeInventory(generation: RuntimeGeneration,
                                       receipt: InstallReceipt,
                                       prefix: AbsolutePath) throws -> Bool {
        let current = try NativeCodeSignatureAuditor.capture(root: prefix)
        return current.records == receipt.nativeInventory.records
            && current.inventoryHash == receipt.nativeInventory.inventoryHash
    }
}
