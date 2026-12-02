import Foundation
import Testing
@testable import DSHManagerCore

@Suite("PlatformModels")
struct PlatformModelsTests {
    @Test("Platform descriptors remain Codable values")
    func platformCodableRoundTrip() throws {
        let lock = LockDescriptor(path: try Fixtures.path("/tmp/dsh-manager-tests/lock"), key: "root", owner: "manager")
        let lease = FileLease(id: "lease", descriptor: lock, mode: .exclusive, acquiredAt: Fixtures.now)
        let keychain = KeychainDescriptor(service: "DSH Manager Test", account: "launch")
        #expect(try JSONDecoder().decode(FileLease.self, from: JSONEncoder().encode(lease)) == lease)
        #expect(try JSONDecoder().decode(KeychainDescriptor.self, from: JSONEncoder().encode(keychain)) == keychain)
        #expect(FilePermissions.privateFile.mode == 0o600)
        #expect(FilePermissions.privateDirectory.mode == 0o700)
    }
}
