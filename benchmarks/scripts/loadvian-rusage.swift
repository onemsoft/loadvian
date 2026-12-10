// Read-only per-process resource sampler for the M5-C overhead report (docs/benchmarks/m5-c-overhead.md).
// Usage: swift loadvian-rusage.swift <seconds> <label=pid>...
// Reads proc_pid_rusage (RUSAGE_INFO_V4) at the start and end of the window and prints, per process:
// physical footprint (phys_footprint, what Activity Monitor calls Memory) and resident size (RSS) at the
// end, average CPU over the window (user+system time delta / wall time; own threads, and reaped child
// processes such as simctl separately), and the OS-reported logical
// disk bytes written during the window. Logical OS write counters are not physical SSD NAND writes.
// It never signals, attaches to or changes the observed processes.
import Darwin
import Foundation

struct Sample {
    var footprint: UInt64
    var resident: UInt64
    var cpuNanoseconds: UInt64
    var bytesWritten: UInt64
    var bytesRead: UInt64
    var childCPUNanoseconds: UInt64
}

func sample(_ pid: Int32) -> Sample? {
    var info = rusage_info_v4()
    let rc = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
    }
    guard rc == 0 else { return nil }
    var tb = mach_timebase_info_data_t()
    mach_timebase_info(&tb)
    let ticks = info.ri_user_time + info.ri_system_time
    let ns = ticks * UInt64(tb.numer) / UInt64(tb.denom)
    let child = (info.ri_child_user_time + info.ri_child_system_time) * UInt64(tb.numer) / UInt64(tb.denom)
    return Sample(footprint: info.ri_phys_footprint, resident: info.ri_resident_size, cpuNanoseconds: ns,
                  bytesWritten: info.ri_diskio_byteswritten, bytesRead: info.ri_diskio_bytesread, childCPUNanoseconds: child)
}

let args = CommandLine.arguments.dropFirst()
guard let first = args.first, let seconds = Double(first), seconds > 0 else {
    FileHandle.standardError.write(Data("usage: loadvian-rusage <seconds> <label=pid>...\n".utf8))
    exit(64)
}
let targets: [(String, Int32)] = args.dropFirst().compactMap {
    let p = $0.split(separator: "=", maxSplits: 1)
    guard p.count == 2, let pid = Int32(p[1]) else { return nil }
    return (String(p[0]), pid)
}
let start = targets.map { ($0.0, $0.1, sample($0.1)) }
let t0 = Date()
Thread.sleep(forTimeInterval: seconds)
let wall = Date().timeIntervalSince(t0)
func mib(_ b: UInt64) -> String { String(format: "%.1f MiB", Double(b) / 1_048_576) }
print("window_seconds=\(String(format: "%.1f", wall))")
for (label, pid, s0) in start {
    // A counter that went backwards means the pid was reused during the window.
    guard let s0, let s1 = sample(pid), s1.cpuNanoseconds >= s0.cpuNanoseconds, s1.bytesWritten >= s0.bytesWritten,
          s1.childCPUNanoseconds >= s0.childCPUNanoseconds
    else { print("\(label) pid=\(pid) unavailable"); continue }
    let cpu = Double(s1.cpuNanoseconds - s0.cpuNanoseconds) / 1e9 / wall * 100
    let written = s1.bytesWritten - s0.bytesWritten
    let childCPU = Double(s1.childCPUNanoseconds - s0.childCPUNanoseconds) / 1e9 / wall * 100
    print("\(label) pid=\(pid) footprint=\(mib(s1.footprint)) rss=\(mib(s1.resident)) "
          + "cpu_avg=\(String(format: "%.2f", cpu))% reaped_children_cpu_avg=\(String(format: "%.2f", childCPU))% disk_written_window=\(written) B "
          + "disk_written_total=\(s1.bytesWritten) B")
}
