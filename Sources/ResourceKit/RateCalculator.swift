import Foundation
import SRMCore

/// Pure derivation of rates from two `HostSample`s. No I/O, no clocks: fully deterministic.
///
/// Rules (docs/resource-measurement-methodology.md):
/// - Intervals use monotonic time only. Wall clock is never used for rates.
/// - No previous sample, missing inputs or a too-short interval give `insufficient_data`, never zero.
/// - A non-positive monotonic interval gives `invalid_output`.
/// - A reboot (boot time changed), a sleep/wake inside the interval, or a decreasing 64-bit counter
///   gives `discontinuity`. 32-bit CPU tick counters are unwrapped modulo 2^32.
/// - Very long intervals stay valid but drop to medium confidence (averaging hides bursts).
public struct RateCalculator: Sendable {
    public struct Policy: Sendable, Hashable {
        /// Intervals shorter than this are too noisy for rates.
        public var minimumIntervalSeconds: Double
        /// Intervals longer than this are averaged too much for high confidence.
        public var highConfidenceMaximumIntervalSeconds: Double
        /// Monotonic-minus-uptime growth above this means the host slept inside the interval.
        public var sleepToleranceSeconds: Double

        public init(minimumIntervalSeconds: Double = 0.5, highConfidenceMaximumIntervalSeconds: Double = 60,
                    sleepToleranceSeconds: Double = 1.0) {
            self.minimumIntervalSeconds = minimumIntervalSeconds
            self.highConfidenceMaximumIntervalSeconds = highConfidenceMaximumIntervalSeconds
            self.sleepToleranceSeconds = sleepToleranceSeconds
        }
    }

    public var policy: Policy
    public init(policy: Policy = Policy()) { self.policy = policy }

    private static let vmSource = "delta host_statistics64(HOST_VM_INFO64)"
    private static let cpuSource = "delta host_statistics(HOST_CPU_LOAD_INFO)"
    private static let diskSource = "delta IOBlockStorageDriver Statistics"

    public func rates(previous: HostSample?, current: HostSample) -> HostRates {
        guard let previous else {
            return Self.allMissing(validity: .insufficientData, reason: "first sample: no previous sample",
                                   from: nil, to: current.sequence)
        }
        switch intervalSeconds(previous, current) {
        case .failure(let issue):
            return Self.allMissing(validity: issue.validity, reason: issue.reason, from: previous.sequence,
                                   to: current.sequence)
        case .success(let seconds):
            let confidence: MeasurementConfidence = seconds > policy.highConfidenceMaximumIntervalSeconds ? .medium : .high
            let vm = vmRates(previous.vmCounters, current.vmCounters, seconds, confidence)
            let cpu = cpuRates(previous.cpuTicks, current.cpuTicks, confidence)
            let disk = diskRates(previous.diskIO, current.diskIO, seconds)
            return HostRates(
                intervalSeconds: .valid(seconds, unit: "s", source: "CLOCK_MONOTONIC_RAW delta", derivation: .derived,
                                        confidence: .high),
                swapInBytesPerSecond: vm.swapIn, swapOutBytesPerSecond: vm.swapOut,
                pageInBytesPerSecond: vm.pageIn, pageOutBytesPerSecond: vm.pageOut,
                compressionsPagesPerSecond: vm.compressions, decompressionsPagesPerSecond: vm.decompressions,
                cpuUserPercent: cpu.user, cpuSystemPercent: cpu.system, cpuIdlePercent: cpu.idle,
                diskReadBytesPerSecond: disk.read, diskWriteBytesPerSecond: disk.write,
                intervalIssue: nil, fromSequence: previous.sequence, toSequence: current.sequence)
        }
    }

    // MARK: - Interval

    struct IntervalIssue: Error, Equatable {
        var validity: MeasurementValidity
        var reason: String
        init(_ validity: MeasurementValidity, _ reason: String) {
            self.validity = validity
            self.reason = reason
        }
    }

    func intervalSeconds(_ previous: HostSample, _ current: HostSample) -> Result<Double, IntervalIssue> {
        let a = previous.collectedAt, b = current.collectedAt
        guard b.monotonicNanoseconds > a.monotonicNanoseconds else {
            return .failure(IntervalIssue(.invalidOutput, "non-positive monotonic interval"))
        }
        if let bootA = previous.bootTimeMicroseconds.value, let bootB = current.bootTimeMicroseconds.value, bootA != bootB {
            return .failure(IntervalIssue(.discontinuity, "host rebooted between samples"))
        }
        let monoDelta = b.monotonicNanoseconds - a.monotonicNanoseconds
        if let upA = a.uptimeNanoseconds, let upB = b.uptimeNanoseconds {
            guard upB >= upA else { return .failure(IntervalIssue(.discontinuity, "uptime clock went backwards")) }
            let upDelta = upB - upA
            if monoDelta > upDelta, Double(monoDelta - upDelta) / 1e9 > policy.sleepToleranceSeconds {
                return .failure(IntervalIssue(.discontinuity, "host slept during the interval"))
            }
        }
        let seconds = Double(monoDelta) / 1e9
        guard seconds >= policy.minimumIntervalSeconds else {
            return .failure(IntervalIssue(.insufficientData, "interval \(String(format: "%.3f", seconds))s shorter than minimum"))
        }
        return .success(seconds)
    }

    // MARK: - Counter deltas

    /// Delta of a monotonically increasing counter. nil means the counter decreased (reset).
    static func delta(_ old: UInt64, _ new: UInt64, counterBits: Int = 64) -> UInt64? {
        if counterBits >= 64 { return new >= old ? new - old : nil }
        let modulus = UInt64(1) << UInt64(counterBits)
        guard old < modulus, new < modulus else { return nil }
        return new >= old ? new - old : (modulus - old) + new
    }

    struct VMRates {
        var swapIn, swapOut, pageIn, pageOut, compressions, decompressions: Measured<Double>
    }

    func vmRates(_ a: Measured<VMCounters>, _ b: Measured<VMCounters>, _ seconds: Double,
                 _ confidence: MeasurementConfidence) -> VMRates {
        func missing(_ unit: String, _ v: MeasurementValidity, _ d: String) -> Measured<Double> {
            .missing(unit: unit, source: Self.vmSource, validity: v, detail: d)
        }
        guard let old = a.value, let new = b.value else {
            let (v, d) = Self.inputProblem(a, b)
            return VMRates(swapIn: missing("B/s", v, d), swapOut: missing("B/s", v, d), pageIn: missing("B/s", v, d),
                           pageOut: missing("B/s", v, d), compressions: missing("pages/s", v, d),
                           decompressions: missing("pages/s", v, d))
        }
        guard old.pageSizeBytes == new.pageSizeBytes, new.pageSizeBytes > 0 else {
            let d = "page size changed"
            return VMRates(swapIn: missing("B/s", .discontinuity, d), swapOut: missing("B/s", .discontinuity, d),
                           pageIn: missing("B/s", .discontinuity, d), pageOut: missing("B/s", .discontinuity, d),
                           compressions: missing("pages/s", .discontinuity, d),
                           decompressions: missing("pages/s", .discontinuity, d))
        }
        let page = Double(new.pageSizeBytes)
        func rate(_ o: UInt64, _ n: UInt64, bytes: Bool) -> Measured<Double> {
            let unit = bytes ? "B/s" : "pages/s"
            guard let d = Self.delta(o, n) else { return missing(unit, .discontinuity, "counter decreased (reset)") }
            let value = Double(d) * (bytes ? page : 1) / seconds
            return .valid(value, unit: unit, source: Self.vmSource, derivation: .derived, confidence: confidence)
        }
        return VMRates(
            swapIn: rate(old.cumulativeSwapins, new.cumulativeSwapins, bytes: true),
            swapOut: rate(old.cumulativeSwapouts, new.cumulativeSwapouts, bytes: true),
            pageIn: rate(old.cumulativePageins, new.cumulativePageins, bytes: true),
            pageOut: rate(old.cumulativePageouts, new.cumulativePageouts, bytes: true),
            compressions: rate(old.cumulativeCompressions, new.cumulativeCompressions, bytes: false),
            decompressions: rate(old.cumulativeDecompressions, new.cumulativeDecompressions, bytes: false))
    }

    func cpuRates(_ a: Measured<CPUTicks>, _ b: Measured<CPUTicks>, _ confidence: MeasurementConfidence)
        -> (user: Measured<Double>, system: Measured<Double>, idle: Measured<Double>) {
        func missing(_ v: MeasurementValidity, _ d: String) -> Measured<Double> {
            .missing(unit: "%", source: Self.cpuSource, validity: v, detail: d)
        }
        guard let old = a.value, let new = b.value else {
            let (v, d) = Self.inputProblem(a, b)
            return (missing(v, d), missing(v, d), missing(v, d))
        }
        let bits = min(old.counterBits, new.counterBits)
        guard let du = Self.delta(old.user, new.user, counterBits: bits),
              let ds = Self.delta(old.system, new.system, counterBits: bits),
              let di = Self.delta(old.idle, new.idle, counterBits: bits),
              let dn = Self.delta(old.nice, new.nice, counterBits: bits) else {
            let m = missing(.discontinuity, "tick counter out of range")
            return (m, m, m)
        }
        let total = Double(du) + Double(ds) + Double(di) + Double(dn)
        guard total > 0 else {
            let m = missing(.insufficientData, "no CPU ticks elapsed")
            return (m, m, m)
        }
        func pct(_ x: UInt64) -> Measured<Double> {
            .valid(Double(x) / total * 100, unit: "%", source: Self.cpuSource, derivation: .derived, confidence: confidence)
        }
        return (pct(du + dn), pct(ds), pct(di))
    }

    func diskRates(_ a: Measured<DiskIOCounters>, _ b: Measured<DiskIOCounters>, _ seconds: Double)
        -> (read: Measured<Double>, write: Measured<Double>) {
        func missing(_ v: MeasurementValidity, _ d: String) -> Measured<Double> {
            .missing(unit: "B/s", source: Self.diskSource, validity: v, detail: d)
        }
        guard let old = a.value, let new = b.value else {
            let (v, d) = Self.inputProblem(a, b)
            return (missing(v, d), missing(v, d))
        }
        guard old.driverCount == new.driverCount else {
            let m = missing(.discontinuity, "block storage driver set changed")
            return (m, m)
        }
        // Medium at best: drivers for disk images and the physical disk can both count the same I/O.
        func rate(_ o: UInt64, _ n: UInt64) -> Measured<Double> {
            guard let d = Self.delta(o, n) else { return missing(.discontinuity, "counter decreased (reset)") }
            return .valid(Double(d) / seconds, unit: "B/s", source: Self.diskSource, derivation: .derived,
                          confidence: .medium, detail: "sum over all block storage drivers; disk images may double count")
        }
        return (rate(old.bytesRead, new.bytesRead), rate(old.bytesWritten, new.bytesWritten))
    }

    static func inputProblem<A: Sendable & Hashable & Codable, B: Sendable & Hashable & Codable>(_ a: Measured<A>, _ b: Measured<B>) -> (MeasurementValidity, String) {
        if b.validity != .valid { return (b.validity, "current sample: \(b.detail ?? b.validity.rawValue)") }
        return (.insufficientData, "previous sample: \(a.detail ?? a.validity.rawValue)")
    }

    static func allMissing(validity: MeasurementValidity, reason: String, from: UInt64?, to: UInt64) -> HostRates {
        func m(_ unit: String, _ source: String) -> Measured<Double> {
            .missing(unit: unit, source: source, validity: validity, detail: reason)
        }
        return HostRates(
            intervalSeconds: m("s", "CLOCK_MONOTONIC_RAW delta"),
            swapInBytesPerSecond: m("B/s", vmSource), swapOutBytesPerSecond: m("B/s", vmSource),
            pageInBytesPerSecond: m("B/s", vmSource), pageOutBytesPerSecond: m("B/s", vmSource),
            compressionsPagesPerSecond: m("pages/s", vmSource), decompressionsPagesPerSecond: m("pages/s", vmSource),
            cpuUserPercent: m("%", cpuSource), cpuSystemPercent: m("%", cpuSource), cpuIdlePercent: m("%", cpuSource),
            diskReadBytesPerSecond: m("B/s", diskSource), diskWriteBytesPerSecond: m("B/s", diskSource),
            intervalIssue: reason, fromSequence: from, toSequence: to)
    }
}
