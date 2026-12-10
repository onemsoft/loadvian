import Foundation

/// Time policy. All durations are enforced in-process against a monotonic clock; wall-clock values
/// are persisted for humans and restart reconciliation only (never as authoritative deadlines).
public struct LeaseTiming: Sendable, Hashable, Codable {
    public var defaultTTLMilliseconds: Int64
    public var minimumTTLMilliseconds: Int64
    public var maximumTTLMilliseconds: Int64
    /// Extra time after the TTL before a lease is ended as expired.
    public var graceMilliseconds: Int64
    public var sessionIdleTimeoutMilliseconds: Int64
    public var defaultQueueWaitMilliseconds: Int64
    public var maximumQueueWaitMilliseconds: Int64
    /// Upper bound for staying in `reconciling` while workload is reported busy.
    public var reconcileBoundMilliseconds: Int64
    /// Minimum spacing between two workload checks of the same device.
    public var reconcileIntervalMilliseconds: Int64
    /// Absolute upper bound on a session's life, whatever its activity (bounds token lifetime, F-07).
    public var maxSessionLifetimeMilliseconds: Int64

    public init(defaultTTLMilliseconds: Int64 = 30 * 60_000, minimumTTLMilliseconds: Int64 = 1_000,
                maximumTTLMilliseconds: Int64 = 8 * 3_600_000, graceMilliseconds: Int64 = 120_000,
                sessionIdleTimeoutMilliseconds: Int64 = 15 * 60_000,
                defaultQueueWaitMilliseconds: Int64 = 5 * 60_000, maximumQueueWaitMilliseconds: Int64 = 3_600_000,
                reconcileBoundMilliseconds: Int64 = 10 * 60_000, reconcileIntervalMilliseconds: Int64 = 5_000,
                maxSessionLifetimeMilliseconds: Int64 = 12 * 3_600_000) {
        self.defaultTTLMilliseconds = defaultTTLMilliseconds
        self.minimumTTLMilliseconds = minimumTTLMilliseconds
        self.maximumTTLMilliseconds = maximumTTLMilliseconds
        self.graceMilliseconds = graceMilliseconds
        self.sessionIdleTimeoutMilliseconds = sessionIdleTimeoutMilliseconds
        self.defaultQueueWaitMilliseconds = defaultQueueWaitMilliseconds
        self.maximumQueueWaitMilliseconds = maximumQueueWaitMilliseconds
        self.reconcileBoundMilliseconds = reconcileBoundMilliseconds
        self.reconcileIntervalMilliseconds = reconcileIntervalMilliseconds
        self.maxSessionLifetimeMilliseconds = maxSessionLifetimeMilliseconds
    }

    /// Lease phase at monotonic time `now` for a lease whose TTL deadline is `deadline` (F-01).
    /// A missing deadline for an active lease is treated as expired (fail closed).
    public func phase(now: UInt64, deadline: UInt64?) -> LeasePhase {
        guard let deadline else { return .expired }
        if now < deadline { return .active }
        let grace = UInt64(max(graceMilliseconds, 0)) &* 1_000_000
        return now < deadline &+ grace ? .grace : .expired
    }

    public static let standard = LeaseTiming()

    /// Validates a requested TTL; nil means the default.
    public func resolveTTL(_ requested: Int64?) -> Result<Int64, LeaseFailure> {
        let ttl = requested ?? defaultTTLMilliseconds
        guard ttl >= minimumTTLMilliseconds, ttl <= maximumTTLMilliseconds else {
            return .failure(LeaseFailure(.ttlOutOfRange, ["min_ms": String(minimumTTLMilliseconds),
                                                          "max_ms": String(maximumTTLMilliseconds)]))
        }
        return .success(ttl)
    }

    public func resolveQueueWait(_ requested: Int64?) -> Result<Int64, LeaseFailure> {
        let wait = requested ?? defaultQueueWaitMilliseconds
        guard wait >= 1, wait <= maximumQueueWaitMilliseconds else {
            return .failure(LeaseFailure(.ttlOutOfRange, ["min_ms": "1",
                                                          "max_ms": String(maximumQueueWaitMilliseconds)]))
        }
        return .success(wait)
    }
}

/// Lease authority phase (Phase 04-A, F-01). Evaluated at every operation boundary against the
/// monotonic clock; periodic ticks only clean up, they never decide validity.
public enum LeasePhase: String, Codable, Sendable {
    /// Before the TTL deadline: managed authorization may be validated; renewal permitted.
    case active
    /// TTL elapsed, grace not yet: the device stays exclusively reserved; renewal and explicit
    /// surrender are permitted for the owning session; no new workload authorization.
    case grace
    /// TTL + grace elapsed: renewal fails, the fence authorizes nothing, the lease is ended and the
    /// device goes to reconciliation (never directly to available).
    case expired
    /// The lease is no longer active (released, expired, session ended, restart, recovery).
    case ended

    /// Only the active phase authorizes new managed operations.
    public var authorizesNewWork: Bool { self == .active }
    /// Renewal and surrender are allowed in the active and grace phases.
    public var allowsRenewal: Bool { self == .active || self == .grace }
}

/// Bounds that keep state and queues finite.
public struct LeaseLimits: Sendable, Hashable, Codable {
    public var maxActiveSessions: Int
    public var maxLeasesPerSession: Int
    public var maxQueueLengthPerPool: Int
    public var maxWaitingPerSession: Int
    public var maxIdempotencyEntriesPerSession: Int
    public var maxAuditEvents: Int
    public var maxListLimit: Int

    public init(maxActiveSessions: Int = 256, maxLeasesPerSession: Int = 8, maxQueueLengthPerPool: Int = 64,
                maxWaitingPerSession: Int = 4, maxIdempotencyEntriesPerSession: Int = 64, maxAuditEvents: Int = 10_000,
                maxListLimit: Int = 500) {
        self.maxActiveSessions = maxActiveSessions
        self.maxLeasesPerSession = maxLeasesPerSession
        self.maxQueueLengthPerPool = maxQueueLengthPerPool
        self.maxWaitingPerSession = maxWaitingPerSession
        self.maxIdempotencyEntriesPerSession = maxIdempotencyEntriesPerSession
        self.maxAuditEvents = maxAuditEvents
        self.maxListLimit = maxListLimit
    }

    public static let standard = LeaseLimits()
}

/// The device availability state machine. Every persisted transition must be listed here.
public enum AvailabilityTransitions {
    public static let allowed: [DeviceAvailability: Set<DeviceAvailability>] = [
        .available: [.leased, .reserved, .quarantined, .unavailable],
        .reserved: [.leased, .available, .quarantined, .unavailable],
        // A lease never returns a device straight to `available`: it must be reconciled first.
        .leased: [.reconciling, .quarantined],
        .reconciling: [.available, .quarantined, .unavailable],
        // Leaving quarantine needs an explicit action: test-only resolution to `available` (synthetic),
        // user-approved resolution to `reconciling` or unenrollment to `unavailable` (M4-B).
        .quarantined: [.reconciling, .available, .unavailable],
        .unavailable: [.reconciling, .quarantined],
        // Unmanaged devices are observed only; no transition into or out of the pool exists in Phase 04.
        .unmanaged: [],
    ]

    public static func canTransition(from: DeviceAvailability, to: DeviceAvailability) -> Bool {
        allowed[from]?.contains(to) ?? false
    }
}

public enum LeaseTransitions {
    /// `active → ended` only; an ended lease is never reactivated (also enforced by a SQLite trigger).
    public static func canTransition(from: LeaseState, to: LeaseState) -> Bool {
        from == .active && to == .ended
    }

    /// Reasons a lease can end with.
    public static let endReasons: Set<LeaseReasonCode> = [
        .leaseReleased, .leaseExpired, .sessionExpired, .sessionClosed, .holderLost, .authorityLostRestart,
        .revokedRecovery,
    ]
}

/// Fence validation for renew/release. Pure, so the same rule is unit-tested and applied inside
/// the store transaction.
public enum FenceValidation {
    /// `currentInstanceId` is the authority instance of the running daemon. Lease identity and
    /// session identity are always checked as well: a token alone never authorizes anything.
    public static func validate(lease: LeaseRecord, device: ManagedDevice, authority: AuthorityRecord,
                                currentInstanceId: String, sessionId: String, presented: FencingToken) -> LeaseFailure? {
        guard presented.namespaceId == authority.namespaceId else {
            return LeaseFailure(.staleEpoch, ["lease_id": lease.id])
        }
        guard !currentInstanceId.isEmpty, presented.authorityInstanceId == currentInstanceId,
              lease.authorityInstanceId == currentInstanceId else {
            return LeaseFailure(.staleAuthorityInstance, ["lease_id": lease.id])
        }
        guard presented.epoch == authority.epoch, presented.epoch == lease.epoch else {
            return LeaseFailure(.staleEpoch, ["lease_id": lease.id])
        }
        guard presented.deviceId == lease.deviceId else {
            return LeaseFailure(.staleFence, ["lease_id": lease.id])
        }
        guard lease.sessionId == sessionId else {
            return LeaseFailure(.leaseSessionMismatch, ["lease_id": lease.id])
        }
        guard lease.state == .active else {
            return LeaseFailure(.leaseNotActive, ["lease_id": lease.id])
        }
        guard presented.generation == lease.fence, device.fenceGeneration == lease.fence else {
            return LeaseFailure(.staleFence, ["lease_id": lease.id, "current": String(device.fenceGeneration)])
        }
        return nil
    }
}

/// Identifier hygiene for everything that crosses the IPC boundary.
public enum LeaseIdentifiers {
    /// Server-issued identifiers: prefix + 32 lowercase hex characters.
    public static func isServerIdentifier(_ value: String, prefix: String) -> Bool {
        guard value.hasPrefix(prefix), value.utf8.count == prefix.utf8.count + 32 else { return false }
        return value.utf8.dropFirst(prefix.utf8.count).allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    /// Client-provided short identifiers (project, pool, labels, request ids, fixture device ids):
    /// 1–64 characters of `[A-Za-z0-9._:-]`. No spaces, slashes or control characters.
    public static func isSafeToken(_ value: String, maxLength: Int = 64) -> Bool {
        guard !value.isEmpty, value.utf8.count <= maxLength else { return false }
        return value.utf8.allSatisfy { b in
            (48...57).contains(b) || (65...90).contains(b) || (97...122).contains(b) || b == 46 || b == 95 || b == 58
                || b == 45
        }
    }

    /// Human-readable display name (fixture device names): printable ASCII letters, digits, space and
    /// `._:-()`, 1…128 bytes, no leading or trailing space. Never used as an identifier or a path.
    public static func isSafeDisplayName(_ value: String, maxLength: Int = 128) -> Bool {
        guard !value.isEmpty, value.utf8.count <= maxLength, value.first != " ", value.last != " " else { return false }
        return value.utf8.allSatisfy { b in
            (48...57).contains(b) || (65...90).contains(b) || (97...122).contains(b)
                || [32, 40, 41, 45, 46, 58, 95].contains(b)
        }
    }

    public static func generate(prefix: String) -> String {
        var g = SystemRandomNumberGenerator()
        let a = g.next() as UInt64
        let b = g.next() as UInt64
        return prefix + hex64(a) + hex64(b)
    }

    static func hex64(_ v: UInt64) -> String {
        let s = String(v, radix: 16)
        return String(repeating: "0", count: 16 - s.count) + s
    }

    public static let sessionPrefix = "ses_"
    public static let leasePrefix = "lea_"
    public static let queuePrefix = "que_"
    public static let clientPrefix = "cli_"
    public static let instancePrefix = "ins_"
}

/// FIFO queue selection. Strictly first-in-first-out per pool: no priority, no bypass.
public enum QueueRules {
    /// The request that may be granted next in `pool`, if any. `requests` may be unsorted.
    public static func head(of requests: [QueueRecord], pool: String) -> QueueRecord? {
        requests.filter { $0.pool == pool && $0.state == .waiting }.min { $0.sequence < $1.sequence }
    }

    /// A direct (non-queued) acquire on a pool must not overtake waiting requests.
    public static func directAcquireAllowed(waitingInPool: Int) -> Bool { waitingInPool == 0 }
}
