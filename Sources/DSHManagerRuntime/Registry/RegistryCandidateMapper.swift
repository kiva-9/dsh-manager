import DSHManagerCore
import Foundation

struct SHA512Integrity: Sendable, Hashable {
    let rawValue: String
    let digest: Data

    init?(parsing rawValue: String) {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let tokens = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        guard tokens.count == 1, tokens[0].hasPrefix("sha512-") else { return nil }
        let encoded = String(tokens[0].dropFirst("sha512-".count))
        guard !encoded.isEmpty, encoded.count <= 88,
              encoded.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "+" || $0 == "/" || $0 == "=") }),
              let data = Data(base64Encoded: encoded), data.count == 64 else { return nil }
        let canonical = data.base64EncodedString().replacingOccurrences(of: "=", with: "")
        guard canonical == encoded.replacingOccurrences(of: "=", with: "") else { return nil }
        self.rawValue = tokens[0]
        self.digest = data
    }

    var cacheKey: String { digest.map { String(format: "%02x", $0) }.joined() }
}

enum RegistryCandidateMapper {
    private struct Packument: Decodable {
        let name: String
        let versions: [String: VersionMetadata]
    }

    private struct VersionMetadata: Decodable {
        let version: String?
        let dist: Distribution
        let engines: [String: String]?
        let os: [String]?
        let cpu: [String]?
        let libc: [String]?
        let familyVersion: String?
        let dshFamilyVersion: String?

        enum CodingKeys: String, CodingKey {
            case version, dist, engines, os, cpu, libc
            case familyVersion = "familyVersion"
            case dshFamilyVersion = "dshFamilyVersion"
        }
    }

    private struct Distribution: Decodable {
        let integrity: String?
        let shasum: String?
        let tarball: String?
    }

    static func map(packument data: Data,
                    version requestedVersion: SemanticVersion,
                    channel: SourceChannel,
                    packumentURL: URL,
                    etag: String?,
                    lastModified: String?,
                    fetchedAt: Date,
                    resolvedAt: Date,
                    configuration: RegistryConfiguration) throws -> RegistryCandidate {
        let decoded: Packument
        do {
            decoded = try JSONDecoder().decode(Packument.self, from: data)
        } catch {
            throw RegistrySupport.registryError("registry.packument_invalid", "The Registry packument is malformed.")
        }
        guard decoded.name == RegistryConfiguration.dshPackageName else {
            throw RegistrySupport.registryError("registry.package_mismatch", "The packument is not for the official DSH package.")
        }
        guard let metadata = decoded.versions[requestedVersion.description] else {
            throw RegistrySupport.registryError("registry.version_missing", "Exact version \(requestedVersion.description) is absent from the packument.")
        }
        guard metadata.version == requestedVersion.description, let versionText = metadata.version, let parsedVersion = SemanticVersion(versionText), parsedVersion == requestedVersion else {
            throw RegistrySupport.registryError("registry.version_mismatch", "The exact version metadata does not match the requested version.")
        }
        guard let rawIntegrity = metadata.dist.integrity, let integrity = SHA512Integrity(parsing: rawIntegrity) else {
            throw RegistrySupport.registryError("registry.integrity_missing", "dist.integrity must contain one valid SHA-512 SRI value.")
        }
        let shasum = metadata.dist.shasum ?? ""
        if !shasum.isEmpty, !isSHA1Hex(shasum) {
            throw RegistrySupport.registryError("registry.shasum_invalid", "dist.shasum is not a valid SHA-1 hex digest.")
        }
        guard let tarballText = metadata.dist.tarball, let tarballURL = URL(string: tarballText) else {
            throw RegistrySupport.registryError("registry.tarball_missing", "dist.tarball is absent or invalid.")
        }
        try RegistrySupport.validateURL(tarballURL, configuration: configuration)
        guard let nodeRange = metadata.engines?["node"], NodeRangeSyntax.isValid(nodeRange) else {
            throw RegistrySupport.registryError("registry.engines_node_invalid", "engines.node is absent, empty, or invalid.")
        }
        if let os = metadata.os, os.isEmpty || os.contains(where: \.isEmpty) {
            throw RegistrySupport.registryError("registry.platform_invalid", "os metadata is present but invalid.")
        }
        if let cpu = metadata.cpu, cpu.isEmpty || cpu.contains(where: \.isEmpty) {
            throw RegistrySupport.registryError("registry.platform_invalid", "cpu metadata is present but invalid.")
        }
        let familyText = metadata.familyVersion ?? metadata.dshFamilyVersion
        let familyVersion = try familyText.map { text in
            guard let parsed = SemanticVersion(text) else {
                throw RegistrySupport.registryError("registry.family_version_invalid", "The declared family version is invalid.")
            }
            return parsed
        }
        let platform = PlatformRequirements(os: metadata.os?.first ?? "darwin",
                                            architectures: metadata.cpu ?? ["arm64"],
                                            libc: metadata.libc?.first)
        return RegistryCandidate(packageName: decoded.name,
                                 channel: channel,
                                 version: parsedVersion,
                                 registry: RegistryProvenance(packumentURL: packumentURL,
                                                               tarballURL: tarballURL,
                                                               integrity: integrity.rawValue,
                                                               shasum: shasum,
                                                               etag: etag,
                                                               lastModified: lastModified,
                                                               fetchedAt: fetchedAt,
                                                               source: RegistrySupport.source(for: packumentURL)),
                                 engines: EngineRequirements(nodeRange: nodeRange.trimmingCharacters(in: .whitespacesAndNewlines)),
                                 platform: platform,
                                 declaredFamilyVersion: familyVersion,
                                 resolvedAt: resolvedAt)
    }

    private static func isSHA1Hex(_ value: String) -> Bool {
        value.count == 40 && value.allSatisfy { $0.isHexDigit && !$0.isUppercase }
    }
}

private enum NodeRangeSyntax {
    private static let versionPattern = #"^[vV]?(?:0|[1-9][0-9]*|[xX*])(?:\.(?:0|[1-9][0-9]*|[xX*])){0,2}(?:-[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?(?:\+[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?$"#

    static func isValid(_ range: String) -> Bool {
        let normalized = range.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return false }
        return normalized.components(separatedBy: "||").allSatisfy { branch in
            let tokens = branch.split(whereSeparator: \.isWhitespace).map(String.init)
            guard !tokens.isEmpty else { return false }
            if tokens.count == 3 && tokens[1] == "-" {
                return isVersion(tokens[0]) && isVersion(tokens[2])
            }
            var index = 0
            while index < tokens.count {
                let token = tokens[index]
                if let operatorToken = [">=", "<=", ">", "<", "=", "^", "~"].first(where: { token.hasPrefix($0) }) {
                    let attached = String(token.dropFirst(operatorToken.count))
                    if !attached.isEmpty {
                        guard isVersion(attached) else { return false }
                    } else {
                        guard index + 1 < tokens.count, isVersion(tokens[index + 1]) else { return false }
                        index += 1
                    }
                } else {
                    guard isVersion(token) || token == "latest" else { return false }
                }
                index += 1
            }
            return true
        }
    }

    private static func isVersion(_ text: String) -> Bool {
        text.range(of: versionPattern, options: .regularExpression) == text.startIndex..<text.endIndex
    }
}
