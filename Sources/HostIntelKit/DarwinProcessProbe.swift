import Darwin
import Foundation
import SRMCore

/// libproc / sysctl based process probe. Reads only: BSD info, executable path, rusage (own-user
/// processes), task info, and for `launchd_sim` alone the argument vector (UDIDs extracted, rest discarded).
public struct DarwinProcessProbe: ProcessProbe {
    public let currentUID: UInt32
    private let timebaseNumer: UInt64
    private let timebaseDenom: UInt64

    public init() {
        currentUID = getuid()
        var tb = mach_timebase_info_data_t()
        if mach_timebase_info(&tb) == KERN_SUCCESS, tb.denom != 0 {
            timebaseNumer = UInt64(tb.numer)
            timebaseDenom = UInt64(tb.denom)
        } else {
            timebaseNumer = 1
            timebaseDenom = 1
        }
    }

    public func listPIDs() -> Result<[Int32], ProbeFailure> {
        let n = proc_listallpids(nil, 0)
        guard n > 0 else { return .failure(.errno(errno, "proc_listallpids")) }
        // Headroom for processes started between the two calls.
        var pids = [pid_t](repeating: 0, count: Int(n) + 64)
        let got = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        guard got > 0 else { return .failure(.errno(errno, "proc_listallpids")) }
        return .success(Array(pids.prefix(Int(got))).filter { $0 > 0 })
    }

    public func read(pid: Int32) -> ProcessReadResult {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        let r = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size)
        guard r == size else {
            let e = errno
            return (e == EPERM || e == EACCES) ? .denied : .exited
        }
        let start = Int64(clamping: info.pbi_start_tvsec) &* 1_000_000 &+ Int64(clamping: info.pbi_start_tvusec)
        let identity = ProcessIdentity(pid: pid, startMicroseconds: start)
        let path = executablePath(pid)
        let comm = withUnsafeBytes(of: info.pbi_comm) { raw in
            String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
        let name = path.map { ($0 as NSString).lastPathComponent } ?? comm

        let usage = rusage(pid)
        let task = taskInfo(pid)
        return .record(ProcessRecord(
            identity: identity, parentPID: Int32(bitPattern: info.pbi_ppid), uid: info.pbi_uid,
            executablePath: path, name: name.isEmpty ? "pid-\(pid)" : name,
            footprintBytes: usage.footprint, residentBytes: usage.resident, virtualBytes: task,
            cpuTimeNanoseconds: usage.cpu))
    }

    public func owner(pid: Int32) -> ProcessOwner {
        for attempt in 0..<3 {
            if attempt > 0 { usleep(5_000) }
            var info = proc_bsdshortinfo()
            let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
            if proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size {
                return info.pbsi_status == UInt32(SZOMB) ? .gone : .user(info.pbsi_uid)
            }
            // Only ESRCH proves the end; signal 0 delivers nothing. Any other failure says nothing about the process.
            if errno == ESRCH || (kill(pid, 0) != 0 && errno == ESRCH) { return .gone }
        }
        return .unknown
    }

    private func executablePath(_ pid: Int32) -> String? {
        var buf = [UInt8](repeating: 0, count: 4096)
        let r = proc_pidpath(pid, &buf, UInt32(buf.count))
        guard r > 0 else { return nil }
        return String(decoding: buf.prefix(while: { $0 != 0 }), as: UTF8.self)
    }

    private func rusage(_ pid: Int32) -> (footprint: Measured<UInt64>, resident: Measured<UInt64>, cpu: Measured<UInt64>) {
        let src = "proc_pid_rusage(RUSAGE_INFO_V4)"
        var info = rusage_info_v4()
        let r = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        guard r == 0 else {
            let f = ProbeFailure.errno(errno, "proc_pid_rusage")
            let m = Measured<UInt64>.missing(unit: "bytes", source: src, validity: f.validity, detail: f.detail)
            return (m, m, .missing(unit: "ns", source: src, validity: f.validity, detail: f.detail))
        }
        // ri_user_time / ri_system_time are Mach absolute time units on Apple silicon.
        let ticks = info.ri_user_time &+ info.ri_system_time
        let (product, overflow) = ticks.multipliedReportingOverflow(by: timebaseNumer)
        let cpu: Measured<UInt64> = overflow
            ? .missing(unit: "ns", source: src, validity: .invalidOutput, detail: "cpu time overflow")
            : .valid(product / timebaseDenom, unit: "ns", source: src, confidence: .high)
        return (.valid(info.ri_phys_footprint, unit: "bytes", source: src, confidence: .high),
                .valid(info.ri_resident_size, unit: "bytes", source: src, confidence: .high), cpu)
    }

    private func taskInfo(_ pid: Int32) -> Measured<UInt64> {
        let src = "proc_pidinfo(PROC_PIDTASKINFO)"
        var info = proc_taskinfo()
        let size = Int32(MemoryLayout<proc_taskinfo>.size)
        let r = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size)
        guard r == size else {
            let f = ProbeFailure.errno(errno, "proc_pidinfo(PROC_PIDTASKINFO)")
            return .missing(unit: "bytes", source: src, validity: f.validity, detail: f.detail)
        }
        return .valid(info.pti_virtual_size, unit: "bytes", source: src, confidence: .high,
                      detail: "reserved address space, not memory use")
    }

    public func launchdSimUDIDs(pid: Int32) -> Result<[String], ProbeFailure> {
        // Guard here as well as in the caller: arguments are read for launchd_sim only.
        guard let path = executablePath(pid), (path as NSString).lastPathComponent == "launchd_sim" else {
            return .failure(ProbeFailure(validity: .unsupported, detail: "not a launchd_sim process"))
        }
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size, size <= 1 << 20 else {
            return .failure(.errno(errno, "KERN_PROCARGS2"))
        }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0 else { return .failure(.errno(errno, "KERN_PROCARGS2")) }
        return .success(ProcArgs.udids(inProcArgs2: Array(buf.prefix(size))))
    }

    public func bundleIdentifier(appPath: String) -> String? {
        let plist = (appPath as NSString).appendingPathComponent("Contents/Info.plist")
        guard let dict = NSDictionary(contentsOfFile: plist) else { return nil }
        return dict["CFBundleIdentifier"] as? String
    }
}

/// Parsing of the `KERN_PROCARGS2` layout: `argc` (Int32), the exec path, NUL padding, then `argc`
/// NUL-terminated arguments, then the environment. Only the `argc` arguments are examined and only
/// UUID-shaped substrings are returned; the environment block is never decoded.
enum ProcArgs {
    static func udids(inProcArgs2 buffer: [UInt8]) -> [String] {
        guard buffer.count > 4 else { return [] }
        let argc = Int(buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        guard argc > 0, argc < 4096 else { return [] }
        var i = 4
        while i < buffer.count, buffer[i] != 0 { i += 1 }      // exec path
        while i < buffer.count, buffer[i] == 0 { i += 1 }      // padding
        var found: [String] = []
        var seen = 0
        while i < buffer.count, seen < argc {
            let start = i
            while i < buffer.count, buffer[i] != 0 { i += 1 }
            let arg = String(decoding: buffer[start..<i], as: UTF8.self)
            found.append(contentsOf: UDIDScan.uuids(in: arg))
            seen += 1
            i += 1
        }
        var unique: [String] = []
        for u in found where !unique.contains(u) { unique.append(u) }
        return unique
    }
}

/// Finds canonical (upper-case) UUID substrings. ASCII only.
public enum UDIDScan {
    public static func uuids(in text: String) -> [String] {
        let bytes = Array(text.utf8)
        let groups = [8, 4, 4, 4, 12]
        let length = 36
        guard bytes.count >= length else { return [] }
        func isHex(_ b: UInt8) -> Bool {
            (b >= 48 && b <= 57) || (b >= 65 && b <= 70) || (b >= 97 && b <= 102)
        }
        var out: [String] = []
        var i = 0
        while i + length <= bytes.count {
            var ok = true
            var j = i
            for (g, n) in groups.enumerated() {
                for _ in 0..<n where ok {
                    if !isHex(bytes[j]) { ok = false }
                    j += 1
                }
                if !ok { break }
                if g < groups.count - 1 {
                    if bytes[j] != UInt8(ascii: "-") { ok = false; break }
                    j += 1
                }
            }
            // Reject matches embedded in a longer hex run.
            if ok, i > 0, isHex(bytes[i - 1]) || bytes[i - 1] == UInt8(ascii: "-") { ok = false }
            if ok, i + length < bytes.count, isHex(bytes[i + length]) || bytes[i + length] == UInt8(ascii: "-") { ok = false }
            if ok {
                out.append(String(decoding: bytes[i..<(i + length)], as: UTF8.self).uppercased())
                i += length
            } else {
                i += 1
            }
        }
        return out
    }
}
