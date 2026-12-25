import Foundation
import IPCKit
import LeaseKit
import SRMCore
import StateStore
import StorageKit

/// Storage for started cleanup operations (M7-B.1). `StateStore` in the daemon; in-memory in tests.
public protocol CleanupPersistence: Sendable {
    func cleanupOperations() throws -> [CleanupOperationRow]
    func saveCleanupOperation(_ row: CleanupOperationRow) throws
    @discardableResult func deleteCleanupOperation(_ id: String) throws -> Bool
}

extension StateStore: CleanupPersistence {}

/// Cleanup operation ledger (M7-B, lifecycle M7-B.1 / D-150). The daemon never deletes or moves anything:
/// it records that the trusted Loadvian app runs one explicitly approved cleanup operation on one exact
/// target and refuses conflicting participating work meanwhile.
///
/// - `reserved`: granted to one app instance (verified peer process + random app instance id) for one
///   operation and target in this daemon generation. Short TTL; nothing has started.
/// - `executing`: `cleanup.begin` validated the reservation immediately before the operation. No TTL: an
///   operation never continues unprotected because time passed. Persisted before `begin` succeeds.
/// - `uncertain`: started, outcome not established (reported by the owner, owner process gone, or the
///   daemon restarted). Persisted; keeps blocking until the trusted app reconciles it from the observed
///   host state. Never retried automatically.
///
/// The authoritative transitions call in with their own lock held (`WorkloadCoordinator` for DerivedData,
/// `LeaseAuthority` for simulators), so a reservation and a conflicting admission cannot interleave. This
/// lock is a leaf below both (it calls only the persistence store, itself a leaf).
/// Tools that do not use Loadvian are not coordinated by this.
///
/// M7-B.2 (D-156): repeated `begin`/`finish` for the same operation are idempotent; a hold whose owner
/// process may still be running (alive or unknown, also across a daemon restart) can be released only by
/// that owner; a ledger that cannot be read is an explicit recovery state that keeps DerivedData work blocked.
///
/// M9-R1 (D-222): it blocks every simulator as well, because the unread rows may name any of them. An interrupted
/// optimization is ended in two steps: `takeOver`, then `reconcile` by the new owner.
public final class CleanupReservationBook: @unchecked Sendable {
    public static let prefix = "clr_"
    public static let maxTTLSeconds = 120
    public static let maxReservations = 8
    /// Bounded evidence of recently finished operations, to answer a retried `finish` (in memory only).
    public static let finishedMemory = 32

    /// Who holds a reservation: one app instance in one verified peer process.
    public struct Owner: Sendable, Hashable {
        public var appInstanceId: String
        public var pid: Int32?
        public var startMicroseconds: Int64?

        public init(appInstanceId: String, pid: Int32?, startMicroseconds: Int64?) {
            self.appInstanceId = appInstanceId
            self.pid = pid
            self.startMicroseconds = startMicroseconds
        }
    }

    private struct Entry {
        var reservation: CleanupReservation
        var owner: Owner
        /// Monotonic deadline of the `reserved` state; nil once started.
        var deadline: UInt64?
    }

    private struct Finished {
        var id: String
        var appInstanceId: String
        var outcome: CleanupFinishOutcome
    }

    private let lock = NSLock()
    private let clock: any SRMClock
    public let generation: String
    private let persistence: (any CleanupPersistence)?
    private let ownerState: @Sendable (Owner) -> CleanupOwnerState
    private var entries: [String: Entry] = [:]
    private var finished: [Finished] = []
    private var loadFailed = false
    private var loadReason: String?
    private var nextLoadAttempt: UInt64 = 0
    static let loadRetryNanoseconds: UInt64 = 5_000_000_000

    /// Loads stored operations. A stored operation is from an earlier daemon generation by definition: its
    /// outcome is not established, so it becomes `uncertain` (and keeps blocking).
    public init(clock: any SRMClock, generation: String, persistence: (any CleanupPersistence)?,
                ownerState: @escaping @Sendable (Owner) -> CleanupOwnerState = CleanupReservationBook.processState) {
        self.clock = clock
        self.generation = generation
        self.persistence = persistence
        self.ownerState = ownerState
        lock.withLock { loadLocked() }
    }

    /// Reads the stored operations (on start, and again on a list request and by the tick while the ledger is
    /// unavailable). A failure keeps every DerivedData workload and every simulator blocked and clears nothing.
    private func loadLocked() {
        guard let persistence else { return }
        do {
            var loaded: [String: Entry] = [:]
            for row in try persistence.cleanupOperations() {
                guard let kind = CleanupReservationKind(rawValue: row.kind),
                      let op = CleanupReservationOperation(rawValue: row.operation) else {
                    throw LeaseFailure(.unsupportedSchema, ["component": "cleanup", "field": "kind"])
                }
                let owner = Owner(appInstanceId: row.appInstanceId, pid: row.ownerPid,
                                  startMicroseconds: row.ownerStartMicroseconds)
                var r = CleanupReservation(id: row.id, kind: kind, target: row.target, planId: row.planId, operation: op,
                                           state: .uncertain, generation: row.generation, appInstanceId: row.appInstanceId,
                                           createdAt: row.createdAt, expiresAt: nil,
                                           uncertainReason: row.uncertainReason ?? "daemon_restart",
                                           identity: row.identity.map(Self.record))
                if row.state != CleanupReservationState.uncertain.rawValue {
                    r.uncertainReason = "daemon_restart"
                    try persistence.saveCleanupOperation(Self.row(r, owner: owner, now: clock.now().wallClock))
                }
                loaded[r.id] = Entry(reservation: r, owner: owner, deadline: nil)
            }
            for (id, e) in loaded where entries[id] == nil { entries[id] = e }
            loadFailed = false
            loadReason = nil
        } catch {
            loadFailed = true
            loadReason = (error as? LeaseFailure)?.code.rawValue ?? "store_read_failed"
        }
    }

    /// `alive` only for the exact process (pid and start time); `exited` only on positive evidence (no such
    /// process, or the pid now belongs to a process started at another time); anything else is `unknown`.
    public static let processState: @Sendable (Owner) -> CleanupOwnerState = { owner in
        guard let pid = owner.pid, pid > 0, let start = owner.startMicroseconds else { return .unknown }
        if let now = DarwinProcessObserver.startMicroseconds(pid: pid) { return now == start ? .alive : .exited }
        if kill(pid, 0) != 0, errno == ESRCH { return .exited }
        return .unknown
    }

    /// Facts about participating work, read by the caller under its own (authoritative) lock.
    public struct WorkFacts: Sendable {
        public var managedDevices: Set<String>
        public var leasedDevice: Bool
        public var deviceBusy: Bool
        /// Admitted or running workloads (any project: DerivedData cannot be tied to one build, Q-021).
        public var activeWorkloads: Int

        public init(managedDevices: Set<String>, leasedDevice: Bool, deviceBusy: Bool, activeWorkloads: Int) {
            self.managedDevices = managedDevices
            self.leasedDevice = leasedDevice
            self.deviceBusy = deviceBusy
            self.activeWorkloads = activeWorkloads
        }
    }

    public static func validate(_ p: CleanupReserveParams) throws {
        guard LeaseIdentifiers.isSafeToken(p.planId) else { throw LeaseFailure(.invalidIdentifier, ["field": "plan_id"]) }
        guard LeaseIdentifiers.isSafeToken(p.appInstanceId) else {
            throw LeaseFailure(.invalidIdentifier, ["field": "app_instance_id"])
        }
        guard p.operation.kind == p.kind else { throw LeaseFailure(.invalidParams, ["field": "operation"]) }
        switch p.kind {
        case .simulator:
            guard UUID(uuidString: p.target)?.uuidString == p.target else {
                throw LeaseFailure(.invalidIdentifier, ["field": "target"])
            }
        case .derivedData:
            let known = switch p.operation {
            case .cleanPackageCache: PackageTool(rawValue: p.target)?.support == .native
            case .deleteDeveloperArtifact: ArtifactTarget.isHoldTarget(p.target)
            default: isProjectDirectoryName(p.target)
            }
            guard known else { throw LeaseFailure(.invalidIdentifier, ["field": "target"]) }
        }
    }

    /// `<Name>-<28 lowercase letters>`, one path component, not hidden.
    static func isProjectDirectoryName(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= 255, !name.hasPrefix("."), !name.contains("/"), !name.contains("\0"),
              let dash = name.lastIndex(of: "-"), dash != name.startIndex else { return false }
        let hash = name[name.index(after: dash)...]
        return hash.count == 28 && hash.allSatisfy { $0 >= "a" && $0 <= "z" }
    }

    /// Creates a `reserved` entry. Call with the authoritative lock held that also guards `facts`.
    public func reserve(_ p: CleanupReserveParams, owner: Owner, facts: WorkFacts, session: SimulatorBootSession? = nil) throws -> CleanupReservation {
        try Self.validate(p)
        // Liveness must be checkable later (H1): no reservation for an unverified owner process.
        guard owner.pid != nil, owner.startMicroseconds != nil else {
            throw LeaseFailure(.cleanupOwnerMismatch, ["reason": "owner_unverified"])
        }
        switch p.kind {
        case .simulator:
            // M9: an unleased, idle managed simulator may be optimized; it is never deleted by cleanup.
            if facts.managedDevices.contains(p.target), !p.operation.isOptimization { throw LeaseFailure(.cleanupTargetManaged) }
            if facts.leasedDevice || facts.deviceBusy { throw LeaseFailure(.cleanupActiveWork, ["kind": "device"]) }
            if p.operation.coversAllSimulators, facts.activeWorkloads > 0 {
                throw LeaseFailure(.cleanupActiveWork, ["kind": "workload", "count": String(facts.activeWorkloads)])
            }
        case .derivedData:
            if facts.activeWorkloads > 0 {
                throw LeaseFailure(.cleanupActiveWork, ["kind": "workload", "count": String(facts.activeWorkloads)])
            }
        }
        let now = clock.now()
        let ttl = min(max(p.ttlSeconds ?? 60, 1), Self.maxTTLSeconds)
        return try lock.withLock {
            guard !loadFailed, persistence != nil else { throw LeaseFailure(.storeUnavailable, ["component": "cleanup"]) }
            pruneLocked(now.monotonicNanoseconds)
            if entries.values.contains(where: { $0.reservation.kind == p.kind && $0.reservation.target == p.target }) {
                throw LeaseFailure(.cleanupReservationConflict)
            }
            // M21: the removal of a runtime and any other work on a simulator exclude each other.
            if p.kind == .simulator, entries.values.contains(where: {
                $0.reservation.kind == .simulator && (p.operation.coversAllSimulators || $0.reservation.operation.coversAllSimulators)
            }) { throw LeaseFailure(.cleanupReservationConflict, ["reason": "simulator_operation"]) }
            // M9: one optimization at a time on this Mac (each one boots or restarts a simulator).
            if p.operation.isOptimization, entries.values.contains(where: { $0.reservation.operation.isOptimization }) {
                throw LeaseFailure(.cleanupReservationConflict, ["reason": "optimization_in_progress"])
            }
            guard entries.count < Self.maxReservations else { throw LeaseFailure(.cleanupReservationConflict, ["reason": "limit"]) }
            let r = CleanupReservation(id: Self.prefix + UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: ""),
                                       kind: p.kind, target: p.target, planId: p.planId, operation: p.operation,
                                       state: .reserved, generation: generation, appInstanceId: p.appInstanceId,
                                       createdAt: now.wallClock, expiresAt: now.wallClock.addingTimeInterval(TimeInterval(ttl)), session: session)
            entries[r.id] = Entry(reservation: r, owner: owner,
                                  deadline: now.monotonicNanoseconds + UInt64(ttl) * 1_000_000_000)
            return r
        }
    }

    /// `reserved → executing`, validated immediately before the operation: same owner and app instance,
    /// same daemon generation, same kind/target/operation, not expired; DerivedData carries the identity
    /// that recovery will need. Persisted (with the identity) before it succeeds.
    ///
    /// Idempotent (M7-B.2): repeating `begin` for the exact same started operation (same owner, instance,
    /// generation, scope and identity) returns it again with `replayed`. Only the owner runs the operation,
    /// and it runs it at most once per reservation id, so a repeated begin cannot cause a second mutation.
    public func begin(_ p: CleanupBeginParams, owner: Owner) throws -> (reservation: CleanupReservation, replayed: Bool) {
        guard p.generation == generation else { throw LeaseFailure(.cleanupGenerationMismatch) }
        if p.kind == .derivedData, p.identity == nil { throw LeaseFailure(.invalidParams, ["field": "identity"]) }
        let now = clock.now()
        return try lock.withLock {
            pruneLocked(now.monotonicNanoseconds)
            guard var e = entries[p.reservationId] else { throw LeaseFailure(.cleanupReservationNotFound) }
            guard e.owner == owner, e.reservation.appInstanceId == p.appInstanceId else {
                throw LeaseFailure(.cleanupOwnerMismatch)
            }
            guard e.reservation.generation == generation else { throw LeaseFailure(.cleanupGenerationMismatch) }
            guard e.reservation.kind == p.kind, e.reservation.target == p.target, e.reservation.operation == p.operation else {
                throw LeaseFailure(.cleanupStateConflict, ["field": "scope"])
            }
            if e.reservation.state == .executing {
                guard e.reservation.identity == p.identity else { throw LeaseFailure(.cleanupStateConflict, ["field": "identity"]) }
                return (e.reservation, true)
            }
            guard e.reservation.state == .reserved else {
                throw LeaseFailure(.cleanupStateConflict, ["state": e.reservation.state.rawValue])
            }
            guard let persistence, !loadFailed else { throw LeaseFailure(.storeUnavailable, ["component": "cleanup"]) }
            e.reservation.state = .executing
            e.reservation.expiresAt = nil
            e.reservation.identity = p.identity
            e.deadline = nil
            do { try persistence.saveCleanupOperation(Self.row(e.reservation, owner: e.owner, now: now.wallClock)) } catch {
                throw LeaseFailure(.persistenceFailure, ["component": "cleanup"])
            }
            entries[e.reservation.id] = e
            return (e.reservation, false)
        }
    }

    /// The owner's report. `completed`/`notStarted` release; `uncertain` keeps blocking until reconciled.
    /// A persistence failure leaves the entry blocking and is returned so the owner retries.
    ///
    /// Idempotent (M7-B.2): the same report again (a retry after a lost response) returns `replayed`; a
    /// `notStarted` report also gives back a reservation that never began (when `begin`'s answer was lost,
    /// the owner cannot rely on `release`). After a daemon restart the owner may still report the outcome of
    /// the operation it ran (the record was marked `daemon_restart`); any other change is a conflict.
    public func finish(_ p: CleanupFinishParams, owner: Owner) throws -> (reservation: CleanupReservation?, replayed: Bool) {
        let now = clock.now()
        return try lock.withLock {
            pruneLocked(now.monotonicNanoseconds)
            guard var e = entries[p.reservationId] else {
                if let f = finished.last(where: { $0.id == p.reservationId }), f.appInstanceId == p.appInstanceId,
                   f.outcome == p.outcome { return (nil, true) }
                throw LeaseFailure(.cleanupReservationNotFound)
            }
            guard e.owner == owner, e.reservation.appInstanceId == p.appInstanceId else {
                throw LeaseFailure(.cleanupOwnerMismatch)
            }
            switch (e.reservation.state, p.outcome) {
            case (.reserved, .notStarted):
                entries[e.reservation.id] = nil
                rememberLocked(e, p.outcome)
                return (nil, false)
            case (.reserved, _):
                throw LeaseFailure(.cleanupStateConflict, ["state": "reserved"])
            case (.executing, .completed), (.executing, .notStarted):
                try removeLocked(e, p.outcome)
                return (nil, false)
            case (.executing, .uncertain):
                e.reservation.state = .uncertain
                e.reservation.uncertainReason = Self.safeReason(p.reason)
                do { try persistence?.saveCleanupOperation(Self.row(e.reservation, owner: e.owner, now: now.wallClock)) } catch {
                    throw LeaseFailure(.persistenceFailure, ["component": "cleanup"])
                }
                entries[e.reservation.id] = e
                return (e.reservation, false)
            case (.uncertain, .uncertain):
                guard e.reservation.uncertainReason == "daemon_restart" else { return (e.reservation, true) }
                // TD-M7B-01: the owner says that its operation has ended. Only then may it reconcile the hold.
                e.reservation.uncertainReason = Self.safeReason(p.reason)
                do { try persistence?.saveCleanupOperation(Self.row(e.reservation, owner: e.owner, now: now.wallClock)) } catch {
                    throw LeaseFailure(.persistenceFailure, ["component": "cleanup"])
                }
                entries[e.reservation.id] = e
                return (e.reservation, false)
            case (.uncertain, _):
                guard e.reservation.uncertainReason == "daemon_restart" else {
                    throw LeaseFailure(.cleanupStateConflict, ["state": "uncertain"])
                }
                try removeLocked(e, p.outcome)
                return (nil, false)
            }
        }
    }

    /// Releases an uncertain (or orphaned executing) operation after the trusted app established its
    /// outcome. Only the original owner can release while its process is alive or its state is unknown
    /// (M7-B.2): a previous-generation owner may still be running the filesystem operation.
    ///
    /// An optimization hold is released by its current owner only (`takeOver` first).
    public func reconcile(_ p: CleanupReconcileParams, caller: Owner) throws {
        try lock.withLock {
            guard let e = entries[p.reservationId] else { throw LeaseFailure(.cleanupReservationNotFound) }
            let isOwner = e.owner == caller && e.reservation.appInstanceId == p.appInstanceId
            if e.reservation.operation.isOptimization, !isOwner { throw LeaseFailure(.cleanupOwnerMismatch) }
            switch e.reservation.state {
            case .reserved:
                throw LeaseFailure(.cleanupStateConflict, ["state": "reserved"])
            case .executing where isOwner:
                // The running owner reports through `finish`.
                throw LeaseFailure(.cleanupStateConflict, ["state": "executing"])
            case .uncertain where isOwner && e.reservation.uncertainReason == "daemon_restart" && !e.reservation.operation.isOptimization:
                // TD-M7B-01: this daemon does not know whether the owner's operation still runs. The owner ends it
                // through `finish` first.
                throw LeaseFailure(.cleanupStateConflict, ["state": "daemon_restart"])
            case .executing, .uncertain:
                if !isOwner {
                    let state = ownerState(e.owner)
                    guard state == .exited else { throw LeaseFailure(.cleanupOwnerActive, ["owner": state.rawValue]) }
                }
            }
            do { try persistence?.deleteCleanupOperation(e.reservation.id) } catch {
                throw LeaseFailure(.persistenceFailure, ["component": "cleanup"])
            }
            entries[e.reservation.id] = nil
        }
    }

    /// First step of ending an interrupted optimization (M9-R1): the caller becomes the owner of the uncertain hold.
    /// Nothing is released. Persisted first, so a crash of the caller leaves a hold the next process can take over.
    public func takeOver(_ id: String, caller: Owner) throws -> CleanupReservation {
        guard caller.pid != nil, caller.startMicroseconds != nil else {
            throw LeaseFailure(.cleanupOwnerMismatch, ["reason": "owner_unverified"])
        }
        return try lock.withLock {
            guard var e = entries[id], e.reservation.operation.isOptimization else { throw LeaseFailure(.cleanupReservationNotFound) }
            guard let persistence, !loadFailed else { throw LeaseFailure(.storeUnavailable, ["component": "cleanup"]) }
            let isOwner = e.owner == caller && e.reservation.appInstanceId == caller.appInstanceId
            guard e.reservation.state != .reserved, !(isOwner && e.reservation.state == .executing) else {
                throw LeaseFailure(.cleanupStateConflict, ["state": e.reservation.state.rawValue])
            }
            if isOwner { return e.reservation }
            let state = ownerState(e.owner)
            guard state == .exited else { throw LeaseFailure(.cleanupOwnerActive, ["owner": state.rawValue]) }
            e.owner = caller
            e.reservation.appInstanceId = caller.appInstanceId
            e.reservation.state = .uncertain
            e.reservation.uncertainReason = "recovery"
            do { try persistence.saveCleanupOperation(Self.row(e.reservation, owner: caller, now: clock.now().wallClock)) } catch {
                throw LeaseFailure(.persistenceFailure, ["component": "cleanup"])
            }
            entries[id] = e
            return e.reservation
        }
    }

    /// Gives back a reservation that never started (owner only).
    public func release(_ id: String, owner: Owner, appInstanceId: String) throws {
        try lock.withLock {
            guard let e = entries[id], e.deadline.map({ $0 > clock.now().monotonicNanoseconds }) ?? true else {
                throw LeaseFailure(.cleanupReservationNotFound)
            }
            guard e.owner == owner, e.reservation.appInstanceId == appInstanceId else { throw LeaseFailure(.cleanupOwnerMismatch) }
            guard e.reservation.state == .reserved else {
                throw LeaseFailure(.cleanupStateConflict, ["state": e.reservation.state.rawValue])
            }
            entries[id] = nil
        }
    }

    /// Executing operations whose owner process verifiably ended become uncertain (persisted). An owner
    /// whose state is unknown keeps its operation executing. Called by the tick.
    public func tick() {
        let now = clock.now()
        lock.withLock {
            pruneLocked(now.monotonicNanoseconds)
            if loadFailed, now.monotonicNanoseconds >= nextLoadAttempt {
                nextLoadAttempt = now.monotonicNanoseconds &+ Self.loadRetryNanoseconds
                loadLocked()
            }
            for (id, var e) in entries where e.reservation.state == .executing && ownerState(e.owner) == .exited {
                e.reservation.state = .uncertain
                e.reservation.uncertainReason = "owner_exited"
                entries[id] = e
                try? persistence?.saveCleanupOperation(Self.row(e.reservation, owner: e.owner, now: now.wallClock))
            }
        }
    }

    /// Why new participating builds and tests wait: a DerivedData cleanup is reserved, executing or
    /// uncertain (`cleanup_in_progress`), or the ledger cannot be read (`ledger_unavailable`). Nil: no hold.
    public func workloadBlockReason() -> String? {
        let now = clock.now().monotonicNanoseconds
        return lock.withLock {
            pruneLocked(now)
            if loadFailed { return "ledger_unavailable" }
            return entries.values.contains { $0.reservation.kind == .derivedData || $0.reservation.operation.coversAllSimulators } ? "cleanup_in_progress" : nil
        }
    }

    public func blocksWorkloads() -> Bool { workloadBlockReason() != nil }

    public func blocksDevice(_ udid: String) -> Bool { deviceFailure(udid) != nil }

    /// The ledger could not be read: any simulator may have an unresolved operation (M9-R1).
    public var isUnavailable: Bool { lock.withLock { loadFailed } }

    /// A runtime is being removed: no simulator may be given out (M21).
    public func blocksEveryDevice() -> Bool {
        let now = clock.now().monotonicNanoseconds
        return lock.withLock {
            pruneLocked(now)
            return loadFailed || entries.values.contains { $0.reservation.operation.coversAllSimulators }
        }
    }

    /// The operation of a current entry; nil when there is none.
    public func operation(_ id: String) -> CleanupReservationOperation? { lock.withLock { entries[id]?.reservation.operation } }

    /// Why participating work on this device waits, or nil. An optimization hold uses `device_busy`, which
    /// every supported client decodes and treats as retryable (M9), and so does an unreadable ledger.
    /// - Parameter whenUnavailable: false only for work that already holds a lease: a lease and a hold exclude each
    ///   other, so an unread row cannot name a leased simulator.
    public func deviceFailure(_ udid: String, whenUnavailable: Bool = true) -> LeaseFailure? {
        let now = clock.now().monotonicNanoseconds
        let target = udid.uppercased()
        return lock.withLock {
            pruneLocked(now)
            guard let e = entries.values.first(where: {
                $0.reservation.kind == .simulator && ($0.reservation.target.uppercased() == target || $0.reservation.operation.coversAllSimulators)
            }) else {
                return loadFailed && whenUnavailable ? LeaseFailure(.deviceBusy, ["reason": "ledger_unavailable"]) : nil
            }
            return e.reservation.operation.isOptimization
                ? LeaseFailure(.deviceBusy, ["reason": "optimization_in_progress"]) : LeaseFailure(.cleanupReserved)
        }
    }

    /// The operation class of a stored entry: `cleanup.*` never acts on optimization holds and vice versa.
    public func requireClass(_ id: String, optimization: Bool) throws {
        let found = lock.withLock { entries[id].map { $0.reservation.operation.isOptimization } }
        // A finished entry is unknown here; `finish` itself answers an exact retry from bounded memory.
        if let found, found != optimization { throw LeaseFailure(.cleanupReservationNotFound) }
    }

    /// The current entry (optimization class only).
    public func optimization(_ id: String) -> CleanupReservation? {
        list().first { $0.id == id && $0.operation.isOptimization }
    }

    /// Devices under any simulator cleanup or optimization (canonical upper-case UDIDs). See `isUnavailable` as well.
    public func blockedDevices() -> Set<String> {
        let now = clock.now().monotonicNanoseconds
        return lock.withLock {
            pruneLocked(now)
            return Set(entries.values.filter { $0.reservation.kind == .simulator }.map { $0.reservation.target.uppercased() })
        }
    }

    public func list() -> [CleanupReservation] {
        let now = clock.now().monotonicNanoseconds
        return lock.withLock {
            pruneLocked(now)
            return entries.values.map { e in
                var r = e.reservation
                if r.state != .reserved { r.ownerState = ownerState(e.owner) }
                return r
            }.sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
        }
    }

    /// `cleanup.list`: retries an unreadable ledger first, then reports it explicitly.
    public func listResult() -> CleanupListResult {
        lock.withLock { if loadFailed { loadLocked() } }
        let ops = list().filter { !$0.operation.isOptimization }
        return lock.withLock {
            CleanupListResult(generation: generation, operations: ops, ledger: loadFailed ? .unavailable : .ok,
                              ledgerReason: loadFailed ? loadReason : nil)
        }
    }

    /// `optimization.list` (M9).
    public func optimizationList() -> OptimizationListResult {
        lock.withLock { if loadFailed { loadLocked() } }
        let holds = list().compactMap(Self.hold)
        return lock.withLock {
            OptimizationListResult(generation: generation, holds: holds, ledger: loadFailed ? .unavailable : .ok)
        }
    }

    static func operation(_ o: SimulatorOptimizationOperation) -> CleanupReservationOperation {
        o == .optimize ? .optimizeSimulator : .restoreSimulator
    }

    static func hold(_ r: CleanupReservation) -> OptimizationHold? {
        guard r.operation.isOptimization else { return nil }
        return OptimizationHold(id: r.id, udid: r.target, operation: r.operation == .optimizeSimulator ? .optimize : .restore,
                                state: r.state, planId: r.planId, generation: r.generation,
                                clientInstanceId: r.appInstanceId, createdAt: r.createdAt, expiresAt: r.expiresAt,
                                uncertainReason: r.uncertainReason, ownerState: r.ownerState, session: r.session)
    }

    public var count: Int { list().count }

    private func removeLocked(_ e: Entry, _ outcome: CleanupFinishOutcome) throws {
        do { try persistence?.deleteCleanupOperation(e.reservation.id) } catch {
            throw LeaseFailure(.persistenceFailure, ["component": "cleanup"])
        }
        entries[e.reservation.id] = nil
        rememberLocked(e, outcome)
    }

    private func rememberLocked(_ e: Entry, _ outcome: CleanupFinishOutcome) {
        finished.append(Finished(id: e.reservation.id, appInstanceId: e.reservation.appInstanceId, outcome: outcome))
        if finished.count > Self.finishedMemory { finished.removeFirst(finished.count - Self.finishedMemory) }
    }

    private func pruneLocked(_ now: UInt64) {
        entries = entries.filter { $0.value.deadline.map { $0 > now } ?? true }
    }

    static func safeReason(_ reason: String?) -> String {
        guard let reason, LeaseIdentifiers.isSafeToken(reason), reason.count <= 64 else { return "unspecified" }
        return reason
    }

    static func record(_ i: CleanupOperationRow.Identity) -> CleanupIdentityRecord {
        CleanupIdentityRecord(rootDevice: i.rootDevice, rootInode: i.rootInode, targetDevice: i.targetDevice,
                              targetInode: i.targetInode)
    }

    static func row(_ r: CleanupReservation, owner: Owner, now: Date) -> CleanupOperationRow {
        CleanupOperationRow(id: r.id, kind: r.kind.rawValue, target: r.target, planId: r.planId, operation: r.operation.rawValue,
                            state: r.state.rawValue, generation: r.generation, appInstanceId: r.appInstanceId,
                            ownerPid: owner.pid, ownerStartMicroseconds: owner.startMicroseconds,
                            uncertainReason: r.uncertainReason, createdAt: r.createdAt, updatedAt: now,
                            identity: r.identity.map {
                                CleanupOperationRow.Identity(rootDevice: $0.rootDevice, rootInode: $0.rootInode,
                                                             targetDevice: $0.targetDevice, targetInode: $0.targetInode)
                            })
    }
}
