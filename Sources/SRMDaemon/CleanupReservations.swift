import Foundation
import IPCKit
import LeaseKit
import SRMCore

/// In-memory cleanup reservations (M7-B, protocol v5). The daemon never deletes or moves anything: it only
/// records that the trusted Loadvian app is about to run one explicitly approved cleanup operation on one
/// exact target, refuses the reservation while participating work could touch that target, and refuses
/// new participating work that could touch it while the reservation lasts. Tools that do not use Loadvian
/// are not coordinated by this; the app treats that uncertainty separately (process and state checks).
///
/// Lock: a leaf lock. The caller gathers lease and workload facts before calling in.
public final class CleanupReservationBook: @unchecked Sendable {
    public static let prefix = "clr_"
    public static let maxTTLSeconds = 120
    public static let maxReservations = 8

    private struct Entry {
        var reservation: CleanupReservation
        var deadline: UInt64
    }

    private let lock = NSLock()
    private let clock: any SRMClock
    private var entries: [String: Entry] = [:]

    public init(clock: any SRMClock) { self.clock = clock }

    /// Facts about participating work, gathered by the caller outside this lock.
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

    public func reserve(_ p: CleanupReserveParams, facts: WorkFacts) throws -> CleanupReservation {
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
            pruneLocked(now.monotonicNanoseconds)
            if entries.values.contains(where: { $0.reservation.kind == p.kind && $0.reservation.target == p.target }) {
                throw LeaseFailure(.cleanupReservationConflict)
            }
            guard entries.count < Self.maxReservations else { throw LeaseFailure(.cleanupReservationConflict, ["reason": "limit"]) }
            let r = CleanupReservation(id: Self.prefix + UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: ""),
                                       kind: p.kind, target: p.target, planId: p.planId, createdAt: now.wallClock,
                                       expiresAt: now.wallClock.addingTimeInterval(TimeInterval(ttl)))
            entries[r.id] = Entry(reservation: r, deadline: now.monotonicNanoseconds + UInt64(ttl) * 1_000_000_000)
            return r
        }
    }

    public func release(_ id: String) -> Bool {
        lock.withLock { entries.removeValue(forKey: id) != nil }
    }

    /// New participating builds and tests wait while any DerivedData cleanup is reserved.
    public func blocksWorkloads() -> Bool {
        let now = clock.now().monotonicNanoseconds
        return lock.withLock {
            pruneLocked(now)
            return entries.values.contains { $0.reservation.kind == .derivedData }
        }
    }

    public func blocksDevice(_ udid: String) -> Bool {
        let now = clock.now().monotonicNanoseconds
        return lock.withLock {
            pruneLocked(now)
            return entries.values.contains { $0.reservation.kind == .simulator && $0.reservation.target == udid }
        }
    }

    public var count: Int {
        let now = clock.now().monotonicNanoseconds
        return lock.withLock {
            pruneLocked(now)
            return entries.count
        }
    }

    private func pruneLocked(_ now: UInt64) {
        entries = entries.filter { $0.value.deadline > now }
    }
}
