import Foundation
import IPCKit
import LeaseKit
import PolicyKit
import SRMAppCore
import SRMCore
import StorageKit

/// Language-independent codes → localized text (D-045). Codes stay English in IPC and JSON.
@MainActor
enum ConnectionPresentation {
    static func level(_ s: DaemonConnectionState) -> StatusLevel {
        switch s {
        case .connected(_, .recovery): .warning
        case .connected: .normal
        case .idle, .connecting: .unknown
        case .notRunning: .neutral
        case .incompatible: .critical
        case .unreachable: .warning
        }
    }

    static func short(_ s: DaemonConnectionState) -> String {
        switch s {
        case .connected(_, .recovery): L("conn.short.recovery")
        case .connected: L("conn.short.connected")
        case .idle, .connecting: L("conn.short.connecting")
        case .notRunning: L("conn.short.notRunning")
        case .incompatible: L("conn.short.incompatible")
        case .unreachable: L("conn.short.unreachable")
        }
    }

    static func title(_ s: DaemonConnectionState) -> String {
        switch s {
        case .connected(let n, .recovery): L("conn.recovery", String(n.requestVersion))
        case .connected(let n, _): L("conn.connected", String(n.requestVersion))
        case .idle, .connecting: L("conn.connecting")
        case .notRunning: L("conn.notRunning")
        case .incompatible(let lo, let hi): L("conn.incompatible", "\(lo)–\(hi)",
                                               "\(ProtocolNegotiation.clientMinimum)–\(ProtocolNegotiation.clientMaximum)")
        case .unreachable(let reason, _): L("conn.unreachable", reason)
        }
    }

    static func detail(_ s: DaemonConnectionState) -> String? {
        switch s {
        case .notRunning(let retry), .unreachable(_, let retry):
            L("conn.retry", Fmt.duration(seconds: retry))
        case .incompatible(let lo, let hi): L("conn.incompatible.detail", "\(lo)–\(hi)",
                                               "\(ProtocolNegotiation.clientMinimum)–\(ProtocolNegotiation.clientMaximum)")
        case .connected(_, .recovery): L("conn.recovery.detail")
        default: nil
        }
    }

    static func launch(_ m: LaunchMessage) -> (StatusLevel, String) {
        switch m {
        case .executableNotFound: (.critical, L("launch.notFound"))
        case .directoryRejected: (.critical, L("launch.directoryRejected"))
        case .spawnFailed: (.critical, L("launch.spawnFailed"))
        case .stopTimedOut: (.warning, L("launch.stopTimedOut"))
        case .exited(_, let e):
            switch e {
            case .stopped: (.info, L("launch.exit.stopped"))
            case .alreadyRunning: (.info, L("launch.exit.alreadyRunning"))
            case .configurationRejected: (.critical, L("launch.exit.configuration"))
            case .unavailable: (.critical, L("launch.exit.unavailable"))
            case .failed(let code): (.critical, L("launch.exit.failed", String(code)))
            case .signalled(let sig): (.warning, L("launch.exit.signalled", String(sig)))
            }
        }
    }
}

@MainActor
enum ReasonText {
    static func policy(_ code: PolicyReasonCode) -> String { L("policy.reason.\(code.rawValue)") }
    static func lease(_ code: LeaseReasonCode) -> String { L("lease.reason.\(code.rawValue)") }
    static func decision(_ d: PolicyDecision) -> String { L("policy.decision.\(d.rawValue)") }
    static func category(_ c: WorkloadCategory) -> String { L("workload.category.\(c.rawValue)") }
    static func workloadState(_ s: WorkloadState) -> String { L("workload.state.\(s.rawValue)") }
    static func availability(_ a: DeviceAvailability) -> String { L("device.availability.\(a.rawValue)") }
    static func sessionState(_ s: SessionState) -> String { L("session.state.\(s.rawValue)") }
    static func storageCategory(_ c: StorageCategory) -> String { L("storage.category.\(c.rawValue)") }
    static func protection(_ p: ProtectionStatus) -> String { L("storage.protection.\(p.rawValue)") }
    static func observationLevel(_ l: ObservationLevel) -> String { L("storage.level.\(l.rawValue)") }

    static func decisionLevel(_ d: PolicyDecision) -> StatusLevel {
        switch d {
        case .allow, .reuse: .normal
        case .wait, .defer, .requestUserApproval: .warning
        case .deny: .critical
        }
    }

    static func stateLevel(_ s: WorkloadState) -> StatusLevel {
        switch s {
        case .running, .admitted: .normal
        case .queued: .warning
        case .completed: .info
        case .failed, .expired: .critical
        case .cancelled, .ended: .neutral
        }
    }

    static func availabilityLevel(_ a: DeviceAvailability) -> StatusLevel {
        switch a {
        case .available: .normal
        case .leased, .reserved: .info
        case .reconciling: .warning
        case .quarantined, .unavailable: .critical
        case .unmanaged: .neutral
        }
    }

    static func pressure(_ s: MemoryPressureState?) -> (StatusLevel, String) {
        switch s {
        case .normal?: (.normal, L("pressure.normal"))
        case .warning?: (.warning, L("pressure.warning"))
        case .critical?: (.critical, L("pressure.critical"))
        case .unknown?, nil: (.unknown, L("pressure.unknown"))
        }
    }

    static func pressure(_ p: PressureLevel?) -> (StatusLevel, String) {
        switch p {
        case .normal?: (.normal, L("pressure.normal"))
        case .warning?: (.warning, L("pressure.warning"))
        case .critical?: (.critical, L("pressure.critical"))
        case .unknown?, nil: (.unknown, L("pressure.unknown"))
        }
    }

    static func insight(_ i: Insight) -> (title: String, body: String) {
        let args = i.args.map { a -> String in
            switch a {
            case .count(let n): Fmt.count(n)
            case .percent(let p): Fmt.percent(Double(p))
            case .bytes(let b): Fmt.bytes(b)
            }
        }
        let title = String(format: L(i.key), locale: Loc.locale, arguments: args.map { $0 as CVarArg })
        let body = String(format: L(i.key + ".body"), locale: Loc.locale, arguments: args.map { $0 as CVarArg })
        return (title, body)
    }
}

/// Localized simctl device state; unknown states stay verbatim (M5-B).
@MainActor
enum DeviceStateText {
    static func text(_ raw: String) -> String {
        switch raw {
        case "Booted": L("sim.state.booted")
        case "Shutdown": L("sim.state.shutdown")
        case "Booting": L("sim.state.booting")
        case "Shutting Down": L("sim.state.shuttingDown")
        case "Creating": L("sim.state.creating")
        default: raw
        }
    }
}
