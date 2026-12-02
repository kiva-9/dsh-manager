import DSHManagerCore
import Darwin
import Foundation

public protocol ProcessMetricsSampling: Sendable {
    func sample(handle: ProcessHandle) async -> ProcessMetrics?
}

public actor ProcessMetricsSampler: ProcessMetricsSampling {
    private struct Key: Hashable {
        let pid: Int32
        let startTime: UInt64
    }

    private struct CPUSample {
        let instant: ContinuousClock.Instant
        let userMicros: UInt64
        let systemMicros: UInt64
    }

    private var previous: [Key: CPUSample] = [:]

    public init() {}

    public func sample(handle: ProcessHandle) async -> ProcessMetrics? {
        guard handle.pid > 1,
              let bsd = Self.bsdInfo(pid: handle.pid),
              Self.startTime(bsd) == handle.processStartTime,
              Int32(bsd.pbi_pgid) == handle.processGroupID else {
            previous[Key(pid: handle.pid, startTime: handle.processStartTime)] = nil
            return nil
        }

        var usage = rusage_info_v2()
        let usageResult = withUnsafeMutablePointer(to: &usage) { pointer -> Int32 in
            // The SDK imports rusage_info_t as void *, while the function writes
            // the selected rusage_info_vN structure into the supplied address.
            proc_pid_rusage(handle.pid,
                            RUSAGE_INFO_V2,
                            UnsafeMutablePointer<rusage_info_t?>(OpaquePointer(pointer)))
        }
        guard usageResult == 0 else {
            previous[Key(pid: handle.pid, startTime: handle.processStartTime)] = nil
            return nil
        }

        var task = proc_taskinfo()
        let taskBytes = proc_pidinfo(handle.pid,
                                     PROC_PIDTASKINFO,
                                     0,
                                     &task,
                                     Int32(MemoryLayout<proc_taskinfo>.size))
        guard taskBytes == Int32(MemoryLayout<proc_taskinfo>.size), task.pti_threadnum > 0 else {
            previous[Key(pid: handle.pid, startTime: handle.processStartTime)] = nil
            return nil
        }

        let now = Date()
        let uptimeSeconds = max(0, now.timeIntervalSince(handle.startedAt))
        guard uptimeSeconds.isFinite else { return nil }
        let key = Key(pid: handle.pid, startTime: handle.processStartTime)
        let instant = ContinuousClock.now
        let userMicros = usage.ri_user_time
        let systemMicros = usage.ri_system_time
        let cpuUsage: Double
        if let prior = previous[key] {
            let elapsed = Self.seconds(from: prior.instant.duration(to: instant))
            let cpuDelta = Double(userMicros &- prior.userMicros) + Double(systemMicros &- prior.systemMicros)
            guard elapsed > 0 else { return nil }
            cpuUsage = max(0, cpuDelta / 1_000_000 / elapsed * 100)
        } else {
            let totalCPU = Double(userMicros) + Double(systemMicros)
            cpuUsage = uptimeSeconds > 0 ? max(0, totalCPU / 1_000_000 / uptimeSeconds * 100) : 0
        }
        previous[key] = CPUSample(instant: instant, userMicros: userMicros, systemMicros: systemMicros)
        previous = previous.filter { $0.value.instant.duration(to: instant) < .seconds(60) }

        return ProcessMetrics(instanceID: handle.instanceID,
                              sampledAt: now,
                              uptime: .seconds(uptimeSeconds),
                              cpuUsage: cpuUsage,
                              residentMemoryBytes: Int64(clamping: usage.ri_resident_size),
                              threadCount: Int(task.pti_threadnum))
    }

    public func forget(handle: ProcessHandle) async {
        previous[Key(pid: handle.pid, startTime: handle.processStartTime)] = nil
    }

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

    private static func seconds(from duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }
}
