import Foundation
import PolicyKit
import SRMCore

public enum InsightSeverity: Int, Sendable, Hashable, Comparable {
    case info = 0
    case advisory = 1
    case warning = 2
    case critical = 3

    public static func < (a: InsightSeverity, b: InsightSeverity) -> Bool { a.rawValue < b.rawValue }
}

/// Typed argument so the presentation layer formats numbers and sizes for the selected locale.
public enum InsightArgument: Sendable, Hashable {
    case count(Int)
    case percent(Int)
    case bytes(Int64)
}

/// A resource explanation or recommendation. Language-independent: `key` and `args` are rendered by
/// the presentation layer's String Catalog (D-045). Recommendations are advice only; the app never
/// acts on them.
public struct Insight: Sendable, Hashable, Identifiable {
    public var id: String { key }
    public var severity: InsightSeverity
    /// Localization key of the title; the body uses `key + ".body"`.
    public var key: String
    public var args: [InsightArgument]

    public init(_ severity: InsightSeverity, _ key: String, _ args: [InsightArgument] = []) {
        self.severity = severity
        self.key = key
        self.args = args
    }
}

/// Inputs for `InsightEngine`. Everything is optional: unknown inputs produce no claim, except
/// unknown memory pressure, which is itself reported (it is treated as unsafe across the product).
public struct InsightInputs: Sendable {
    public var reading: HostReading?
    public var volume: VolumeReading?
    public var daemonReachable: Bool?
    public var daemonRecovery: Bool
    public var policyConstrained: Bool?
    public var queueLength: Int?
    public var bootedSimulators: Int?
    public var thresholds: PolicyConfiguration

    public init(reading: HostReading? = nil, volume: VolumeReading? = nil, daemonReachable: Bool? = nil,
                daemonRecovery: Bool = false, policyConstrained: Bool? = nil, queueLength: Int? = nil,
                bootedSimulators: Int? = nil, thresholds: PolicyConfiguration = .standard) {
        self.reading = reading
        self.volume = volume
        self.daemonReachable = daemonReachable
        self.daemonRecovery = daemonRecovery
        self.policyConstrained = policyConstrained
        self.queueLength = queueLength
        self.bootedSimulators = bootedSimulators
        self.thresholds = thresholds
    }
}

/// Pure, deterministic explanations. Thresholds are the policy engine's (uncalibrated hypotheses,
/// S-1506), so the app and the daemon describe the host with the same numbers.
public enum InsightEngine {
    public static func insights(_ i: InsightInputs) -> [Insight] {
        var out: [Insight] = []
        let t = i.thresholds
        if let r = i.reading {
            switch r.pressure {
            case .critical: out.append(Insight(.critical, "insight.pressure.critical"))
            case .warning: out.append(Insight(.warning, "insight.pressure.warning"))
            case .unknown: out.append(Insight(.warning, "insight.pressure.unknown"))
            case .normal: out.append(Insight(.info, "insight.pressure.normal"))
            }
            if let out_ = r.swapOutBytesPerSecond {
                if out_ >= t.swapOutCriticalBytesPerSecond {
                    out.append(Insight(.critical, "insight.swap.critical"))
                } else if out_ >= t.swapOutWarnBytesPerSecond {
                    out.append(Insight(.warning, "insight.swap.high"))
                } else if let used = r.swapUsedBytes, used > 0 {
                    out.append(Insight(.info, "insight.swap.occupancyOnly"))
                }
            }
            if let cpu = r.cpuBusyPercent, cpu >= t.cpuBusyDeferPercent {
                out.append(Insight(.advisory, "insight.cpu.saturated", [.percent(Int(cpu.rounded()))]))
            }
        }
        if let v = i.volume, let avail = v.importantUsageBytes ?? v.availableBytes, avail < t.minFreeDiskBytes {
            out.append(Insight(.warning, "insight.disk.low", [.bytes(avail), .bytes(t.minFreeDiskBytes)]))
        }
        if let booted = i.bootedSimulators, booted >= 2 {
            out.append(Insight(.advisory, "insight.simulators.multipleBooted", [.count(booted)]))
        }
        if i.daemonReachable == false {
            out.append(Insight(.info, "insight.daemon.notRunning"))
        } else if i.daemonRecovery {
            out.append(Insight(.warning, "insight.daemon.recovery"))
        }
        if i.policyConstrained == true {
            out.append(Insight(.advisory, "insight.policy.constrained"))
        }
        if let q = i.queueLength, q > 0 {
            out.append(Insight(.info, "insight.queue.waiting", [.count(q)]))
        }
        // Most severe first; stable within a severity.
        return out.enumerated().sorted { a, b in
            a.element.severity != b.element.severity ? a.element.severity > b.element.severity : a.offset < b.offset
        }.map(\.element)
    }
}
