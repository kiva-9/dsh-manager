import DSHManagerCore
import Darwin
import Foundation
import Security

public protocol ProcessIdentityInspecting: Sendable {
    func identity(for pid: Int32) -> HelperProcessIdentity?
    func bootID() -> String?
}

public struct LiveProcessIdentityInspector: ProcessIdentityInspecting {
    public init() {}

    public func identity(for pid: Int32) -> HelperProcessIdentity? {
        guard let bsd = Self.bsdInfo(pid: pid) else { return nil }
        let path = Self.executablePath(pid: pid)
        guard !path.isEmpty else { return nil }
        let signature = Self.codeSignature(path: path)
        return HelperProcessIdentity(pid: Int32(bsd.pbi_pid),
                                     pgid: Int32(bsd.pbi_pgid),
                                     sid: getsid(pid),
                                     startTime: Self.startTime(bsd),
                                     path: path,
                                     cdHash: signature?.cdHash,
                                     teamID: signature?.teamID)
    }

    public func bootID() -> String? { Self.currentBootID() }

    static func bsdInfo(pid: Int32) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = MemoryLayout<proc_bsdinfo>.size
        let result = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(size))
        guard result == Int32(size) else { return nil }
        return info
    }

    static func startTime(_ info: proc_bsdinfo) -> UInt64 {
        UInt64(info.pbi_start_tvsec) * 1_000_000 + UInt64(info.pbi_start_tvusec)
    }

    static func executablePath(pid: Int32) -> String {
        var buffer = [CChar](repeating: 0, count: 4096)
        let length = buffer.withUnsafeMutableBytes { pointer in
            proc_pidpath(pid, pointer.baseAddress, UInt32(pointer.count))
        }
        guard length > 0 else { return "" }
        return String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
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
        guard copyStatus == errSecSuccess, let dictionary = information as? [String: Any],
              let hashData = dictionary[kSecCodeInfoUnique as String] as? Data else { return nil }
        let teamID = dictionary[kSecCodeInfoTeamIdentifier as String] as? String
        return (hashData.map { String(format: "%02x", $0) }.joined(), teamID)
    }
}
