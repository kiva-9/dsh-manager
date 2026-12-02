import Darwin
import Foundation
import DSHManagerCore

extension LegacyLayout {
    private struct Identity: Decodable {
        let pid: Int32
        let pgid: Int32
        let startTime: UInt64

        var isAlive: Bool {
            guard pid > 0 else { return true }
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            if proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size {
                let observed = UInt64(info.pbi_start_tvsec) * 1_000_000 + UInt64(info.pbi_start_tvusec)
                return observed == startTime
            }
            return kill(pid, 0) == 0 || errno != ESRCH
        }

        var groupIsAlive: Bool {
            guard pgid > 1 else { return true }
            return kill(-pgid, 0) == 0 || errno != ESRCH
        }
    }

    private struct Launch: Decodable {
        struct Stop: Decodable { let residualProcesses: [Identity]? }
        let instanceID: String
        let launchID: String
        let bootID: String
        let child: Identity
        let supervisor: Identity?
        let state: String
        let stop: Stop?

        var hasWriters: Bool {
            if child.isAlive || supervisor?.isAlive == true || stop?.residualProcesses?.contains(where: \.isAlive) == true {
                return true
            }
            return !["stopped", "exited"].contains(state) && child.groupIsAlive
        }
    }

    private struct Intent: Decodable {
        let instanceID: String
        let launchID: String
        let bootID: String
        let helperPID: Int32?
    }

    /// A detached 1.x helper can outlive its Manager (and its global lock).
    func verifyQuiescent() throws {
        let instances = root.appending("instances")!
        let bootID = Self.bootID()
        for id in try ManagedFiles.children(of: instances) {
            guard ManagedFiles.component(id), let directory = instances.appending(id),
                  try ManagedFiles.directory(directory) else { throw unconfirmed() }
            let process = directory.appending("process")!
            let names = try ManagedFiles.children(of: process).filter { $0.hasSuffix(".json") }
            var launches = Set<String>()
            for name in names where !name.hasSuffix(".intent.json") {
                let suffix = name.hasSuffix(".helper.json") ? ".helper.json" : ".json"
                guard ManagedFiles.component(name),
                      let launch = try? ManagedFiles.read(Launch.self, from: process.appending(name)!),
                      Self.identityKey(launch.instanceID) == Self.identityKey(id),
                      Self.identityKey(String(name.dropLast(suffix.count))) == Self.identityKey(launch.launchID) else {
                    throw unconfirmed()
                }
                guard bootID == nil || launch.bootID == bootID || launch.bootID == "unknown" else { continue }
                if launch.hasWriters { throw unconfirmed() }
                launches.insert(Self.identityKey(launch.launchID))
            }
            for name in names where name.hasSuffix(".intent.json") {
                guard ManagedFiles.component(name),
                      let intent = try? ManagedFiles.read(Intent.self, from: process.appending(name)!),
                      Self.identityKey(intent.instanceID) == Self.identityKey(id),
                      Self.identityKey(String(name.dropLast(".intent.json".count))) == Self.identityKey(intent.launchID) else {
                    throw unconfirmed()
                }
                guard bootID == nil || intent.bootID == bootID || intent.bootID == "unknown" else { continue }
                if launches.contains(Self.identityKey(intent.launchID)) { continue }
                guard let pid = intent.helperPID, pid > 0, kill(pid, 0) != 0, errno == ESRCH else {
                    throw unconfirmed()
                }
            }
        }
    }

    private func unconfirmed() -> StorageError {
        ManagedFiles.failure("legacy_writer_unconfirmed",
                             "Quit the old Manager and stop its background DSH before migrating its data.", root)
    }

    private static func bootID() -> String? {
        var value = [CChar](repeating: 0, count: 256)
        var length = value.count
        let status = value.withUnsafeMutableBytes { pointer in
            sysctlbyname("kern.bootsessionuuid", pointer.baseAddress, &length, nil, 0)
        }
        guard status == 0, length > 1 else { return nil }
        return String(decoding: value.prefix(length - 1).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}
