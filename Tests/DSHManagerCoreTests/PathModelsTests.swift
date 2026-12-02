import Foundation
import Testing
@testable import DSHManagerCore

@Suite("PathModels")
struct PathModelsTests {
    @Test("Absolute paths normalize lexical components")
    func normalizesAbsolutePaths() throws {
        let path = try Fixtures.path("/tmp/dsh-manager-tests/../dsh-manager-tests/instance")
        #expect(path.rawValue == "/tmp/dsh-manager-tests/instance")
        #expect(path.url.isFileURL)
        #expect(path.lastPathComponent == "instance")
    }

    @Test("A path and its stored spelling stay stable when the directory is created")
    func preservesLexicalPathAcrossCreation() throws {
        let input = "/private/tmp/dsh-path-" + UUID().uuidString
        let before = try #require(AbsolutePath(validating: input))
        defer { try? FileManager.default.removeItem(at: before.url) }
        try FileManager.default.createDirectory(at: before.url, withIntermediateDirectories: false)

        let after = try #require(AbsolutePath(validating: input))
        #expect(after == before)
        #expect(after.rawValue == input)
        let oldAlias = input.replacingOccurrences(of: "/private/tmp/", with: "/tmp/")
        let oldJSON = try JSONEncoder().encode(oldAlias)
        let decoded = try JSONDecoder().decode(AbsolutePath.self, from: oldJSON)
        #expect(decoded.rawValue == oldAlias)
        #expect(FileManager.default.fileExists(atPath: decoded.rawValue))
    }

    @Test("Invalid absolute and relative paths fail closed")
    func rejectsInvalidPaths() {
        #expect(AbsolutePath(validating: "relative/path") == nil)
        #expect(AbsolutePath(validating: "/tmp/bad\0path") == nil)
        #expect(AbsolutePath(validating: "/tmp/bad\npath") == nil)
        #expect(RelativePath(validating: "/absolute") == nil)
        #expect(RelativePath(validating: "../escape") == nil)
        #expect(RelativePath(validating: "a/../../escape") == nil)
        #expect(RelativePath(validating: "a\0b") == nil)
    }

    @Test("Appending validated components cannot escape the parent")
    func appendingPaths() throws {
        let root = try Fixtures.path("/tmp/dsh-manager-tests")
        let relative = try Fixtures.relativePath("instance/dsh-home")
        #expect(root.appending(relative: relative).rawValue == "/tmp/dsh-manager-tests/instance/dsh-home")
        #expect(root.appending("instance")?.rawValue == "/tmp/dsh-manager-tests/instance")
        #expect(root.appending("../escape") == nil)
        #expect(root.appending("") == nil)
    }

    @Test("Paths round-trip through Codable as strings")
    func pathCodableRoundTrip() throws {
        let absolute = try Fixtures.path("/tmp/dsh-manager-tests/instance")
        let relative = try Fixtures.relativePath("instance/dsh-home")
        let absoluteData = try JSONEncoder().encode(absolute)
        let relativeData = try JSONEncoder().encode(relative)
        #expect(try JSONDecoder().decode(AbsolutePath.self, from: absoluteData) == absolute)
        #expect(try JSONDecoder().decode(RelativePath.self, from: relativeData) == relative)
    }
}
