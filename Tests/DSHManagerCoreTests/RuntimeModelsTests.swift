import Foundation
import Testing
@testable import DSHManagerCore

@Suite("RuntimeModels")
struct RuntimeModelsTests {
    @Test("Runtime identity records checksum-only signature evidence honestly")
    func runtimeSignatureEvidence() throws {
        let node = try Fixtures.node()
        #expect(node.signatureStatus == .httpsAndSha256Only)
        #expect(node.abi == "127")
        #expect(node.os == "macos")
        #expect(node.arch == "arm64")
    }
}
