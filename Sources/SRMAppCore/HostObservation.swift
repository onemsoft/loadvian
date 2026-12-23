import Foundation
import ResourceKit
import SRMCore

/// Memory composition with Activity Monitor-compatible semantics, derived from one VM counter
/// sample. "Used" is informational: memory pressure, not free RAM, describes system health.
public struct MemoryComposition: Sendable, Hashable {
    public var physicalBytes: UInt64
    /// Anonymous memory minus purgeable (`internal − purgeable`).
    public var appBytes: UInt64
    public var wiredBytes: UInt64
    /// Physical memory occupied by the compressor.
    public var compressedBytes: UInt64
    /// File-backed and purgeable pages the system can reclaim (`external + purgeable`).
    public var cachedFilesBytes: UInt64
    public var freeBytes: UInt64

    public init(physicalBytes: UInt64, appBytes: UInt64, wiredBytes: UInt64, compressedBytes: UInt64, cachedFilesBytes: UInt64,
                freeBytes: UInt64) {
        self.physicalBytes = physicalBytes
        self.appBytes = appBytes
        self.wiredBytes = wiredBytes
        self.compressedBytes = compressedBytes
        self.cachedFilesBytes = cachedFilesBytes
        self.freeBytes = freeBytes
    }

    public var usedBytes: UInt64 { appBytes &+ wiredBytes &+ compressedBytes }

    public static func from(_ c: VMCounters, physicalBytes: UInt64) -> MemoryComposition {
        let p = c.pageSizeBytes
        func b(_ pages: UInt64) -> UInt64 { pages.multipliedReportingOverflow(by: p).partialValue }
        let app = c.internalPages > c.purgeablePages ? c.internalPages - c.purgeablePages : 0
        return MemoryComposition(physicalBytes: physicalBytes, appBytes: b(app), wiredBytes: b(c.wiredPages),
                                 compressedBytes: b(c.compressorPages),
                                 cachedFilesBytes: b(c.externalPages &+ c.purgeablePages),
                                 freeBytes: b(c.freePages &+ c.speculativePages))
    }
}

/// One observation of the host, as the app displays it. Every optional is nil when the source was
/// unavailable; nothing is filled in with a guess.
public struct HostReading: Sendable, Hashable {
    public var collectedAt: Date
    public var pressure: MemoryPressureState
    public var memory: MemoryComposition?
    public var swapTotalBytes: UInt64?
    public var swapUsedBytes: UInt64?
    /// Rates need two samples; nil on the first sample or across a discontinuity (sleep, reset).
    public var swapInBytesPerSecond: Double?
    public var swapOutBytesPerSecond: Double?
    public var cpuUserPercent: Double?
    public var cpuSystemPercent: Double?
    public var cpuBusyPercent: Double? {
        guard let u = cpuUserPercent, let s = cpuSystemPercent else { return nil }
        return min(100, max(0, u + s))
    }
    public var loadAverage1m: Double?
    public var intervalIssue: String?

    public init(collectedAt: Date, pressure: MemoryPressureState, memory: MemoryComposition? = nil,
                swapTotalBytes: UInt64? = nil, swapUsedBytes: UInt64? = nil, swapInBytesPerSecond: Double? = nil,
                swapOutBytesPerSecond: Double? = nil, cpuUserPercent: Double? = nil, cpuSystemPercent: Double? = nil,
                loadAverage1m: Double? = nil, intervalIssue: String? = nil) {
        self.collectedAt = collectedAt
        self.pressure = pressure
        self.memory = memory
        self.swapTotalBytes = swapTotalBytes
        self.swapUsedBytes = swapUsedBytes
        self.swapInBytesPerSecond = swapInBytesPerSecond
        self.swapOutBytesPerSecond = swapOutBytesPerSecond
        self.cpuUserPercent = cpuUserPercent
        self.cpuSystemPercent = cpuSystemPercent
        self.loadAverage1m = loadAverage1m
        self.intervalIssue = intervalIssue
    }
}

/// Volume capacity of the home volume (no traversal).
public struct VolumeReading: Sendable, Hashable {
    public var collectedAt: Date
    public var totalBytes: Int64?
    public var availableBytes: Int64?
    /// What macOS would make available for important use (includes purgeable space).
    public var importantUsageBytes: Int64?

    public init(collectedAt: Date, totalBytes: Int64?, availableBytes: Int64?, importantUsageBytes: Int64?) {
        self.collectedAt = collectedAt
        self.totalBytes = totalBytes
        self.availableBytes = availableBytes
        self.importantUsageBytes = importantUsageBytes
    }
}

/// One point of the bounded in-memory chart history.
public struct HostHistoryPoint: Sendable, Hashable, Identifiable {
    public var id: Date { time }
    public var time: Date
    public var pressureLevel: Int?
    public var usedMemoryBytes: UInt64?
    public var appBytes: UInt64?
    public var wiredBytes: UInt64?
    public var cachedFilesBytes: UInt64?
    public var compressedBytes: UInt64?
    public var swapUsedBytes: UInt64?
    public var swapInBytesPerSecond: Double?
    public var swapOutBytesPerSecond: Double?
    public var cpuUserPercent: Double?
    public var cpuSystemPercent: Double?

    public init(_ r: HostReading) {
        time = r.collectedAt
        pressureLevel = switch r.pressure {
        case .normal: 1
        case .warning: 2
        case .critical: 3
        case .unknown: nil
        }
        usedMemoryBytes = r.memory?.usedBytes
        appBytes = r.memory?.appBytes
        wiredBytes = r.memory?.wiredBytes
        cachedFilesBytes = r.memory?.cachedFilesBytes
        compressedBytes = r.memory?.compressedBytes
        swapUsedBytes = r.swapUsedBytes
        swapInBytesPerSecond = r.swapInBytesPerSecond
        swapOutBytesPerSecond = r.swapOutBytesPerSecond
        cpuUserPercent = r.cpuUserPercent
        cpuSystemPercent = r.cpuSystemPercent
    }
}

/// Read-only local host sampling for presentation (sysctl/Mach only; no subprocess, no traversal).
/// It reuses `HostCollector` and `RateCalculator` so the app shows exactly the measurement
/// semantics of `loadvian resources`. Thread-safe; call from a background task.
public final class LocalHostSampler: @unchecked Sendable {
    private let collector: HostCollector
    private let rates = RateCalculator()
    private let lock = NSLock()
    private var previous: HostSample?
    private var sequence: UInt64 = 0

    public init(collector: HostCollector = HostCollector()) { self.collector = collector }

    public func environment() -> HostEnvironment { collector.hostEnvironment() }

    public func read() -> HostReading {
        let (prev, seq) = lock.withLock { () -> (HostSample?, UInt64) in
            sequence += 1
            return (previous, sequence)
        }
        let s = collector.sample(sequence: seq)
        let r = rates.rates(previous: prev, current: s)
        lock.withLock { previous = s }
        return Self.reading(sample: s, rates: prev == nil ? nil : r, physicalBytes: physicalBytes())
    }

    public func volume() -> VolumeReading {
        let v = collector.resourceSnapshot().volume
        return VolumeReading(collectedAt: Date(), totalBytes: v.totalBytes.isValid ? v.totalBytes.value : nil,
                             availableBytes: v.availableBytes.isValid ? v.availableBytes.value : nil,
                             importantUsageBytes: v.availableForImportantUsageBytes.isValid
                                ? v.availableForImportantUsageBytes.value : nil)
    }

    private var cachedPhysical: UInt64?
    private func physicalBytes() -> UInt64? {
        if let p = lock.withLock({ cachedPhysical }) { return p }
        let env = collector.hostEnvironment()
        let p = env.physicalMemoryBytes.isValid ? env.physicalMemoryBytes.value : nil
        lock.withLock { cachedPhysical = p }
        return p
    }

    /// Pure mapping from one sample and its rates (testable with fixtures).
    public static func reading(sample s: HostSample, rates r: HostRates?, physicalBytes: UInt64?) -> HostReading {
        func v(_ m: Measured<Double>?) -> Double? {
            guard let m, m.isValid else { return nil }
            return m.value
        }
        let memory: MemoryComposition? = {
            guard s.vmCounters.isValid, let c = s.vmCounters.value, let physicalBytes else { return nil }
            return MemoryComposition.from(c, physicalBytes: physicalBytes)
        }()
        let swap = s.swap.isValid ? s.swap.value : nil
        let load = s.loadAverages.isValid ? s.loadAverages.value?.oneMinute : nil
        return HostReading(collectedAt: s.collectedAt.wallClock, pressure: s.pressure.state, memory: memory,
                           swapTotalBytes: swap?.totalBytes, swapUsedBytes: swap?.usedBytes,
                           swapInBytesPerSecond: v(r?.swapInBytesPerSecond),
                           swapOutBytesPerSecond: v(r?.swapOutBytesPerSecond),
                           cpuUserPercent: v(r?.cpuUserPercent), cpuSystemPercent: v(r?.cpuSystemPercent),
                           loadAverage1m: load, intervalIssue: r?.intervalIssue)
    }
}
