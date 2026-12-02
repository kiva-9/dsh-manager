import DSHManagerCore
import Foundation
import XCTest
@testable import DSHManagerRuntime

final class RegistryCandidateMapperTests: XCTestCase {
    func testMapsImmutableCandidateFromDynamicPackument() throws {
        let version = try XCTUnwrap(SemanticVersion("9.4.0"))
        let tarball = URL(string: "https://registry.npmjs.org/dsh/-/dsh-9.4.0.tgz")!
        let integrity = RegistryPackumentFactory.integrity(Data("dynamic-release".utf8))
        let data = RegistryPackumentFactory.data(versions: [
            RegistryPackumentVersion(version: version.description,
                                     nodeRange: ">=8.0.0 <11.0.0",
                                     integrity: integrity,
                                     shasum: RegistryPackumentFactory.sha1(Data("dynamic-release".utf8)),
                                     tarballURL: tarball,
                                     familyVersion: version.description)
        ], tags: ["channel-a": version.description])
        let candidate = try RegistryCandidateMapper.map(packument: data,
                                                        version: version,
                                                        channel: .npmDistTag(name: "channel-a"),
                                                        packumentURL: RegistryConfiguration.officialPackumentURL,
                                                        etag: "\"etag\"",
                                                        lastModified: "yesterday",
                                                        fetchedAt: Date(timeIntervalSince1970: 100),
                                                        resolvedAt: Date(timeIntervalSince1970: 200),
                                                        configuration: .official)
        XCTAssertEqual(candidate.packageName, RegistryConfiguration.dshPackageName)
        XCTAssertEqual(candidate.version, version)
        XCTAssertEqual(candidate.engines.nodeRange, ">=8.0.0 <11.0.0")
        XCTAssertEqual(candidate.platform.os, "darwin")
        XCTAssertEqual(candidate.platform.architectures, ["arm64"])
        XCTAssertEqual(candidate.declaredFamilyVersion, version)
        XCTAssertEqual(candidate.registry.integrity, integrity)
        XCTAssertEqual(candidate.registry.etag, "\"etag\"")
        XCTAssertEqual(candidate.registry.source, .official)
    }

    func testMissingOrMalformedRequiredFieldsFailClosed() throws {
        let version = try XCTUnwrap(SemanticVersion("9.4.0"))
        let tarball = URL(string: "https://registry.npmjs.org/dsh/-/dsh-9.4.0.tgz")!
        let validIntegrity = RegistryPackumentFactory.integrity(Data("tarball".utf8))
        let cases: [(RegistryPackumentVersion, String)] = [
            (RegistryPackumentVersion(version: version.description, integrity: nil, tarballURL: tarball, includeIntegrity: false), "registry.integrity_missing"),
            (RegistryPackumentVersion(version: version.description, integrity: "sha512-not-base64", tarballURL: tarball), "registry.integrity_missing"),
            (RegistryPackumentVersion(version: version.description, integrity: validIntegrity + " sha512-AAAA", tarballURL: tarball), "registry.integrity_missing"),
            (RegistryPackumentVersion(version: version.description, nodeRange: nil, integrity: validIntegrity, tarballURL: tarball), "registry.engines_node_invalid"),
            (RegistryPackumentVersion(version: version.description, nodeRange: ">= banana", integrity: validIntegrity, tarballURL: tarball), "registry.engines_node_invalid"),
            (RegistryPackumentVersion(version: version.description, integrity: validIntegrity, tarballURL: tarball, includeVersion: false), "registry.version_mismatch"),
            (RegistryPackumentVersion(version: version.description, integrity: validIntegrity, tarballURL: URL(string: "https://evil.example/dsh.tgz")!), "registry.origin_not_allowed")
        ]
        for (metadata, expectedCode) in cases {
            let data = RegistryPackumentFactory.data(versions: [metadata], tags: [:])
            do {
                _ = try RegistryCandidateMapper.map(packument: data,
                                                    version: version,
                                                    channel: .exact(version),
                                                    packumentURL: RegistryConfiguration.officialPackumentURL,
                                                    etag: nil,
                                                    lastModified: nil,
                                                    fetchedAt: Date(),
                                                    resolvedAt: Date(),
                                                    configuration: .official)
                XCTFail("Expected \(expectedCode)")
            } catch {
                XCTAssertEqual(registryCode(error), expectedCode)
            }
        }
    }

    func testAbsentExactVersionDoesNotFallBackToTag() throws {
        let requested = try XCTUnwrap(SemanticVersion("9.4.0"))
        let present = try XCTUnwrap(SemanticVersion("9.5.0"))
        let data = RegistryPackumentFactory.data(versions: [RegistryPackumentVersion(version: present.description)], tags: ["channel-a": present.description])
        do {
            _ = try RegistryCandidateMapper.map(packument: data,
                                                version: requested,
                                                channel: .npmDistTag(name: "channel-a"),
                                                packumentURL: RegistryConfiguration.officialPackumentURL,
                                                etag: nil,
                                                lastModified: nil,
                                                fetchedAt: Date(),
                                                resolvedAt: Date(),
                                                configuration: .official)
            XCTFail("Missing exact version should not fall back to the tag")
        } catch {
            XCTAssertEqual(registryCode(error), "registry.version_missing")
        }
    }

    func testInstallCacheKeyUsesExactIdentityAndPlatformNotChannel() throws {
        let version = try XCTUnwrap(SemanticVersion("9.4.0"))
        let node = try XCTUnwrap(SemanticVersion("9.4.0"))
        func identity(channel: SourceChannel, abi: String = "127", architectures: [String] = ["arm64"], optional: String = "a", scripts: String = "b") -> InstallIdentity {
            InstallIdentity(packageName: RegistryConfiguration.dshPackageName,
                            version: version,
                            lockfileHash: "lock",
                            nodeVersion: node,
                            nodeABI: abi,
                            os: "macos",
                            architectures: architectures,
                            optionalSetHash: optional,
                            scriptSetHash: scripts)
        }
        let tagIdentity = identity(channel: .npmDistTag(name: "channel-a"))
        let exactIdentity = identity(channel: .exact(version))
        XCTAssertEqual(tagIdentity.cacheKeyValue, exactIdentity.cacheKeyValue)
        XCTAssertNotEqual(tagIdentity.cacheKeyValue, identity(channel: .exact(version), abi: "128").cacheKeyValue)
        XCTAssertNotEqual(tagIdentity.cacheKeyValue, identity(channel: .exact(version), architectures: ["x64"]).cacheKeyValue)
        XCTAssertNotEqual(tagIdentity.cacheKeyValue, identity(channel: .exact(version), optional: "c").cacheKeyValue)
        XCTAssertNotEqual(tagIdentity.cacheKeyValue, identity(channel: .exact(version), scripts: "c").cacheKeyValue)
    }
}
