import Foundation
import LeaseKit

// Protocol v5 (M7-B): cleanup reservations. The daemon never deletes anything. A reservation tells the
// authoritative service that the Loadvian app is about to run one explicitly approved cleanup operation
// on one exact target, so participating workloads cannot start against it in the meantime. Accepted only
// from the trusted app surface (verified peer executable); never an MCP tool or CLI command.

public enum CleanupReservationKind: String, Codable, Sendable, Hashable {
    /// One top-level DerivedData project directory (`<Name>-<hash>`), by name.
    case derivedData = "derived_data"
    /// One simulator device, by canonical UDID.
    case simulator
}

public struct CleanupReserveParams: Codable, Sendable, Hashable {
    public var kind: CleanupReservationKind
    public var target: String
    public var planId: String
    /// Requested validity; clamped to 1...120 s.
    public var ttlSeconds: Int?
    public var surface: ApprovalSurface

    public init(kind: CleanupReservationKind, target: String, planId: String, ttlSeconds: Int? = nil,
                surface: ApprovalSurface = .app) {
        self.kind = kind
        self.target = target
        self.planId = planId
        self.ttlSeconds = ttlSeconds
        self.surface = surface
    }
}

public struct CleanupReservation: Codable, Sendable, Hashable {
    public var id: String
    public var kind: CleanupReservationKind
    public var target: String
    public var planId: String
    public var createdAt: Date
    /// Informational; enforcement uses the monotonic clock.
    public var expiresAt: Date

    public init(id: String, kind: CleanupReservationKind, target: String, planId: String, createdAt: Date, expiresAt: Date) {
        self.id = id
        self.kind = kind
        self.target = target
        self.planId = planId
        self.createdAt = createdAt
        self.expiresAt = expiresAt
    }
}

public struct CleanupReservationResult: Codable, Sendable, Hashable {
    public var reservation: CleanupReservation

    public init(reservation: CleanupReservation) { self.reservation = reservation }
}

public struct CleanupReleaseParams: Codable, Sendable, Hashable {
    public var reservationId: String
    public var surface: ApprovalSurface

    public init(reservationId: String, surface: ApprovalSurface = .app) {
        self.reservationId = reservationId
        self.surface = surface
    }
}

public struct CleanupReleaseResult: Codable, Sendable, Hashable {
    public var released: Bool

    public init(released: Bool) { self.released = released }
}
