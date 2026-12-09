import Darwin
import Foundation
import IOKit
import SRMCore

/// The host port is obtained once per process: every `mach_host_self()` call adds a send right.
private let cachedHostPort: mach_port_t = mach_host_self()

public struct DarwinHostProbe: HostProbe {
    public init() {}

    public func sysctlInteger(_ name: String) -> Result<Int64, ProbeFailure> {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0 else { return .failure(.errno(errno, name)) }
        switch size {
        case MemoryLayout<Int32>.size:
            var v: Int32 = 0
            guard sysctlbyname(name, &v, &size, nil, 0) == 0 else { return .failure(.errno(errno, name)) }
            return .success(Int64(v))
        case MemoryLayout<Int64>.size:
            var v: Int64 = 0
            guard sysctlbyname(name, &v, &size, nil, 0) == 0 else { return .failure(.errno(errno, name)) }
            return .success(v)
        default:
            return .failure(ProbeFailure(validity: .invalidOutput, detail: "\(name): unexpected size \(size)"))
        }
    }

    public func sysctlString(_ name: String) -> Result<String, ProbeFailure> {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0 else { return .failure(.errno(errno, name)) }
        guard size > 0, size < 4096 else {
            return .failure(ProbeFailure(validity: .invalidOutput, detail: "\(name): unexpected size \(size)"))
        }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return .failure(.errno(errno, name)) }
        let bytes = buffer.prefix(while: { $0 != 0 })
        return .success(String(decoding: bytes, as: UTF8.self))
    }

    public func swapUsage() -> Result<SwapUsage, ProbeFailure> {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 else {
            return .failure(.errno(errno, "vm.swapusage"))
        }
        return .success(SwapUsage(totalBytes: usage.xsu_total, usedBytes: usage.xsu_used,
                                  availableBytes: usage.xsu_avail, encrypted: usage.xsu_encrypted != 0))
    }

    public func vmCounters() -> Result<VMCounters, ProbeFailure> {
        var stats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let host = cachedHostPort
        let kr = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else {
            return .failure(ProbeFailure(validity: .unavailable, detail: "host_statistics64: kern_return=\(kr)"))
        }
        var pageSize: vm_size_t = 0
        guard host_page_size(host, &pageSize) == KERN_SUCCESS, pageSize > 0 else {
            return .failure(ProbeFailure(validity: .unavailable, detail: "host_page_size failed"))
        }
        return .success(VMCounters(
            pageSizeBytes: UInt64(pageSize),
            freePages: UInt64(stats.free_count),
            activePages: UInt64(stats.active_count),
            inactivePages: UInt64(stats.inactive_count),
            speculativePages: UInt64(stats.speculative_count),
            wiredPages: UInt64(stats.wire_count),
            purgeablePages: UInt64(stats.purgeable_count),
            compressorPages: UInt64(stats.compressor_page_count),
            internalPages: UInt64(stats.internal_page_count),
            externalPages: UInt64(stats.external_page_count),
            cumulativeSwapins: UInt64(stats.swapins),
            cumulativeSwapouts: UInt64(stats.swapouts),
            cumulativeCompressions: UInt64(stats.compressions),
            cumulativeDecompressions: UInt64(stats.decompressions),
            cumulativePageins: UInt64(stats.pageins),
            cumulativePageouts: UInt64(stats.pageouts)
        ))
    }

    public func volumeCapacity(path: String) -> Result<(total: Int64?, available: Int64?, important: Int64?), ProbeFailure> {
        let url = URL(fileURLWithPath: path, isDirectory: true)
        do {
            let v = try url.resourceValues(forKeys: [
                .volumeTotalCapacityKey, .volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey,
            ])
            return .success((v.volumeTotalCapacity.map(Int64.init), v.volumeAvailableCapacity.map(Int64.init),
                             v.volumeAvailableCapacityForImportantUsage))
        } catch {
            return .failure(ProbeFailure(validity: .unavailable, detail: "volume resource values unavailable"))
        }
    }

    public func cpuTicks() -> Result<CPUTicks, ProbeFailure> {
        var info = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(cachedHostPort, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else {
            return .failure(ProbeFailure(validity: .unavailable, detail: "host_statistics(HOST_CPU_LOAD_INFO): kern_return=\(kr)"))
        }
        // cpu_ticks is a tuple indexed by CPU_STATE_USER(0), SYSTEM(1), IDLE(2), NICE(3).
        let t = info.cpu_ticks
        return .success(CPUTicks(user: UInt64(t.0), system: UInt64(t.1), idle: UInt64(t.2), nice: UInt64(t.3),
                                 counterBits: MemoryLayout.size(ofValue: t.0) * 8))
    }

    public func loadAverages() -> Result<LoadAverages, ProbeFailure> {
        var values = [Double](repeating: 0, count: 3)
        let n = getloadavg(&values, 3)
        guard n == 3, values.allSatisfy({ $0.isFinite && $0 >= 0 }) else {
            return .failure(ProbeFailure(validity: .unavailable, detail: "getloadavg returned \(n)"))
        }
        return .success(LoadAverages(oneMinute: values[0], fiveMinutes: values[1], fifteenMinutes: values[2]))
    }

    public func bootTimeMicroseconds() -> Result<Int64, ProbeFailure> {
        var tv = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &tv, &size, nil, 0) == 0 else { return .failure(.errno(errno, "kern.boottime")) }
        guard size == MemoryLayout<timeval>.size, tv.tv_sec > 0 else {
            return .failure(ProbeFailure(validity: .invalidOutput, detail: "kern.boottime: unexpected value"))
        }
        let (micros, overflow) = Int64(tv.tv_sec).multipliedReportingOverflow(by: 1_000_000)
        guard !overflow else { return .failure(ProbeFailure(validity: .invalidOutput, detail: "kern.boottime: overflow")) }
        return .success(micros + Int64(tv.tv_usec))
    }

    /// Reads only the "Statistics" dictionary of each `IOBlockStorageDriver`. No filesystem access,
    /// no per-process data. Counters are summed; a sum overflow is reported as invalid output.
    public func diskIOCounters() -> Result<DiskIOCounters, ProbeFailure> {
        guard let matching = IOServiceMatching("IOBlockStorageDriver") else {
            return .failure(ProbeFailure(validity: .unavailable, detail: "IOServiceMatching failed"))
        }
        var iterator: io_iterator_t = 0
        let kr = IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator)
        guard kr == KERN_SUCCESS else {
            return .failure(ProbeFailure(validity: .unavailable, detail: "IOServiceGetMatchingServices: kern_return=\(kr)"))
        }
        defer { IOObjectRelease(iterator) }
        var totals = (read: UInt64(0), written: UInt64(0), readOps: UInt64(0), writeOps: UInt64(0))
        var drivers = 0
        var overflow = false
        func add(_ a: inout UInt64, _ b: UInt64) {
            let r = a.addingReportingOverflow(b)
            a = r.partialValue
            overflow = overflow || r.overflow
        }
        func number(_ dict: NSDictionary, _ key: String) -> UInt64 {
            (dict[key] as? NSNumber)?.uint64Value ?? 0
        }
        while true {
            let service = IOIteratorNext(iterator)
            if service == 0 { break }
            defer { IOObjectRelease(service) }
            guard let raw = IORegistryEntryCreateCFProperty(service, "Statistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue(), let stats = raw as? NSDictionary else { continue }
            drivers += 1
            add(&totals.read, number(stats, "Bytes (Read)"))
            add(&totals.written, number(stats, "Bytes (Write)"))
            add(&totals.readOps, number(stats, "Operations (Read)"))
            add(&totals.writeOps, number(stats, "Operations (Write)"))
        }
        guard !overflow else { return .failure(ProbeFailure(validity: .invalidOutput, detail: "disk counter sum overflow")) }
        guard drivers > 0 else { return .failure(ProbeFailure(validity: .unavailable, detail: "no block storage statistics")) }
        return .success(DiskIOCounters(bytesRead: totals.read, bytesWritten: totals.written,
                                       readOperations: totals.readOps, writeOperations: totals.writeOps,
                                       driverCount: drivers))
    }
}
