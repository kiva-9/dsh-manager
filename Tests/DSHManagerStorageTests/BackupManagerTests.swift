import Foundation
import XCTest
import DSHManagerCore
@testable import DSHManagerStorage

final class BackupManagerTests: XCTestCase {
    private func makeManager(_ temporary: TemporaryRoot,
                             keychain: FakeKeychain?) -> BackupManager {
        let instances = InstanceStore(root: temporary.root)
        let generations = GenerationStore(root: temporary.root, instanceStore: instances)
        let cloner = DataGenerationCloner(root: temporary.root, generationStore: generations)
        return BackupManager(root: temporary.root,
                             instanceStore: instances,
                             generationStore: generations,
                             cloner: cloner,
                             keychain: keychain)
    }

    private func makeInstance(_ temporary: TemporaryRoot) async throws -> (InstanceStore, Instance) {
        let instances = InstanceStore(root: temporary.root)
        let draft = Fixtures.draft(root: temporary.root)
        try FileManager.default.createDirectory(at: draft.dshHome.url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.createDirectory(at: draft.agentsHome.url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try Data("session-data".utf8).write(to: draft.dshHome.appending("session.txt")!.url)
        let credentials = draft.dshHome.appending(".credentials.yaml")!
        try Data("secret: backup-canary".utf8).write(to: credentials.url)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: credentials.path)
        return (instances, try await instances.create(draft))
    }

    func testT27EncryptedBackupVerifyRestoreAndNoPlaintext() async throws {
        let temporary = try TemporaryRoot()
        let keychain = FakeKeychain()
        let manager = makeManager(temporary, keychain: keychain)
        let (_, instance) = try await makeInstance(temporary)
        let backup = try await manager.create(instanceID: instance.id, kind: .manual, scope: [.dshHome, .credentials])
        XCTAssertEqual(backup.state, .complete)
        XCTAssertTrue(backup.credentialsEncrypted)
        let manifest = try await manager.verify(backup.id)
        XCTAssertEqual(manifest.fileCount, 2)
        let backupDirectory = temporary.path("backups", backup.id.rawValue)
        for name in try FileManager.default.contentsOfDirectory(atPath: backupDirectory.appending("files")!.path) {
            let data = try Data(contentsOf: backupDirectory.appending("files")!.appending(name)!.url)
            XCTAssertNil(data.range(of: Data("backup-canary".utf8)))
        }
        let report = try await manager.restore(backup.id, options: RestoreOptions(targetInstanceID: instance.id, requireSmokeTest: false))
        let restored = temporary.path("data-generations", report.dataGenerationID.rawValue, "dsh-home", "session.txt")
        XCTAssertEqual(try Data(contentsOf: restored.url), Data("session-data".utf8))
        XCTAssertEqual(try Data(contentsOf: instance.dshHome.appending("session.txt")!.url), Data("session-data".utf8))
        XCTAssertNil(report.activationID)
    }

    func testRestoreFromLegacyNestedArchiveAlongsideNewBackups() async throws {
        let temporary = try TemporaryRoot()
        let keychain = FakeKeychain()
        let manager = makeManager(temporary, keychain: keychain)
        let (_, instance) = try await makeInstance(temporary)
        let old = try await manager.create(instanceID: instance.id, kind: .manual, scope: [.dshHome])
        let archive = temporary.path("backups")
        let nested = archive.appending("backups")!
        try FileManager.default.createDirectory(at: nested.url, withIntermediateDirectories: true)
        for name in [old.id.rawValue, "index.json"] {
            try FileManager.default.moveItem(at: archive.appending(name)!.url, to: nested.appending(name)!.url)
        }
        let new = try await manager.create(instanceID: instance.id, kind: .manual, scope: [.dshHome])
        let backups = try await manager.list(instanceID: instance.id)
        XCTAssertEqual(Set(backups.map(\.id)), [old.id, new.id])
        let restore = try await manager.restore(old.id, options: RestoreOptions(targetInstanceID: instance.id, requireSmokeTest: false))
        let session = temporary.path("data-generations", restore.dataGenerationID.rawValue, "dsh-home", "session.txt")
        XCTAssertEqual(try Data(contentsOf: session.url), Data("session-data".utf8))
        try await manager.delete(old.id)
        let remaining = try await manager.list(instanceID: instance.id)
        XCTAssertEqual(remaining.map(\.id), [new.id])
    }

    func testPartialDataBackupRestoresProfileAndRejectsUnsafeOptionalSources() async throws {
        let temporary = try TemporaryRoot()
        let manager = makeManager(temporary, keychain: FakeKeychain())
        let (instances, instance) = try await makeInstance(temporary)
        let profile = instance.dshHome.appending("profiles")!.appending(instance.profileName)!
        try FileManager.default.createDirectory(at: profile.url, withIntermediateDirectories: true)
        let config = Data("profile fixture".utf8)
        try config.write(to: profile.appending("config.yml")!.url)
        let backup = try await manager.create(instanceID: instance.id, kind: .manual,
                                              scope: [.profile, .credentials, .environment, .sessions, .storages, .attachments])
        let fork = try await instances.create(InstanceDraft(displayName: "Fork", profileName: "fork",
                                                              dshHome: temporary.path("fork-home"), agentsHome: temporary.path("fork-agents"),
                                                              portPolicy: .automatic, launchArguments: [], autoStart: false,
                                                              desiredChannel: instance.desiredChannel))
        let restored = try await manager.restore(backup.id, options: RestoreOptions(targetInstanceID: fork.id, requireSmokeTest: false))
        let home = temporary.path("data-generations", restored.dataGenerationID.rawValue, "dsh-home")
        XCTAssertEqual(try Data(contentsOf: home.appending("profiles")!.appending("fork")!.appending("config.yml")!.url), config)
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appending("attachments")!.path))
        let env = instance.dshHome.appending(".env")!
        try FileManager.default.createSymbolicLink(at: env.url, withDestinationURL: profile.url)
        do {
            _ = try await manager.create(instanceID: instance.id, kind: .manual, scope: [.environment])
            XCTFail("An existing symlink cannot be treated as an absent optional file")
        } catch { XCTAssertEqual(error.dshCode, "backup.source_missing") }
    }

    func testBackupCorruptionAndWrongKeyFailClosed() async throws {
        let temporary = try TemporaryRoot()
        let keychain = FakeKeychain()
        let manager = makeManager(temporary, keychain: keychain)
        let (_, instance) = try await makeInstance(temporary)
        let backup = try await manager.create(instanceID: instance.id, kind: .manual, scope: [.dshHome])
        let directory = temporary.path("backups", backup.id.rawValue)
        let firstFile = directory.appending("files")!.appending("0.bin")!
        var corrupted = try Data(contentsOf: firstFile.url)
        corrupted[corrupted.count - 1] ^= 0xFF
        try corrupted.write(to: firstFile.url)
        do {
            _ = try await manager.verify(backup.id)
            XCTFail("Corrupt backup must fail verification")
        } catch {}

        let second = try await manager.create(instanceID: instance.id, kind: .manual, scope: [.dshHome])
        let envelope = try StorageSupport.jsonDecoder.decode(BackupEnvelope.self,
                                                              from: Data(contentsOf: temporary.path("backups", second.id.rawValue, "manifest.json").url))
        await keychain.replace(Data(repeating: 0, count: 32), for: envelope.keychain)
        do {
            _ = try await manager.verify(second.id)
            XCTFail("Wrong key must fail verification")
        } catch {}
    }

    func testMissingKeychainFailsExplicitly() async throws {
        let temporary = try TemporaryRoot()
        let manager = makeManager(temporary, keychain: nil)
        let (_, instance) = try await makeInstance(temporary)
        do {
            _ = try await manager.create(instanceID: instance.id, kind: .manual, scope: [.dshHome])
            XCTFail("Missing keychain must fail")
        } catch {
            XCTAssertEqual(error.dshCode, "backup.key_unavailable")
        }
    }
}
