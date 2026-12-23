import Foundation
import IPCKit
import LeaseKit
import PolicyKit
import SRMCore

/// Overall state shown by the menu bar icon (M4-C). Derived only from the shared host observation;
/// the daemon is optional, so its connection is shown in the panel, not folded into the icon.
public enum MenuBarLevel: String, Sendable, Hashable, CaseIterable {
    case normal
    case warning
    case critical
    /// No fresh host reading (first sample pending, sampling stalled or stale).
    case unavailable
}

/// Overview headline condition (M5-C). `level` is what the menu bar icon shows.
public enum HostCondition: String, Sendable, Hashable, CaseIterable {
    /// Every required measurement is known and below the thresholds; the policy is not constrained.
    case headroom
    /// Measurements look normal, but the resource policy is constrained (recent warning, hysteresis or warm-up).
    case policyConstrained = "policy_constrained"
    /// Fresh reading, but swap-out rate or free disk space is not known yet.
    case incomplete
    case warning
    case critical
    case unavailable

    public var level: MenuBarLevel {
        switch self {
        case .headroom: .normal
        case .policyConstrained, .warning: .warning
        case .critical: .critical
        case .incomplete, .unavailable: .unavailable
        }
    }
}

/// What the menu bar shows next to the icon. `icon` keeps the status item as narrow as possible.
public enum MenuBarDisplay: String, Sendable, Hashable, CaseIterable, Codable {
    case icon
    case memory
    case cpu
    case pressure
}

/// Pure, deterministic menu bar status. Thresholds are the policy engine's (S-1506, uncalibrated),
/// so the icon, the insights and the daemon describe the host with the same numbers.
public enum MenuBarStatus {
    public static func level(reading: HostReading?, hostFresh: Bool, volume: VolumeReading?,
                             thresholds: PolicyConfiguration = .standard) -> MenuBarLevel {
        guard let r = reading, hostFresh else { return .unavailable }
        var level = MenuBarLevel.normal
        switch r.pressure {
        case .critical: return .critical
        case .warning, .unknown: level = .warning
        case .normal: break
        }
        if let out = r.swapOutBytesPerSecond {
            if out >= thresholds.swapOutCriticalBytesPerSecond { return .critical }
            if out >= thresholds.swapOutWarnBytesPerSecond { level = .warning }
        }
        if let v = volume, let avail = v.importantUsageBytes ?? v.availableBytes, avail < thresholds.minFreeDiskBytes {
            level = .warning
        }
        return level
    }

    /// Overall host condition shown by the Overview headline and the menu bar (M5-C release gate).
    /// "Headroom" is claimed only when every required measurement is known (fresh pressure, swap-out rate,
    /// free disk) and the background service's resource policy, when connected, is not constrained.
    /// The policy is conservative (warning signals, hysteresis, start-up warm-up), so a constrained policy
    /// never sits under a "headroom" headline.
    public static func condition(reading: HostReading?, hostFresh: Bool, volume: VolumeReading?,
                                 policyConstrained: Bool?, thresholds: PolicyConfiguration = .standard)
        -> HostCondition {
        switch level(reading: reading, hostFresh: hostFresh, volume: volume, thresholds: thresholds) {
        case .unavailable: return .unavailable
        case .critical: return .critical
        case .warning: return .warning
        case .normal:
            let diskKnown = volume.map { ($0.importantUsageBytes ?? $0.availableBytes) != nil } ?? false
            guard reading?.swapOutBytesPerSecond != nil, diskKnown else { return .incomplete }
            return policyConstrained == true ? .policyConstrained : .headroom
        }
    }

    /// Used share of physical memory in percent (app + wired + compressed), nil when unknown.
    public static func memoryPercent(_ r: HostReading?) -> Double? {
        guard let m = r?.memory, m.physicalBytes > 0 else { return nil }
        return min(100, max(0, Double(m.usedBytes) / Double(m.physicalBytes) * 100))
    }
}

/// Coordination counts for the menu bar panel. Computed from the snapshots the app already polls;
/// never a second source of truth (the daemon stays the only coordination authority).
public struct CoordinationSummary: Sendable, Hashable {
    /// Nil when the service did not say, never shown as zero.
    public var activeWorkloads: Int?
    public var waitingWorkloads: Int?
    public var activeLeases: Int?
    public var pendingApprovals: Int?
    public var quarantinedDevices: Int?

    public init(activeWorkloads: Int? = 0, waitingWorkloads: Int? = 0, activeLeases: Int? = 0, pendingApprovals: Int? = 0,
                quarantinedDevices: Int? = 0) {
        self.activeWorkloads = activeWorkloads
        self.waitingWorkloads = waitingWorkloads
        self.activeLeases = activeLeases
        self.pendingApprovals = pendingApprovals
        self.quarantinedDevices = quarantinedDevices
    }

    public static func make(workloads: [WorkloadRecord], leases: [LeaseRecord], approvals: [ApprovalRecord],
                            devices: [PoolDeviceView]) -> CoordinationSummary {
        CoordinationSummary(
            activeWorkloads: workloads.filter { $0.state == .admitted || $0.state == .running }.count,
            waitingWorkloads: workloads.filter { $0.state == .queued }.count,
            activeLeases: leases.filter { $0.state == .active }.count,
            pendingApprovals: approvals.filter { $0.state == .pending }.count,
            quarantinedDevices: devices.filter { $0.effectiveAvailability == .quarantined }.count)
    }
}
