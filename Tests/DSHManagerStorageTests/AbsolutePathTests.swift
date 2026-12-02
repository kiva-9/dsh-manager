import Foundation
import XCTest
import DSHManagerCore
@testable import DSHManagerStorage

final class AbsolutePathTests: XCTestCase {
    func testCanonicalizesDotDotAndSymlinkAliases() throws {
        let temporary = try TemporaryRoot()
        let real = temporary.path("real")
        try FileManager.default.createDirectory(at: real.url, withIntermediateDirectories: true)
        let alias = temporary.root.appending("alias")!
        try FileManager.default.createSymbolicLink(at: alias.url, withDestinationURL: real.url)
        let resolver = CanonicalPathResolver()
        let resolvedAlias = try XCTUnwrap(resolver.resolve(alias))
        let resolvedReal = try XCTUnwrap(resolver.resolve(real))
        XCTAssertEqual(resolvedAlias.path, resolvedReal.path)
        let lexical = AbsolutePath(validating: real.rawValue + "/child/../other")!
        XCTAssertEqual(resolver.resolve(lexical)?.path, resolver.resolve(real.appending("other")!)?.path)
        XCTAssertEqual(try resolver.lockKey([alias, real]), try resolver.lockKey([real]))
        XCTAssertNotEqual(try resolver.lockKey([real]), try resolver.lockKey([temporary.path("other")]))
    }

    func testMissingSuffixUsesNearestExistingAncestor() throws {
        let temporary = try TemporaryRoot()
        let resolved = try XCTUnwrap(CanonicalPathResolver().resolve(temporary.path("missing", "nested", "file")))
        XCTAssertEqual(resolved.nearestExistingAncestor, temporary.root)
        XCTAssertEqual(resolved.path.lastPathComponent, "file")
    }
}
