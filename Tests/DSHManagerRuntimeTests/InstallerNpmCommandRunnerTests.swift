import DSHManagerCore
import Foundation
import XCTest
@testable import DSHManagerRuntime

final class NpmCommandRunnerTests: XCTestCase {
    func testCommandUsesArrayArgvAndIsolatedEnvironment() async throws {
        let root = try RegistryTemporaryRoot()
        let node = try fixtureNode(in: root, script: """
        #!/bin/sh
        printf 'ARG=%s\n' "$@"
        printf 'HOME=%s\n' "$HOME"
        printf 'USERCONFIG=%s\n' "$NPM_CONFIG_USERCONFIG"
        printf 'CACHE=%s\n' "$NPM_CONFIG_CACHE"
        printf 'PREFIX=%s\n' "$NPM_CONFIG_PREFIX"
        printf 'SECRET=%s\n' "${SECRET-unset}"
        """)
        let npmCLI = root.url.appendingPathComponent("npm-cli.js")
        try Data().write(to: npmCLI)
        let workspace = try NpmWorkspace(root: AbsolutePath(validating: root.url.appendingPathComponent("workspace").path)!)
        let injected = "; touch \(root.url.appendingPathComponent("shell-ran").path)"
        let installArguments = OfficialNpmInstaller.npmArguments(for: try XCTUnwrap(SemanticVersion("1.2.3")))
        let command = try workspace.command(node: node,
                                            npmCLI: npmCLI,
                                            arguments: installArguments + [injected],
                                            workingDirectory: workspace.root)
        XCTAssertEqual(command.executableURL, node.directory.url.appendingPathComponent("bin/node"))
        XCTAssertEqual(command.arguments, [npmCLI.path, "install", "--ignore-scripts", "--save-exact", "--omit=dev",
                                           "--include=optional", "--registry", "https://registry.npmjs.org",
                                           "@deepseek-ai/dsh@1.2.3", injected])
        XCTAssertNil(command.environment["SECRET"])
        XCTAssertEqual(command.environment["NPM_CONFIG_USERCONFIG"], workspace.userConfig.rawValue)
        XCTAssertEqual(command.environment["NPM_CONFIG_CACHE"], workspace.cache.rawValue)
        XCTAssertEqual(command.environment["NPM_CONFIG_PREFIX"], workspace.prefix.rawValue)

        let result = try await NpmCommandRunner().run(command)
        XCTAssertTrue(result.succeeded, result.stderr)
        XCTAssertTrue(result.stdout.contains("ARG=\(npmCLI.path)"))
        XCTAssertTrue(result.stdout.contains("ARG=--ignore-scripts\n"))
        XCTAssertTrue(result.stdout.contains("ARG=\(injected)"))
        XCTAssertTrue(result.stdout.contains("HOME=\(workspace.home.rawValue)"))
        XCTAssertTrue(result.stdout.contains("SECRET=unset"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.url.appendingPathComponent("shell-ran").path))
    }

    func testNonzeroExitThrowsStableInstallError() async throws {
        let root = try RegistryTemporaryRoot()
        let node = try fixtureNode(in: root, script: "#!/bin/sh\nexit 7\n")
        let npmCLI = root.url.appendingPathComponent("npm-cli.js")
        try Data().write(to: npmCLI)
        let workspace = try NpmWorkspace(root: AbsolutePath(validating: root.url.appendingPathComponent("workspace").path)!)
        let command = try workspace.command(node: node, npmCLI: npmCLI, arguments: ["ci"], workingDirectory: workspace.root)
        do {
            _ = try await NpmCommandRunner().runChecked(command)
            XCTFail("Nonzero npm exit must fail")
        } catch {
            XCTAssertEqual((error as? InstallError)?.code, "install.command_failed")
        }
    }

    private func fixtureNode(in root: RegistryTemporaryRoot, script: String) throws -> NodeRuntimeIdentity {
        let directory = root.path.appending("node")!
        let bin = directory.url.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let executable = bin.appendingPathComponent("node")
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        return NodeRuntimeIdentity(id: NodeRuntimeID("node-fixture"), version: SemanticVersion("24.0.0")!, abi: "137",
                                   os: "macos", arch: "arm64", downloadURL: URL(string: "https://nodejs.org/fixture")!,
                                   sha256: String(repeating: "a", count: 64), signatureStatus: .adHocSigned,
                                   directory: directory)
    }
}
