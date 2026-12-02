import DSHManagerCore
import Darwin
import Foundation
import Security

struct ProcessIdentity: Codable, Sendable, Hashable {
    var pid: Int32
    var pgid: Int32
    var sid: Int32
    var startTime: UInt64
    var path: String
    var cdHash: String?
    var teamID: String?

    var executableIdentity: String {
        if let cdHash { return "cdhash-sha256-\(cdHash)" }
        return "unverified:\(path)"
    }

    func matches(_ expected: ProcessIdentity, requireCDHash: Bool = true) -> Bool {
        guard pid == expected.pid,
              pgid == expected.pgid,
              sid == expected.sid,
              startTime == expected.startTime,
              Self.canonicalPath(path) == Self.canonicalPath(expected.path) else { return false }
        guard requireCDHash else { return true }
        guard let expectedHash = expected.cdHash else { return true }
        return cdHash == expectedHash
    }

    static func capture(pid: Int32) -> ProcessIdentity? {
        guard let bsd = captureBSD(pid: pid) else { return nil }
        let path = executablePath(pid: pid)
        let signature = path.isEmpty ? nil : codeSignature(path: path)
        return ProcessIdentity(pid: bsd.pid,
                               pgid: bsd.pgid,
                               sid: bsd.sid,
                               startTime: bsd.startTime,
                               path: path,
                               cdHash: signature?.cdHash,
                               teamID: signature?.teamID)
    }

    static func captureBSD(pid: Int32) -> ProcessIdentity? {
        var info = proc_bsdinfo()
        let size = MemoryLayout<proc_bsdinfo>.size
        let result = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(size))
        guard Int(result) == size else { return nil }
        let pgid = getpgid(pid)
        let sid = getsid(pid)
        guard pgid > 1, sid > 1 else { return nil }
        let startTime = UInt64(info.pbi_start_tvsec) * 1_000_000 + UInt64(info.pbi_start_tvusec)
        return ProcessIdentity(pid: pid,
                               pgid: pgid,
                               sid: sid,
                               startTime: startTime,
                               path: executablePath(pid: pid),
                               cdHash: nil,
                               teamID: nil)
    }

    static func executablePath(pid: Int32) -> String {
        var buffer = [CChar](repeating: 0, count: 4096)
        let length = buffer.withUnsafeMutableBytes { pointer in
            proc_pidpath(pid, pointer.baseAddress, UInt32(pointer.count))
        }
        guard length > 0 else { return "" }
        return String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static func canonicalPath(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }

    static func currentBootID() -> String? {
        var buffer = [CChar](repeating: 0, count: 256)
        var size = buffer.count
        let result = buffer.withUnsafeMutableBytes { pointer in
            sysctlbyname("kern.bootsessionuuid", pointer.baseAddress, &size, nil, 0)
        }
        guard result == 0, size > 1 else { return nil }
        return String(decoding: buffer.prefix(Int(size - 1)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static func codeSignature(path: String) -> (cdHash: String, teamID: String?)? {
        var code: SecStaticCode?
        let status = SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code)
        guard status == errSecSuccess, let code else { return nil }
        var information: CFDictionary?
        let copyStatus = SecCodeCopySigningInformation(code, SecCSFlags(rawValue: 0), &information)
        guard copyStatus == errSecSuccess, let dictionary = information as? [String: Any] else {
            return nil
        }
        guard let hashData = dictionary[kSecCodeInfoUnique as String] as? Data else { return nil }
        let teamID = dictionary[kSecCodeInfoTeamIdentifier as String] as? String
        return (hashData.map { String(format: "%02x", $0) }.joined(), teamID)
    }
}

protocol ProcessInspecting: Sendable {
    func identity(for pid: Int32) -> ProcessIdentity?
    func groupMembers(pgid: Int32, sid: Int32, notBefore startTime: UInt64) -> [ProcessIdentity]
    func bootID() -> String?
}

struct LiveProcessInspector: ProcessInspecting {
    func identity(for pid: Int32) -> ProcessIdentity? {
        ProcessIdentity.capture(pid: pid)
    }

    func groupMembers(pgid: Int32, sid: Int32, notBefore startTime: UInt64) -> [ProcessIdentity] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count))
        let used = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard used > 0 else { return [] }
        var members: [ProcessIdentity] = []
        for pid in pids.prefix(Int(used)) where pid > 1 {
            guard let identity = ProcessIdentity.captureBSD(pid: pid),
                  identity.pgid == pgid,
                  identity.sid == sid,
                  identity.startTime >= startTime else { continue }
            members.append(identity)
        }
        return members.sorted { $0.pid < $1.pid }
    }

    func bootID() -> String? { ProcessIdentity.currentBootID() }
}
