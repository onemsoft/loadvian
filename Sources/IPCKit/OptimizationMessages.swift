import Foundation
import SRMCore

// Protocol v7 (M9, D-216): simulator optimization holds. The daemon never runs the optimization tool and never
// touches a simulator (D-081): a hold tells the authoritative service that the user approved one optimize or
// restore operation on one exact simulator in the Loadvian app or on an interactive terminal, so participating
// work cannot start on that simulator in the meantime. It shares the lifecycle, the persistence and the owner
// rules of the cleanup operation ledger: `reserved` (short TTL) → `executing` (persisted, no TTL) → finished or
// `uncertain` (persisted; keeps blocking until reconciled from the observed state).

/// Release gate for optimizing in the default (production) namespace (M14, D-278). The per-user service refuses
/// a hold that could begin an `optimize` operation there while this is false; restoring, recovery and isolated
/// test namespaces are never gated. Opening it is a Product Owner decision recorded for one accepted commit:
/// open since D-285 (2026-12-23), after stop commands were bound to one start of the simulator (D-284, V-2507).
public enum OptimizationReleaseGate {
    public static let defaultNamespaceExecution = true
}

public enum SimulatorOptimizationOperation: String, Codable, Sendable, Hashable {
    case optimize
    case restore
}

public struct OptimizationReserveParams: Codable, Sendable, Hashable {
    /// Canonical upper-case UDID.
    public var udid: String
    public var operation: SimulatorOptimizationOperation
    /// Identifier of the preview the user approved.
    public var planId: String
    /// Random identifier of one running client instance (ownership, with the verified peer process).
    public var clientInstanceId: String
    public var ttlSeconds: Int?
    public var surface: ApprovalSurface
    /// The start of the simulator the user approved (M9-R3, D-235). The service compares it with the running one here
    /// and again at `begin`. Without it the hold can only be used to read the simulator (recovery), never to begin.
    public var session: SimulatorBootSession?

    public init(udid: String, operation: SimulatorOptimizationOperation, planId: String, clientInstanceId: String,
                ttlSeconds: Int? = nil, surface: ApprovalSurface, session: SimulatorBootSession? = nil) {
        self.session = session
        self.udid = udid
        self.operation = operation
        self.planId = planId
        self.clientInstanceId = clientInstanceId
        self.ttlSeconds = ttlSeconds
        self.surface = surface
    }
}

public struct OptimizationHold: Codable, Sendable, Hashable {
    public var id: String
    public var udid: String
    public var operation: SimulatorOptimizationOperation
    public var state: CleanupReservationState
    public var planId: String
    /// Daemon instance that granted it.
    public var generation: String
    public var clientInstanceId: String
    public var createdAt: Date
    public var expiresAt: Date?
    public var uncertainReason: String?
    /// Owner liveness at the time of the response (`optimization.list`).
    public var ownerState: CleanupOwnerState?
    /// The approved start of the simulator, as the service checked it at `reserve`.
    public var session: SimulatorBootSession?

    public init(id: String, udid: String, operation: SimulatorOptimizationOperation, state: CleanupReservationState,
                planId: String, generation: String, clientInstanceId: String, createdAt: Date, expiresAt: Date? = nil,
                uncertainReason: String? = nil, ownerState: CleanupOwnerState? = nil, session: SimulatorBootSession? = nil) {
        self.session = session
        self.id = id
        self.udid = udid
        self.operation = operation
        self.state = state
        self.planId = planId
        self.generation = generation
        self.clientInstanceId = clientInstanceId
        self.createdAt = createdAt
        self.expiresAt = expiresAt
        self.uncertainReason = uncertainReason
        self.ownerState = ownerState
    }
}

/// `optimization.begin` carries the whole approved scope again; every field must match the reservation.
public struct OptimizationBeginParams: Codable, Sendable, Hashable {
    public var holdId: String
    public var udid: String
    public var operation: SimulatorOptimizationOperation
    public var generation: String
    public var clientInstanceId: String
    public var surface: ApprovalSurface
    public var session: SimulatorBootSession?

    public init(hold: OptimizationHold, surface: ApprovalSurface) {
        session = hold.session
        holdId = hold.id
        udid = hold.udid
        operation = hold.operation
        generation = hold.generation
        clientInstanceId = hold.clientInstanceId
        self.surface = surface
    }
}

public struct OptimizationHoldResult: Codable, Sendable, Hashable {
    public var hold: OptimizationHold
    public var replayed: Bool?

    public init(hold: OptimizationHold, replayed: Bool? = nil) {
        self.hold = hold
        self.replayed = replayed
    }
}

public struct OptimizationFinishParams: Codable, Sendable, Hashable {
    public var holdId: String
    public var clientInstanceId: String
    /// `not_started` also gives back a hold that never began.
    public var outcome: CleanupFinishOutcome
    public var reason: String?
    public var surface: ApprovalSurface

    public init(holdId: String, clientInstanceId: String, outcome: CleanupFinishOutcome, reason: String? = nil,
                surface: ApprovalSurface) {
        self.holdId = holdId
        self.clientInstanceId = clientInstanceId
        self.outcome = outcome
        self.reason = reason
        self.surface = surface
    }
}

/// The two steps that end an interrupted operation (M9-R1, D-222). The hold blocks the simulator during both.
public enum OptimizationReconcileStep: String, Codable, Sendable, Hashable {
    /// The caller becomes the owner of the still blocking hold. Refused while the previous owner may still run.
    case takeOver = "take_over"
    /// The caller, who owns the hold, verified the simulator and recorded its state: the hold ends.
    case release
}

/// Both steps are refused while any host process may still work on the simulator.
public struct OptimizationReconcileParams: Codable, Sendable, Hashable {
    public var holdId: String
    public var udid: String
    public var clientInstanceId: String
    public var step: OptimizationReconcileStep
    public var surface: ApprovalSurface

    public init(holdId: String, udid: String, clientInstanceId: String, step: OptimizationReconcileStep, surface: ApprovalSurface) {
        self.step = step
        self.holdId = holdId
        self.udid = udid
        self.clientInstanceId = clientInstanceId
        self.surface = surface
    }
}

public struct OptimizationReleaseResult: Codable, Sendable, Hashable {
    public var released: Bool
    /// The hold when it stays (an `uncertain` report); nil when it was released.
    public var hold: OptimizationHold?

    public init(released: Bool, hold: OptimizationHold? = nil) {
        self.released = released
        self.hold = hold
    }
}

public struct OptimizationListParams: Codable, Sendable, Hashable {
    public var surface: ApprovalSurface
    public init(surface: ApprovalSurface) { self.surface = surface }
}

public struct OptimizationListResult: Codable, Sendable, Hashable {
    public var generation: String
    public var holds: [OptimizationHold]
    public var ledger: CleanupLedgerStatus
    /// Whether this service grants holds that optimize (D-278). Absent from services before M14, which did.
    public var optimizeAvailable: Bool?

    public init(generation: String, holds: [OptimizationHold], ledger: CleanupLedgerStatus, optimizeAvailable: Bool? = nil) {
        self.generation = generation
        self.holds = holds
        self.ledger = ledger
        self.optimizeAvailable = optimizeAvailable
    }
}
