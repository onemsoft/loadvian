import Foundation
import HostIntelKit
import IPCKit
import LeaseKit
import SRMCLI
import SRMCore
import SimulatorKit
import StorageKit

// M7-B limited cleanup execution, hardened in M7-B.1 (D-150–D-155). One operation only: a DerivedData
// project directory → Trash, through the descriptor-based staging mover (H4). Irreversible simulator
// deletion is deferred (H5): it is refused everywhere and its command adapter no longer exists. Execution
// sits behind a development gate that is compiled out of release builds and off by default in debug
// builds. Nothing here is reachable from the CLI or MCP.

/// Development feature gate. Release builds: always off (the flag is defined for debug builds only).
/// Debug builds: on only when the app was launched with `LOADVIAN_DEV_CLEANUP_EXECUTION=1`.
public enum CleanupFeatureGate {
    public static let environmentKey = "LOADVIAN_DEV_CLEANUP_EXECUTION"

    public static var compiledIn: Bool {
        #if LOADVIAN_CLEANUP_EXECUTION
        true
        #else
        false
        #endif
    }

    /// Development builds only, with the development variable, and **never in demo mode**: the demo
    /// environment shows a synthetic inventory and must not reach a real cleanup path through any flag.
    public static func isEnabled(environment: [String: String] = ProcessInfo.processInfo.environment, demo: Bool) -> Bool {
        compiledIn && !demo && environment[environmentKey] == "1"
    }
}

public enum DeviceLookup: Sendable, Hashable {
    case found(state: String, availability: String, name: String, runtimeIdentifier: String)
    case absent
    case unknown
}

/// Host-side effects and observations, injected so tests use temporary directories and mocks.
public protocol CleanupSystem: Sendable {
    func observeDerivedData(_ directory: String) -> Result<CleanupIdentity, CleanupPathProblem>
    /// Moves the approved directory to the Trash through staging (`token` names the staging entry).
    func stageToTrash(_ directory: String, approved: CleanupIdentity, token: String) -> DerivedDataStagingResult
    /// Establishes the outcome of an earlier operation from the filesystem; never deletes or retries.
    func reconcileDerivedData(_ directory: String, approved: CleanupIdentity?, token: String) -> DerivedDataReconcileResult
    func lookupSimulator(_ udid: String) async -> DeviceLookup
    func availableBytes() -> UInt64?
    func activity(at: MeasurementTimestamp) -> ActivityObservation
    func pressure() -> MemoryPressureState
    func now() -> MeasurementTimestamp
}

public struct CoordinationFacts: Sendable, Hashable {
    public var leased: Bool?
    public var managed: Bool?
    public var runningWorkloads: Int?

    public init(leased: Bool?, managed: Bool?, runningWorkloads: Int?) {
        self.leased = leased
        self.managed = managed
        self.runningWorkloads = runningWorkloads
    }
}

/// The authoritative coordination service (loadviand), seen from the app.
public protocol CleanupCoordination: Sendable {
    func reserve(_ operation: CleanupOperation, target: String, planID: String) async
        -> Result<CleanupReservation, CleanupReservationRefusal>
    /// Validated by the service immediately before the operation (owner, generation, scope, expiry).
    func begin(_ reservation: CleanupReservation) async -> Result<CleanupReservation, CleanupReservationRefusal>
    /// False when the service did not acknowledge (unreachable): the caller keeps it pending and retries.
    func finish(_ reservationID: String, outcome: CleanupFinishOutcome, reason: String?) async -> Bool
    /// Gives back a reservation that never started; false when not acknowledged.
    func release(_ reservationID: String) async -> Bool
    func facts(udid: String?) async -> CoordinationFacts
    /// Stored operations (nil = service unreachable or too old).
    func operations() async -> [CleanupReservation]?
    func reconcile(_ reservationID: String, resolution: CleanupResolution) async -> Bool
}

public struct CleanupReservationRefusal: Error, Sendable, Hashable {
    public var code: LeaseReasonCode?
    public init(code: LeaseReasonCode?) { self.code = code }
}

/// One approved item to execute.
public struct CleanupWorkItem: Sendable, Hashable {
    public var candidate: CleanupCandidate
    public var approval: CleanupApproval

    public init(candidate: CleanupCandidate, approval: CleanupApproval) {
        self.candidate = candidate
        self.approval = approval
    }
}

/// Conditions read again at every operation boundary (mode, gate, pins can change while a run is in progress).
public struct CleanupRunConditions: Sendable, Hashable {
    public var gateEnabled: Bool
    public var demo: Bool
    public var pinned: Set<String>

    public init(gateEnabled: Bool, demo: Bool, pinned: Set<String>) {
        self.gateEnabled = gateEnabled
        self.demo = demo
        self.pinned = pinned
    }
}

/// A completion report the service has not acknowledged yet (retried by the app; the hold stays meanwhile).
public struct CleanupPendingFinish: Sendable, Hashable {
    public var reservationID: String
    public var outcome: CleanupFinishOutcome
    public var reason: String?

    public init(reservationID: String, outcome: CleanupFinishOutcome, reason: String?) {
        self.reservationID = reservationID
        self.outcome = outcome
        self.reason = reason
    }
}

public struct CleanupRunReport: Sendable, Hashable {
    public var results: [CleanupItemResult]
    public var pendingFinishes: [CleanupPendingFinish]
}

public struct CleanupExecutor: Sendable {
    public let system: any CleanupSystem
    public let coordination: any CleanupCoordination
    public let approvals: CleanupApprovalBook

    public init(system: any CleanupSystem, coordination: any CleanupCoordination, approvals: CleanupApprovalBook) {
        self.system = system
        self.coordination = coordination
        self.approvals = approvals
    }

    /// Runs items one at a time. Conditions are read again before each item and immediately before each
    /// operation; a failure refuses that item only. Cancellation stops before the next item (the operation in
    /// progress finishes and is reported). Nothing runs unless execution is compiled in, whatever the caller says.
    public func run(_ items: [CleanupWorkItem], planID: String,
                    conditions: @Sendable () async -> CleanupRunConditions) async -> CleanupRunReport {
        var out: [CleanupItemResult] = []
        var pending: [CleanupPendingFinish] = []
        for item in items {
            let started = system.now().wallClock
            let c = await conditions()
            if !CleanupFeatureGate.compiledIn || !c.gateEnabled || c.demo {
                out.append(result(item, .refused, failures: c.demo ? [.modeChanged] : [], errorCode: "feature_disabled",
                                  started: started))
                continue
            }
            if DemoStorageFixture.isSynthetic(item.approval.target) {
                out.append(result(item, .refused, errorCode: "demo_target", started: started))
                continue
            }
            if Task.isCancelled {
                out.append(result(item, .cancelled, started: started))
                continue
            }
            let (r, p) = await runOne(item, planID: planID, conditions: conditions, started: started)
            out.append(r)
            if let p { pending.append(p) }
        }
        return CleanupRunReport(results: out, pendingFinishes: pending)
    }

    private func runOne(_ item: CleanupWorkItem, planID: String, conditions: @Sendable () async -> CleanupRunConditions,
                        started: Date) async -> (CleanupItemResult, CleanupPendingFinish?) {
        let a = item.approval
        let targetName: String
        switch a.target {
        case .derivedData(let d): targetName = d
        case .simulator:
            // H5 (D-154): irreversible simulator deletion is deferred; recommendations stay read-only.
            return (result(item, .refused, errorCode: "simulator_deletion_deferred", started: started), nil)
        case .item: return (result(item, .refused, errorCode: "not_executable", started: started), nil)
        }
        guard a.operation == item.candidate.operation, a.operation == .trashDerivedData else {
            return (result(item, .refused, errorCode: CleanupApprovalError.operationMismatch.rawValue, started: started), nil)
        }
        let before = system.availableBytes()
        let reservation: CleanupReservation
        switch await coordination.reserve(a.operation, target: targetName, planID: planID) {
        case .success(let r): reservation = r
        case .failure(let r):
            return (result(item, .refused, failures: [.noReservation], errorCode: r.code?.rawValue ?? "coordination_unreachable",
                           before: before, started: started), nil)
        }
        // Not started yet: every refusal below gives the reservation back.
        func refuse(_ failures: [CleanupPreflightFailure], _ code: String?) async -> (CleanupItemResult, CleanupPendingFinish?) {
            _ = await coordination.release(reservation.id)
            return (result(item, .refused, failures: failures, errorCode: code, before: before, started: started), nil)
        }
        let facts = await coordination.facts(udid: nil)
        let now = system.now()
        let observation = CleanupObservation(identity: system.observeDerivedData(targetName), leased: false, managed: false,
                                             runningWorkloads: facts.runningWorkloads, activity: system.activity(at: now),
                                             now: now, pressure: system.pressure(), pinned: false)
        let failures = CleanupPreflight.check(a, observation)
        if !failures.isEmpty { return await refuse(failures, nil) }
        guard case .success(let identity)? = observation.identity else { return await refuse([.targetMissing], nil) }
        // Single use, full scope, monotonic deadline checked now: replayed, expired or changed is refused.
        do throws(CleanupApprovalError) {
            _ = try approvals.consume(a.id, planID: planID, candidate: item.candidate, identity: identity)
        } catch {
            return await refuse([.approvalInvalid], error.rawValue)
        }
        // Mode, gate and pins again, at the operation boundary.
        let c = await conditions()
        if !CleanupFeatureGate.compiledIn || !c.gateEnabled || c.demo { return await refuse([.modeChanged], "feature_disabled") }
        if Task.isCancelled {
            _ = await coordination.release(reservation.id)
            return (result(item, .cancelled, before: before, started: started), nil)
        }
        // H1: the service validates owner, generation, scope and expiry, and stops any TTL from now on.
        switch await coordination.begin(reservation) {
        case .success: break
        case .failure(let r): return await refuse([.noReservation], r.code?.rawValue ?? "coordination_unreachable")
        }
        let staged = system.stageToTrash(targetName, approved: identity, token: reservation.id)
        let outcome: CleanupOutcome
        let finish: CleanupFinishOutcome
        var code: String?
        var fails: [CleanupPreflightFailure] = []
        switch staged {
        case .trashed:
            (outcome, finish) = (.movedToTrash, .completed)
        case .refused(let c):
            (outcome, finish, code) = (.refused, .notStarted, c)
            if c == "identity_changed" || c == "root_changed" { fails = [.identityChanged] }
        case .restored(let c):
            (outcome, finish, code, fails) = (.refused, .notStarted, c, [.identityChanged])
        case .preserved(let c, _):
            (outcome, finish, code, fails) = (.preserved, .uncertain, c, [.identityChanged])
        case .uncertain(let c):
            (outcome, finish, code) = (.uncertain, .uncertain, c)
        }
        let reason = finish == .uncertain ? (code ?? "unspecified") : nil
        let acknowledged = await coordination.finish(reservation.id, outcome: finish, reason: reason)
        let r = result(item, outcome, failures: fails, errorCode: code, before: before,
                       after: outcome == .movedToTrash ? system.availableBytes() : nil, started: started)
        return (r, acknowledged ? nil : CleanupPendingFinish(reservationID: reservation.id, outcome: finish, reason: reason))
    }

    private func result(_ item: CleanupWorkItem, _ outcome: CleanupOutcome, failures: [CleanupPreflightFailure] = [],
                        errorCode: String? = nil, before: UInt64? = nil, after: UInt64? = nil,
                        started: Date) -> CleanupItemResult {
        CleanupItemResult(approvalID: item.approval.id, operation: item.approval.operation, target: item.approval.target,
                          label: item.candidate.label, location: item.candidate.location, outcome: outcome,
                          failures: failures, errorCode: errorCode, estimatedBytes: item.candidate.reclaimableUpperBytes,
                          freeBytesBefore: before, freeBytesAfter: after, startedAt: started, finishedAt: system.now().wallClock)
    }
}

/// Reconciliation of stored uncertain operations (M7-B.1, H1/H4). Observes, puts staged objects back when
/// their name is free, and reports; never deletes, never retries an operation.
public enum CleanupReconciler {
    public struct Summary: Sendable, Hashable {
        public var resolved: Int
        public var remaining: [CleanupReservation]
        public var preservedLocations: [String]
    }

    public static func run(system: any CleanupSystem, coordination: any CleanupCoordination,
                           pending: [CleanupPendingFinish]) async -> (Summary?, [CleanupPendingFinish]) {
        var stillPending: [CleanupPendingFinish] = []
        for p in pending where !(await coordination.finish(p.reservationID, outcome: p.outcome, reason: p.reason)) {
            stillPending.append(p)
        }
        guard let ops = await coordination.operations() else { return (nil, stillPending) }
        var resolved = 0
        var remaining: [CleanupReservation] = []
        var preserved: [String] = []
        let waiting = Set(stillPending.map(\.reservationID))
        for op in ops where op.state == .uncertain && !waiting.contains(op.id) {
            var resolution: CleanupResolution?
            switch op.kind {
            case .derivedData:
                switch system.reconcileDerivedData(op.target, approved: nil, token: op.id) {
                case .completed: resolution = .completed
                case .notApplied: resolution = .notApplied
                case .restored: resolution = .preserved
                case .preserved(let location):
                    resolution = .preserved
                    preserved.append(location)
                case .unknown: resolution = nil
                }
            case .simulator:
                switch await system.lookupSimulator(op.target) {
                case .absent: resolution = .completed
                case .found: resolution = .notApplied
                case .unknown: resolution = nil
                }
            }
            if let resolution, await coordination.reconcile(op.id, resolution: resolution) {
                resolved += 1
            } else {
                remaining.append(op)
            }
        }
        remaining += ops.filter { $0.state != .uncertain && $0.state != .reserved }
        return (Summary(resolved: resolved, remaining: remaining, preservedLocations: preserved), stillPending)
    }
}

// MARK: - Live adapters

/// Real host adapter. Reads metadata; in builds with cleanup execution compiled in, moves one approved
/// directory to the Trash through staging. Release builds contain no moving or deleting code (D-155).
public struct LiveCleanupSystem: CleanupSystem {
    let resolver = StorageRootResolver()
    let runner: any CommandRunner
    let clock: any SRMClock = SystemClock()

    public init(runner: any CommandRunner = ProcessCommandRunner()) { self.runner = runner }

    public func observeDerivedData(_ directory: String) -> Result<CleanupIdentity, CleanupPathProblem> {
        DerivedDataPathGuard.observe(directory, resolver: resolver)
    }

    public func stageToTrash(_ directory: String, approved: CleanupIdentity, token: String) -> DerivedDataStagingResult {
        #if LOADVIAN_CLEANUP_EXECUTION
        guard case .success(let root) = resolver.resolve(.derivedData) else { return .refused("root_unavailable") }
        return DerivedDataStager(rootPath: root).trash(directory: directory, approved: approved, token: token)
        #else
        return .refused("feature_disabled")
        #endif
    }

    public func reconcileDerivedData(_ directory: String, approved: CleanupIdentity?, token: String) -> DerivedDataReconcileResult {
        #if LOADVIAN_CLEANUP_EXECUTION
        guard case .success(let root) = resolver.resolve(.derivedData) else { return .unknown("root_unavailable") }
        var object: FileIdentity?
        var pinnedRoot: FileIdentity?
        if case .directory(_, let o, let r)? = approved { (object, pinnedRoot) = (o, r) }
        return DerivedDataStager(rootPath: root).reconcile(directory: directory, approved: object, root: pinnedRoot, token: token)
        #else
        return .unknown("feature_disabled")
        #endif
    }

    public func lookupSimulator(_ udid: String) async -> DeviceLookup {
        let discovery = SimulatorDiscovery(runner: runner, clock: clock)
        guard let inv = try? await discovery.inventory(), !inv.isPartial else { return .unknown }
        guard let d = inv.devices.first(where: { $0.udid.uppercased() == udid.uppercased() }) else { return .absent }
        return .found(state: d.state.rawValue, availability: d.availability.statusString, name: d.name,
                      runtimeIdentifier: d.runtimeIdentifier)
    }

    public func availableBytes() -> UInt64? {
        let v = DarwinVolumeCapacityProbe().volume(path: resolver.homeDirectory, label: "~", at: clock.now())
        return v.availableBytes.value.flatMap { $0 >= 0 ? UInt64($0) : nil }
    }

    public func activity(at: MeasurementTimestamp) -> ActivityObservation {
        ActivitySampler.observe(probe: DarwinProcessProbe(), at: at)
    }

    public func pressure() -> MemoryPressureState {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else {
            return .unknown(rawLevel: nil)
        }
        return MemoryPressureState(rawLevel: Int(level))
    }

    public func now() -> MeasurementTimestamp { clock.now() }
}

/// The daemon as the coordination service. Unreachable or refusing means "no reservation" (blocks).
public struct DaemonCleanupCoordination: CleanupCoordination {
    let transport: DaemonTransport
    /// Identifies this running app instance to the service (with its verified process identity).
    public let appInstanceID: String

    public init(transport: DaemonTransport, appInstanceID: String) {
        self.transport = transport
        self.appInstanceID = appInstanceID
    }

    static func operation(_ o: CleanupOperation) -> CleanupReservationOperation {
        switch o {
        case .trashDerivedData: .trashDerivedData
        case .deleteUnavailableSimulator: .deleteUnavailableSimulator
        }
    }

    public func reserve(_ operation: CleanupOperation, target: String, planID: String) async
        -> Result<CleanupReservation, CleanupReservationRefusal> {
        let op = Self.operation(operation)
        let p = CleanupReserveParams(kind: op.kind, target: target, planId: planID, operation: op,
                                     appInstanceId: appInstanceID, ttlSeconds: 120)
        switch await transport.call(.cleanupReserve, p, as: CleanupReservationResult.self) {
        case .success(let r): return .success(r.reservation)
        case .failure(.protocolError(let body)): return .failure(CleanupReservationRefusal(code: body.code))
        case .failure: return .failure(CleanupReservationRefusal(code: nil))
        }
    }

    public func begin(_ r: CleanupReservation) async -> Result<CleanupReservation, CleanupReservationRefusal> {
        let p = CleanupBeginParams(reservationId: r.id, appInstanceId: appInstanceID, generation: r.generation, kind: r.kind,
                                   target: r.target, operation: r.operation)
        switch await transport.call(.cleanupBegin, p, as: CleanupReservationResult.self) {
        case .success(let r): return .success(r.reservation)
        case .failure(.protocolError(let body)): return .failure(CleanupReservationRefusal(code: body.code))
        case .failure: return .failure(CleanupReservationRefusal(code: nil))
        }
    }

    public func finish(_ id: String, outcome: CleanupFinishOutcome, reason: String?) async -> Bool {
        let p = CleanupFinishParams(reservationId: id, appInstanceId: appInstanceID, outcome: outcome, reason: reason)
        switch await transport.call(.cleanupFinish, p, as: CleanupFinishResult.self) {
        case .success: return true
        // Not found: already finished (an earlier report arrived) or reconciled after a daemon restart.
        case .failure(.protocolError(let body)): return body.code == .cleanupReservationNotFound
        case .failure: return false
        }
    }

    public func release(_ id: String) async -> Bool {
        let p = CleanupReleaseParams(reservationId: id, appInstanceId: appInstanceID)
        if case .success = await transport.call(.cleanupRelease, p, as: CleanupReleaseResult.self) { return true }
        return false
    }

    public func operations() async -> [CleanupReservation]? {
        if case .success(let r) = await transport.call(.cleanupList, EmptyParams(), as: CleanupListResult.self) {
            return r.operations
        }
        return nil
    }

    public func reconcile(_ id: String, resolution: CleanupResolution) async -> Bool {
        let p = CleanupReconcileParams(reservationId: id, appInstanceId: appInstanceID, resolution: resolution)
        if case .success = await transport.call(.cleanupReconcile, p, as: CleanupReleaseResult.self) { return true }
        return false
    }

    public func facts(udid: String?) async -> CoordinationFacts {
        var leased: Bool?
        var managed: Bool?
        if let udid {
            if case .success(let r) = await transport.call(.leasesList, ListParams(state: "active", deviceId: udid, limit: 1),
                                                           as: LeasesListResult.self) {
                leased = !r.leases.isEmpty
            }
            if case .success(let r) = await transport.call(.poolList, EmptyParams(), as: PoolListResult.self) {
                managed = r.devices.contains { $0.device.id.uppercased() == udid.uppercased() }
            }
        }
        var running: Int?
        var total = 0
        var known = true
        for state in ["admitted", "running"] {
            if case .success(let r) = await transport.call(.workloadsList, WorkloadsListParams(state: state, limit: 500),
                                                           as: WorkloadsListResult.self) {
                total += r.workloads.count
            } else {
                known = false
            }
        }
        if known { running = total }
        return CoordinationFacts(leased: leased, managed: managed, runningWorkloads: running)
    }
}
