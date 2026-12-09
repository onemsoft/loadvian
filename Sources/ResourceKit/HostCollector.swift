import Foundation
import SRMCore

/// Builds `HostEnvironment` and `ResourceSnapshot` from a `HostProbe`.
/// Single-shot: every call reads the sources once. No polling, no policy, no admission.
public struct HostCollector: Sendable {
    private let probe: any HostProbe
    private let clock: any SRMClock
    private let volumePath: String
    private let volumeLabel: String

    public init(probe: any HostProbe = DarwinHostProbe(), clock: any SRMClock = SystemClock(),
                volumePath: String = NSHomeDirectory(), volumeLabel: String = "~") {
        self.probe = probe
        self.clock = clock
        self.volumePath = volumePath
        self.volumeLabel = volumeLabel
    }

    public static let snapshotNotes = [
        "No 'available memory' figure is reported: free page counts are not a reliable admission signal on macOS.",
        "Swap occupancy is informational; swap-out rate (delta of cumulativeSwapouts) is the dynamic signal.",
        "Unknown memory pressure must be treated as unsafe by any future admission logic.",
        "Cumulative VM counters are since boot; compare two snapshots for rates.",
    ]

    public func hostEnvironment() -> HostEnvironment {
        HostEnvironment(
            architecture: string("hw.machine"),
            modelIdentifier: string("hw.model"),
            osProductVersion: string("kern.osproductversion"),
            osBuildVersion: string("kern.osversion"),
            physicalMemoryBytes: unsigned("hw.memsize", unit: "bytes"),
            cpu: cpuConfiguration(),
            runningTranslated: translated(),
            collectedAt: clock.now()
        )
    }

    public func resourceSnapshot() -> ResourceSnapshot {
        let now = clock.now()
        let pressureSource = "sysctl kern.memorystatus_vm_pressure_level"
        let level: Measured<Int>
        switch probe.sysctlInteger("kern.memorystatus_vm_pressure_level") {
        case .success(let v): level = .valid(Int(v), unit: "level", source: pressureSource)
        case .failure(let f): level = .missing(unit: "level", source: pressureSource, validity: f.validity, detail: f.detail)
        }

        let swap: Measured<SwapUsage>
        switch probe.swapUsage() {
        case .success(let s): swap = .valid(s, unit: "bytes", source: "sysctl vm.swapusage")
        case .failure(let f): swap = .missing(unit: "bytes", source: "sysctl vm.swapusage", validity: f.validity, detail: f.detail)
        }

        let vmSource = "host_statistics64(HOST_VM_INFO64)"
        let vm: Measured<VMCounters>
        let compressor: Measured<UInt64>
        let wired: Measured<UInt64>
        switch probe.vmCounters() {
        case .success(let c):
            vm = .valid(c, unit: "pages", source: vmSource)
            compressor = Self.pagesToBytes(c.compressorPages, c.pageSizeBytes, source: vmSource)
            wired = Self.pagesToBytes(c.wiredPages, c.pageSizeBytes, source: vmSource)
        case .failure(let f):
            vm = .missing(unit: "pages", source: vmSource, validity: f.validity, detail: f.detail)
            compressor = .missing(unit: "bytes", source: vmSource, validity: f.validity, detail: f.detail)
            wired = .missing(unit: "bytes", source: vmSource, validity: f.validity, detail: f.detail)
        }

        let memory = MemorySnapshot(
            physicalBytes: unsigned("hw.memsize", unit: "bytes"),
            pressure: MemoryPressureReading(level: level),
            swap: swap,
            vmCounters: vm,
            compressorOccupiedBytes: compressor,
            wiredBytes: wired
        )
        return ResourceSnapshot(memory: memory, cpu: cpuConfiguration(), volume: volume(),
                                notes: Self.snapshotNotes, collectedAt: now)
    }

    static func pagesToBytes(_ pages: UInt64, _ pageSize: UInt64, source: String) -> Measured<UInt64> {
        let r = pages.multipliedReportingOverflow(by: pageSize)
        if r.overflow {
            return .missing(unit: "bytes", source: source, validity: .invalidOutput, detail: "overflow")
        }
        return .valid(r.partialValue, unit: "bytes", source: source, derivation: .derived)
    }

    private func cpuConfiguration() -> CPUConfiguration {
        CPUConfiguration(
            logicalCores: int("hw.logicalcpu", unit: "cores"),
            physicalCores: int("hw.physicalcpu", unit: "cores"),
            performanceCores: int("hw.perflevel0.physicalcpu", unit: "cores"),
            efficiencyCores: int("hw.perflevel1.physicalcpu", unit: "cores")
        )
    }

    private func volume() -> VolumeCapacity {
        let source = "URLResourceValues(volume capacity)"
        switch probe.volumeCapacity(path: volumePath) {
        case .success(let v):
            func m(_ x: Int64?) -> Measured<Int64> {
                x.map { .valid($0, unit: "bytes", source: source) }
                    ?? .missing(unit: "bytes", source: source, validity: .unavailable)
            }
            return VolumeCapacity(pathLabel: volumeLabel, totalBytes: m(v.total), availableBytes: m(v.available),
                                  availableForImportantUsageBytes: m(v.important))
        case .failure(let f):
            let missing = Measured<Int64>.missing(unit: "bytes", source: source, validity: f.validity, detail: f.detail)
            return VolumeCapacity(pathLabel: volumeLabel, totalBytes: missing, availableBytes: missing,
                                  availableForImportantUsageBytes: missing)
        }
    }

    private func string(_ name: String) -> Measured<String> {
        switch probe.sysctlString(name) {
        case .success(let s) where !s.isEmpty: .valid(s, unit: "text", source: "sysctl \(name)")
        case .success: .missing(unit: "text", source: "sysctl \(name)", validity: .invalidOutput, detail: "empty")
        case .failure(let f): .missing(unit: "text", source: "sysctl \(name)", validity: f.validity, detail: f.detail)
        }
    }

    private func int(_ name: String, unit: String) -> Measured<Int> {
        switch probe.sysctlInteger(name) {
        case .success(let v) where v >= 0: .valid(Int(v), unit: unit, source: "sysctl \(name)")
        case .success: .missing(unit: unit, source: "sysctl \(name)", validity: .invalidOutput, detail: "negative")
        case .failure(let f): .missing(unit: unit, source: "sysctl \(name)", validity: f.validity, detail: f.detail)
        }
    }

    private func unsigned(_ name: String, unit: String) -> Measured<UInt64> {
        switch probe.sysctlInteger(name) {
        case .success(let v) where v > 0: .valid(UInt64(v), unit: unit, source: "sysctl \(name)")
        case .success: .missing(unit: unit, source: "sysctl \(name)", validity: .invalidOutput, detail: "non-positive")
        case .failure(let f): .missing(unit: unit, source: "sysctl \(name)", validity: f.validity, detail: f.detail)
        }
    }

    private func translated() -> Measured<Bool> {
        switch probe.sysctlInteger("sysctl.proc_translated") {
        case .success(let v): .valid(v == 1, unit: "flag", source: "sysctl sysctl.proc_translated")
        // ENOENT means the key does not exist: the process is native.
        case .failure(let f) where f.validity == .unsupported:
            .valid(false, unit: "flag", source: "sysctl sysctl.proc_translated")
        case .failure(let f):
            .missing(unit: "flag", source: "sysctl sysctl.proc_translated", validity: f.validity, detail: f.detail)
        }
    }
}
