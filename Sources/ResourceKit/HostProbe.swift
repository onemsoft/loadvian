import Foundation
import SRMCore

/// Raw access to host facts. The Darwin implementation uses sysctl, Mach host statistics and
/// URL resource values only: no subprocesses, no recursive scans, no polling.
public protocol HostProbe: Sendable {
    func sysctlInteger(_ name: String) -> Result<Int64, ProbeFailure>
    func sysctlString(_ name: String) -> Result<String, ProbeFailure>
    func swapUsage() -> Result<SwapUsage, ProbeFailure>
    func vmCounters() -> Result<VMCounters, ProbeFailure>
    func volumeCapacity(path: String) -> Result<(total: Int64?, available: Int64?, important: Int64?), ProbeFailure>
    /// Phase 02: cumulative CPU ticks (`HOST_CPU_LOAD_INFO`).
    func cpuTicks() -> Result<CPUTicks, ProbeFailure>
    /// Phase 02: `getloadavg`.
    func loadAverages() -> Result<LoadAverages, ProbeFailure>
    /// Phase 02: cumulative block-storage counters (IOKit `IOBlockStorageDriver` "Statistics").
    func diskIOCounters() -> Result<DiskIOCounters, ProbeFailure>
    /// Phase 02: `kern.boottime` in microseconds since the epoch.
    func bootTimeMicroseconds() -> Result<Int64, ProbeFailure>
}

/// Defaults keep Phase 01 probes (and test fakes) source compatible: a probe that does not
/// implement a Phase 02 source reports it as unsupported, never as zero.
extension HostProbe {
    public func cpuTicks() -> Result<CPUTicks, ProbeFailure> {
        .failure(ProbeFailure(validity: .unsupported, detail: "cpu ticks not provided by this probe"))
    }
    public func loadAverages() -> Result<LoadAverages, ProbeFailure> {
        .failure(ProbeFailure(validity: .unsupported, detail: "load averages not provided by this probe"))
    }
    public func diskIOCounters() -> Result<DiskIOCounters, ProbeFailure> {
        .failure(ProbeFailure(validity: .unsupported, detail: "disk counters not provided by this probe"))
    }
    public func bootTimeMicroseconds() -> Result<Int64, ProbeFailure> {
        .failure(ProbeFailure(validity: .unsupported, detail: "boot time not provided by this probe"))
    }
}
