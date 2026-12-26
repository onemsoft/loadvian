import Foundation
import ProviderKit
import SimulatorKit
import SRMCore
import StorageKit

/// What the user can approve on its own (M21): one simulator, one runtime image, one folder.
public enum ApprovalTarget: Sendable, Hashable, Identifiable {
    case reset(udid: String)
    case removeRuntime(imageID: String)
    case shutDown(udid: String)
    case artifact(ArtifactTarget)
    case leftover(id: String)

    public var id: String {
        switch self {
        case .reset(let u): "reset:" + u
        case .removeRuntime(let i): "runtime:" + i
        case .shutDown(let u): "shutdown:" + u
        case .artifact(let t): "artifact:" + t.path
        case .leftover(let i): "leftover:" + i
        }
    }
}

/// The evidence as it was read for this question, and the approval that a yes to it uses. Valid for a short time.
public struct ApprovalReading: Sendable {
    public enum Evidence: Sendable, Hashable {
        case maintenance(MaintenancePlan)
        case artifact(ArtifactReview)
        case leftover(ArtifactLeftover)
        case missing
    }

    public var target: ApprovalTarget
    public var evidence: Evidence
    /// Stable codes of what speaks against it. Empty exactly when it can be approved.
    public var blockers: [String]
    let approval: SingleUseApprovals.Approval?
    public var canApprove: Bool { approval != nil }

    /// Loadvian could not read anything about it.
    public static func unavailable(_ t: ApprovalTarget) -> ApprovalReading { ApprovalReading(target: t, evidence: .missing, blockers: ["state_incomplete"], approval: nil) }
    #if DEBUG
    /// For design reviews: it looks like one that can be approved, and its approval is known nowhere.
    public static func sample(_ t: ApprovalTarget, _ e: Evidence) -> ApprovalReading { ApprovalReading(target: t, evidence: e, blockers: [], approval: .init(id: UUID())) }
    #endif
}

public enum ApprovedResult: Sendable, Hashable {
    case done(freeBefore: UInt64?, freeAfter: UInt64?)
    /// Nothing changed.
    case refused(String)
    /// Something is left; Loadvian can finish it after a new approval.
    case left(String, location: String)
    /// The hold stays until this is settled.
    case uncertain(String)
}

/// Reads, asks and runs for the app. The rules are those of `SimulatorMaintenance` and `ArtifactCleanup`; nothing is decided here.
public struct ApprovalDesk: Sendable {
    public let maintenance: SimulatorMaintenance
    public let artifacts: ArtifactCleanup
    let approvals: SingleUseApprovals

    public init(maintenance: SimulatorMaintenance, artifacts: ArtifactCleanup, approvals: SingleUseApprovals) {
        (self.maintenance, self.artifacts, self.approvals) = (maintenance, artifacts, approvals)
    }

    /// The desk of this Mac, or of a test home with its isolated service in a development build.
    public static func live(_ deps: CLIDependencies, coordination: DaemonCleanupCoordination, testHome: CleanupTestHome?, approvals: SingleUseApprovals) async -> ApprovalDesk? {
        guard let env = deps.storage else { return nil }
        return ApprovalDesk(
            maintenance: SimulatorMaintenance(system: LiveMaintenanceSystem(runner: deps.commandRunner, storage: env), coordination: coordination, gate: .current(service: await coordination.service()),
                                              journal: MaintenanceJournal(home: testHome?.path ?? env.resolver.homeDirectory)),
            artifacts: ArtifactCleanup(guardian: await ArtifactCLI.guardian(deps), coordination: coordination, journal: ArtifactJournal(home: testHome?.path ?? env.resolver.homeDirectory), gate: .current(testHome: testHome), calm: { env.pressure() == .normal }),
            approvals: approvals)
    }

    public func read(_ target: ApprovalTarget) async -> ApprovalReading {
        func reading(_ e: ApprovalReading.Evidence, _ blockers: [String], _ released: Bool, _ grant: () -> SingleUseApprovals.Approval?) -> ApprovalReading {
            guard released else { return ApprovalReading(target: target, evidence: e, blockers: ["not_released"], approval: nil) }
            let a = blockers.isEmpty ? grant() : nil
            return ApprovalReading(target: target, evidence: e, blockers: a == nil && blockers.isEmpty ? ["unreadable"] : blockers, approval: a)
        }
        func plan(_ o: MaintenanceOperation) async -> ApprovalReading {
            let p = await maintenance.plan(o)
            // `runtime_in_use` only says that the more exact reasons beside it exist.
            let own = p.blockers.filter { $0 != .runtimeInUse || p.runtimeBlockers.isEmpty }.map(\.rawValue)
            return reading(.maintenance(p), own + p.runtimeBlockers.map(\.rawValue), maintenance.gate.permits(p)) { approvals.grant(p) }
        }
        switch target {
        case .reset(let udid): return await plan(.reset(udid: udid))
        case .removeRuntime(let id): return await plan(.removeRuntime(imageID: id))
        case .shutDown(let udid): return await plan(.shutDown(udid: udid))
        case .artifact(let t):
            // A closed kind is not even read.
            guard artifacts.gate.permits(t), artifacts.calm() else {
                let e = ApprovalReading.Evidence.artifact(ArtifactReview(unread: t))
                return ApprovalReading(target: target, evidence: e, blockers: [artifacts.gate.permits(t) ? "memory_pressure" : "not_released"], approval: nil)
            }
            let r = artifacts.guardian.review(t)
            return reading(.artifact(r), r.blockers.map(\.rawValue), artifacts.gate.permits(t)) { approvals.grant(r) }
        case .leftover(let id):
            guard let l = artifacts.leftovers().first(where: { $0.id == id }) else { return ApprovalReading(target: target, evidence: .missing, blockers: ["not_found"], approval: nil) }
            return reading(.leftover(l), l.now == nil ? ["unreadable"] : [], artifacts.gate.permits(l.target)) { approvals.grant(l) }
        }
    }

    public func run(_ r: ApprovalReading) async -> ApprovedResult {
        guard let a = r.approval else { return .refused("not_ready") }
        switch r.evidence {
        case .missing: return .refused("not_found")
        case .maintenance(let p):
            return switch await maintenance.run(p, approval: a, in: approvals) {
            case .done(let before, let after): .done(freeBefore: before, freeAfter: after)
            case .refused(let c), .notChanged(let c): .refused(c)
            case .uncertain(let c): .uncertain(c)
            }
        case .artifact(let review):
            guard let id = review.identity else { return .refused("unreadable") }
            return Self.map(await artifacts.run(id, approval: a, in: approvals))
        case .leftover(let l): return Self.map(await artifacts.finish(l, approval: a, in: approvals))
        }
    }

    private static func map(_ o: ArtifactOutcome) -> ApprovedResult {
        switch o {
        case .removed(_, let before, let after): .done(freeBefore: before, freeAfter: after)
        case .refused(let c): .refused(c)
        case .partial(let c, let l): .left(c, location: l)
        case .uncertain(let c): .uncertain(c)
        }
    }
}

#if DEBUG
extension MaintenancePlan {
    /// For design reviews.
    public static func sample(udid: String, name: String) -> MaintenancePlan {
        MaintenancePlan(operation: .reset(udid: udid), device: .init(udid: udid, name: name, runtime: "com.apple.CoreSimulator.SimRuntime.iOS-27-2", deviceType: nil), runtime: nil,
                        otherDevices: [], otherImages: [], blockers: [], runtimeBlockers: [], reportedBytes: 4_200_000_000, losesAppData: true)
    }
}
#endif
