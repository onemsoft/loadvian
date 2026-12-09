import Foundation

/// Cumulative CPU ticks across all logical CPUs (`host_statistics(HOST_CPU_LOAD_INFO)`).
/// The kernel exposes these as 32-bit `natural_t` counters, so they can wrap; only deltas are meaningful.
public struct CPUTicks: Sendable, Hashable, Codable {
    public var user: UInt64
    public var system: UInt64
    public var idle: UInt64
    public var nice: UInt64
    /// Width of the kernel counters (32 on current macOS). Used for wrap-aware deltas.
    public var counterBits: Int

    public init(user: UInt64, system: UInt64, idle: UInt64, nice: UInt64, counterBits: Int = 32) {
        self.user = user
        self.system = system
        self.idle = idle
        self.nice = nice
        self.counterBits = counterBits
    }
}

/// 1, 5 and 15 minute load averages (`getloadavg`). Run-queue based; not a utilization percentage.
public struct LoadAverages: Sendable, Hashable, Codable {
    public var oneMinute: Double
    public var fiveMinutes: Double
    public var fifteenMinutes: Double

    public init(oneMinute: Double, fiveMinutes: Double, fifteenMinutes: Double) {
        self.oneMinute = oneMinute
        self.fiveMinutes = fiveMinutes
        self.fifteenMinutes = fifteenMinutes
    }
}

/// Cumulative block-storage counters summed over all `IOBlockStorageDriver` instances.
/// Disk images and synthesized APFS containers can be counted more than once, so derived
/// throughput carries medium confidence at best. `driverCount` changes are discontinuities.
public struct DiskIOCounters: Sendable, Hashable, Codable {
    public var bytesRead: UInt64
    public var bytesWritten: UInt64
    public var readOperations: UInt64
    public var writeOperations: UInt64
    public var driverCount: Int

    public init(bytesRead: UInt64, bytesWritten: UInt64, readOperations: UInt64, writeOperations: UInt64,
                driverCount: Int) {
        self.bytesRead = bytesRead
        self.bytesWritten = bytesWritten
        self.readOperations = readOperations
        self.writeOperations = writeOperations
        self.driverCount = driverCount
    }
}

/// One host sample: the raw inputs for derived rates. Every field keeps its own validity.
public struct HostSample: Sendable, Hashable, Codable {
    public var sequence: UInt64
    public var collectedAt: MeasurementTimestamp
    /// `kern.boottime` in microseconds since the epoch; a change means the counters restarted.
    public var bootTimeMicroseconds: Measured<Int64>
    public var pressure: MemoryPressureReading
    public var swap: Measured<SwapUsage>
    public var vmCounters: Measured<VMCounters>
    public var cpuTicks: Measured<CPUTicks>
    public var loadAverages: Measured<LoadAverages>
    public var diskIO: Measured<DiskIOCounters>

    public init(sequence: UInt64, collectedAt: MeasurementTimestamp, bootTimeMicroseconds: Measured<Int64>,
                pressure: MemoryPressureReading, swap: Measured<SwapUsage>, vmCounters: Measured<VMCounters>,
                cpuTicks: Measured<CPUTicks>, loadAverages: Measured<LoadAverages>, diskIO: Measured<DiskIOCounters>) {
        self.sequence = sequence
        self.collectedAt = collectedAt
        self.bootTimeMicroseconds = bootTimeMicroseconds
        self.pressure = pressure
        self.swap = swap
        self.vmCounters = vmCounters
        self.cpuTicks = cpuTicks
        self.loadAverages = loadAverages
        self.diskIO = diskIO
    }
}

/// Rates derived from two consecutive `HostSample`s. Each value is valid only when both inputs
/// were valid, the interval was usable and no discontinuity was detected.
public struct HostRates: Sendable, Hashable, Codable {
    /// Elapsed monotonic time between the two samples.
    public var intervalSeconds: Measured<Double>
    public var swapInBytesPerSecond: Measured<Double>
    public var swapOutBytesPerSecond: Measured<Double>
    public var pageInBytesPerSecond: Measured<Double>
    public var pageOutBytesPerSecond: Measured<Double>
    public var compressionsPagesPerSecond: Measured<Double>
    public var decompressionsPagesPerSecond: Measured<Double>
    /// Share of all logical CPUs, 0...100. `user` includes `nice`.
    public var cpuUserPercent: Measured<Double>
    public var cpuSystemPercent: Measured<Double>
    public var cpuIdlePercent: Measured<Double>
    public var diskReadBytesPerSecond: Measured<Double>
    public var diskWriteBytesPerSecond: Measured<Double>
    /// Why the whole interval was rejected, if it was (first sample, sleep/wake, reboot, ...).
    public var intervalIssue: String?
    public var fromSequence: UInt64?
    public var toSequence: UInt64

    public init(intervalSeconds: Measured<Double>, swapInBytesPerSecond: Measured<Double>,
                swapOutBytesPerSecond: Measured<Double>, pageInBytesPerSecond: Measured<Double>,
                pageOutBytesPerSecond: Measured<Double>, compressionsPagesPerSecond: Measured<Double>,
                decompressionsPagesPerSecond: Measured<Double>, cpuUserPercent: Measured<Double>,
                cpuSystemPercent: Measured<Double>, cpuIdlePercent: Measured<Double>,
                diskReadBytesPerSecond: Measured<Double>, diskWriteBytesPerSecond: Measured<Double>,
                intervalIssue: String?, fromSequence: UInt64?, toSequence: UInt64) {
        self.intervalSeconds = intervalSeconds
        self.swapInBytesPerSecond = swapInBytesPerSecond
        self.swapOutBytesPerSecond = swapOutBytesPerSecond
        self.pageInBytesPerSecond = pageInBytesPerSecond
        self.pageOutBytesPerSecond = pageOutBytesPerSecond
        self.compressionsPagesPerSecond = compressionsPagesPerSecond
        self.decompressionsPagesPerSecond = decompressionsPagesPerSecond
        self.cpuUserPercent = cpuUserPercent
        self.cpuSystemPercent = cpuSystemPercent
        self.cpuIdlePercent = cpuIdlePercent
        self.diskReadBytesPerSecond = diskReadBytesPerSecond
        self.diskWriteBytesPerSecond = diskWriteBytesPerSecond
        self.intervalIssue = intervalIssue
        self.fromSequence = fromSequence
        self.toSequence = toSequence
    }
}

extension Measured {
    /// Returns this measurement marked `.stale` when it was taken more than `maxAgeSeconds` before `now`
    /// (monotonic time). A non-positive or reversed age is treated as stale too: it cannot be trusted.
    public func checkingFreshness(sampledAt: MeasurementTimestamp, now: MeasurementTimestamp,
                                  maxAgeSeconds: Double) -> Measured {
        guard validity == .valid else { return self }
        guard now.monotonicNanoseconds >= sampledAt.monotonicNanoseconds else {
            return .missing(unit: unit, source: source, validity: .stale, detail: "sample is from the future (clock domain mismatch)")
        }
        let age = Double(now.monotonicNanoseconds - sampledAt.monotonicNanoseconds) / 1e9
        if age > maxAgeSeconds {
            return .missing(unit: unit, source: source, validity: .stale,
                            detail: "age \(String(format: "%.1f", age))s > \(String(format: "%.1f", maxAgeSeconds))s")
        }
        return self
    }
}
