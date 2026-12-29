import Foundation
import LeaseKit
import SRMCore

/// The one release gate for deleting in the default (production) namespace (D-290): service, app and CLI all follow it. The
/// per-user service refuses every cleanup hold there while it is closed, and grants only the removal of build output when it
/// is open; isolated test namespaces are never gated. Open since D-304 (Product Owner, 2026-12-24).
public enum CleanupReleaseGate {
    public static let defaultNamespaceExecution = true
    /// The package tools whose own cache command may run on the user's own files, one by one and by name (M20, D-410).
    /// Open since D-417 (Product Owner, 2026-12-25): Composer and SwiftPM. **Every other tool is closed.** A tool gets in by a
    /// recorded decision of the Product Owner after its command was checked on a real cache; that says nothing about the others.
    /// It is no approval: each cleanup still needs the user's own.
    public static let packageCaches: Set<String> = ["composer", "swiftpm"]
    /// M21: erasing one simulator (`simctl erase`) and removing one simulator runtime. Open since D-438 (Product Owner, 2026-12-25)
    /// for the candidate of 1.6.0. What the independent review does not accept is closed again before signing.
    public static let simulatorReset = true
    public static let runtimeRemoval = true
    /// Shutting down one idle simulator after an approval of its own. Open in the source since D-457 (Product Owner, 2026-12-29), which
    /// changes D-238; a restore of an optimization still waits for the user's own restart. What the independent review does not
    /// accept is closed again before signing.
    public static let simulatorShutdown = true
    /// M21: build output inside project folders, by the name of its `ArtifactProvider`. Open since D-438, each on its own evidence.
    /// `next_build` is closed (D-439): a running server of the project is not found in every ordinary case (TD-4029).
    public static let developerArtifacts: Set<String> = ["swiftpm_build", "xcode_build"]
    /// Deep Developer Cleanup, and old Swift output whose lock file macOS took away (D-454, D-455). **Both closed** until an
    /// independent review and a decision of the Product Owner. Deep also needs `node_modules` in `developerArtifacts`.
    public static let deepCleanup = false
    public static let staleSwiftOutput = false

    /// - Parameter target: what the operation works on. A package cache is granted by the name of its tool, never without one.
    public static func grants(_ operation: CleanupReservationOperation, target: String?, in namespace: AuthorityNamespaceKind,
                              released: Bool = defaultNamespaceExecution, packageCaches: Set<String> = packageCaches) -> Bool {
        if namespace == .test { return true }
        return switch operation {
        case .deleteBuildProducts: released
        case .cleanPackageCache: released && target.map(packageCaches.contains) == true
        case .deleteDeveloperArtifact: target.flatMap { $0.split(separator: ":").first }.map { developerArtifacts.contains(String($0)) } == true
        case .resetSimulator: simulatorReset
        case .deleteSimulatorRuntime: runtimeRemoval
        case .shutDownSimulator: simulatorShutdown
        default: false
        }
    }
}

// Protocol v5 (M7-B, lifecycle M7-B.1): cleanup operations. The daemon never deletes or moves anything. A
// reservation tells the authoritative service that the Loadvian app is about to run one explicitly approved
// cleanup operation on one exact target, so participating work cannot start against it in the meantime.
// Accepted only from the app or, since M10, the `loadvian cleanup` command (verified peer executable); never from MCP.
//
// Lifecycle (D-150): `reserved` (short TTL, nothing started) → `executing` (no TTL; persisted) →
// completed / not started (released) or `uncertain` (persisted, keeps blocking until reconciled).

public enum CleanupReservationKind: String, Codable, Sendable, Hashable {
    /// Files that builds use: one top-level DerivedData project directory (`<Name>-<hash>`), by name, or since M19 the cache of
    /// one package tool. The store knows only this name for both.
    case derivedData = "derived_data"
    /// One simulator device, by canonical UDID.
    case simulator
}

/// The approved operation a reservation is bound to (mirrors StorageKit's `CleanupOperation`).
public enum CleanupReservationOperation: String, Codable, Sendable, Hashable {
    case trashDerivedData = "trash_derived_data"
    case deleteUnavailableSimulator = "delete_unavailable_simulator"
    /// M10: permanent removal of one project's `Build` folder; the target is the project folder. An older daemon cannot
    /// decode it and refuses, and a store that holds it is fenced against older daemons.
    case deleteBuildProducts = "delete_build_products"
    /// M19: a package tool's own command empties its cache; the target is the tool. Same kind as DerivedData: work on files that
    /// a build may read, so builds and this exclude each other.
    case cleanPackageCache = "clean_package_cache"
    /// M21: build output inside a project's folder. The target is the kind and a hash of the path. Builds and this exclude each other.
    case deleteDeveloperArtifact = "delete_developer_artifact"
    /// M21: one simulator is erased by Apple's own command; the target is its UDID.
    case resetSimulator = "reset_simulator"
    /// M21: one simulator runtime is removed by Apple's own command; the target is the identifier of its disk image. Apple's
    /// command shuts simulators down first, so this one excludes every simulator, lease and build.
    case deleteSimulatorRuntime = "delete_simulator_runtime"
    /// One running simulator is shut down by Apple's own command; the target is its UDID (D-448).
    case shutDownSimulator = "shut_down_simulator"
    // M9 (D-216): optimization holds share the ledger. They are reachable only through the v7
    // `optimization.*` methods; the `cleanup.*` methods refuse them and never list them.
    case optimizeSimulator = "optimize_simulator"
    case restoreSimulator = "restore_simulator"

    public var kind: CleanupReservationKind {
        switch self {
        case .trashDerivedData, .deleteBuildProducts, .cleanPackageCache, .deleteDeveloperArtifact: .derivedData
        case .deleteUnavailableSimulator, .optimizeSimulator, .restoreSimulator, .resetSimulator, .deleteSimulatorRuntime, .shutDownSimulator: .simulator
        }
    }

    public var isOptimization: Bool { self == .optimizeSimulator || self == .restoreSimulator }
    /// Excludes every simulator and every build, not only its target.
    public var coversAllSimulators: Bool { self == .deleteSimulatorRuntime }
    /// The service checks the simulators and the running programs itself, when it grants the hold and again when work starts.
    public var needsQuietSimulators: Bool { self == .resetSimulator || self == .deleteSimulatorRuntime || self == .shutDownSimulator }
}

public enum CleanupReservationState: String, Codable, Sendable, Hashable {
    /// Granted; the operation has not started. Expires after its TTL.
    case reserved
    /// The owner reported that the operation is about to start. Never expires by time.
    case executing
    /// Started, outcome not established (timeout, crash, daemon restart, identity mismatch). Blocks until
    /// the trusted app reconciles it from the observed state.
    case uncertain
}

/// Filesystem identity bound to a DerivedData operation before it starts (M7-B.2, D-157): the pinned
/// DerivedData root and the approved directory object (`st_dev`/`st_ino`). The staging entry is named by
/// the operation id and holds the same object (a rename keeps the inode). Persisted with the operation so
/// recovery never acts on an unverified object.
public struct CleanupIdentityRecord: Codable, Sendable, Hashable {
    public var rootDevice: UInt64
    public var rootInode: UInt64
    public var targetDevice: UInt64
    public var targetInode: UInt64

    public init(rootDevice: UInt64, rootInode: UInt64, targetDevice: UInt64, targetInode: UInt64) {
        self.rootDevice = rootDevice
        self.rootInode = rootInode
        self.targetDevice = targetDevice
        self.targetInode = targetInode
    }
}

/// Liveness of the app process that owns an operation, as the daemon sees it (M7-B.2, D-156).
public enum CleanupOwnerState: String, Codable, Sendable, Hashable {
    case alive
    case exited
    /// Could not be established; treated like `alive` (the hold stays).
    case unknown
}

/// Whether the daemon could read its stored cleanup operations (M7-B.2, D-156).
public enum CleanupLedgerStatus: String, Codable, Sendable, Hashable {
    case ok
    /// Stored operations could not be loaded: every DerivedData workload stays blocked (fail closed) and
    /// nothing is cleared automatically. The daemon retries the load on `cleanup.list`.
    case unavailable
}

public struct CleanupReserveParams: Codable, Sendable, Hashable {
    public var kind: CleanupReservationKind
    public var target: String
    public var planId: String
    public var operation: CleanupReservationOperation
    /// Random identifier of one running app instance (ownership, with the verified peer process).
    public var appInstanceId: String
    /// Requested validity of the `reserved` state; clamped to 1...120 s.
    public var ttlSeconds: Int?
    public var surface: ApprovalSurface

    public init(kind: CleanupReservationKind, target: String, planId: String, operation: CleanupReservationOperation,
                appInstanceId: String, ttlSeconds: Int? = nil, surface: ApprovalSurface = .app) {
        self.kind = kind
        self.target = target
        self.planId = planId
        self.operation = operation
        self.appInstanceId = appInstanceId
        self.ttlSeconds = ttlSeconds
        self.surface = surface
    }
}

public struct CleanupReservation: Codable, Sendable, Hashable {
    public var id: String
    public var kind: CleanupReservationKind
    public var target: String
    public var planId: String
    public var operation: CleanupReservationOperation
    public var state: CleanupReservationState
    /// Daemon instance that granted it (the daemon generation).
    public var generation: String
    public var appInstanceId: String
    public var createdAt: Date
    /// `reserved` only; informational (enforcement uses the monotonic clock). Nil once executing.
    public var expiresAt: Date?
    /// Why the operation is uncertain (stable code), if it is.
    public var uncertainReason: String?
    /// Bound at `begin` (DerivedData; M7-B.2). Nil before begin, for simulators and for v4 records.
    public var identity: CleanupIdentityRecord?
    /// Owner liveness at the time of the response (`cleanup.list`; M7-B.2).
    public var ownerState: CleanupOwnerState?
    /// Optimization holds only (M9-R3): the approved start of the simulator. Kept in memory, so nil after a restart of
    /// the daemon; it matters until `begin`, which a hold of an earlier daemon can no longer reach.
    public var session: SimulatorBootSession?

    public init(id: String, kind: CleanupReservationKind, target: String, planId: String,
                operation: CleanupReservationOperation, state: CleanupReservationState, generation: String,
                appInstanceId: String, createdAt: Date, expiresAt: Date?, uncertainReason: String? = nil,
                identity: CleanupIdentityRecord? = nil, ownerState: CleanupOwnerState? = nil, session: SimulatorBootSession? = nil) {
        self.id = id
        self.kind = kind
        self.target = target
        self.planId = planId
        self.operation = operation
        self.state = state
        self.generation = generation
        self.appInstanceId = appInstanceId
        self.createdAt = createdAt
        self.expiresAt = expiresAt
        self.uncertainReason = uncertainReason
        self.identity = identity
        self.ownerState = ownerState
        self.session = session
    }
}

public struct CleanupReservationResult: Codable, Sendable, Hashable {
    public var reservation: CleanupReservation
    /// True when `cleanup.begin` was repeated for the exact same, already started operation (M7-B.2).
    public var replayed: Bool?

    public init(reservation: CleanupReservation, replayed: Bool? = nil) {
        self.reservation = reservation
        self.replayed = replayed
    }
}

/// Gives back a `reserved` (not started) reservation. Refused once executing: use `cleanup.finish`.
public struct CleanupReleaseParams: Codable, Sendable, Hashable {
    public var reservationId: String
    public var appInstanceId: String
    public var surface: ApprovalSurface

    public init(reservationId: String, appInstanceId: String, surface: ApprovalSurface = .app) {
        self.reservationId = reservationId
        self.appInstanceId = appInstanceId
        self.surface = surface
    }
}

public struct CleanupReleaseResult: Codable, Sendable, Hashable {
    public var released: Bool

    public init(released: Bool) { self.released = released }
}

/// Validates the reservation immediately before the operation and moves it to `executing`. Every field
/// must match what was reserved, by the same app instance and verified peer, in the same daemon generation.
public struct CleanupBeginParams: Codable, Sendable, Hashable {
    public var reservationId: String
    public var appInstanceId: String
    public var generation: String
    public var kind: CleanupReservationKind
    public var target: String
    public var operation: CleanupReservationOperation
    /// Required for DerivedData (M7-B.2): persisted before `begin` succeeds. A repeated `begin` must carry
    /// the same identity to be accepted as the same operation.
    public var identity: CleanupIdentityRecord?
    public var surface: ApprovalSurface

    public init(reservationId: String, appInstanceId: String, generation: String, kind: CleanupReservationKind,
                target: String, operation: CleanupReservationOperation, identity: CleanupIdentityRecord? = nil,
                surface: ApprovalSurface = .app) {
        self.reservationId = reservationId
        self.appInstanceId = appInstanceId
        self.generation = generation
        self.kind = kind
        self.target = target
        self.operation = operation
        self.identity = identity
        self.surface = surface
    }
}

public enum CleanupFinishOutcome: String, Codable, Sendable, Hashable {
    /// The operation never touched the target (refused or failed before any change).
    case notStarted = "not_started"
    /// The effect was positively verified.
    case completed
    /// The effect could not be established; the reservation stays and keeps blocking.
    case uncertain
}

public struct CleanupFinishParams: Codable, Sendable, Hashable {
    public var reservationId: String
    public var appInstanceId: String
    public var outcome: CleanupFinishOutcome
    /// Stable code for an uncertain outcome; never paths or command output.
    public var reason: String?
    public var surface: ApprovalSurface

    public init(reservationId: String, appInstanceId: String, outcome: CleanupFinishOutcome, reason: String? = nil,
                surface: ApprovalSurface = .app) {
        self.reservationId = reservationId
        self.appInstanceId = appInstanceId
        self.outcome = outcome
        self.reason = reason
        self.surface = surface
    }
}

public struct CleanupFinishResult: Codable, Sendable, Hashable {
    /// The reservation after the call; nil when it was released.
    public var reservation: CleanupReservation?
    /// True when the same report had already been applied (a retry after a lost response; M7-B.2).
    public var replayed: Bool?

    public init(reservation: CleanupReservation?, replayed: Bool? = nil) {
        self.reservation = reservation
        self.replayed = replayed
    }
}

/// What the trusted app observed for an uncertain (or orphaned executing) operation. The daemon cannot
/// verify the host itself; it accepts the result only from the verified app surface.
public enum CleanupResolution: String, Codable, Sendable, Hashable {
    /// The target is verifiably gone from its location and nothing of it is left in a transition location.
    case completed
    /// The target is verifiably still in place with its approved identity.
    case notApplied = "not_applied"
    /// The object was restored or preserved by Loadvian (never deleted); the user was told where it is.
    case preserved
    /// The user explicitly reviewed the item in the app and released the hold.
    case acknowledged
}

public struct CleanupReconcileParams: Codable, Sendable, Hashable {
    public var reservationId: String
    public var appInstanceId: String
    public var resolution: CleanupResolution
    public var surface: ApprovalSurface

    public init(reservationId: String, appInstanceId: String, resolution: CleanupResolution,
                surface: ApprovalSurface = .app) {
        self.reservationId = reservationId
        self.appInstanceId = appInstanceId
        self.resolution = resolution
        self.surface = surface
    }
}

public struct CleanupListResult: Codable, Sendable, Hashable {
    public var generation: String
    public var operations: [CleanupReservation]
    /// M7-B.2: explicit recovery state when stored operations cannot be read (nil from older daemons = ok).
    public var ledger: CleanupLedgerStatus?
    public var ledgerReason: String?
    /// Whether this service grants holds that delete build output (D-290). Absent from services before v1.4.0.
    public var executionAvailable: Bool?

    public init(generation: String, operations: [CleanupReservation], ledger: CleanupLedgerStatus? = nil,
                ledgerReason: String? = nil, executionAvailable: Bool? = nil) {
        self.executionAvailable = executionAvailable
        self.generation = generation
        self.operations = operations
        self.ledger = ledger
        self.ledgerReason = ledgerReason
    }
}
