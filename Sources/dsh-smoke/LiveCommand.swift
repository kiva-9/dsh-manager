import AppKit
import Darwin
import DSHManagerCore
import DSHManagerPlatform
import DSHManagerRuntime
import DSHManagerStorage
import Foundation

private func require(_ condition: Bool, _ message: String) throws {
    guard condition else { throw SmokeError("live", message) }
}

private func reuseOfficialDownloads(in root: TestRoot) throws {
    guard let cacheRoot = ProcessInfo.processInfo.environment["DSH_SMOKE_PUBLIC_CACHE_ROOT"] else { return }
    let source = URL(fileURLWithPath: cacheRoot).resolvingSymlinksInPath()
    let temporaryRoot = URL(fileURLWithPath: "/private/tmp").resolvingSymlinksInPath()
    try require(source.deletingLastPathComponent().path == temporaryRoot.path && source.lastPathComponent.hasPrefix("dsh2-"),
                "Only a previous disposable acceptance run can supply public downloads.")
    let files = FileManager.default
    let npmCache = root.url.appendingPathComponent("npm-cache")
    try files.createDirectory(at: npmCache, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    try files.copyItem(at: source.appendingPathComponent("npm-cache/_cacache"), to: npmCache.appendingPathComponent("_cacache"))
    let nodeRoot = root.url.appendingPathComponent("node")
    try files.createDirectory(at: nodeRoot, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    let nodes = try files.contentsOfDirectory(at: source.appendingPathComponent("node"), includingPropertiesForKeys: nil,
                                              options: [.skipsHiddenFiles])
    for node in nodes {
        let manifest = "runtime.json"
        let cached = try JSONDecoder().decode(NodeRuntimeIdentity.self, from: Data(contentsOf: node.appendingPathComponent(manifest)))
        let destination = nodeRoot.appendingPathComponent(node.lastPathComponent)
        try files.copyItem(at: node, to: destination)
        try require(try FileHasher.sha256(node.appendingPathComponent("bin/node")) ==
                    FileHasher.sha256(destination.appendingPathComponent("bin/node")), "Copied managed Node binary changed.")
        let reused = NodeRuntimeIdentity(id: cached.id, version: cached.version, abi: cached.abi, os: cached.os, arch: cached.arch,
                                         downloadURL: cached.downloadURL, sha256: cached.sha256,
                                         signatureStatus: cached.signatureStatus, directory: AbsolutePath(destination.path)!)
        try JSONEncoder().encode(reused).write(to: destination.appendingPathComponent(manifest), options: .atomic)
    }
    print("Using official Node and npm download caches from the isolated cold run with a fresh environment.")
}

/// Exercise the exact URL the production runtime passes to the default browser.
/// An ephemeral client reads the official HTML without logging the URL or cookies.
@MainActor
private final class VerifyWeb: WebURLOpening {
    let handoff: Bool
    private var launchTokens: Set<String> = []
    private var sessionCookie: String?

    init(handoff: Bool) { self.handoff = handoff }

    func open(_ url: URL) async throws {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let token = parts.queryItems?.first(where: { $0.name == "token" })?.value, !token.isEmpty else {
            throw SmokeError("live.web", "Official browser handoff was missing its launch token.")
        }
        let firstHandoff = launchTokens.isEmpty
        launchTokens.insert(token)
        guard firstHandoff else { return }
        let transport = LiveHealthRequestPerformer()
        parts.query = nil
        let clean = parts.url!
        let unauthorized = try await transport.perform(URLRequest(url: clean))
        let authorized = try await transport.perform(URLRequest(url: url))
        try require(unauthorized.statusCode == 401 && authorized.statusCode == 303, "official authentication handshake")
        guard let header = authorized.headers.first(where: { $0.key.lowercased() == "set-cookie" })?.value,
              let cookie = header.components(separatedBy: ";").first,
              let value = cookie.split(separator: "=", maxSplits: 1).last, value != cookie else {
            throw SmokeError("live.web", "missing session cookie")
        }
        sessionCookie = String(value)
        var request = URLRequest(url: clean)
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let (html, response) = try await session.data(for: request)
        try require((response as? HTTPURLResponse)?.statusCode == 200 &&
                    String(decoding: html, as: UTF8.self).lowercased().contains("<html"), "official Web UI HTML")
        if handoff { try await SystemBrowserOpener().open(url) }
        print("PASS official Web 401 → 303 + cookie → HTML 200; default browser handoff =", handoff)
    }

    func verifyLogs(_ events: [LogEvent], root: TestRoot) throws {
        guard launchTokens.count >= 2, let sessionCookie, !events.isEmpty,
              let files = FileManager.default.enumerator(at: root.url.appendingPathComponent("logs"),
                                                         includingPropertiesForKeys: nil) else {
            throw SmokeError("live.logs", "Insufficient actual authentication evidence or runtime logs.")
        }
        let secrets = launchTokens.union([sessionCookie])
        func safe(_ text: String) -> Bool { !secrets.contains(where: text.contains) }
        try require(events.contains { $0.source == .stdout && $0.message.hasPrefix("dsh web:") },
                    "No browser startup log was visible.")
        let displayed = String(decoding: try JSONEncoder().encode(events), as: UTF8.self)
        try require(safe(displayed), "An actual browser credential appeared in displayed logs.")
        var count = 0
        var hasStartupLog = false
        for case let file as URL in files where file.pathExtension == "jsonl" {
            let text = String(decoding: try Data(contentsOf: file), as: UTF8.self)
            try require(safe(text), "An actual browser credential appeared in persisted logs.")
            hasStartupLog = hasStartupLog || text.contains("dsh web:")
            count += 1
        }
        try require(count > 0 && hasStartupLog, "No persisted browser startup log was checked.")
        print("PASS log redaction checked", launchTokens.count, "actual launch tokens and a session cookie across",
              events.count, "visible entries and", count, "persisted segments")
    }
}

private func failSwitchAfterWriting(runtime: DSHRuntime, target: InstalledVersion, root: TestRoot) async throws {
    let cli = URL(fileURLWithPath: target.executable.rawValue)
    let prefix = root.url.resolvingSymlinksInPath().path + "/versions/" + target.id + "/"
    try require(cli.resolvingSymlinksInPath().path.hasPrefix(prefix), "Fault fixture target escaped its disposable install.")
    let original = try Data(contentsOf: cli)
    let fault = """
    import('node:fs').then(({ writeFileSync }) => {
      writeFileSync(process.env.DSH_HOME + '/AGENTS.md', 'failed target changed instructions');
      writeFileSync(process.env.DSH_AGENTS_HOME + '/skills/continuity/SKILL.md', 'failed target changed skill');
      writeFileSync(process.env.DSH_HOME + '/../../fault-write-confirmed', 'both writes completed');
      setTimeout(() => process.exit(42), 1200);
    });
    """
    try Data(fault.utf8).write(to: cli, options: .atomic)
    let failure: (any Error)?
    do {
        try await runtime.switchVersion(id: target.id)
        failure = nil
    } catch {
        failure = error
    }
    try original.write(to: cli, options: .atomic)
    try require(try Data(contentsOf: cli) == original, "The original official target CLI was not restored.")
    guard case .switchFailed(recovered: true)? = failure as? DSHRuntimeError else {
        if let failure { throw failure }
        throw SmokeError("live.rollback", "The injected failing program unexpectedly completed startup.")
    }
    try require(FileManager.default.fileExists(atPath: root.url.appendingPathComponent("fault-write-confirmed").path),
                "The failed target did not reach both fixture writes.")
}

private func causeUnexpectedExit(_ snapshot: DSHRuntimeSnapshot, root: TestRoot) throws {
    guard let launch = snapshot.launchID, UUID(uuidString: launch.rawValue) != nil,
          let pid = snapshot.processID, pid > 1, let version = snapshot.current else {
        throw SmokeError("live.process", "No verified isolated launch to exercise.")
    }
    let receipt = root.url.appendingPathComponent("runner/" + launch.rawValue + ".json")
    let record = try JSONDecoder().decode(HelperLaunchRecord.self, from: Data(contentsOf: receipt))
    let inspector = LiveProcessIdentityInspector()
    let nodeRoot = root.url.resolvingSymlinksInPath().path + "/node/"
    let recordedNode = record.executablePath.url.resolvingSymlinksInPath().path
    try require(record.exit == nil && record.launchID == launch && record.versionID == version.id &&
                record.bootID == inspector.bootID() && record.child.pid == pid &&
                recordedNode.hasPrefix(nodeRoot) && recordedNode == version.nodeExecutable.url.resolvingSymlinksInPath().path &&
                inspector.identity(for: pid)?.matches(record.child) == true, "Isolated child identity mismatch before exit.")
    try require(Darwin.kill(pid, SIGTERM) == 0, "Could not terminate the verified disposable child.")
}

@MainActor
func runLive(root: TestRoot, openBrowser: Bool) async throws {
    let keychain = MemoryKeychain()
    let helperURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        .resolvingSymlinksInPath().deletingLastPathComponent().appendingPathComponent("DSHNodeHelper")
    let helper = AbsolutePath(helperURL.path)!
    func makeRuntime() -> DSHRuntime { DSHRuntime(root: root.path, helperExecutable: helper, keychain: keychain) }
    let fixed = EnvironmentStore(root: root.path).environment
    var runtime = makeRuntime()
    let web = VerifyWeb(handoff: openBrowser)
    print("Live isolation:", root.path)
    do {
        try reuseOfficialDownloads(in: root)
        _ = try await runtime.bootstrap()
        let tags = try await runtime.checkForUpdates()
        guard let alpha = tags.first(where: { $0.name == "alpha" }),
              let baseline = tags.filter({ $0.resolvedVersion < alpha.resolvedVersion }).max(by: { $0.resolvedVersion < $1.resolvedVersion }) else {
            throw SmokeError("live.channels", "Two distinct ordered official channel releases are required by this scenario.")
        }
        print("Registry:", baseline.name, baseline.resolvedVersion, "→", alpha.name, alpha.resolvedVersion)
        try await runtime.install(channel: baseline.name)
        var snapshot = try await runtime.snapshot()
        guard let first = snapshot.current, first.exactVersion == baseline.resolvedVersion else {
            throw SmokeError("live.install", "First installation did not select the registry version.")
        }
        if snapshot.service == .stopped { try await runtime.start() }
        snapshot = try await runtime.snapshot()
        try require(snapshot.service == .running && snapshot.launchID != nil, "initial launch")
        try await runtime.openInBrowser(using: web)
        print("PASS first installation and launch", first.exactVersion)

        let instruction = fixed.dshHome.url.appendingPathComponent("AGENTS.md")
        let skill = fixed.agentsHome.url.appendingPathComponent("skills/continuity/SKILL.md")
        let initial = Data("# Project instructions\nUse British English for this isolated test.\n".utf8)
        let edited = Data("# Project instructions\nUse Japanese for this isolated test.\n".utf8)
        let skillBody = Data("---\nname: continuity\ndescription: Read the continuity fixture.\n---\nRead the project instructions.\n".utf8)
        try FileManager.default.createDirectory(at: skill.deletingLastPathComponent(), withIntermediateDirectories: true)
        try initial.write(to: instruction, options: .atomic)
        try skillBody.write(to: skill, options: .atomic)
        let initialLaunch = snapshot.launchID
        let initialPID = snapshot.processID
        await runtime.detach()
        runtime = makeRuntime()
        snapshot = try await runtime.bootstrap()
        try require(snapshot.service == .running && snapshot.launchID == initialLaunch && snapshot.processID == initialPID, "process reattachment")
        try await runtime.setChannel(alpha.name)
        _ = try await runtime.checkForUpdates()
        _ = try await runtime.prepareUpdate()
        snapshot = try await runtime.snapshot()
        try require(snapshot.launchID == initialLaunch && snapshot.current?.id == first.id &&
                    snapshot.preparedVersion?.exactVersion == alpha.resolvedVersion, "background preparation interrupted running DSH")
        print("PASS background preparation and reattachment kept PID and launch identity")
        try await runtime.applyPreparedUpdate()
        snapshot = try await runtime.snapshot()
        guard let second = snapshot.current, second.exactVersion == alpha.resolvedVersion,
              snapshot.service == .running,
              let backup = snapshot.backups.first(where: { $0.version == first.exactVersion }) else {
            throw SmokeError("live.update", "New version, healthy process or pre-update backup missing.")
        }
        try require(try Data(contentsOf: instruction) == initial && Data(contentsOf: skill) == skillBody, "update data continuity")
        print("PASS update", first.exactVersion, "→", second.exactVersion, "with both homes unchanged")
        try await runtime.openInBrowser(using: web)
        try edited.write(to: instruction, options: .atomic)
        let beforeFault = snapshot.launchID
        try await failSwitchAfterWriting(runtime: runtime, target: first, root: root)
        snapshot = try await runtime.snapshot()
        try require(snapshot.service == .running && snapshot.current?.id == second.id && !snapshot.recoveryPending &&
                    snapshot.launchID != beforeFault && (try? Data(contentsOf: instruction)) == edited &&
                    (try? Data(contentsOf: skill)) == skillBody, "failed program did not recover old runtime and checkpoint")
        try await runtime.openInBrowser(using: web)
        print("PASS failed program wrote to both homes, checkpoint restored and previous version restarted")

        try await runtime.switchVersion(id: first.id)
        snapshot = try await runtime.snapshot()
        try require(snapshot.service == .running && snapshot.current?.id == first.id &&
                    (try? Data(contentsOf: instruction)) == edited && (try? Data(contentsOf: skill)) == skillBody, "rollback lost newer data")
        print("PASS program rollback retained work written after update")
        try await runtime.openInBrowser(using: web)

        try await runtime.restoreBackup(id: backup.id)
        snapshot = try await runtime.snapshot()
        try require(snapshot.current?.id == first.id && (try? Data(contentsOf: instruction)) == initial &&
                    (try? Data(contentsOf: skill)) == skillBody, "independent restore did not recover both homes")
        try require(snapshot.backups.count == 3 && !snapshot.backups.contains(where: { $0.id == backup.id }),
                    "restore must finish before its oldest source is retired; three checkpoints should remain")
        print("PASS explicit recovery from the oldest checkpoint; three backups retained after restore")
        try await runtime.openInBrowser(using: web)
        try await runtime.restart()
        snapshot = try await runtime.snapshot()
        try require(snapshot.service == .running, "restart")
        try await runtime.openInBrowser(using: web)

        let endingLaunch = snapshot.launchID
        try causeUnexpectedExit(snapshot, root: root)
        let deadline = ContinuousClock.now.advanced(by: .seconds(25))
        repeat {
            try await Task.sleep(for: .milliseconds(250))
            snapshot = try await runtime.snapshot()
        } while ContinuousClock.now < deadline && (snapshot.launchID == endingLaunch || snapshot.service != .running)
        try require(snapshot.service == .running && snapshot.launchID != endingLaunch && snapshot.current?.id == first.id,
                    "DSH failed to restart after the unexpected exit")
        let restartedID = snapshot.launchID
        try await runtime.openInBrowser(using: web)
        print("PASS unexpected verified child exit recovered with a new launch of the same installed version")

        try await runtime.setHistoryLimit(0)
        snapshot = try await runtime.snapshot()
        try require(snapshot.history.map(\.id) == [first.id] && snapshot.current?.id == first.id &&
                    snapshot.launchID == restartedID && snapshot.service == .running &&
                    FileManager.default.fileExists(atPath: first.executable.rawValue) &&
                    !FileManager.default.fileExists(atPath: second.directory.rawValue),
                    "history cleanup failed to remove the older program or protect the running program")
        print("PASS history limit 0 removed the inactive program and preserved the running launch")

        let logs = try await runtime.recentLogs()
        try require(logs.contains { $0.message == "DSH recovered after its confirmed exit." },
                    "The confirmed unexpected-exit recovery log was missing.")
        try web.verifyLogs(logs, root: root)
        try await runtime.stop()
        await runtime.detach()
        runtime = makeRuntime()
        snapshot = try await runtime.bootstrap()
        try require(snapshot.service == .stopped, "explicit stop was undone on same boot")
        await runtime.detach()
        print("PASS restart, logs, stop and stopped-state persistence")
    } catch {
        // This service and all its files belong exclusively to the disposable test root.
        try? await runtime.recoverInterruptedOperation()
        try? await runtime.stop()
        await runtime.detach()
        throw error
    }
}
