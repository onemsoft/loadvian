import Foundation

/// A measurement timestamp: wall clock for humans/logs, monotonic for intervals.
/// The monotonic value is only comparable within one boot of the host.
public struct MeasurementTimestamp: Codable, Sendable, Hashable {
    public var wallClock: Date
    /// Nanoseconds from `CLOCK_MONOTONIC_RAW` (includes sleep, not wall-clock adjusted).
    public var monotonicNanoseconds: UInt64
    /// Nanoseconds from `CLOCK_UPTIME_RAW` (excludes sleep). Comparing its delta with the
    /// monotonic delta reveals a sleep/wake inside an interval. Optional: absent in Phase 01 JSON.
    public var uptimeNanoseconds: UInt64?

    public init(wallClock: Date, monotonicNanoseconds: UInt64, uptimeNanoseconds: UInt64? = nil) {
        self.wallClock = wallClock
        self.monotonicNanoseconds = monotonicNanoseconds
        self.uptimeNanoseconds = uptimeNanoseconds
    }
}

public protocol SRMClock: Sendable {
    func now() -> MeasurementTimestamp
}

public struct SystemClock: SRMClock {
    public init() {}
    public func now() -> MeasurementTimestamp {
        MeasurementTimestamp(wallClock: Date(), monotonicNanoseconds: clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW),
                             uptimeNanoseconds: clock_gettime_nsec_np(CLOCK_UPTIME_RAW))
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

/// Manually advanced clock for deterministic sampling tests. Monotonic and uptime advance together
/// unless `sleep(seconds:)` is used, which advances only the monotonic clock (simulated sleep/wake).
public final class ManualClock: SRMClock, @unchecked Sendable {
    private let lock = NSLock()
    private var current: MeasurementTimestamp

    public init(wallClockSeconds: TimeInterval = 1_800_000_000, monotonicNanoseconds: UInt64 = 1_000_000_000,
                uptimeNanoseconds: UInt64 = 1_000_000_000) {
        current = MeasurementTimestamp(wallClock: Date(timeIntervalSince1970: wallClockSeconds),
                                       monotonicNanoseconds: monotonicNanoseconds, uptimeNanoseconds: uptimeNanoseconds)
    }

    public func now() -> MeasurementTimestamp { lock.withLock { current } }

    public func advance(nanoseconds: UInt64) {
        lock.withLock {
            current.monotonicNanoseconds &+= nanoseconds
            current.uptimeNanoseconds = current.uptimeNanoseconds.map { $0 &+ nanoseconds }
            current.wallClock = current.wallClock.addingTimeInterval(Double(nanoseconds) / 1e9)
        }
    }

    public func advance(seconds: Double) { advance(nanoseconds: UInt64(seconds * 1e9)) }

    /// Simulates a wall-clock adjustment (NTP step, manual change): only the wall clock moves.
    public func adjustWallClock(seconds: Double) {
        lock.withLock { current.wallClock = current.wallClock.addingTimeInterval(seconds) }
    }

    /// Simulates the host sleeping: monotonic (and wall) time moves, uptime does not.
    public func sleep(seconds: Double) {
        lock.withLock {
            current.monotonicNanoseconds &+= UInt64(seconds * 1e9)
            current.wallClock = current.wallClock.addingTimeInterval(seconds)
        }
    }
}
