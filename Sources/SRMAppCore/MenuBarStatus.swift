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

    /// Used share of physical memory in percent (app + wired + compressed), nil when unknown.
    public static func memoryPercent(_ r: HostReading?) -> Double? {
        guard let m = r?.memory, m.physicalBytes > 0 else { return nil }
        return min(100, max(0, Double(m.usedBytes) / Double(m.physicalBytes) * 100))
    }
}

/// Coordination counts for the menu bar panel. Computed from the snapshots the app already polls;
/// never a second source of truth (the daemon stays the only coordination authority).
public struct CoordinationSummary: Sendable, Hashable {
    public var activeWorkloads: Int
    public var waitingWorkloads: Int
    public var activeLeases: Int
    public var pendingApprovals: Int
    public var quarantinedDevices: Int

    public init(activeWorkloads: Int = 0, waitingWorkloads: Int = 0, activeLeases: Int = 0, pendingApprovals: Int = 0,
                quarantinedDevices: Int = 0) {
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
