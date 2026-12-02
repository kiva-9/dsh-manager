import CryptoKit
import Darwin
import Security
import MachO
import DSHManagerCore
import Foundation

public struct ManagerUpdateConfiguration: Sendable, Hashable {
    public let repository: String?
    public let feedURL: URL?

    public init(repository: String? = nil, feedURL: URL? = nil) {
        let name = repository?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.repository = name?.isEmpty == false ? name : nil
        self.feedURL = feedURL?.absoluteString.isEmpty == false ? feedURL : nil
    }

    public static var fromBundle: ManagerUpdateConfiguration {
        let info = Bundle.main.infoDictionary ?? [:]
        let repository = (info["DSHManagerGitHubRepository"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let feedString = (info["DSHManagerUpdateFeedURL"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return ManagerUpdateConfiguration(repository: repository?.isEmpty == false ? repository : nil,
                                          feedURL: feedString.flatMap { $0.isEmpty ? nil : URL(string: $0) })
    }

    public var isConfigured: Bool {
        (repository?.isEmpty == false) || feedURL != nil
    }
}

public actor ManagerUpdateService: ManagerUpdateServicing {
    private let stateRoot: AbsolutePath
    private let configuration: ManagerUpdateConfiguration
    private let currentBundleURL: URL
    private let bundledVersion: SemanticVersion?
    private let expectedBundleIdentifier: String?
    private let allowsFileURLs: Bool
    private let session: URLSession
    private let now: @Sendable () -> Date
    private let fileManager: FileManager

    public init(stateRoot: AbsolutePath,
                configuration: ManagerUpdateConfiguration = .fromBundle,
                currentBundleURL: URL = Bundle.main.bundleURL,
                currentVersion: SemanticVersion? = nil,
                expectedBundleIdentifier: String? = nil,
                allowsFileURLs: Bool = false,
                session: URLSession = .shared,
                now: @escaping @Sendable () -> Date = Date.init) {
        self.stateRoot = stateRoot
        self.configuration = configuration
        self.currentBundleURL = currentBundleURL
        self.bundledVersion = currentVersion ?? SemanticVersion((Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "")
        self.expectedBundleIdentifier = expectedBundleIdentifier ?? Bundle.main.bundleIdentifier
        self.allowsFileURLs = allowsFileURLs
        self.session = session
        self.now = now
        self.fileManager = .default
    }

    public nonisolated func currentVersion() -> SemanticVersion? { bundledVersion }

    public func check(forceRefresh: Bool) async throws -> ManagerUpdateCheckResult {
        guard configuration.isConfigured else {
            throw ManagerUpdateFailure(code: "manager_update.not_configured",
                                       message: "Manager 更新源未配置。请在构建时设置 GitHub 仓库或更新 feed URL。",
                                       isRetryable: false)
        }
        let release: ManagerRelease
        if let feedURL = configuration.feedURL {
            release = try await fetchFeedRelease(feedURL)
        } else if let repository = configuration.repository {
            release = try await fetchGitHubRelease(repository: repository)
        } else {
            throw ManagerUpdateFailure(code: "manager_update.not_configured",
                                       message: "Manager 更新源未配置。",
                                       isRetryable: false)
        }
        try validateRelease(release)
        guard let current = bundledVersion else {
            throw ManagerUpdateFailure(code: "manager_update.current_version_missing",
                                       message: "无法读取当前 Manager 版本，未执行更新比较。",
                                       isRetryable: false)
        }
        guard release.version > current else { return .upToDate }
        return .available(release)
    }

    public func download(_ release: ManagerRelease) async throws -> ManagerUpdateStaged {
        try validateRelease(release)
        let data = try await fetchData(release.assetURL, headers: ["Accept": "application/octet-stream"], maximumBytes: 256 * 1024 * 1024)
        try verifyArchive(data, release: release)
        let downloads = stateRoot.appending("downloads")!
        try ensurePrivateDirectory(downloads)
        let directory = downloads.url.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try createDirectory(directory)
        do {
            let archive = directory.appendingPathComponent("ManagerUpdate.zip")
            try data.write(to: archive, options: .atomic)
            let app = try ManagerUpdateArchive.extract(data, to: directory)
            try validateUpdate(at: app, release: release)
            return ManagerUpdateStaged(release: release, archiveURL: archive, appURL: app, verifiedAt: now())
        } catch {
            try? fileManager.removeItem(at: directory)
            throw error
        }
    }

    public func install(_ staged: ManagerUpdateStaged) async throws -> ManagerUpdateInstallResult {
        let release = staged.release
        try validateRelease(release)
        let directory = staged.archiveURL.deletingLastPathComponent().standardizedFileURL
        let downloads = stateRoot.url.appendingPathComponent("downloads").standardizedFileURL
        guard staged.archiveURL.isFileURL, staged.appURL.isFileURL,
              directory.deletingLastPathComponent().path == downloads.path,
              UUID(uuidString: directory.lastPathComponent) != nil,
              staged.archiveURL.lastPathComponent == "ManagerUpdate.zip",
              staged.appURL.standardizedFileURL.path == directory.appendingPathComponent("DSHManager.app").path,
              [stateRoot.url, downloads, directory].allSatisfy({ isFile($0, type: S_IFDIR) }),
              isFile(staged.archiveURL, type: S_IFREG) else {
            throw failure("invalid_staging", "更新文件不属于此 Manager 的暂存目录。")
        }
        let lock = open(stateRoot.url.appendingPathComponent("install.lock").path,
                        O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard lock >= 0 else { throw failure("lock_failed", "无法访问 Manager 更新锁。") }
        defer { close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            throw failure("install_in_progress", "另一个 Manager 正在安装更新。")
        }
        let data = try readBoundedFile(staged.archiveURL, maximumBytes: 256 * 1024 * 1024)
        try verifyArchive(data, release: release)
        try validateUpdate(at: staged.appURL, release: release)

        // A fresh extraction binds the installed bytes to the verified archive.
        // Put it beside the installed app so the exchange is on the same volume.
        let transaction = UUID().uuidString
        let sibling = currentBundleURL.deletingLastPathComponent()
            .appendingPathComponent(".dsh-manager-update-" + transaction, isDirectory: true)
        try createDirectory(sibling)
        defer { try? fileManager.removeItem(at: sibling) }
        let candidate = try ManagerUpdateArchive.extract(data, to: sibling)
        try validateUpdate(at: candidate, release: release)

        let backups = stateRoot.appending("backups")!
        try ensurePrivateDirectory(backups)
        let backup = backups.url.appendingPathComponent("DSHManager-" + transaction + ".app")
        do {
            try fileManager.copyItem(at: currentBundleURL, to: backup)
            try verifySignature(at: backup)
        } catch {
            try? fileManager.removeItem(at: backup)
            throw error
        }
        guard renamex_np(candidate.path, currentBundleURL.path, UInt32(RENAME_SWAP)) == 0 else {
            try? fileManager.removeItem(at: backup)
            throw failure("replace_failed", "系统无法原子替换 Manager 应用，请检查安装目录的权限。")
        }
        do {
            try writeReceipt(staged: staged, backupURL: backup)
        } catch {
            guard renamex_np(candidate.path, currentBundleURL.path, UInt32(RENAME_SWAP)) == 0 else {
                throw failure("recovery_required", "Manager 已替换，更新收据写入和自动还原失败。旧版本保存在备份目录。")
            }
            throw error
        }
        try? fileManager.removeItem(at: directory)
        return ManagerUpdateInstallResult(appURL: currentBundleURL, backupAppURL: backup,
                                          installedAt: now(), requiresRelaunch: true)
    }

    private func fetchGitHubRelease(repository: String) async throws -> ManagerRelease {
        let parts = repository.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, parts.allSatisfy({ Self.isIdentifier(String($0)) }) else {
            throw ManagerUpdateFailure(code: "manager_update.invalid_repository",
                                       message: "Manager GitHub 仓库必须使用 owner/name 格式。",
                                       isRetryable: false)
        }
        let url = URL(string: "https://api.github.com/repos/\(parts[0])/\(parts[1])/releases/latest")!
        let data = try await fetchData(url, headers: ["Accept": "application/vnd.github+json",
                                                       "X-GitHub-Api-Version": "2022-11-28",
                                                       "User-Agent": "DSH-Manager-Updater"])
        let response = try Self.makeDecoder().decode(GitHubRelease.self, from: data)
        guard let version = SemanticVersion(response.tagName.hasPrefix("v") ? String(response.tagName.dropFirst()) : response.tagName) else {
            throw ManagerUpdateFailure(code: "manager_update.invalid_version",
                                       message: "Manager 发布标签不是有效语义版本。",
                                       isRetryable: false)
        }
        let zipAssets = response.assets.filter { $0.name.lowercased().hasSuffix("arm64.zip") }
        guard zipAssets.count == 1, let asset = zipAssets.first else {
            throw ManagerUpdateFailure(code: "manager_update.asset_missing",
                                       message: "Manager 发布中没有可用的 ZIP 更新包。",
                                       isRetryable: false)
        }
        let sha256 = try await resolveSHA256(response: response, asset: asset)
        return ManagerRelease(id: response.tagName,
                              version: version,
                              build: nil,
                              assetURL: asset.browserDownloadURL,
                              sha256: sha256,
                              sizeBytes: asset.size,
                              releaseNotes: response.body ?? "",
                              publishedAt: response.publishedAt,
                              source: "GitHub Releases · \(repository)")
    }

    private func resolveSHA256(response: GitHubRelease, asset: GitHubAsset) async throws -> String {
        if let digest = asset.digest, digest.lowercased().hasPrefix("sha256:") {
            return String(digest.dropFirst(7))
        }
        let checksumAssets = response.assets.filter {
            $0.name.lowercased().contains("sha256") || $0.name.lowercased().contains("checksum")
        }
        for checksumAsset in checksumAssets {
            let data = try await fetchData(checksumAsset.browserDownloadURL,
                                           headers: ["Accept": "text/plain", "User-Agent": "DSH-Manager-Updater"])
            if let text = String(data: data, encoding: .utf8) {
                for line in text.split(whereSeparator: \.isNewline) {
                    let fields = line.split(whereSeparator: \.isWhitespace)
                    guard fields.count >= 2 else { continue }
                    let candidateHash = fields[0].replacingOccurrences(of: "*", with: "")
                    let fileName = fields.last!.replacingOccurrences(of: "*", with: "")
                    if fileName == asset.name {
                        return candidateHash
                    }
                }
            }
        }
        throw ManagerUpdateFailure(code: "manager_update.checksum_missing",
                                   message: "Manager 发布缺少 ZIP 的 SHA-256 校验值，已拒绝安装。",
                                   isRetryable: false)
    }

    private func fetchFeedRelease(_ feedURL: URL) async throws -> ManagerRelease {
        let data = try await fetchData(feedURL, headers: ["Accept": "application/json", "User-Agent": "DSH-Manager-Updater"])
        let feed = try Self.makeDecoder().decode(ManagerFeed.self, from: data)
        guard let version = SemanticVersion(feed.version),
              let assetURL = URL(string: feed.url),
              feed.sha256.count == 64,
              feed.sha256.allSatisfy({ $0.isHexDigit }) else {
            throw ManagerUpdateFailure(code: "manager_update.invalid_feed",
                                       message: "Manager 更新 feed 格式或校验值无效。",
                                       isRetryable: false)
        }
        return ManagerRelease(id: feed.id ?? feed.version,
                              version: version,
                              build: feed.build,
                              assetURL: assetURL,
                              sha256: feed.sha256,
                              sizeBytes: feed.sizeBytes ?? 0,
                              releaseNotes: feed.notes ?? "",
                              publishedAt: feed.publishedAt,
                              source: "Manager update feed")
    }

    private func fetchData(_ url: URL, headers: [String: String], maximumBytes: Int = 2 * 1024 * 1024) async throws -> Data {
        if url.isFileURL && allowsFileURLs { return try readBoundedFile(url, maximumBytes: maximumBytes) }
        guard Self.isHTTPS(url) else { throw failure("invalid_transport", "Manager 更新仅接受 HTTPS。") }
        var request = URLRequest(url: url)
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        request.timeoutInterval = 60
        let (temporary, response) = try await session.download(for: request, delegate: HTTPSDownload(maximumBytes: maximumBytes))
        defer { try? fileManager.removeItem(at: temporary) }
        guard let http = response as? HTTPURLResponse, let finalURL = response.url, Self.isHTTPS(finalURL),
              (200..<300).contains(http.statusCode) else {
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw ManagerUpdateFailure(code: "manager_update.http_\(status)", message: "Manager 更新服务器返回 HTTP \(status)。",
                                       isRetryable: status >= 500 || status == 429)
        }
        return try readBoundedFile(temporary, maximumBytes: maximumBytes)
    }

    fileprivate nonisolated static func isHTTPS(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host?.isEmpty == false && url.user == nil && url.password == nil
    }

    private static func isIdentifier(_ value: String) -> Bool {
        (1...200).contains(value.utf8.count) && value != "." && value != ".." &&
            value.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) ||
                (97...122).contains($0) || [45, 46, 95, 43].contains($0) }
    }

    private func validateRelease(_ release: ManagerRelease) throws {
        guard Self.isIdentifier(release.id),
              Self.isHTTPS(release.assetURL) || (allowsFileURLs && release.assetURL.isFileURL),
              (0...256 * 1024 * 1024).contains(release.sizeBytes),
              release.sha256.utf8.count == 64,
              release.sha256.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) else {
            throw failure("invalid_release", "Manager 发布标识、下载 URL、大小或 SHA-256 无效。")
        }
    }

    private func readBoundedFile(_ url: URL, maximumBytes: Int) throws -> Data {
        let size = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard size.isRegularFile == true, let length = size.fileSize, length <= maximumBytes else {
            throw failure("size_limit", "Manager 更新文件大小或类型无效。")
        }
        return try Data(contentsOf: url)
    }

    private func verifyArchive(_ data: Data, release: ManagerRelease) throws {
        guard release.sizeBytes == 0 || release.sizeBytes == Int64(data.count) else {
            throw failure("size_mismatch", "更新包大小与发布清单不一致。")
        }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard digest == release.sha256.lowercased() else {
            throw failure("sha256_mismatch", "更新包 SHA-256 与发布清单不一致。")
        }
    }

    private func validateUpdate(at url: URL, release: ManagerRelease) throws {
        let installed = try bundleInfo(currentBundleURL)
        let candidate = try bundleInfo(url)
        guard let oldVersion = (installed["CFBundleShortVersionString"] as? String).flatMap(SemanticVersion.init),
              release.version > oldVersion,
              candidate["CFBundleShortVersionString"] as? String == release.version.description,
              release.build == nil || candidate["CFBundleVersion"] as? String == release.build else {
            throw failure("version_mismatch", "更新包的版本或构建号与发布记录不符，或已安装相同或更新的版本。")
        }
        let current = try verifySignature(at: currentBundleURL)
        let update = try verifySignature(at: url)
        if !current.isAdHoc {
            var requirement: SecRequirement?
            guard !update.isAdHoc, current.team == update.team,
                  SecCodeCopyDesignatedRequirement(current.code, [], &requirement) == errSecSuccess,
                  let requirement, SecStaticCodeCheckValidity(update.code, signatureFlags, requirement) == errSecSuccess else {
                throw failure("signer_mismatch", "更新包与已安装 Manager 的签名主体不一致。")
            }
        }
    }

    private func bundleInfo(_ url: URL) throws -> [String: Any] {
        let executable = url.appendingPathComponent("Contents/MacOS/DSHManager")
        let helper = url.appendingPathComponent("Contents/Helpers/DSHNodeHelper")
        guard isFile(url, type: S_IFDIR),
              let info = try PropertyListSerialization.propertyList(from: Data(contentsOf: url.appendingPathComponent("Contents/Info.plist")),
                                                                     options: [], format: nil) as? [String: Any],
              let expectedBundleIdentifier, info["CFBundleIdentifier"] as? String == expectedBundleIdentifier,
              info["CFBundlePackageType"] as? String == "APPL", info["CFBundleExecutable"] as? String == "DSHManager",
              try [executable, helper].allSatisfy({ try isManagerExecutable($0) }) else {
            throw failure("invalid_app", "应用标识、类型或 Manager/helper 可执行文件不正确。")
        }
        return info
    }

    private func isManagerExecutable(_ url: URL) throws -> Bool {
        guard isFile(url, type: S_IFREG), fileManager.isExecutableFile(atPath: url.path) else { return false }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let size = MemoryLayout<mach_header_64>.size
        guard let data = try file.read(upToCount: size), data.count == size else { return false }
        let header = data.withUnsafeBytes { $0.loadUnaligned(as: mach_header_64.self) }
        return header.magic == MH_MAGIC_64 && header.cputype == CPU_TYPE_ARM64 && header.filetype == MH_EXECUTE
    }

    private var signatureFlags: SecCSFlags {
        SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSCheckNestedCode)
    }

    @discardableResult
    private func verifySignature(at url: URL) throws -> (code: SecStaticCode, team: String?, isAdHoc: Bool) {
        var code: SecStaticCode?
        var info: CFDictionary?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, signatureFlags, nil) == errSecSuccess,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let info = info as? [String: Any], let flags = info[kSecCodeInfoFlags as String] as? NSNumber else {
            throw failure("invalid_signature", "Manager 应用签名或封装内容未通过 macOS 完整性校验。")
        }
        return (code, info[kSecCodeInfoTeamIdentifier as String] as? String, SecCodeSignatureFlags(rawValue: flags.uint32Value).contains(.adhoc))
    }

    private func isFile(_ url: URL, type: mode_t) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == type
    }

    private func createDirectory(_ url: URL) throws {
        guard mkdir(url.path, 0o700) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    private func ensurePrivateDirectory(_ path: AbsolutePath) throws {
        for directory in [stateRoot, path] {
            try fileManager.createDirectory(at: directory.url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            guard isFile(directory.url, type: S_IFDIR) else { throw failure("invalid_directory", "更新目录无效。") }
            try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.rawValue)
        }
    }

    private func failure(_ code: String, _ message: String) -> ManagerUpdateFailure {
        ManagerUpdateFailure(code: "manager_update." + code, message: message, isRetryable: false)
    }

    private func writeReceipt(staged: ManagerUpdateStaged, backupURL: URL?) throws {
        struct Receipt: Codable { let version: String; let installedAt: Date; let appURL: String; let backupAppURL: String? }
        let receipt = Receipt(version: staged.release.version.description,
                              installedAt: now(),
                              appURL: currentBundleURL.path,
                              backupAppURL: backupURL?.path)
        let url = stateRoot.appending("manager-update-receipt.json")!.url
        let data = try JSONEncoder().encode(receipt)
        try data.write(to: url, options: .atomic)
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

private struct GitHubRelease: Decodable {
    let tagName: String
    let body: String?
    let publishedAt: Date
    let assets: [GitHubAsset]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case body
        case publishedAt = "published_at"
        case assets
    }
}

private struct GitHubAsset: Decodable {
    let name: String
    let size: Int64
    let browserDownloadURL: URL
    let digest: String?

    enum CodingKeys: String, CodingKey {
        case name
        case size
        case browserDownloadURL = "browser_download_url"
        case digest
    }
}

private struct ManagerFeed: Decodable {
    let id: String?
    let version: String
    let build: String?
    let url: String
    let sha256: String
    let sizeBytes: Int64?
    let notes: String?
    let publishedAt: Date

    enum CodingKeys: String, CodingKey {
        case id, version, build, url, sha256, notes
        case sizeBytes = "sizeBytes"
        case publishedAt = "publishedAt"
    }
}

private extension ManagerUpdateService {
    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

private final class HTTPSDownload: NSObject, URLSessionDownloadDelegate {
    let maximumBytes: Int64

    init(maximumBytes: Int) {
        self.maximumBytes = Int64(maximumBytes)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesWritten > maximumBytes || totalBytesExpectedToWrite > maximumBytes { downloadTask.cancel() }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}


    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(request.url.map(ManagerUpdateService.isHTTPS) == true ? request : nil)
    }
}
