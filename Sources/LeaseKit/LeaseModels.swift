import Foundation

/// Which authority namespace a daemon state directory belongs to. `test` namespaces hold synthetic
/// fixture devices only and are the only place where lease mutations are accepted in Phase 04.
public enum AuthorityNamespaceKind: String, Codable, Sendable, CaseIterable {
    case `default`
    case test
}

/// How the tool knows that it may manage a device. A name match never makes a device managed.
/// - `synthetic_fixture`: test namespace only (Phase 04).
/// - `user_enrolled` (M4-B): an existing real device the user explicitly enrolled by UDID through the
///   trusted approval surface; the approval id is recorded as append-only ownership evidence.
public enum DeviceOwnership: String, Codable, Sendable, CaseIterable {
    case syntheticFixture = "synthetic_fixture"
    case userEnrolled = "user_enrolled"
}

/// Device availability (pool state). Kept separate from the boot state and from lease state (R-013).
public enum DeviceAvailability: String, Codable, Sendable, CaseIterable {
    /// Observed but never managed (every real device in Phase 04).
    case unmanaged
    /// Managed, workload known idle, grantable.
    case available
    /// Reserved for a future grant (defined for the model; no Phase 04 operation produces it).
    case reserved
    /// Exactly one active lease exists.
    case leased
    /// A lease ended; leftover workload is being checked. Not grantable.
    case reconciling
    /// Workload or ownership uncertain; requires explicit action. Not grantable.
    case quarantined
    /// Missing, or the runtime/device is unusable. Not grantable.
    case unavailable

    public var isGrantable: Bool { self == .available }
}

/// Observed boot state. Independent from availability: a booted device is not "leased" and a
/// shutdown device is not "available" unless the pool says so.
public enum ObservedBootState: String, Codable, Sendable {
    case unknown, shutdown, booting, booted, shuttingDown = "shutting_down"
}

public enum LeaseState: String, Codable, Sendable, CaseIterable {
    case active
    case ended
}

public enum SessionState: String, Codable, Sendable, CaseIterable {
    case active
    case closed
    case expired
    case holderLost = "holder_lost"
    case authorityLost = "authority_lost"
}

public enum QueueRequestState: String, Codable, Sendable, CaseIterable {
    case waiting
    case granted
    case cancelled
    case expired
}

/// Result of a workload check during reconciliation. `unknown` is never treated as idle
/// (S-01: attribution of simulator workload is still unverified on the reference host).
public enum WorkloadObservation: String, Codable, Sendable {
    case idle
    case busy
    case unknown
}

public struct AuthorityRecord: Codable, Sendable, Hashable {
    /// Random identifier of this authority namespace; a new state store gets a new one, so tokens
    /// from a lost or replaced store can never validate.
    public var namespaceId: String
    public var namespaceKind: AuthorityNamespaceKind
    /// Authority epoch; increases on explicit recovery acknowledgement, never decreases.
    public var epoch: Int64
    public var recoveryReason: LeaseReasonCode?
    public var recoverySince: Date?

    public init(namespaceId: String, namespaceKind: AuthorityNamespaceKind, epoch: Int64,
                recoveryReason: LeaseReasonCode? = nil, recoverySince: Date? = nil) {
        self.namespaceId = namespaceId
        self.namespaceKind = namespaceKind
        self.epoch = epoch
        self.recoveryReason = recoveryReason
        self.recoverySince = recoverySince
    }
}

public struct ManagedDevice: Codable, Sendable, Hashable {
    public var id: String
    public var name: String
    public var pool: String
    public var ownership: DeviceOwnership
    public var deviceType: String?
    public var runtime: String?
    /// Highest fencing generation ever issued for this device. Never decreases.
    public var fenceGeneration: Int64
    public var availability: DeviceAvailability
    public var availabilityReason: LeaseReasonCode
    public var availabilitySince: Date
    public var enrolledAt: Date

    public init(id: String, name: String, pool: String, ownership: DeviceOwnership, deviceType: String? = nil,
                runtime: String? = nil, fenceGeneration: Int64, availability: DeviceAvailability,
                availabilityReason: LeaseReasonCode, availabilitySince: Date, enrolledAt: Date) {
        self.id = id
        self.name = name
        self.pool = pool
        self.ownership = ownership
        self.deviceType = deviceType
        self.runtime = runtime
        self.fenceGeneration = fenceGeneration
        self.availability = availability
        self.availabilityReason = availabilityReason
        self.availabilitySince = availabilitySince
        self.enrolledAt = enrolledAt
    }
}

/// The fencing token handed to a lease holder (protocol v2). Valid only while the lease is in its
/// active phase (or grace, for renewal and surrender only), the authority namespace, the authority
/// instance and the epoch are unchanged, and no newer generation was issued for the device.
///
/// `authorityInstanceId` is a cryptographically random identifier of the daemon lifecycle that
/// issued the lease (F-06). A restart, or a restored older database, never reuses it, so a token
/// can never validate against a later authority even if `(namespace, epoch, device, generation)`
/// repeats after a database restore.
public struct FencingToken: Codable, Sendable, Hashable {
    public var namespaceId: String
    public var authorityInstanceId: String
    public var epoch: Int64
    public var deviceId: String
    public var generation: Int64

    public init(namespaceId: String, authorityInstanceId: String, epoch: Int64, deviceId: String, generation: Int64) {
        self.namespaceId = namespaceId
        self.authorityInstanceId = authorityInstanceId
        self.epoch = epoch
        self.deviceId = deviceId
        self.generation = generation
    }
}

public struct LeaseRecord: Codable, Sendable, Hashable {
    public var id: String
    public var deviceId: String
    public var sessionId: String
    public var project: String
    public var epoch: Int64
    public var fence: Int64
    public var state: LeaseState
    public var endReason: LeaseReasonCode?
    public var createdAt: Date
    /// Wall-clock expiry, informational and for restart reconciliation only. The running daemon
    /// enforces expiry with a monotonic deadline (never persisted).
    public var expiresAt: Date
    public var renewedAt: Date?
    public var endedAt: Date?
    public var ttlMilliseconds: Int64
    public var renewCount: Int64
    public var queueRequestId: String?
    /// Daemon lifecycle that issued the lease (part of the fencing contract, F-06).
    public var authorityInstanceId: String

    public init(id: String, deviceId: String, sessionId: String, project: String, epoch: Int64, fence: Int64,
                state: LeaseState, endReason: LeaseReasonCode?, createdAt: Date, expiresAt: Date, renewedAt: Date?,
                endedAt: Date?, ttlMilliseconds: Int64, renewCount: Int64, queueRequestId: String? = nil,
                authorityInstanceId: String = "") {
        self.id = id
        self.deviceId = deviceId
        self.sessionId = sessionId
        self.project = project
        self.epoch = epoch
        self.fence = fence
        self.state = state
        self.endReason = endReason
        self.createdAt = createdAt
        self.expiresAt = expiresAt
        self.renewedAt = renewedAt
        self.endedAt = endedAt
        self.ttlMilliseconds = ttlMilliseconds
        self.renewCount = renewCount
        self.queueRequestId = queueRequestId
        self.authorityInstanceId = authorityInstanceId
    }
}

public struct SessionRecord: Codable, Sendable, Hashable {
    public var id: String
    public var clientId: String
    public var instanceId: String
    /// Descriptive only; never authenticated (anyone can claim any label).
    public var label: String?
    public var clientKind: String
    /// Bound sessions end when their connection closes (holder_lost).
    public var boundToConnection: Bool
    public var state: SessionState
    public var endReason: LeaseReasonCode?
    public var createdAt: Date
    public var lastSeenAt: Date
    public var endedAt: Date?
    public var idleTimeoutMilliseconds: Int64
    public var peerPID: Int32?
    /// Highest mutation sequence number accepted for this session (F-15 replay protection).
    public var lastRequestSequence: Int64

    public init(id: String, clientId: String, instanceId: String, label: String?, clientKind: String,
                boundToConnection: Bool, state: SessionState, endReason: LeaseReasonCode?, createdAt: Date,
                lastSeenAt: Date, endedAt: Date?, idleTimeoutMilliseconds: Int64, peerPID: Int32?,
                lastRequestSequence: Int64 = 0) {
        self.id = id
        self.clientId = clientId
        self.instanceId = instanceId
        self.label = label
        self.clientKind = clientKind
        self.boundToConnection = boundToConnection
        self.state = state
        self.endReason = endReason
        self.createdAt = createdAt
        self.lastSeenAt = lastSeenAt
        self.endedAt = endedAt
        self.idleTimeoutMilliseconds = idleTimeoutMilliseconds
        self.peerPID = peerPID
        self.lastRequestSequence = lastRequestSequence
    }
}

public struct QueueRecord: Codable, Sendable, Hashable {
    public var id: String
    public var sequence: Int64
    public var sessionId: String
    public var pool: String
    public var project: String
    public var ttlMilliseconds: Int64
    public var state: QueueRequestState
    public var leaseId: String?
    public var enqueuedAt: Date
    public var waitDeadlineAt: Date
    public var endedAt: Date?
    public var endReason: LeaseReasonCode?

    public init(id: String, sequence: Int64, sessionId: String, pool: String, project: String, ttlMilliseconds: Int64,
                state: QueueRequestState, leaseId: String?, enqueuedAt: Date, waitDeadlineAt: Date, endedAt: Date?,
                endReason: LeaseReasonCode?) {
        self.id = id
        self.sequence = sequence
        self.sessionId = sessionId
        self.pool = pool
        self.project = project
        self.ttlMilliseconds = ttlMilliseconds
        self.state = state
        self.leaseId = leaseId
        self.enqueuedAt = enqueuedAt
        self.waitDeadlineAt = waitDeadlineAt
        self.endedAt = endedAt
        self.endReason = endReason
    }
}

public struct AuditEvent: Codable, Sendable, Hashable {
    public var sequence: Int64
    public var at: Date
    public var instanceId: String?
    public var kind: String
    public var subject: String?
    public var reason: LeaseReasonCode?
    /// Machine-readable key=value context; never free text from clients.
    public var detail: String?

    public init(sequence: Int64, at: Date, instanceId: String?, kind: String, subject: String?,
                reason: LeaseReasonCode?, detail: String?) {
        self.sequence = sequence
        self.at = at
        self.instanceId = instanceId
        self.kind = kind
        self.subject = subject
        self.reason = reason
        self.detail = detail
    }
}

public struct PoolRecord: Codable, Sendable, Hashable {
    public var name: String
    public var deviceCount: Int
    public var availableCount: Int
    public var waitingCount: Int

    public init(name: String, deviceCount: Int, availableCount: Int, waitingCount: Int) {
        self.name = name
        self.deviceCount = deviceCount
        self.availableCount = availableCount
        self.waitingCount = waitingCount
    }
}

/// What a daemon start found about its predecessor.
public struct RestartSummary: Codable, Sendable, Hashable {
    public var previousInstanceId: String?
    public var previousShutdownClean: Bool?
    public var bootSessionChanged: Bool?
    public var sessionsEnded: Int
    public var leasesEnded: Int
    public var queueRequestsExpired: Int

    public init(previousInstanceId: String?, previousShutdownClean: Bool?, bootSessionChanged: Bool?,
                sessionsEnded: Int, leasesEnded: Int, queueRequestsExpired: Int) {
        self.previousInstanceId = previousInstanceId
        self.previousShutdownClean = previousShutdownClean
        self.bootSessionChanged = bootSessionChanged
        self.sessionsEnded = sessionsEnded
        self.leasesEnded = leasesEnded
        self.queueRequestsExpired = queueRequestsExpired
    }
}

/// Size and row counts of the authority store.
public struct StoreStatistics: Codable, Sendable, Hashable {
    public var schemaVersion: Int64
    public var journalMode: String
    public var pageCount: Int64
    public var pageSize: Int64
    public var databaseBytes: Int64
    public var walBytes: Int64?
    public var managedDevices: Int
    public var activeLeases: Int
    public var totalLeases: Int
    public var activeSessions: Int
    public var waitingQueueRequests: Int
    public var auditEvents: Int

    public init(schemaVersion: Int64, journalMode: String, pageCount: Int64, pageSize: Int64, databaseBytes: Int64,
                walBytes: Int64?, managedDevices: Int, activeLeases: Int, totalLeases: Int, activeSessions: Int,
                waitingQueueRequests: Int, auditEvents: Int) {
        self.schemaVersion = schemaVersion
        self.journalMode = journalMode
        self.pageCount = pageCount
        self.pageSize = pageSize
        self.databaseBytes = databaseBytes
        self.walBytes = walBytes
        self.managedDevices = managedDevices
        self.activeLeases = activeLeases
        self.totalLeases = totalLeases
        self.activeSessions = activeSessions
        self.waitingQueueRequests = waitingQueueRequests
        self.auditEvents = auditEvents
    }
}

