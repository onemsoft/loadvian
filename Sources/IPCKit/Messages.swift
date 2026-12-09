import Foundation
import LeaseKit

// Parameter and result types of protocol version 2 (Phase 04-A). Shared by the daemon and every client.

public struct HelloResult: Codable, Sendable, Hashable {
    public var protocolVersion: Int
    public var minimumSupportedVersion: Int
    public var maximumSupportedVersion: Int
    public var daemonVersion: String
    public var namespaceKind: AuthorityNamespaceKind?
    public var instanceId: String
    public var maxRequestFrameBytes: Int
    public var maxResponseFrameBytes: Int

    public init(protocolVersion: Int, minimumSupportedVersion: Int, maximumSupportedVersion: Int, daemonVersion: String,
                namespaceKind: AuthorityNamespaceKind?, instanceId: String, maxRequestFrameBytes: Int,
                maxResponseFrameBytes: Int) {
        self.protocolVersion = protocolVersion
        self.minimumSupportedVersion = minimumSupportedVersion
        self.maximumSupportedVersion = maximumSupportedVersion
        self.daemonVersion = daemonVersion
        self.namespaceKind = namespaceKind
        self.instanceId = instanceId
        self.maxRequestFrameBytes = maxRequestFrameBytes
        self.maxResponseFrameBytes = maxResponseFrameBytes
    }
}

public enum AuthorityMode: String, Codable, Sendable {
    case normal
    /// Grants stopped; state preserved; read-only observation continues.
    case recovery
}

public struct ConnectionStatistics: Codable, Sendable, Hashable {
    public var active: Int
    public var maximum: Int
    public var accepted: Int
    public var rejectedLimit: Int
    public var rejectedPeer: Int
    public var oversizedFrames: Int
    public var malformedRequests: Int
    public var timeouts: Int
    public var rateLimited: Int
    /// Phase 04-A aggregate bounds (F-09).
    public var rejectedPeerConnections: Int
    public var rejectedReconnectRate: Int
    public var globalRateLimited: Int
    public var serverBusy: Int

    public init(active: Int = 0, maximum: Int = 0, accepted: Int = 0, rejectedLimit: Int = 0, rejectedPeer: Int = 0,
                oversizedFrames: Int = 0, malformedRequests: Int = 0, timeouts: Int = 0, rateLimited: Int = 0,
                rejectedPeerConnections: Int = 0, rejectedReconnectRate: Int = 0, globalRateLimited: Int = 0,
                serverBusy: Int = 0) {
        self.active = active
        self.maximum = maximum
        self.accepted = accepted
        self.rejectedLimit = rejectedLimit
        self.rejectedPeer = rejectedPeer
        self.oversizedFrames = oversizedFrames
        self.malformedRequests = malformedRequests
        self.timeouts = timeouts
        self.rateLimited = rateLimited
        self.rejectedPeerConnections = rejectedPeerConnections
        self.rejectedReconnectRate = rejectedReconnectRate
        self.globalRateLimited = globalRateLimited
        self.serverBusy = serverBusy
    }
}

public struct DaemonProcessMetrics: Codable, Sendable, Hashable {
    public var pid: Int32
    /// `phys_footprint` (the memory figure used across the product); nil if unreadable.
    public var physFootprintBytes: UInt64?
    /// Resident size, reported for comparison only.
    public var residentBytes: UInt64?
    public var userCPUSeconds: Double?
    public var systemCPUSeconds: Double?
    public var threadCount: Int?

    public init(pid: Int32, physFootprintBytes: UInt64?, residentBytes: UInt64?, userCPUSeconds: Double?,
                systemCPUSeconds: Double?, threadCount: Int?) {
        self.pid = pid
        self.physFootprintBytes = physFootprintBytes
        self.residentBytes = residentBytes
        self.userCPUSeconds = userCPUSeconds
        self.systemCPUSeconds = systemCPUSeconds
        self.threadCount = threadCount
    }
}

public struct ClockStatus: Codable, Sendable, Hashable {
    public var wallClock: Date
    public var monotonicNanoseconds: UInt64
    /// Wall-clock jumps detected against the monotonic clock since start (adjustments, NTP steps).
    public var wallClockAdjustments: Int
    /// Intervals where monotonic time advanced while uptime did not (host sleep).
    public var sleepIntervalsDetected: Int

    public init(wallClock: Date, monotonicNanoseconds: UInt64, wallClockAdjustments: Int, sleepIntervalsDetected: Int) {
        self.wallClock = wallClock
        self.monotonicNanoseconds = monotonicNanoseconds
        self.wallClockAdjustments = wallClockAdjustments
        self.sleepIntervalsDetected = sleepIntervalsDetected
    }
}

/// Deadline and reconciliation health (Phase 04-A). Failures are counted and retried, never dropped.
public struct AuthorityHealth: Codable, Sendable, Hashable {
    public var shuttingDown: Bool
    /// Deadlines whose state transition failed and is waiting for a bounded-backoff retry.
    public var pendingDeadlineRetries: Int
    public var deadlineTransitionFailures: Int
    public var lastDeadlineFailure: LeaseReasonCode?
    public var probeBatchInFlight: Bool
    public var probeBatchAgeMilliseconds: Int64?
    public var staleObservationsRejected: Int

    public init(shuttingDown: Bool = false, pendingDeadlineRetries: Int = 0, deadlineTransitionFailures: Int = 0,
                lastDeadlineFailure: LeaseReasonCode? = nil, probeBatchInFlight: Bool = false,
                probeBatchAgeMilliseconds: Int64? = nil, staleObservationsRejected: Int = 0) {
        self.shuttingDown = shuttingDown
        self.pendingDeadlineRetries = pendingDeadlineRetries
        self.deadlineTransitionFailures = deadlineTransitionFailures
        self.lastDeadlineFailure = lastDeadlineFailure
        self.probeBatchInFlight = probeBatchInFlight
        self.probeBatchAgeMilliseconds = probeBatchAgeMilliseconds
        self.staleObservationsRejected = staleObservationsRejected
    }
}

public struct DaemonStatusResult: Codable, Sendable, Hashable {
    public var daemonVersion: String
    public var protocolVersion: Int
    public var instanceId: String
    public var startedAt: Date
    public var uptimeSeconds: Double
    public var namespaceKind: AuthorityNamespaceKind?
    public var namespaceId: String?
    public var epoch: Int64?
    public var mode: AuthorityMode
    public var recoveryReason: LeaseReasonCode?
    public var recoveryDetail: String?
    public var restart: RestartSummary?
    public var store: StoreStatistics?
    public var connections: ConnectionStatistics
    public var activeSessions: Int
    public var process: DaemonProcessMetrics
    public var clock: ClockStatus
    public var limits: IPCLimits
    public var timing: LeaseTiming
    public var health: AuthorityHealth

    public init(daemonVersion: String, protocolVersion: Int, instanceId: String, startedAt: Date, uptimeSeconds: Double,
                namespaceKind: AuthorityNamespaceKind?, namespaceId: String?, epoch: Int64?, mode: AuthorityMode,
                recoveryReason: LeaseReasonCode?, recoveryDetail: String?, restart: RestartSummary?,
                store: StoreStatistics?, connections: ConnectionStatistics, activeSessions: Int,
                process: DaemonProcessMetrics, clock: ClockStatus, limits: IPCLimits, timing: LeaseTiming,
                health: AuthorityHealth = AuthorityHealth()) {
        self.daemonVersion = daemonVersion
        self.protocolVersion = protocolVersion
        self.instanceId = instanceId
        self.startedAt = startedAt
        self.uptimeSeconds = uptimeSeconds
        self.namespaceKind = namespaceKind
        self.namespaceId = namespaceId
        self.epoch = epoch
        self.mode = mode
        self.recoveryReason = recoveryReason
        self.recoveryDetail = recoveryDetail
        self.restart = restart
        self.store = store
        self.connections = connections
        self.activeSessions = activeSessions
        self.process = process
        self.clock = clock
        self.limits = limits
        self.timing = timing
        self.health = health
    }
}

public struct SessionOpenParams: Codable, Sendable, Hashable {
    /// Descriptive label (for example an agent name). Not authenticated.
    public var label: String?
    public var clientKind: String?
    /// End the session (and its leases) when this connection closes.
    public var bindToConnection: Bool
    /// The namespace the client intends to use; a mismatch fails closed (`namespace_mismatch`, F-05).
    public var expectedNamespaceKind: AuthorityNamespaceKind

    public init(label: String? = nil, clientKind: String? = nil, bindToConnection: Bool,
                expectedNamespaceKind: AuthorityNamespaceKind) {
        self.label = label
        self.clientKind = clientKind
        self.bindToConnection = bindToConnection
        self.expectedNamespaceKind = expectedNamespaceKind
    }
}

public struct SessionOpenResult: Codable, Sendable, Hashable {
    public var session: SessionRecord
    /// Bearer secret for `session.resume`. Shown once; only its SHA-256 is stored. Cooperative only:
    /// any same-user process that obtains it can act as the session.
    public var token: String
    public var heartbeatIntervalMilliseconds: Int64

    public init(session: SessionRecord, token: String, heartbeatIntervalMilliseconds: Int64) {
        self.session = session
        self.token = token
        self.heartbeatIntervalMilliseconds = heartbeatIntervalMilliseconds
    }
}

public struct SessionResumeParams: Codable, Sendable, Hashable {
    public var sessionId: String
    public var token: String
    public var expectedNamespaceKind: AuthorityNamespaceKind

    public init(sessionId: String, token: String, expectedNamespaceKind: AuthorityNamespaceKind) {
        self.sessionId = sessionId
        self.token = token
        self.expectedNamespaceKind = expectedNamespaceKind
    }
}

public struct SessionResult: Codable, Sendable, Hashable {
    public var session: SessionRecord

    public init(session: SessionRecord) { self.session = session }
}

public struct ListParams: Codable, Sendable, Hashable {
    public var state: String?
    public var sessionId: String?
    public var deviceId: String?
    public var limit: Int?

    public init(state: String? = nil, sessionId: String? = nil, deviceId: String? = nil, limit: Int? = nil) {
        self.state = state
        self.sessionId = sessionId
        self.deviceId = deviceId
        self.limit = limit
    }
}

public struct SessionsListResult: Codable, Sendable, Hashable {
    public var sessions: [SessionRecord]

    public init(sessions: [SessionRecord]) { self.sessions = sessions }
}

public struct PoolDeviceView: Codable, Sendable, Hashable {
    public var device: ManagedDevice
    /// What callers must assume: in recovery mode every managed device is effectively quarantined.
    public var effectiveAvailability: DeviceAvailability
    public var effectiveReason: LeaseReasonCode
    public var activeLeaseId: String?

    public init(device: ManagedDevice, effectiveAvailability: DeviceAvailability, effectiveReason: LeaseReasonCode,
                activeLeaseId: String?) {
        self.device = device
        self.effectiveAvailability = effectiveAvailability
        self.effectiveReason = effectiveReason
        self.activeLeaseId = activeLeaseId
    }
}

public struct ObservedDevice: Codable, Sendable, Hashable {
    public var udid: String
    public var name: String
    public var bootState: String
    public var runtime: String?
    /// Always `unmanaged` in Phase 04: observation never enrolls a device.
    public var availability: DeviceAvailability

    public init(udid: String, name: String, bootState: String, runtime: String?) {
        self.udid = udid
        self.name = name
        self.bootState = bootState
        self.runtime = runtime
        availability = .unmanaged
    }
}

public enum SnapshotStatus: String, Codable, Sendable {
    case fresh
    case stale
    case unavailable
    case disabled
}

public struct ObservedDevicesView: Codable, Sendable, Hashable {
    public var status: SnapshotStatus
    public var observedAt: Date?
    public var ageSeconds: Double?
    public var devices: [ObservedDevice]
    public var reason: LeaseReasonCode?

    public init(status: SnapshotStatus, observedAt: Date?, ageSeconds: Double?, devices: [ObservedDevice],
                reason: LeaseReasonCode?) {
        self.status = status
        self.observedAt = observedAt
        self.ageSeconds = ageSeconds
        self.devices = devices
        self.reason = reason
    }
}

public struct PoolListResult: Codable, Sendable, Hashable {
    public var namespaceKind: AuthorityNamespaceKind?
    public var mode: AuthorityMode
    public var pools: [PoolRecord]
    public var devices: [PoolDeviceView]
    public var observedUnmanaged: ObservedDevicesView

    public init(namespaceKind: AuthorityNamespaceKind?, mode: AuthorityMode, pools: [PoolRecord],
                devices: [PoolDeviceView], observedUnmanaged: ObservedDevicesView) {
        self.namespaceKind = namespaceKind
        self.mode = mode
        self.pools = pools
        self.devices = devices
        self.observedUnmanaged = observedUnmanaged
    }
}

public struct LeasesListResult: Codable, Sendable, Hashable {
    public var leases: [LeaseRecord]

    public init(leases: [LeaseRecord]) { self.leases = leases }
}

public struct LeaseInspectParams: Codable, Sendable, Hashable {
    public var leaseId: String

    public init(leaseId: String) { self.leaseId = leaseId }
}

public struct LeaseInspectResult: Codable, Sendable, Hashable {
    public var lease: LeaseRecord
    public var device: ManagedDevice?
    public var session: SessionRecord?
    public var events: [AuditEvent]

    public init(lease: LeaseRecord, device: ManagedDevice?, session: SessionRecord?, events: [AuditEvent]) {
        self.lease = lease
        self.device = device
        self.session = session
        self.events = events
    }
}

public struct AcquireParams: Codable, Sendable, Hashable {
    /// Client-chosen idempotency key, unique per session (`[A-Za-z0-9._:-]{1,64}`).
    public var requestId: String
    /// Per-session mutation sequence number (F-15): strictly greater than every earlier mutation of
    /// the session. A retry reuses the same `requestId` and `sequence`.
    public var sequence: Int64
    public var pool: String?
    public var deviceId: String?
    public var project: String
    public var ttlMilliseconds: Int64?
    public var wait: Bool?
    public var waitMilliseconds: Int64?

    public init(requestId: String, sequence: Int64, pool: String? = nil, deviceId: String? = nil, project: String,
                ttlMilliseconds: Int64? = nil, wait: Bool? = nil, waitMilliseconds: Int64? = nil) {
        self.requestId = requestId
        self.sequence = sequence
        self.pool = pool
        self.deviceId = deviceId
        self.project = project
        self.ttlMilliseconds = ttlMilliseconds
        self.wait = wait
        self.waitMilliseconds = waitMilliseconds
    }
}

public enum AcquireStatus: String, Codable, Sendable {
    case granted
    case queued
}

/// Present authority of a lease, evaluated at the moment of the response (F-01, F-04). A replayed
/// historical success never implies present authority: read `phase` and `authorized`.
public struct LeaseAuthorityView: Codable, Sendable, Hashable {
    public var phase: LeasePhase
    /// True only in the active phase (new managed work may be authorized).
    public var authorized: Bool
    public var ttlRemainingMilliseconds: Int64?
    public var graceRemainingMilliseconds: Int64?

    public init(phase: LeasePhase, ttlRemainingMilliseconds: Int64? = nil, graceRemainingMilliseconds: Int64? = nil) {
        self.phase = phase
        authorized = phase.authorizesNewWork
        self.ttlRemainingMilliseconds = ttlRemainingMilliseconds
        self.graceRemainingMilliseconds = graceRemainingMilliseconds
    }
}

public struct LeaseGrantResult: Codable, Sendable, Hashable {
    /// Original outcome of the request (also when replayed).
    public var status: AcquireStatus
    /// Current lease record (replay: re-read, not the historical copy).
    public var lease: LeaseRecord?
    /// Only returned while the lease is active or in grace; never for an ended or expired lease.
    public var fence: FencingToken?
    public var queue: QueueRecord?
    /// True when this response was replayed from the idempotency record.
    public var replayed: Bool
    /// Present authority (nil for a queued request without a lease).
    public var current: LeaseAuthorityView?

    public init(status: AcquireStatus, lease: LeaseRecord?, fence: FencingToken?, queue: QueueRecord?, replayed: Bool,
                current: LeaseAuthorityView? = nil) {
        self.status = status
        self.lease = lease
        self.fence = fence
        self.queue = queue
        self.replayed = replayed
        self.current = current
    }
}

public struct LeaseFenceParams: Codable, Sendable, Hashable {
    public var requestId: String
    public var sequence: Int64
    public var leaseId: String
    public var fence: FencingToken
    public var ttlMilliseconds: Int64?

    public init(requestId: String, sequence: Int64, leaseId: String, fence: FencingToken, ttlMilliseconds: Int64? = nil) {
        self.requestId = requestId
        self.sequence = sequence
        self.leaseId = leaseId
        self.fence = fence
        self.ttlMilliseconds = ttlMilliseconds
    }
}

public struct LeaseResult: Codable, Sendable, Hashable {
    public var lease: LeaseRecord
    /// Only returned while the lease is active or in grace.
    public var fence: FencingToken?
    public var replayed: Bool
    public var current: LeaseAuthorityView

    public init(lease: LeaseRecord, fence: FencingToken?, replayed: Bool, current: LeaseAuthorityView) {
        self.lease = lease
        self.fence = fence
        self.replayed = replayed
        self.current = current
    }
}

/// `lease.validate`: the operation-boundary authorization check for managed work (F-01).
public struct LeaseValidateParams: Codable, Sendable, Hashable {
    public var leaseId: String
    public var fence: FencingToken

    public init(leaseId: String, fence: FencingToken) {
        self.leaseId = leaseId
        self.fence = fence
    }
}

public struct LeaseValidateResult: Codable, Sendable, Hashable {
    public var lease: LeaseRecord
    public var current: LeaseAuthorityView

    public init(lease: LeaseRecord, current: LeaseAuthorityView) {
        self.lease = lease
        self.current = current
    }
}

public struct QueueParams: Codable, Sendable, Hashable {
    public var queueId: String

    public init(queueId: String) { self.queueId = queueId }
}

public struct QueueResult: Codable, Sendable, Hashable {
    public var queue: QueueRecord
    /// Set once the request was granted; the fence is only returned to the owning session.
    public var lease: LeaseRecord?
    public var fence: FencingToken?
    public var position: Int?

    public init(queue: QueueRecord, lease: LeaseRecord?, fence: FencingToken?, position: Int?) {
        self.queue = queue
        self.lease = lease
        self.fence = fence
        self.position = position
    }
}

public struct DeviceParams: Codable, Sendable, Hashable {
    public var deviceId: String

    public init(deviceId: String) { self.deviceId = deviceId }
}

public struct DeviceResult: Codable, Sendable, Hashable {
    public var device: ManagedDevice

    public init(device: ManagedDevice) { self.device = device }
}

public struct SnapshotView: Codable, Sendable, Hashable {
    public var status: SnapshotStatus
    public var observedAt: Date?
    public var ageSeconds: Double?
    public var refreshInFlight: Bool
    public var value: JSONValue?
    public var reason: LeaseReasonCode?

    public init(status: SnapshotStatus, observedAt: Date?, ageSeconds: Double?, refreshInFlight: Bool, value: JSONValue?,
                reason: LeaseReasonCode?) {
        self.status = status
        self.observedAt = observedAt
        self.ageSeconds = ageSeconds
        self.refreshInFlight = refreshInFlight
        self.value = value
        self.reason = reason
    }
}

public struct ResourcesSnapshotResult: Codable, Sendable, Hashable {
    /// Host resources (memory, swap, pressure, CPU). Observation only: no admission decision is made from it.
    public var resources: SnapshotView
    /// Lightweight volume capacity (no recursive scan, never a detailed storage scan).
    public var storageVolume: SnapshotView

    public init(resources: SnapshotView, storageVolume: SnapshotView) {
        self.resources = resources
        self.storageVolume = storageVolume
    }
}
