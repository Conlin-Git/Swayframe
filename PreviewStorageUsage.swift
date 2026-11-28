import Darwin
import Foundation

struct PreviewStorageUsage: Sendable {
    let cacheBytes: Int64
    let memoryBytes: Int64?

    static func format(_ bytes: Int64) -> String {
        let gigabytes = bytes >= 1_000_000_000
        let amount = Double(bytes) / (gigabytes ? 1_000_000_000 : 1_000_000)
        if bytes > 0 && amount < 0.01 { return "<0.01 MB" }
        let value = amount.formatted(.number.precision(.fractionLength(0...2)).rounded(rule: .down))
        return "\(value) \(gigabytes ? "GB" : "MB")"
    }

    static func applicationMemory(helper: URL?) -> Int64? {
        guard let main = physicalFootprint(of: getpid()) else { return nil }
        guard let helper, let pid = processID(for: helper) else { return main }
        return main + (physicalFootprint(of: pid) ?? 0)
    }

    private static func physicalFootprint(of pid: pid_t) -> Int64? {
        var info = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
            }
        }
        return status == 0 ? Int64(clamping: info.ri_phys_footprint) : nil
    }

    private static func processID(for helper: URL) -> pid_t? {
        let uid = getuid()
        let stride = MemoryLayout<pid_t>.stride
        let expectedBytes = proc_listpids(UInt32(PROC_UID_ONLY), uid, nil, 0)
        guard expectedBytes > 0 else { return nil }
        var pids = [pid_t](repeating: 0, count: Int(expectedBytes) / stride + 32)
        let bytes = pids.withUnsafeMutableBytes {
            proc_listpids(UInt32(PROC_UID_ONLY), uid, $0.baseAddress, Int32($0.count))
        }
        let expectedPath = helper.resolvingSymlinksInPath().path
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        for pid in pids.prefix(max(0, Int(bytes)) / stride) where pid > 0 {
            let length = path.withUnsafeMutableBufferPointer { proc_pidpath(pid, $0.baseAddress, UInt32($0.count)) }
            guard length > 0 else { continue }
            let executable = path.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
            if executable == expectedPath { return pid }
        }
        return nil
    }
}
