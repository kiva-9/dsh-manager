import Foundation
import Testing
@testable import DSHManagerCore

@Suite("LaunchArgumentPolicy")
struct LaunchArgumentPolicyTests {
    @Test("T52 accepts only typed trusted-host loopback literals")
    func acceptsTrustedHost() throws {
        let parsed = try LaunchArgumentPolicy.parse(["--trusted-host", "127.0.0.1", "--trusted-host=[::1]"])
        #expect(parsed == [.trustedHost(loopbackLiteral: "127.0.0.1"), .trustedHost(loopbackLiteral: "[::1]")])
        #expect(try LaunchArgumentPolicy.validate(parsed) == ["--trusted-host=127.0.0.1", "--trusted-host=[::1]"])
        #expect(try LaunchArgumentPolicy.parse([]).isEmpty)
    }

    @Test("T52 rejects reserved host, port, profile, authentication, and destructive arguments")
    func rejectsDangerousArguments() {
        let dangerous = [
            ["--host", "0.0.0.0"], ["--port", "3080"], ["--profile", "desktop"],
            ["--public-url", "https://example.com"], ["--token", "secret"], ["--auth-token=secret"],
            ["--no-open"], ["--add-dir", "/"], ["--session-id", "session"], ["--permission", "bypass"],
            ["--patch", "unsafe"], ["plugin", "install"], ["--", "--host=0.0.0.0"]
        ]
        for arguments in dangerous {
            #expect(throws: DSHManagerError.self) { try LaunchArgumentPolicy.parse(arguments) }
        }
    }

    @Test("T52 rejects wildcard, remote, URL, and credential-bearing host values")
    func rejectsUnsafeLiterals() {
        for literal in ["0.0.0.0", "127.0.0.1.evil.example", "localhost", "127.0.0.1:3080", "https://127.0.0.1", "127.0.0.1 token=secret", "[::2]"] {
            #expect(throws: DSHManagerError.self) { try LaunchArgumentPolicy.parse(["--trusted-host=\(literal)"]) }
        }
        #expect(LaunchArgumentPolicy.isLoopbackLiteral("127.2.3.4"))
        #expect(!LaunchArgumentPolicy.isLoopbackLiteral("128.0.0.1"))
    }

    @Test("T52 rejection diagnostics never echo secret argument values")
    func errorsDoNotEchoSecrets() throws {
        let secret = "canary-token-value"
        do {
            _ = try LaunchArgumentPolicy.parse(["--token", secret])
            Issue.record("Expected rejection")
        } catch let error as DSHManagerError {
            #expect(error.code == "launch_argument.rejected")
            #expect(!error.message.contains(secret))
            #expect(!(error.diagnosticContext.underlyingErrorDescription ?? "").contains(secret))
        }
    }
}
