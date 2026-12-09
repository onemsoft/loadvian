import Foundation

/// A measurement timestamp: wall clock for humans/logs, monotonic for intervals.
/// The monotonic value is only comparable within one boot of the host.
public struct MeasurementTimestamp: Codable, Sendable, Hashable {
    public var wallClock: Date
    /// Nanoseconds from `CLOCK_MONOTONIC_RAW` (includes sleep, not wall-clock adjusted).
    public var monotonicNanoseconds: UInt64

    public init(wallClock: Date, monotonicNanoseconds: UInt64) {
        self.wallClock = wallClock
        self.monotonicNanoseconds = monotonicNanoseconds
    }
}

public protocol SRMClock: Sendable {
    func now() -> MeasurementTimestamp
}

public struct SystemClock: SRMClock {
    public init() {}
    public func now() -> MeasurementTimestamp {
        MeasurementTimestamp(wallClock: Date(), monotonicNanoseconds: clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW))
    }
}

/// Deterministic clock for tests and fixtures.
public struct FixedClock: SRMClock {
    public let timestamp: MeasurementTimestamp
    public init(_ timestamp: MeasurementTimestamp) { self.timestamp = timestamp }
    public init(wallClockSeconds: TimeInterval = 1_800_000_000, monotonicNanoseconds: UInt64 = 1_000_000_000) {
        self.timestamp = MeasurementTimestamp(
            wallClock: Date(timeIntervalSince1970: wallClockSeconds),
            monotonicNanoseconds: monotonicNanoseconds
        )
    }
    public func now() -> MeasurementTimestamp { timestamp }
}
