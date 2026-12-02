import DSHManagerCore
import Foundation
import XCTest
@testable import DSHManagerRuntime

final class NpmCommandRunnerTests: XCTestCase {
    func testCommandUsesArrayArgvAndIsolatedEnvironment() async throws {
        let root = try InstallerTemporaryRoot()
        let node = try InstallerFixtures.node(in: root, script: """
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
        let command = try workspace.command(node: node,
                                            npmCLI: npmCLI,
                                            arguments: ["install", "--package-lock-only", "--ignore-scripts", "@deepseek-ai/dsh@1.2.3", injected],
                                            workingDirectory: workspace.root)
        XCTAssertEqual(command.executableURL, node.directory.url.appendingPathComponent("bin/node"))
        XCTAssertEqual(command.arguments, [npmCLI.path, "install", "--package-lock-only", "--ignore-scripts", "@deepseek-ai/dsh@1.2.3", injected])
        XCTAssertNil(command.environment["SECRET"])
        XCTAssertEqual(command.environment["NPM_CONFIG_USERCONFIG"], workspace.userConfig.rawValue)
        XCTAssertEqual(command.environment["NPM_CONFIG_CACHE"], workspace.cache.rawValue)
        XCTAssertEqual(command.environment["NPM_CONFIG_PREFIX"], workspace.prefix.rawValue)

        let result = try await NpmCommandRunner().run(command)
        XCTAssertTrue(result.succeeded, result.stderr)
        XCTAssertTrue(result.stdout.contains("ARG=\(npmCLI.path)"))
        XCTAssertTrue(result.stdout.contains("ARG=\(injected)"))
        XCTAssertTrue(result.stdout.contains("HOME=\(workspace.home.rawValue)"))
        XCTAssertTrue(result.stdout.contains("SECRET=unset"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.url.appendingPathComponent("shell-ran").path))
    }

    func testNonzeroExitThrowsStableInstallError() async throws {
        let root = try InstallerTemporaryRoot()
        let node = try InstallerFixtures.node(in: root, script: "#!/bin/sh\nexit 7\n")
        let npmCLI = root.url.appendingPathComponent("npm-cli.js")
        try Data().write(to: npmCLI)
        let workspace = try NpmWorkspace(root: AbsolutePath(validating: root.url.appendingPathComponent("workspace").path)!)
        let command = try workspace.command(node: node, npmCLI: npmCLI, arguments: ["ci"], workingDirectory: workspace.root)
        do {
            _ = try await NpmCommandRunner().runChecked(command)
            XCTFail("Nonzero npm exit must fail")
        } catch {
            XCTAssertEqual(installerCode(error), "install.command_failed")
        }
    }
}
