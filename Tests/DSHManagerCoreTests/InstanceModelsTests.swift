import Foundation
import Testing
@testable import DSHManagerCore

@Suite("InstanceModels")
struct InstanceModelsTests {
    @Test("T52 instance configuration carries autoStart, port policy, and typed arguments")
    func instanceConfiguration() throws {
        let instance = try Fixtures.instance()
        #expect(instance.autoStart == false)
        #expect(instance.portPolicy == .automatic)
        #expect(instance.launchArguments == [.trustedHost(loopbackLiteral: "127.0.0.1")])
        #expect(instance.desiredChannel == .npmDistTag(name: "latest"))
    }

    @Test("T52 reserved desktop profile is rejected case-insensitively")
    func rejectsDesktopProfile() throws {
        for name in ["desktop", "Desktop", "DESKTOP", " desktop "] {
            #expect(throws: DSHManagerError.self) { try InstanceProfilePolicy.validate(name) }
        }
        #expect(throws: DSHManagerError.self) { try InstanceProfilePolicy.validate("") }
        #expect(throws: DSHManagerError.self) { try InstanceProfilePolicy.validate("../work") }
        try InstanceProfilePolicy.validate("work")
    }

    @Test("Fixed port zero is invalid")
    func fixedPortValidation() {
        #expect(PortPolicy.fixed(port: 0).isValid == false)
        #expect(PortPolicy.fixed(port: 3080).isValid)
        #expect(PortPolicy.automatic.isValid)
    }

    @Test("Deletion policies retain data by default")
    func deletionPolicies() throws {
        let report = DeletionReport(
            instanceID: "instance",
            policy: .tombstoneRetainData,
            dataRetained: true,
            backupID: nil,
            tombstonePath: try Fixtures.path("/tmp/dsh-manager-tests/tombstones/instance.json"),
            deletedAt: Fixtures.now
        )
        #expect(report.dataRetained)
        #expect(report.policy == .tombstoneRetainData)
        let decoded = try JSONDecoder().decode(DeletionReport.self, from: JSONEncoder().encode(report))
        #expect(decoded == report)
    }

    @Test("Instance patches preserve explicit empty allowlists")
    func patchCodableRoundTrip() throws {
        let patch = InstancePatch(launchArguments: [], autoStart: true, desiredChannel: .exact(try Fixtures.version("1.2.3")))
        let decoded = try JSONDecoder().decode(InstancePatch.self, from: JSONEncoder().encode(patch))
        #expect(decoded.launchArguments?.isEmpty == true)
        #expect(decoded.autoStart == true)
        #expect(decoded.desiredChannel == .exact(try Fixtures.version("1.2.3")))
    }
}
