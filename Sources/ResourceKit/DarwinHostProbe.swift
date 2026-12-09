import Darwin
import Foundation
import SRMCore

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
        let host = mach_host_self()
        // Note: each mach_host_self() call adds a send-right reference. Acceptable for a single-shot
        // CLI; a long-running daemon must cache the host port (tracked for Phase 02+).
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
}
