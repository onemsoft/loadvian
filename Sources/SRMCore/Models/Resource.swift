import Foundation

/// Kernel memory pressure level (`kern.memorystatus_vm_pressure_level`).
/// 1 = normal, 2 = warning, 4 = critical. Anything else is unknown and must be treated as unsafe
/// by any future admission logic (D-008). Phase 01 does not implement admission.
public enum MemoryPressureState: Sendable, Hashable, Codable {
    case normal
    case warning
    case critical
    case unknown(rawLevel: Int?)

    public init(rawLevel: Int?) {
        switch rawLevel {
        case 1: self = .normal
        case 2: self = .warning
        case 4: self = .critical
        default: self = .unknown(rawLevel: rawLevel)
        }
    }

    public var label: String {
        switch self {
        case .normal: "normal"
        case .warning: "warning"
        case .critical: "critical"
        case .unknown: "unknown"
        }
    }

    public var isKnown: Bool {
        if case .unknown = self { return false }
        return true
    }

    private enum CodingKeys: String, CodingKey { case state, rawLevel }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let raw = try c.decodeIfPresent(Int.self, forKey: .rawLevel)
        let label = try c.decode(String.self, forKey: .state)
        let parsed = MemoryPressureState(rawLevel: raw)
        self = parsed.label == label ? parsed : .unknown(rawLevel: raw)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(label, forKey: .state)
        switch self {
        case .normal: try c.encode(1, forKey: .rawLevel)
        case .warning: try c.encode(2, forKey: .rawLevel)
        case .critical: try c.encode(4, forKey: .rawLevel)
        case .unknown(let raw): try c.encodeIfPresent(raw, forKey: .rawLevel)
        }
    }
}

public struct MemoryPressureReading: Sendable, Hashable, Codable {
    public var state: MemoryPressureState
    public var level: Measured<Int>

    public init(level: Measured<Int>) {
        self.level = level
        self.state = MemoryPressureState(rawLevel: level.value)
    }
}

/// `vm.swapusage`. Swap occupancy is informational only; swap-out RATE is the dynamic signal (D-008).
public struct SwapUsage: Sendable, Hashable, Codable {
    public var totalBytes: UInt64
    public var usedBytes: UInt64
    public var availableBytes: UInt64
    public var encrypted: Bool

    public init(totalBytes: UInt64, usedBytes: UInt64, availableBytes: UInt64, encrypted: Bool) {
        self.totalBytes = totalBytes
        self.usedBytes = usedBytes
        self.availableBytes = availableBytes
        self.encrypted = encrypted
    }
}

/// Raw `host_statistics64(HOST_VM_INFO64)` counters. Page counts are in pages of `pageSizeBytes`;
/// cumulative counters are since boot and only meaningful as deltas.
public struct VMCounters: Sendable, Hashable, Codable {
    public var pageSizeBytes: UInt64
    public var freePages: UInt64
    public var activePages: UInt64
    public var inactivePages: UInt64
    public var speculativePages: UInt64
    public var wiredPages: UInt64
    public var purgeablePages: UInt64
    public var compressorPages: UInt64
    public var internalPages: UInt64
    public var externalPages: UInt64
    public var cumulativeSwapins: UInt64
    public var cumulativeSwapouts: UInt64
    public var cumulativeCompressions: UInt64
    public var cumulativeDecompressions: UInt64
    public var cumulativePageins: UInt64
    public var cumulativePageouts: UInt64

    public init(pageSizeBytes: UInt64, freePages: UInt64, activePages: UInt64, inactivePages: UInt64,
                speculativePages: UInt64, wiredPages: UInt64, purgeablePages: UInt64, compressorPages: UInt64,
                internalPages: UInt64, externalPages: UInt64, cumulativeSwapins: UInt64,
                cumulativeSwapouts: UInt64, cumulativeCompressions: UInt64, cumulativeDecompressions: UInt64,
                cumulativePageins: UInt64, cumulativePageouts: UInt64) {
        self.pageSizeBytes = pageSizeBytes
        self.freePages = freePages
        self.activePages = activePages
        self.inactivePages = inactivePages
        self.speculativePages = speculativePages
        self.wiredPages = wiredPages
        self.purgeablePages = purgeablePages
        self.compressorPages = compressorPages
        self.internalPages = internalPages
        self.externalPages = externalPages
        self.cumulativeSwapins = cumulativeSwapins
        self.cumulativeSwapouts = cumulativeSwapouts
        self.cumulativeCompressions = cumulativeCompressions
        self.cumulativeDecompressions = cumulativeDecompressions
        self.cumulativePageins = cumulativePageins
        self.cumulativePageouts = cumulativePageouts
    }
}

public struct VolumeCapacity: Sendable, Hashable, Codable {
    /// Sanitized label of the path whose volume was measured (for example `~`).
    public var pathLabel: String
    public var totalBytes: Measured<Int64>
    public var availableBytes: Measured<Int64>
    /// `volumeAvailableCapacityForImportantUsage`: includes purgeable space macOS may free.
    public var availableForImportantUsageBytes: Measured<Int64>

    public init(pathLabel: String, totalBytes: Measured<Int64>, availableBytes: Measured<Int64>,
                availableForImportantUsageBytes: Measured<Int64>) {
        self.pathLabel = pathLabel
        self.totalBytes = totalBytes
        self.availableBytes = availableBytes
        self.availableForImportantUsageBytes = availableForImportantUsageBytes
    }
}

public struct MemorySnapshot: Sendable, Hashable, Codable {
    public var physicalBytes: Measured<UInt64>
    public var pressure: MemoryPressureReading
    public var swap: Measured<SwapUsage>
    public var vmCounters: Measured<VMCounters>
    /// compressorPages * pageSize. Derived; NOT "used memory".
    public var compressorOccupiedBytes: Measured<UInt64>
    /// wiredPages * pageSize. Derived.
    public var wiredBytes: Measured<UInt64>

    public init(physicalBytes: Measured<UInt64>, pressure: MemoryPressureReading, swap: Measured<SwapUsage>,
                vmCounters: Measured<VMCounters>, compressorOccupiedBytes: Measured<UInt64>,
                wiredBytes: Measured<UInt64>) {
        self.physicalBytes = physicalBytes
        self.pressure = pressure
        self.swap = swap
        self.vmCounters = vmCounters
        self.compressorOccupiedBytes = compressorOccupiedBytes
        self.wiredBytes = wiredBytes
    }
}

/// Foundational, single-shot host resource snapshot. No polling, no policy, no admission.
/// It intentionally does not report a simplistic "available memory" number.
public struct ResourceSnapshot: Sendable, Hashable, Codable {
    public var memory: MemorySnapshot
    public var cpu: CPUConfiguration
    public var volume: VolumeCapacity
    /// Phase 02 (additive, optional in JSON): 1/5/15 minute load averages.
    public var loadAverages: Measured<LoadAverages>?
    public var notes: [String]
    public var collectedAt: MeasurementTimestamp

    public init(memory: MemorySnapshot, cpu: CPUConfiguration, volume: VolumeCapacity,
                notes: [String], collectedAt: MeasurementTimestamp, loadAverages: Measured<LoadAverages>? = nil) {
        self.memory = memory
        self.cpu = cpu
        self.volume = volume
        self.loadAverages = loadAverages
        self.notes = notes
        self.collectedAt = collectedAt
    }
}
