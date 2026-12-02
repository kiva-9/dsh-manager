import Foundation
import XCTest
import DSHManagerCore
@testable import DSHManagerStorage

final class AtomicFileWriterTests: XCTestCase {
    private struct Payload: Codable, Equatable, Sendable {
        let name: String
        let value: Int
    }

    func testAtomicWriteReadbackAndPermissions() async throws {
        let temporary = try TemporaryRoot()
        let writer = AtomicFileWriter()
        let url = temporary.path("state", "instance.json").url
        let value = Payload(name: "test", value: 42)
        try await writer.writeAtomically(value, to: url, permissions: .privateFile)
        let decoded = try JSONDecoder().decode(Payload.self, from: Data(contentsOf: url))
        XCTAssertEqual(decoded, value)
        XCTAssertEqual(try StorageSupport.permissions(url), 0o600)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
            .filter { $0.hasSuffix(".tmp") }.isEmpty)
    }

    func testInvalidJSONPreservesExistingFile() async throws {
        let temporary = try TemporaryRoot()
        let writer = AtomicFileWriter()
        let url = temporary.path("state.json").url
        try await writer.writeAtomically(Payload(name: "old", value: 1), to: url, permissions: .privateFile)
        do {
            try await writer.writeAtomically(Data("not-json".utf8), to: url, permissions: .privateFile)
            XCTFail("Invalid JSON should fail")
        } catch {
            XCTAssertEqual(try JSONDecoder().decode(Payload.self, from: Data(contentsOf: url)).value, 1)
        }
    }

    func testSymlinkTargetIsRejectedAndPointerReplacementIsAtomic() async throws {
        let temporary = try TemporaryRoot()
        let writer = AtomicFileWriter()
        let target = temporary.path("target.json").url
        try Data("{\"ok\":true}".utf8).write(to: target)
        let link = temporary.root.appending("link.json")!
        try FileManager.default.createSymbolicLink(at: link.url, withDestinationURL: target)
        do {
            try await writer.writeAtomically(Payload(name: "new", value: 2), to: link.url, permissions: .privateFile)
            XCTFail("Symlink state target should fail")
        } catch {}
        let pointer = temporary.root.appending("current")!
        try await writer.replaceSymlinkTarget("../../activations/new", at: pointer.url, maximumParentTraversals: 2)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: pointer.path), "../../activations/new")
    }
}
