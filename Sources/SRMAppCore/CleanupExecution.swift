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
    /// Establishes the outcome of an earlier operation from the filesystem against the identity persisted with
    /// it (M7-B.2); never deletes or retries.
    func reconcileDerivedData(_ directory: String, recorded: CleanupIdentityRecord, token: String) -> DerivedDataReconcileResult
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
    /// This app instance (ownership, with the verified process identity).
    var appInstanceID: String { get }
    /// Validated by the service immediately before the operation (owner, generation, scope, expiry) and
    /// persisted with the identity recovery needs. Idempotent for the same operation. A refusal without a
    /// code is ambiguous (no answer): the operation may have been recorded as started.
    func begin(_ reservation: CleanupReservation, identity: CleanupIdentityRecord?) async
        -> Result<CleanupReservation, CleanupReservationRefusal>
    /// Idempotent completion report.
    func finish(_ reservationID: String, outcome: CleanupFinishOutcome, reason: String?) async -> CleanupReportAck
    /// Gives back a reservation that never started; false when not acknowledged.
    func release(_ reservationID: String) async -> Bool
    func facts(udid: String?) async -> CoordinationFacts
    /// Stored operations and ledger state (nil = service unreachable or too old).
    func ledger() async -> CleanupListResult?
    func reconcile(_ reservationID: String, resolution: CleanupResolution) async -> Result<Void, CleanupReservationRefusal>
}

/// How the service answered a completion report (M7-B.2).
public enum CleanupReportAck: Sendable, Hashable {
    /// Applied now, or the same report had already been applied (a retry).
    case acknowledged
    /// No such operation: it was already finished or reconciled. Nothing is held for it.
    case alreadyResolved
    /// The service refused it (state conflict, owner mismatch): drop the report; reconciliation decides.
    case refused(LeaseReasonCode)
    /// No answer: keep the report and retry it.
    case unreachable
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
    /// The coordination service is an isolated test-namespace daemon (M7-B.2, D-158): execution never holds
    /// work in the default (production) namespace, which also refuses such holds itself.
    public var isolatedNamespace: Bool

    public init(gateEnabled: Bool, demo: Bool, pinned: Set<String>, isolatedNamespace: Bool) {
        self.gateEnabled = gateEnabled
        self.demo = demo
        self.pinned = pinned
        self.isolatedNamespace = isolatedNamespace
    }

    /// Execution may (still) proceed: compiled in, gate on, not demo, isolated namespace.
    public var permitsExecution: Bool { CleanupFeatureGate.compiledIn && gateEnabled && !demo && isolatedNamespace }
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
            if !c.isolatedNamespace {
                out.append(result(item, .refused, errorCode: LeaseReasonCode.cleanupNamespaceRefused.rawValue, started: started))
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
        if !c.permitsExecution { return await refuse([.modeChanged], "feature_disabled") }
        if Task.isCancelled {
            _ = await coordination.release(reservation.id)
            return (result(item, .cancelled, before: before, started: started), nil)
        }
        guard case .directory(_, let objectID, let rootID) = identity else { return await refuse([.targetMissing], nil) }
        let record = CleanupIdentityRecord(rootDevice: rootID.device, rootInode: rootID.inode,
                                           targetDevice: objectID.device, targetInode: objectID.inode)
        // H1: the service validates owner, generation, scope and expiry, persists the identity and stops any
        // TTL from now on. `begin` is idempotent (M7-B.2): when its answer is lost it is asked once more. If it
        // stays ambiguous the operation may be recorded as started, so it is ended with an explicit
        // `not_started` report (never `release`, which a started operation refuses). Nothing has moved.
        var ambiguous = false
        var refusal: LeaseReasonCode?
        var began = false
        for _ in 0..<2 where !began && refusal == nil {
            switch await coordination.begin(reservation, identity: record) {
            case .success: began = true
            case .failure(let r):
                if let code = r.code { refusal = code } else { ambiguous = true }
            }
        }
        if !began {
            let code = refusal?.rawValue ?? "coordination_unreachable"
            guard ambiguous else { return await refuse([.noReservation], code) }
            let pending = await report(reservation.id, .notStarted, nil)
            return (result(item, .refused, failures: [.noReservation], errorCode: code, before: before, started: started),
                    pending)
        }
        // M7-B.2: last check between a successful `begin` and the first filesystem mutation (the user may have
        // cancelled, entered demo mode or the gate may have changed while `begin` was in flight).
        let last = await conditions()
        if Task.isCancelled || !last.permitsExecution {
            let pending = await report(reservation.id, .notStarted, nil)
            let outcome: CleanupOutcome = Task.isCancelled ? .cancelled : .refused
            return (result(item, outcome, failures: Task.isCancelled ? [] : [.modeChanged],
                           errorCode: Task.isCancelled ? nil : "feature_disabled", before: before, started: started), pending)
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
        let pending = await report(reservation.id, finish, reason)
        let r = result(item, outcome, failures: fails, errorCode: code, before: before,
                       after: outcome == .movedToTrash ? system.availableBytes() : nil, started: started)
        return (r, pending)
    }

    /// Sends one completion report; returns it as pending only when the service gave no answer. Never
    /// repeats the filesystem operation.
    private func report(_ id: String, _ outcome: CleanupFinishOutcome, _ reason: String?) async -> CleanupPendingFinish? {
        switch await coordination.finish(id, outcome: outcome, reason: reason) {
        case .acknowledged, .alreadyResolved, .refused: nil
        case .unreachable: CleanupPendingFinish(reservationID: id, outcome: outcome, reason: reason)
        }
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

/// Reconciliation of stored uncertain operations (M7-B.1, hardened in M7-B.2). Observes, puts the verified
/// staged object back when its name is free, and reports; never deletes, never retries an operation. Runs
/// only while this app instance is not executing a cleanup (the caller guarantees it).
public enum CleanupReconciler {
    public struct Summary: Sendable, Hashable {
        public var resolved: Int
        public var remaining: [CleanupReservation]
        public var preservedLocations: [String]
        /// Why an operation could not be resolved (operation id → stable code), for actionable guidance.
        public var attention: [String: String]
        /// The service could not read its stored operations: workloads stay blocked, nothing is cleared.
        public var ledgerUnavailable: Bool
    }

    public static func run(system: any CleanupSystem, coordination: any CleanupCoordination,
                           pending: [CleanupPendingFinish]) async -> (Summary?, [CleanupPendingFinish]) {
        // Retried reports: only "no answer" stays pending. An applied, already resolved or refused report is
        // dropped, so a pending report can never keep an operation from being reconciled (M7-B.2).
        var stillPending: [CleanupPendingFinish] = []
        for p in pending {
            if case .unreachable = await coordination.finish(p.reservationID, outcome: p.outcome, reason: p.reason) {
                stillPending.append(p)
            }
        }
        guard let ledger = await coordination.ledger() else { return (nil, stillPending) }
        var resolved = 0
        var remaining: [CleanupReservation] = []
        var preserved: [String] = []
        var attention: [String: String] = [:]
        let waiting = Set(stillPending.map(\.reservationID))
        for op in ledger.operations where op.state == .uncertain && !waiting.contains(op.id) {
            // H1: another app instance that may still be running the operation owns it; leave everything as is.
            if op.appInstanceId != coordination.appInstanceID, (op.ownerState ?? .unknown) != .exited {
                attention[op.id] = "owner_active"
                remaining.append(op)
                continue
            }
            var resolution: CleanupResolution?
            switch op.kind {
            case .derivedData:
                // H4: recovery acts only against the identity persisted at begin.
                guard let recorded = op.identity else {
                    attention[op.id] = "identity_missing"
                    break
                }
                switch system.reconcileDerivedData(op.target, recorded: recorded, token: op.id) {
                case .completed: resolution = .completed
                case .notApplied, .restored: resolution = .notApplied
                case .preserved(let location):
                    resolution = .preserved
                    preserved.append(location)
                case .unknown(let code): attention[op.id] = code
                }
            case .simulator:
                switch await system.lookupSimulator(op.target) {
                case .absent: resolution = .completed
                case .found: resolution = .notApplied
                case .unknown: attention[op.id] = "simulator_state_unknown"
                }
            }
            if let resolution {
                switch await coordination.reconcile(op.id, resolution: resolution) {
                case .success:
                    resolved += 1
                    continue
                case .failure(let r):
                    attention[op.id] = r.code == .cleanupOwnerActive ? "owner_active" : (r.code?.rawValue ?? "coordination_unreachable")
                }
            }
            remaining.append(op)
        }
        remaining += ledger.operations.filter { $0.state == .executing }
        return (Summary(resolved: resolved, remaining: remaining, preservedLocations: preserved, attention: attention,
                        ledgerUnavailable: ledger.ledger == .unavailable), stillPending)
    }
}

// MARK: - Live adapters

/// Real host adapter. Reads metadata; in builds with cleanup execution compiled in, moves one approved
/// directory to the Trash through staging. Release builds contain no moving or deleting code (D-155).
public struct LiveCleanupSystem: CleanupSystem {
    let resolver = StorageRootResolver()
    let runner: any CommandRunner
    let clock: any SRMClock = SystemClock()
    /// Test seams (temporary directories, fake Trash); nil in the app: the resolved DerivedData root, the
    /// system Trash and the Trash lookup.
    var rootOverride: String?
    var deliverOverride: (@Sendable (String) throws -> String)?
    var locateOverride: (@Sendable (FileIdentity) -> TrashLookup)?

    public init(runner: any CommandRunner = ProcessCommandRunner()) { self.runner = runner }

    #if LOADVIAN_CLEANUP_EXECUTION
    /// Same adapter over a disposable root with a fake Trash (tests of the product reconciliation path).
    init(derivedDataRoot: String, deliver: @escaping @Sendable (String) throws -> String,
         locate: @escaping @Sendable (FileIdentity) -> TrashLookup) {
        self.runner = ProcessCommandRunner()
        self.rootOverride = derivedDataRoot
        self.deliverOverride = deliver
        self.locateOverride = locate
    }

    func stager() -> DerivedDataStager? {
        let root: String
        if let rootOverride { root = rootOverride } else {
            guard case .success(let r) = resolver.resolve(.derivedData) else { return nil }
            root = r
        }
        return DerivedDataStager(rootPath: root, deliver: deliverOverride ?? DerivedDataStager.systemTrash,
                                 locate: locateOverride ?? DerivedDataStager.systemTrashLookup)
    }
    #endif

    public func observeDerivedData(_ directory: String) -> Result<CleanupIdentity, CleanupPathProblem> {
        DerivedDataPathGuard.observe(directory, resolver: resolver)
    }

    public func stageToTrash(_ directory: String, approved: CleanupIdentity, token: String) -> DerivedDataStagingResult {
        #if LOADVIAN_CLEANUP_EXECUTION
        guard let stager = stager() else { return .refused("root_unavailable") }
        return stager.trash(directory: directory, approved: approved, token: token)
        #else
        return .refused("feature_disabled")
        #endif
    }

    public func reconcileDerivedData(_ directory: String, recorded: CleanupIdentityRecord,
                                     token: String) -> DerivedDataReconcileResult {
        #if LOADVIAN_CLEANUP_EXECUTION
        guard let stager = stager() else { return .unknown("root_unavailable") }
        return stager.reconcile(directory: directory,
                                approved: FileIdentity(device: recorded.targetDevice, inode: recorded.targetInode),
                                root: FileIdentity(device: recorded.rootDevice, inode: recorded.rootInode), token: token)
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

    public func begin(_ r: CleanupReservation, identity: CleanupIdentityRecord?) async
        -> Result<CleanupReservation, CleanupReservationRefusal> {
        let p = CleanupBeginParams(reservationId: r.id, appInstanceId: appInstanceID, generation: r.generation, kind: r.kind,
                                   target: r.target, operation: r.operation, identity: identity)
        switch await transport.call(.cleanupBegin, p, as: CleanupReservationResult.self) {
        case .success(let r): return .success(r.reservation)
        case .failure(.protocolError(let body)): return .failure(CleanupReservationRefusal(code: body.code))
        case .failure: return .failure(CleanupReservationRefusal(code: nil))
        }
    }

    public func finish(_ id: String, outcome: CleanupFinishOutcome, reason: String?) async -> CleanupReportAck {
        let p = CleanupFinishParams(reservationId: id, appInstanceId: appInstanceID, outcome: outcome, reason: reason)
        switch await transport.call(.cleanupFinish, p, as: CleanupFinishResult.self) {
        case .success: return .acknowledged
        // Not found: already finished (an earlier report arrived) or reconciled after a daemon restart.
        case .failure(.protocolError(let body)):
            return body.code == .cleanupReservationNotFound ? .alreadyResolved : .refused(body.code)
        case .failure: return .unreachable
        }
    }

    public func release(_ id: String) async -> Bool {
        let p = CleanupReleaseParams(reservationId: id, appInstanceId: appInstanceID)
        if case .success = await transport.call(.cleanupRelease, p, as: CleanupReleaseResult.self) { return true }
        return false
    }

    public func ledger() async -> CleanupListResult? {
        if case .success(let r) = await transport.call(.cleanupList, EmptyParams(), as: CleanupListResult.self) { return r }
        return nil
    }

    public func reconcile(_ id: String, resolution: CleanupResolution) async -> Result<Void, CleanupReservationRefusal> {
        let p = CleanupReconcileParams(reservationId: id, appInstanceId: appInstanceID, resolution: resolution)
        switch await transport.call(.cleanupReconcile, p, as: CleanupReleaseResult.self) {
        case .success: return .success(())
        case .failure(.protocolError(let body)): return .failure(CleanupReservationRefusal(code: body.code))
        case .failure: return .failure(CleanupReservationRefusal(code: nil))
        }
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
