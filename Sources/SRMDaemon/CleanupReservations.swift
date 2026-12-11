import Foundation
import IPCKit
import LeaseKit
import SRMCore
import StateStore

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
public final class CleanupReservationBook: @unchecked Sendable {
    public static let prefix = "clr_"
    public static let maxTTLSeconds = 120
    public static let maxReservations = 8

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

    private let lock = NSLock()
    private let clock: any SRMClock
    public let generation: String
    private let persistence: (any CleanupPersistence)?
    private let ownerAlive: @Sendable (Owner) -> Bool
    private var entries: [String: Entry] = [:]
    private var loadFailed = false

    /// Loads stored operations. A stored operation is from an earlier daemon generation by definition: its
    /// outcome is not established, so it becomes `uncertain` (and keeps blocking).
    public init(clock: any SRMClock, generation: String, persistence: (any CleanupPersistence)?,
                ownerAlive: @escaping @Sendable (Owner) -> Bool = CleanupReservationBook.processAlive) {
        self.clock = clock
        self.generation = generation
        self.persistence = persistence
        self.ownerAlive = ownerAlive
        guard let persistence else { return }
        do {
            for row in try persistence.cleanupOperations() {
                guard let kind = CleanupReservationKind(rawValue: row.kind),
                      let op = CleanupReservationOperation(rawValue: row.operation) else { continue }
                var r = CleanupReservation(id: row.id, kind: kind, target: row.target, planId: row.planId, operation: op,
                                           state: .uncertain, generation: row.generation, appInstanceId: row.appInstanceId,
                                           createdAt: row.createdAt, expiresAt: nil,
                                           uncertainReason: row.uncertainReason ?? "daemon_restart")
                if row.state != CleanupReservationState.uncertain.rawValue {
                    r.uncertainReason = "daemon_restart"
                    try? persistence.saveCleanupOperation(Self.row(r, owner: Owner(appInstanceId: row.appInstanceId,
                                                                                   pid: row.ownerPid,
                                                                                   startMicroseconds: row.ownerStartMicroseconds),
                                                                   now: clock.now().wallClock))
                }
                entries[r.id] = Entry(reservation: r, owner: Owner(appInstanceId: row.appInstanceId, pid: row.ownerPid,
                                                                    startMicroseconds: row.ownerStartMicroseconds),
                                      deadline: nil)
            }
        } catch {
            // Unknown stored state: fail closed (no new reservation can begin, everything stays blocked).
            loadFailed = true
        }
    }

    public static let processAlive: @Sendable (Owner) -> Bool = { owner in
        guard let pid = owner.pid, let start = owner.startMicroseconds else { return false }
        return DarwinProcessObserver.startMicroseconds(pid: pid) == start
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
            guard isProjectDirectoryName(p.target) else { throw LeaseFailure(.invalidIdentifier, ["field": "target"]) }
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
    public func reserve(_ p: CleanupReserveParams, owner: Owner, facts: WorkFacts) throws -> CleanupReservation {
        try Self.validate(p)
        switch p.kind {
        case .simulator:
            if facts.managedDevices.contains(p.target) { throw LeaseFailure(.cleanupTargetManaged) }
            if facts.leasedDevice || facts.deviceBusy { throw LeaseFailure(.cleanupActiveWork, ["kind": "device"]) }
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
            guard entries.count < Self.maxReservations else { throw LeaseFailure(.cleanupReservationConflict, ["reason": "limit"]) }
            let r = CleanupReservation(id: Self.prefix + UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: ""),
                                       kind: p.kind, target: p.target, planId: p.planId, operation: p.operation,
                                       state: .reserved, generation: generation, appInstanceId: p.appInstanceId,
                                       createdAt: now.wallClock, expiresAt: now.wallClock.addingTimeInterval(TimeInterval(ttl)))
            entries[r.id] = Entry(reservation: r, owner: owner,
                                  deadline: now.monotonicNanoseconds + UInt64(ttl) * 1_000_000_000)
            return r
        }
    }

    /// `reserved → executing`, validated immediately before the operation: same owner and app instance,
    /// same daemon generation, same kind/target/operation, not expired. Persisted before it succeeds.
    public func begin(_ p: CleanupBeginParams, owner: Owner) throws -> CleanupReservation {
        guard p.generation == generation else { throw LeaseFailure(.cleanupGenerationMismatch) }
        let now = clock.now()
        return try lock.withLock {
            pruneLocked(now.monotonicNanoseconds)
            guard var e = entries[p.reservationId] else { throw LeaseFailure(.cleanupReservationNotFound) }
            guard e.owner == owner, e.reservation.appInstanceId == p.appInstanceId else {
                throw LeaseFailure(.cleanupOwnerMismatch)
            }
            guard e.reservation.generation == generation else { throw LeaseFailure(.cleanupGenerationMismatch) }
            guard e.reservation.state == .reserved else {
                throw LeaseFailure(.cleanupStateConflict, ["state": e.reservation.state.rawValue])
            }
            guard e.reservation.kind == p.kind, e.reservation.target == p.target, e.reservation.operation == p.operation else {
                throw LeaseFailure(.cleanupStateConflict, ["field": "scope"])
            }
            guard let persistence, !loadFailed else { throw LeaseFailure(.storeUnavailable, ["component": "cleanup"]) }
            e.reservation.state = .executing
            e.reservation.expiresAt = nil
            e.deadline = nil
            do { try persistence.saveCleanupOperation(Self.row(e.reservation, owner: e.owner, now: now.wallClock)) } catch {
                throw LeaseFailure(.persistenceFailure, ["component": "cleanup"])
            }
            entries[e.reservation.id] = e
            return e.reservation
        }
    }

    /// The owner's report. `completed`/`notStarted` release; `uncertain` keeps blocking until reconciled.
    /// A persistence failure leaves the entry blocking and is returned so the owner retries.
    public func finish(_ p: CleanupFinishParams, owner: Owner) throws -> CleanupReservation? {
        let now = clock.now().wallClock
        return try lock.withLock {
            guard var e = entries[p.reservationId] else { throw LeaseFailure(.cleanupReservationNotFound) }
            guard e.owner == owner, e.reservation.appInstanceId == p.appInstanceId else {
                throw LeaseFailure(.cleanupOwnerMismatch)
            }
            guard e.reservation.state == .executing else {
                throw LeaseFailure(.cleanupStateConflict, ["state": e.reservation.state.rawValue])
            }
            switch p.outcome {
            case .completed, .notStarted:
                do { try persistence?.deleteCleanupOperation(e.reservation.id) } catch {
                    throw LeaseFailure(.persistenceFailure, ["component": "cleanup"])
                }
                entries[e.reservation.id] = nil
                return nil
            case .uncertain:
                e.reservation.state = .uncertain
                e.reservation.uncertainReason = Self.safeReason(p.reason)
                entries[e.reservation.id] = e
                do { try persistence?.saveCleanupOperation(Self.row(e.reservation, owner: e.owner, now: now)) } catch {
                    throw LeaseFailure(.persistenceFailure, ["component": "cleanup"])
                }
                return e.reservation
            }
        }
    }

    /// Releases an uncertain (or orphaned executing) operation after the trusted app established its
    /// outcome. An executing operation whose owner is still running can only be finished by that owner.
    public func reconcile(_ p: CleanupReconcileParams) throws {
        try lock.withLock {
            guard let e = entries[p.reservationId] else { throw LeaseFailure(.cleanupReservationNotFound) }
            switch e.reservation.state {
            case .uncertain: break
            case .executing:
                guard e.reservation.generation != generation || !ownerAlive(e.owner) else {
                    throw LeaseFailure(.cleanupStateConflict, ["state": "executing"])
                }
            case .reserved:
                throw LeaseFailure(.cleanupStateConflict, ["state": "reserved"])
            }
            do { try persistence?.deleteCleanupOperation(e.reservation.id) } catch {
                throw LeaseFailure(.persistenceFailure, ["component": "cleanup"])
            }
            entries[e.reservation.id] = nil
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

    /// Executing operations whose owner process ended become uncertain (persisted). Called by the tick.
    public func tick() {
        let now = clock.now()
        lock.withLock {
            pruneLocked(now.monotonicNanoseconds)
            for (id, var e) in entries where e.reservation.state == .executing && !ownerAlive(e.owner) {
                e.reservation.state = .uncertain
                e.reservation.uncertainReason = "owner_exited"
                entries[id] = e
                try? persistence?.saveCleanupOperation(Self.row(e.reservation, owner: e.owner, now: now.wallClock))
            }
        }
    }

    /// New participating builds and tests wait while any DerivedData cleanup is reserved, executing or uncertain.
    public func blocksWorkloads() -> Bool {
        let now = clock.now().monotonicNanoseconds
        return lock.withLock {
            pruneLocked(now)
            return loadFailed || entries.values.contains { $0.reservation.kind == .derivedData }
        }
    }

    public func blocksDevice(_ udid: String) -> Bool {
        blockedDevices().contains(udid.uppercased())
    }

    /// Devices under any simulator cleanup (canonical upper-case UDIDs).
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
            return entries.values.map(\.reservation).sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
        }
    }

    public var count: Int { list().count }

    private func pruneLocked(_ now: UInt64) {
        entries = entries.filter { $0.value.deadline.map { $0 > now } ?? true }
    }

    static func safeReason(_ reason: String?) -> String {
        guard let reason, LeaseIdentifiers.isSafeToken(reason), reason.count <= 64 else { return "unspecified" }
        return reason
    }

    static func row(_ r: CleanupReservation, owner: Owner, now: Date) -> CleanupOperationRow {
        CleanupOperationRow(id: r.id, kind: r.kind.rawValue, target: r.target, planId: r.planId, operation: r.operation.rawValue,
                            state: r.state.rawValue, generation: r.generation, appInstanceId: r.appInstanceId,
                            ownerPid: owner.pid, ownerStartMicroseconds: owner.startMicroseconds,
                            uncertainReason: r.uncertainReason, createdAt: r.createdAt, updatedAt: now)
    }
}
