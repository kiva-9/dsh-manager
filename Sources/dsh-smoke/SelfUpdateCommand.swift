import DSHManagerCore
import DSHManagerPlatform
import Foundation

func runSelfUpdate(options: CLIOptions, writer: JSONLWriter) async -> Int32 {
    do {
        let root = try TemporaryRoot(explicitPath: options.value("root"), keepRoot: options.flag("keep-root"))
        defer { root.cleanup() }
        let currentApp = root.url.appendingPathComponent("current/DSHManager.app")
        let newApp = root.url.appendingPathComponent("candidate/DSHManager.app")
        let canary = root.url.appendingPathComponent("dsh-data-canary.txt")
        let syntheticMain = root.url.appendingPathComponent("self-update-main.c")
        let syntheticBinary = root.url.appendingPathComponent("self-update-main")
        try Data("int main(void) { return 0; }\n".utf8).write(to: syntheticMain)
        try runCapturedProcess("/usr/bin/xcrun", arguments: ["clang", "-arch", "arm64", syntheticMain.path, "-o", syntheticBinary.path])
        try createFakeApp(binary: syntheticBinary, at: currentApp, version: "1.0.0", bundleIdentifier: "com.dshmanager.selftest")
        try createFakeApp(binary: syntheticBinary, at: newApp, version: "2.0.0", bundleIdentifier: "com.dshmanager.selftest")
        try Data("unchanged-dsh-data".utf8).write(to: canary)
        let canaryBefore = try FileHasher.sha256(canary)

        let zip = root.url.appendingPathComponent("DSHManager-2.0.0-arm64.zip")
        try runCapturedProcess("/usr/bin/ditto", arguments: ["-c", "-k", "--sequesterRsrc", "--keepParent", newApp.path, zip.path])
        let zipHash = try FileHasher.sha256(zip)
        let feedURL = root.url.appendingPathComponent("manager-feed.json")
        let feed: [String: Any] = [
            "version": "2.0.0",
            "build": "2",
            "url": zip.absoluteString,
            "sha256": zipHash,
            "sizeBytes": try FileManager.default.attributesOfItem(atPath: zip.path)[.size] as? Int64 ?? 0,
            "notes": "Synthetic self-update fixture",
            "publishedAt": "2026-01-01T00:00:00Z"
        ]
        let feedData = try JSONSerialization.data(withJSONObject: feed, options: [.sortedKeys])
        try feedData.write(to: feedURL)

        let emptyFeed = ManagerUpdateConfiguration(repository: "example/manager", feedURL: URL(string: ""))
        guard emptyFeed.repository != nil, emptyFeed.feedURL == nil else {
            throw SmokeError("self_update.empty_feed", "An empty feed URL shadowed the GitHub configuration.")
        }
        let service = ManagerUpdateService(
            stateRoot: root.path.appending("manager-updates")!,
            configuration: ManagerUpdateConfiguration(feedURL: feedURL),
            currentBundleURL: currentApp,
            currentVersion: SemanticVersion(major: 1, minor: 0, patch: 0),
            expectedBundleIdentifier: "com.dshmanager.selftest",
            allowsFileURLs: true)
        guard case .available(let release) = try await service.check(forceRefresh: true) else {
            throw SmokeError("self_update.no_release", "The synthetic feed did not produce an available release.")
        }
        func expectRejection(_ code: String, operation: () async throws -> Void) async throws {
            do {
                try await operation()
            } catch let error as ManagerUpdateFailure where error.code == "manager_update." + code {
                return
            }
            throw SmokeError("self_update.negative_failed", "The negative self-update check unexpectedly succeeded: " + code)
        }
        func replaceFeed(_ replacements: [String: Any]) throws {
            try JSONSerialization.data(withJSONObject: feed.merging(replacements) { _, new in new }, options: [.sortedKeys])
                .write(to: feedURL, options: .atomic)
        }
        try replaceFeed(["id": "invalid/path"])
        try await expectRejection("invalid_release") { _ = try await service.check(forceRefresh: true) }
        try replaceFeed(["url": "http://localhost/Manager.zip"])
        try await expectRejection("invalid_release") { _ = try await service.check(forceRefresh: true) }
        try replaceFeed(["version": "2.0.1"])
        if case .available(let wrongVersion) = try await service.check(forceRefresh: true) {
            try await expectRejection("version_mismatch") { _ = try await service.download(wrongVersion) }
        } else {
            throw SmokeError("self_update.no_release", "Version-mismatch fixture did not produce a release.")
        }
        let unrelatedZIP = root.url.appendingPathComponent("unrelated.zip")
        try runCapturedProcess("/usr/bin/ditto", arguments: ["-c", "-k", "--keepParent", canary.path, unrelatedZIP.path])
        try replaceFeed(["url": unrelatedZIP.absoluteString, "sha256": try FileHasher.sha256(unrelatedZIP), "sizeBytes": 0])
        if case .available(let unrelated) = try await service.check(forceRefresh: true) {
            try await expectRejection("invalid_archive") { _ = try await service.download(unrelated) }
        } else {
            throw SmokeError("self_update.no_release", "Non-app ZIP fixture did not produce a release.")
        }
        try replaceFeed([:])

        let staged = try await service.download(release)
        let storedArchive = try Data(contentsOf: staged.archiveURL)
        var changedArchive = storedArchive
        changedArchive[changedArchive.startIndex] ^= 1
        try changedArchive.write(to: staged.archiveURL)
        try await expectRejection("sha256_mismatch") { _ = try await service.install(staged) }
        try storedArchive.write(to: staged.archiveURL)
        let resource = staged.appURL.appendingPathComponent("Contents/Resources/marker.txt")
        let originalResource = try Data(contentsOf: resource)
        try Data("changed".utf8).write(to: resource)
        try await expectRejection("invalid_signature") { _ = try await service.install(staged) }
        try originalResource.write(to: resource)
        let receipt = root.url.appendingPathComponent("manager-updates/manager-update-receipt.json")
        try FileManager.default.createDirectory(at: receipt, withIntermediateDirectories: false)
        do {
            _ = try await service.install(staged)
            throw SmokeError("self_update.negative_failed", "The receipt write should have failed.")
        } catch is CocoaError {
            let restored = try String(contentsOf: currentApp.appendingPathComponent("Contents/Resources/marker.txt"), encoding: .utf8)
            guard restored == "1.0.0" else { throw SmokeError("self_update.rollback_failed", "Previous Manager was not restored.") }
        }
        try FileManager.default.removeItem(at: receipt)
        let result = try await service.install(staged)
        let installedInfo = try PropertyListSerialization.propertyList(from: Data(contentsOf: result.appURL.appendingPathComponent("Contents/Info.plist")), options: [], format: nil) as? [String: Any]
        guard installedInfo?["CFBundleShortVersionString"] as? String == "2.0.0",
              result.requiresRelaunch,
              let backupURL = result.backupAppURL,
              try String(contentsOf: backupURL.appendingPathComponent("Contents/Resources/marker.txt"), encoding: .utf8) == "1.0.0",
              try String(contentsOf: result.appURL.appendingPathComponent("Contents/Resources/marker.txt"), encoding: .utf8) == "2.0.0",
              try FileHasher.sha256(canary) == canaryBefore else {
            throw SmokeError("self_update.verification_failed", "The synthetic update did not preserve DSH data or replace the app correctly.")
        }
        writer.emit(SelfUpdateResult(status: "PASS",
                                     previousVersion: "1.0.0",
                                     installedVersion: release.version.description,
                                     sha256Verified: true,
                                     negativeChecks: ["invalid release ID", "HTTP asset", "bundle version", "non-app ZIP", "archive hash", "bundle signature", "receipt rollback"],
                                     backupCreated: result.backupAppURL != nil,
                                     dshDataUnchanged: true,
                                     mutationPerformed: true), event: "self-update-result", testId: "T30")
        return 0
    } catch {
        writer.emit(error: error)
        return (error as? SmokeError)?.exitCode ?? 1
    }
}

private func createFakeApp(binary: URL, at url: URL, version: String, bundleIdentifier: String) throws {
    let macOS = url.appendingPathComponent("Contents/MacOS")
    try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
    let executable = macOS.appendingPathComponent("DSHManager")
    try FileManager.default.copyItem(at: binary, to: executable)
    let helper = url.appendingPathComponent("Contents/Helpers/DSHNodeHelper")
    try FileManager.default.createDirectory(at: helper.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.copyItem(at: binary, to: helper)
    try runCapturedProcess("/usr/bin/codesign", arguments: ["--force", "--sign", "-", helper.path])
    let marker = url.appendingPathComponent("Contents/Resources/marker.txt")
    try FileManager.default.createDirectory(at: marker.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(version.utf8).write(to: marker)
    let info: [String: Any] = [
        "CFBundleIdentifier": bundleIdentifier,
        "CFBundleExecutable": "DSHManager",
        "CFBundleShortVersionString": version,
        "CFBundleVersion": String(version.prefix(while: { $0 != "." })),
        "CFBundlePackageType": "APPL"
    ]
    let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
    try data.write(to: url.appendingPathComponent("Contents/Info.plist"))
    try runCapturedProcess("/usr/bin/codesign", arguments: ["--force", "--sign", "-", url.path])
}

private func runCapturedProcess(_ executable: String, arguments: [String]) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        throw SmokeError("self_update.process_failed", "A synthetic update helper process failed.")
    }
}

private struct SelfUpdateResult: Encodable {
    let status: String
    let previousVersion: String
    let installedVersion: String
    let sha256Verified: Bool
    let negativeChecks: [String]
    let backupCreated: Bool
    let dshDataUnchanged: Bool
    let mutationPerformed: Bool
}
