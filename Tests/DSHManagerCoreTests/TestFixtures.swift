import Foundation
import Testing
@testable import DSHManagerCore

enum Fixtures {
    static let now = Date(timeIntervalSince1970: 1_000_000)

    static func version(_ raw: String) throws -> SemanticVersion {
        try #require(SemanticVersion(raw))
    }

    static func path(_ raw: String) throws -> AbsolutePath {
        try #require(AbsolutePath(validating: raw))
    }

    static func relativePath(_ raw: String) throws -> RelativePath {
        try #require(RelativePath(validating: raw))
    }

    static func candidate(channel: SourceChannel? = nil) throws -> RegistryCandidate {
        let version = try version("1.2.3")
        return RegistryCandidate(
            packageName: "@deepseek-ai/dsh",
            channel: channel ?? .npmDistTag(name: "latest"),
            version: version,
            registry: RegistryProvenance(
                packumentURL: try #require(URL(string: "https://registry.npmjs.org/@deepseek-ai%2fdsh")),
                tarballURL: try #require(URL(string: "https://registry.npmjs.org/@deepseek-ai/dsh/-/dsh-1.2.3.tgz")),
                integrity: "sha512-test-integrity",
                shasum: "test-shasum",
                fetchedAt: now,
                source: .official
            ),
            engines: EngineRequirements(nodeRange: "^20.0.0 || >=22.0.0"),
            platform: PlatformRequirements(os: "macos", architectures: ["arm64"]),
            declaredFamilyVersion: version,
            resolvedAt: now
        )
    }

    static func node() throws -> NodeRuntimeIdentity {
        NodeRuntimeIdentity(
            id: "node-runtime",
            version: try version("22.1.0"),
            abi: "127",
            os: "macos",
            arch: "arm64",
            downloadURL: try #require(URL(string: "https://nodejs.org/dist/v22.1.0/node-v22.1.0-darwin-arm64.tar.gz")),
            sha256: "node-sha256",
            signatureStatus: .httpsAndSha256Only,
            directory: try path("/tmp/dsh-manager-tests/node")
        )
    }

    static func processExit(kind: ProcessExitKind = .normal,
                            exitCode: Int32 = 1,
                            signal: Int32? = nil,
                            expected: Bool = false) -> ProcessExit {
        ProcessExit(kind: kind,
                    exitCode: exitCode,
                    signal: signal,
                    reason: expected ? .userRequested : nil,
                    diagnosticPath: nil,
                    exitedAt: now,
                    isExpected: expected)
    }
}
