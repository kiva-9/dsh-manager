import Darwin
import Foundation
import XCTest
import DSHManagerCore
@testable import DSHManagerStorage

final class SingleEnvironmentStorageTests: XCTestCase, @unchecked Sendable {
    func testFreshEnvironmentHasStableHomesAndSettings() async throws {
        let temp = try TemporaryRoot()
        let store = EnvironmentStore(root: temp.root)
        let before = try await store.migrationStatus()
        XCTAssertEqual(before, .fresh)

        let homes = try await store.initialize()
        XCTAssertEqual(homes.dshHome, temp.path("environment", "dsh-home"))
        XCTAssertEqual(homes.agentsHome, temp.path("environment", "agents-home"))
        XCTAssertEqual(try StorageSupport.permissions(homes.root.url), 0o700)
        let defaults = try await store.settings()
        XCTAssertEqual(defaults, EnvironmentSettings())
        let settings = EnvironmentSettings(channel: "preview", autoStart: false,
                                           historicalVersionLimit: 0, manualStopBootID: "boot")
        try await store.saveSettings(settings)
        let reopened = EnvironmentStore(root: temp.root)
        let status = try await reopened.migrationStatus()
        let reopenedHomes = try await reopened.initialize()
        let reopenedSettings = try await reopened.settings()
        XCTAssertEqual(status, .ready)
        XCTAssertEqual(reopenedHomes, homes)
        XCTAssertEqual(reopenedSettings, settings)
    }

    func testLegacyCurrentWithHistoricalDataCopiesFixedHomesAndReusesVerifiedProgram() async throws {
        let temp = try TemporaryRoot()
        let legacy = LegacyFixture(root: temp)
        let owner = "691C0FA8-164F-4C63-B8A4-13A879A7A665"
        try legacy.data(id: "history", owner: owner, contents: "old conversation")
        try legacy.activeInstance(owner, contents: "current conversation", profile: "legacy-web", folder: owner.lowercased())
        let launch = "FE082452-BB51-4FCB-8C1B-F7FAC403E996"
        _ = try temp.file("instances/\(owner.lowercased())/process/\(launch.lowercased()).helper.json", contents: Data("""
            {"instanceID":"\(owner)","launchID":"\(launch)","bootID":"unknown","state":"stopped",
            "child":{"pid":2147483647,"pgid":2147483647,"startTime":0}}
            """.utf8))
        let program = try legacy.program()
        let canonicalRoot = try XCTUnwrap(ManagedFiles.resolvedPath(temp.root))
        let store = EnvironmentStore(root: canonicalRoot)
        let status = try await store.migrationStatus()
        guard case .automatic(let source) = status else { return XCTFail("One corroborated source should migrate automatically") }
        XCTAssertEqual(source.version, program.id)
        let oldContents = try Data(contentsOf: source.location.appending("dsh-home")!.url.appendingPathComponent("sessions.txt"))

        let environment = try await store.initialize()
        XCTAssertEqual(environment.profile, "legacy-web")
        XCTAssertEqual(try String(contentsOf: environment.dshHome.url.appendingPathComponent("sessions.txt"), encoding: .utf8),
                       "current conversation")
        XCTAssertEqual(try String(contentsOf: environment.dshHome.url.appendingPathComponent("profiles/legacy-web/cordis.patch.yml"),
                                  encoding: .utf8), "model: legacy")
        XCTAssertEqual(try Data(contentsOf: source.location.appending("dsh-home")!.url.appendingPathComponent("sessions.txt")), oldContents)
        XCTAssertEqual(try String(contentsOf: temp.path("data-generations", "history", "dsh-home", "sessions.txt").url,
                                  encoding: .utf8), "old conversation")
        let migrationSettings = try await store.settings()
        XCTAssertEqual(migrationSettings.channel, "preview")
        XCTAssertFalse(migrationSettings.autoStart)

        let importable = try await store.importableLegacyVersion()
        let reusable = try XCTUnwrap(importable)
        XCTAssertEqual(reusable.release, program.release)
        XCTAssertEqual(reusable.installedAt, program.installedAt)
        XCTAssertTrue(ManagedFiles.sameLocation(reusable.executable, program.executable))
        XCTAssertTrue(ManagedFiles.sameLocation(reusable.nodeExecutable, program.nodeExecutable))
        let versions = VersionStore(root: canonicalRoot)
        _ = try await versions.reuseLegacy(reusable)
        let current = try await versions.current()
        XCTAssertEqual(current, reusable)
        try await versions.select(nil)
        try await versions.prune(retaining: 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: program.executable.rawValue))
        try Data("damaged".utf8).write(to: program.executable.url)
        let damaged = try await store.importableLegacyVersion()
        XCTAssertNil(damaged)
    }

    func testAmbiguousLegacySourcesNeedSelectionAndWriterEvidenceBlocksCopy() async throws {
        let temp = try TemporaryRoot()
        let legacy = LegacyFixture(root: temp)
        try legacy.activeInstance("one", contents: "one", profile: "web")
        try legacy.activeInstance("two", contents: "two", profile: "old-web")
        let store = EnvironmentStore(root: temp.root)
        guard case .choose(let candidates) = try await store.migrationStatus() else {
            return XCTFail("Two active legacy records need a choice")
        }
        XCTAssertEqual(Set(candidates.map(\.displayName)), ["one", "two"])
        do {
            _ = try await store.initialize()
            XCTFail("Migration must not guess")
        } catch { XCTAssertEqual(error.dshCode, "storage.migration_choice_required") }

        let selected = try XCTUnwrap(candidates.first { $0.displayName == "two" })
        let intent = try temp.file("instances/one/process/launch.intent.json", contents: Data("""
            {"instanceID":"one","launchID":"launch","bootID":"unknown"}
            """.utf8))
        do {
            _ = try await store.initialize(selection: selected.id)
            XCTFail("An unresolved writer must block migration")
        } catch { XCTAssertEqual(error.dshCode, "storage.legacy_writer_unconfirmed") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: temp.path("environment").rawValue))
        try FileManager.default.removeItem(at: intent)
        let environment = try await store.initialize(selection: selected.id)
        XCTAssertEqual(environment.profile, "old-web")
        XCTAssertEqual(try String(contentsOf: environment.dshHome.url.appendingPathComponent("sessions.txt"), encoding: .utf8), "two")
        XCTAssertTrue(FileManager.default.fileExists(atPath: temp.path("data-generations", "one-data", "dsh-home", "sessions.txt").rawValue))
    }

    func testVersionIntentAndRetentionKeepCurrentAndCheckpointTargets() async throws {
        let temp = try TemporaryRoot()
        let legacy = LegacyFixture(root: temp)
        let store = VersionStore(root: temp.root)
        for value in [1, 2, 3] {
            let target = try legacy.stage(patch: value)
            _ = try await store.publish(target.version, from: target.stage)
        }
        try await store.select("1.0.1")
        let checkpoint = BackupID(UUID().uuidString)
        let intent = VersionSwitch(previousID: "1.0.1", targetID: "1.0.2", backupID: checkpoint, restartOnRecovery: true)
        try await store.recordSwitch(intent)
        try await store.select("1.0.2")
        try await store.prune(retaining: 0)
        let reopened = VersionStore(root: temp.root)
        let pending = try await reopened.pendingSwitch()
        let installed = try await reopened.installed()
        let historyBeforeSuccess = try await reopened.history()
        XCTAssertEqual(pending, intent)
        XCTAssertEqual(Set(installed.map(\.id)), ["1.0.1", "1.0.2"])
        XCTAssertEqual(historyBeforeSuccess.map(\.id), ["1.0.1"])

        try await reopened.confirmSelection()
        try await reopened.prune(retaining: 1)
        let retainedHistory = try await reopened.history()
        XCTAssertEqual(retainedHistory.map(\.id), ["1.0.2", "1.0.1"])
        try await reopened.prune(retaining: 0)
        let history = try await reopened.history()
        let current = try await reopened.current()
        let pendingAfterSuccess = try await reopened.pendingSwitch()
        XCTAssertEqual(history.map(\.id), ["1.0.2"])
        XCTAssertEqual(current?.id, "1.0.2")
        XCTAssertNil(pendingAfterSuccess)
    }

    func testEncryptedBackupRestoresBothHomesAndRejectsTamperedArchive() async throws {
        let temp = try TemporaryRoot()
        let environmentStore = EnvironmentStore(root: temp.root)
        let environment = try await environmentStore.initialize()
        let credential = try temp.file("environment/dsh-home/.credentials.yaml", contents: Data("dsh-test-secret".utf8))
        let nested = try temp.file("environment/dsh-home/plugin/bin/tool", contents: Data("installed plugin".utf8))
        let sibling = try temp.file("environment/dsh-home/plugin-extra", contents: Data("sort order".utf8))
        let config = try temp.file("environment/agents-home/config.json", contents: Data("model config".utf8))
        let symlink = environment.dshHome.url.appendingPathComponent("plugin/tool")
        try FileManager.default.createSymbolicLink(atPath: symlink.path, withDestinationPath: "bin/tool")
        let backups = EnvironmentBackupStore(root: temp.root, keychain: FakeKeychain())
        let backup = try await backups.create(environment: environment, version: nil)
        let stored = temp.path("backups", "environment", backup.id.rawValue)
        for name in try FileManager.default.contentsOfDirectory(atPath: stored.rawValue) {
            let data = try Data(contentsOf: stored.url.appendingPathComponent(name))
            XCTAssertNil(data.range(of: Data("dsh-test-secret".utf8)))
            XCTAssertEqual(try StorageSupport.permissions(stored.url.appendingPathComponent(name)), 0o600)
        }
        _ = try await backups.verify(backup.id)
        try Data("new credential".utf8).write(to: credential)
        try Data("new config".utf8).write(to: config)
        _ = try temp.file("environment/agents-home/new.txt", contents: Data("new session".utf8))

        try await backups.restore(backup.id, into: environment)
        let restoredEnvironment = try await environmentStore.initialize()
        XCTAssertEqual(restoredEnvironment, environment)
        XCTAssertEqual(try String(contentsOf: credential, encoding: .utf8), "dsh-test-secret")
        XCTAssertEqual(try String(contentsOf: config, encoding: .utf8), "model config")
        XCTAssertEqual(try String(contentsOf: nested, encoding: .utf8), "installed plugin")
        XCTAssertEqual(try String(contentsOf: sibling, encoding: .utf8), "sort order")
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: symlink.path), "bin/tool")
        XCTAssertFalse(FileManager.default.fileExists(atPath: environment.agentsHome.url.appendingPathComponent("new.txt").path))

        let encryptedFile = stored.appending("file-0.bin")!.url
        try Data("tamper".utf8).write(to: encryptedFile)
        try Data("keep current".utf8).write(to: credential)
        do {
            try await backups.restore(backup.id, into: environment)
            XCTFail("Damaged archives cannot be restored")
        } catch { XCTAssertEqual(error.dshCode, "backup.verification_failed") }
        XCTAssertEqual(try String(contentsOf: credential, encoding: .utf8), "keep current")
        XCTAssertEqual(try String(contentsOf: config, encoding: .utf8), "model config")
    }

    func testExternalDataSymlinkCannotBeArchived() async throws {
        let temp = try TemporaryRoot()
        let environment = try await EnvironmentStore(root: temp.root).initialize()
        let outside = try temp.file("outside.txt", contents: Data("other data".utf8))
        let pointer = environment.dshHome.url.appendingPathComponent("outside.txt")
        try FileManager.default.createSymbolicLink(atPath: pointer.path, withDestinationPath: outside.path)
        let backups = EnvironmentBackupStore(root: temp.root, keychain: FakeKeychain())
        do {
            _ = try await backups.create(environment: environment, version: nil)
            XCTFail("An external symlink must not cross the fixed data boundary")
        } catch { XCTAssertEqual(error.dshCode, "storage.unsafe_link") }
        let list = try await backups.list()
        XCTAssertEqual(list, [])
        XCTAssertEqual(try String(contentsOf: outside, encoding: .utf8), "other data")
    }

    func testBackupRetentionCountsVerifiedArchivesAndKeepsTheRecoveryCheckpoint() async throws {
        let temp = try TemporaryRoot()
        let environment = try await EnvironmentStore(root: temp.root).initialize()
        _ = try temp.file("environment/dsh-home/session.txt", contents: Data("test session".utf8))
        let keychain = FakeKeychain()
        let backups = EnvironmentBackupStore(root: temp.root, keychain: keychain)
        var originals: [EnvironmentBackup] = []
        for _ in 0..<4 {
            originals.append(try await backups.create(environment: environment, version: nil, deferPruning: true))
        }
        let checkpoint = originals[0]
        let versions = VersionStore(root: temp.root)
        let target = try LegacyFixture(root: temp).stage(patch: 1)
        _ = try await versions.publish(target.version, from: target.stage)
        try await versions.recordSwitch(.init(previousID: nil, targetID: target.version.id,
                                              backupID: checkpoint.id, restartOnRecovery: false))

        let damaged = try await backups.create(environment: environment, version: nil, deferPruning: true)
        let archive = temp.path("backups", "environment")
        let ciphertext = archive.appending(damaged.id.rawValue)!.url.appendingPathComponent("file-0.bin")
        try Data("corrupt authenticated content".utf8).write(to: ciphertext)
        let malformedID = UUID().uuidString
        let corruptRecord = try temp.file("backups/environment/\(malformedID)/backup.json", contents: Data("malformed".utf8))
        let foreignRoot = try TemporaryRoot()
        let foreignEnvironment = try await EnvironmentStore(root: foreignRoot.root).initialize()
        let foreign = try await EnvironmentBackupStore(root: foreignRoot.root, keychain: keychain)
            .create(environment: foreignEnvironment, version: nil)
        try FileManager.default.copyItem(at: foreignRoot.path("backups", "environment", foreign.id.rawValue).url,
                                         to: archive.appending(foreign.id.rawValue)!.url)

        let newest = try await backups.create(environment: environment, version: nil)
        let listed = try await backups.list()
        XCTAssertEqual(Set(listed.map(\.id)), [checkpoint.id, originals[2].id, originals[3].id, damaged.id, foreign.id, newest.id])
        for backup in [checkpoint, originals[2], originals[3], newest] {
            _ = try await backups.verify(backup.id)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: corruptRecord.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: archive.appending(originals[1].id.rawValue)!.rawValue))
    }

    func testFailedKeychainReadbackPublishesNothingAndLeavesPriorBackupsAvailable() async throws {
        let temp = try TemporaryRoot()
        let environment = try await EnvironmentStore(root: temp.root).initialize()
        let keychain = FakeKeychain()
        let backups = EnvironmentBackupStore(root: temp.root, keychain: keychain)
        var earlier: [EnvironmentBackup] = []
        for _ in 0..<3 { earlier.append(try await backups.create(environment: environment, version: nil)) }
        await keychain.setReadsUnavailable(true)
        do {
            _ = try await backups.create(environment: environment, version: nil)
            XCTFail("The stored key must be available before the archive can be published")
        } catch { XCTAssertEqual(error.dshCode, "backup.key_unavailable") }
        let afterFailure = try await backups.list()
        XCTAssertEqual(afterFailure, Array(earlier.reversed()))

        await keychain.setReadsUnavailable(false)
        let retry = try await backups.create(environment: environment, version: nil)
        let afterRetry = try await backups.list()
        XCTAssertEqual(afterRetry, [retry, earlier[2], earlier[1]])
    }

    func testDeferredPruningKeepsTheRestoreInputUntilRestoreCompletes() async throws {
        let temp = try TemporaryRoot()
        let environment = try await EnvironmentStore(root: temp.root).initialize()
        let data = try temp.file("environment/dsh-home/session.txt", contents: Data("recover this session".utf8))
        let backups = EnvironmentBackupStore(root: temp.root, keychain: FakeKeychain())
        let chosen = try await backups.create(environment: environment, version: nil)
        for message in ["second session", "current session"] {
            try Data(message.utf8).write(to: data)
            _ = try await backups.create(environment: environment, version: nil)
        }
        let checkpoint = try await backups.create(environment: environment, version: nil, deferPruning: true)
        let duringRestore = try await backups.list()
        XCTAssertEqual(duringRestore.count, 4)
        XCTAssertTrue(duringRestore.contains(chosen))
        try await backups.restore(chosen.id, into: environment)
        XCTAssertEqual(try String(contentsOf: data, encoding: .utf8), "recover this session")

        await backups.prune(after: checkpoint.id, environment: environment)
        let final = try await backups.list()
        XCTAssertEqual(final.count, 3)
        XCTAssertTrue(final.contains(checkpoint))
        XCTAssertFalse(final.contains(chosen))
    }

    func testRetiredBackupKeyDeletionIsRetriedAfterNextVerifiedBackup() async throws {
        let temp = try TemporaryRoot()
        let environment = try await EnvironmentStore(root: temp.root).initialize()
        let keychain = FakeKeychain()
        let backups = EnvironmentBackupStore(root: temp.root, keychain: keychain, keychainService: "test backup keys")
        let oldest = try await backups.create(environment: environment, version: nil)
        for _ in 0..<2 { _ = try await backups.create(environment: environment, version: nil) }

        let descriptor = KeychainDescriptor(service: "test backup keys", account: "backup.\(oldest.id.rawValue)")
        await keychain.setDeletionDenied(true, for: descriptor)
        _ = try await backups.create(environment: environment, version: nil)
        let archive = temp.path("backups", "environment")
        let retired = archive.appending(".pruning-" + oldest.id.rawValue)!
        XCTAssertFalse(FileManager.default.fileExists(atPath: archive.appending(oldest.id.rawValue)!.rawValue))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: retired.rawValue), [])
        let keyAfterFailure = try await keychain.read(descriptor)
        XCTAssertNotNil(keyAfterFailure)

        await keychain.setDeletionDenied(false, for: descriptor)
        let next = try await backups.create(environment: environment, version: nil)
        let afterRetry = try await backups.list()
        let keyAfterRetry = try await keychain.read(descriptor)
        XCTAssertEqual(afterRetry.count, 3)
        XCTAssertEqual(afterRetry.first, next)
        XCTAssertNil(keyAfterRetry)
        XCTAssertFalse(FileManager.default.fileExists(atPath: retired.rawValue))
    }
}

private struct LegacyFixture {
    let root: TemporaryRoot

    func activeInstance(_ id: String, contents: String, profile: String, folder: String? = nil) throws {
        let dataID = id + "-data"
        let activationID = id + "-active"
        let instanceFolder = folder ?? id
        try data(id: dataID, owner: id, contents: contents)
        let dataRoot = "data-generations/\(dataID)"
        _ = try root.file(dataRoot + "/dsh-home/profiles/\(profile)/cordis.patch.yml", contents: Data("model: legacy".utf8))
        _ = try root.file("instances/\(instanceFolder)/instance.json", contents: json([
            "id": id, "displayName": id, "profileName": profile,
            "currentActivationID": activationID, "autoStart": false,
            "desiredChannel": object(SourceChannel.npmDistTag(name: "preview")),
            "createdAt": 60, "updatedAt": 120,
            "dshHome": root.path("data-generations", dataID, "dsh-home").rawValue,
            "agentsHome": root.path("data-generations", dataID, "agents-home").rawValue,
        ]))
        var activation: [String: Any] = [
            "id": activationID, "instanceID": id, "runtimeGenerationID": "program",
            "dataGenerationID": dataID, "manifestHash": "", "createdAt": 100, "activatedAt": 120,
        ]
        activation["manifestHash"] = try StorageSupport.sha256(json(["activation": activation]))
        _ = try root.file("activations/\(activationID)/manifest.json",
                          contents: json(["schemaVersion": 1, "activation": activation, "files": []]))
        try link(root.path("instances", instanceFolder, "current"), to: "../../activations/\(activationID)")
        try link(root.path("activations", activationID, "runtime"), to: "../../generations/program")
        try link(root.path("activations", activationID, "data"), to: "../../data-generations/\(dataID)")
    }

    func data(id: String, owner: String, contents: String) throws {
        let directory = root.path("data-generations", id)
        _ = try root.file("data-generations/\(id)/dsh-home/sessions.txt", contents: Data(contents.utf8))
        try ManagedFiles.directory(directory.appending("agents-home")!, create: true)
        var record: [String: Any] = [
            "id": id, "instanceID": owner, "directory": directory.rawValue,
            "dshHome": directory.appending("dsh-home")!.rawValue,
            "agentsHome": directory.appending("agents-home")!.rawValue,
            "manifestHash": "", "state": "verified", "createdAt": 100,
        ]
        record["manifestHash"] = try StorageSupport.sha256(json(["generation": record, "files": []]))
        _ = try root.file("data-generations/\(id)/manifest.json",
                          contents: json(["schemaVersion": 1, "generation": record, "files": []]))
    }

    func program() throws -> InstalledVersion {
        let tree = "generations/program"
        let package = "node_modules/@deepseek-ai/dsh"
        let bin = package + "/dist/cli.js"
        let release = candidate(patch: 1)
        let node = try managedNode()
        let cliFile = try root.file(tree + "/prefix/" + bin, contents: Data("#!/usr/bin/env node\n".utf8))
        let pkgFile = try root.file(tree + "/prefix/" + package + "/package.json", contents: json([
            "name": release.packageName, "version": release.version.description, "bin": ["dsh": "dist/cli.js"],
        ]))
        let version = InstalledVersion(id: release.version.description, release: release, node: node,
                                       directory: root.path("generations", "program"),
                                       cliRelativePath: RelativePath("prefix/" + bin)!,
                                       installedAt: Date(timeIntervalSinceReferenceDate: 100))
        let encodedRelease: [String: Any] = [
            "prepared": ["candidate": try object(release)],
            "installKey": "historical", "generationManifestHash": "receipt",
        ]
        let encodedNode = try object(node)
        let receipt = try root.file(tree + "/install-receipt.json", contents: json([
            "schemaVersion": 1, "release": encodedRelease, "node": encodedNode,
            "cliRelativePath": bin, "createdAt": 100,
        ]))
        let fileEntries = try [
            fileEntry(receipt, path: "install-receipt.json"),
            fileEntry(cliFile, path: "prefix/" + bin),
            fileEntry(pkgFile, path: "prefix/" + package + "/package.json"),
        ]
        var generation: [String: Any] = [
            "id": "program", "directory": version.directory.rawValue, "node": encodedNode,
            "release": encodedRelease, "state": "verified", "manifestHash": "",
        ]
        let hashData = try json(["generation": generation, "files": fileEntries])
        generation["manifestHash"] = StorageSupport.sha256(hashData)
        _ = try root.file(tree + "/manifest.json", contents: json([
            "schemaVersion": 1, "generation": generation, "files": fileEntries,
        ]))
        return version
    }

    func stage(patch: Int) throws -> (version: InstalledVersion, stage: AbsolutePath) {
        let release = candidate(patch: patch)
        let id = release.version.description
        let stage = root.path("staging", id)
        _ = try root.file("staging/\(id)/cli.js", contents: Data("#!/usr/bin/env node\n".utf8))
        let version = InstalledVersion(id: id, release: release, node: try managedNode(),
                                       directory: root.path("versions", id), cliRelativePath: RelativePath("cli.js")!,
                                       installedAt: Date(timeIntervalSinceReferenceDate: Double(patch)))
        return (version, stage)
    }

    private func managedNode() throws -> NodeRuntimeIdentity {
        let directory = root.path("node", "test")
        _ = try root.file("node/test/bin/node", contents: Data("#!/bin/sh\nexit 0\n".utf8))
        guard chmod(directory.appending(relative: RelativePath("bin/node")!).rawValue, 0o700) == 0 else {
            throw CocoaError(.fileWriteNoPermission)
        }
        return NodeRuntimeIdentity(id: "node", version: SemanticVersion("24.0.0")!, abi: "137", os: "macos", arch: "arm64",
                                   downloadURL: URL(string: "https://nodejs.org/dist/archive")!, sha256: String(repeating: "a", count: 64),
                                   signatureStatus: .httpsAndSha256Only, directory: directory)
    }

    private func candidate(patch: Int) -> RegistryCandidate {
        let version = SemanticVersion(major: 1, minor: 0, patch: patch)
        let date = Date(timeIntervalSinceReferenceDate: 100)
        return RegistryCandidate(packageName: "@deepseek-ai/dsh", channel: .npmDistTag(name: "alpha"), version: version,
                                 registry: RegistryProvenance(packumentURL: URL(string: "https://registry.npmjs.org/@deepseek-ai%2Fdsh")!,
                                                               tarballURL: URL(string: "https://registry.npmjs.org/@deepseek-ai/dsh/-/dsh-\(version).tgz")!,
                                                               integrity: "sha512-test", shasum: String(repeating: "b", count: 40),
                                                               fetchedAt: date, source: .official),
                                 engines: EngineRequirements(nodeRange: ">=22"),
                                 platform: PlatformRequirements(os: "darwin", architectures: ["arm64"]),
                                 declaredFamilyVersion: nil, resolvedAt: date)
    }

    private func fileEntry(_ url: URL, path: String) throws -> [String: Any] {
        let data = try Data(contentsOf: url)
        return ["path": path, "sha256": StorageSupport.sha256(data), "size": data.count,
                "mode": try StorageSupport.permissions(url)]
    }

    private func link(_ path: AbsolutePath, to target: String) throws {
        try FileManager.default.createSymbolicLink(atPath: path.rawValue, withDestinationPath: target)
    }

    private func json(_ value: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
    }

    private func object<Value: Encodable>(_ value: Value) throws -> Any {
        try JSONSerialization.jsonObject(with: StorageSupport.jsonEncoder.encode(value))
    }
}
