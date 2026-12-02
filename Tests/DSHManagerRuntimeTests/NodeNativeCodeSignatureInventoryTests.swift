import DSHManagerCore
import Foundation
import XCTest
@testable import DSHManagerRuntime

final class NativeCodeSignatureInventoryTests: XCTestCase {
    func testUnsignedNativeBinaryIsInventoriedAndAdHocSigned() throws {
        let root = try RegistryTemporaryRoot()
        try compileDylib(in: root, name: "libfixture.dylib")
        let remove = NodeProcessRunner.run(executable: "/usr/bin/codesign", arguments: ["--remove-signature", root.url.appendingPathComponent("libfixture.dylib").path])
        XCTAssertEqual(remove.status, 0, remove.output)
        let before = try NativeCodeSignatureAuditor.capture(root: root.path)
        XCTAssertEqual(before.records.count, 1)
        XCTAssertEqual(before.records[0].signatureStatus, .unverified)
        XCTAssertTrue(before.records[0].cdhash.isEmpty)

        let after = try NativeCodeSignatureAuditor.auditAndSign(root: root.path)
        XCTAssertEqual(after.records.count, 1)
        XCTAssertEqual(after.records[0].signatureStatus, .adHocSigned)
        XCTAssertEqual(after.records[0].cdhash.count, 40)
        XCTAssertEqual(after.records[0].architecture, "arm64")
        XCTAssertFalse(after.inventoryHash.isEmpty)
    }

    func testNewNativeBinaryAfterScriptsFailsDiffGate() throws {
        let root = try RegistryTemporaryRoot()
        let before = try NativeCodeSignatureAuditor.capture(root: root.path)
        try compileDylib(in: root, name: "libunexpected.dylib")
        let after = try NativeCodeSignatureAuditor.capture(root: root.path)
        do {
            try after.assertNoUnreviewedChanges(before: before)
            XCTFail("Unaudited native binary should fail the diff gate")
        } catch {
            XCTAssertEqual(registryCode(error), "node.native_binary_unreviewed")
        }
        try after.assertNoUnreviewedChanges(before: before, allowedNewPaths: [RelativePath("libunexpected.dylib")!])
        XCTAssertEqual(after.records.count, 1)
    }

    func testSymlinkEscapeAndNonArm64BinaryAreRejected() throws {
        let root = try RegistryTemporaryRoot()
        try FileManager.default.createSymbolicLink(atPath: root.url.appendingPathComponent("escape").path,
                                                   withDestinationPath: "/bin/ls")
        do {
            _ = try NativeCodeSignatureAuditor.capture(root: root.path)
            XCTFail("Escaping symlink should fail")
        } catch {
            XCTAssertEqual(registryCode(error), "node.native_symlink_escape")
        }
        try FileManager.default.removeItem(at: root.url.appendingPathComponent("escape"))

        var header = Data()
        header.append(contentsOf: [0xCF, 0xFA, 0xED, 0xFE])
        header.append(contentsOf: [0x07, 0x00, 0x00, 0x01])
        header.append(Data(repeating: 0, count: 24))
        try header.write(to: root.url.appendingPathComponent("wrong.node"))
        do {
            _ = try NativeCodeSignatureAuditor.capture(root: root.path)
            XCTFail("Non-arm64 native binary should fail")
        } catch {
            XCTAssertEqual(registryCode(error), "node.native_architecture_invalid")
        }
    }

    private func compileDylib(in root: RegistryTemporaryRoot, name: String) throws {
        let source = root.url.appendingPathComponent(name + ".c")
        try "int fixture(void) { return 42; }\n".write(to: source, atomically: true, encoding: .utf8)
        let output = root.url.appendingPathComponent(name)
        let result = NodeProcessRunner.run(executable: "/usr/bin/clang",
                                           arguments: ["-dynamiclib", "-arch", "arm64", "-o", output.path, source.path])
        XCTAssertEqual(result.status, 0, result.output)
    }
}
