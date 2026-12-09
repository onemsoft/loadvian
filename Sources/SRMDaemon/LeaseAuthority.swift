import CryptoKit
import Foundation
import IPCKit
import LeaseKit
import SRMCore
import StateStore

/// The single in-process authority over sessions, leases, queue and reconciliation.
///
/// - Every state change goes through `StateStore` transactions (the database enforces I1 and fencing).
/// - Deadlines (lease expiry, session idle, queue wait, reconcile bound) are monotonic and in memory
///   only; persisted wall-clock values are informational. A restart therefore ends all authority.
/// - In recovery mode nothing is granted, renewed or released; reads continue.
public final class LeaseAuthority: @unchecked Sendable {
    public struct Recovery: Sendable, Hashable {
        public var reason: LeaseReasonCode
        public var detail: String
    }

    private let lock = NSLock()
    public let store: StateStore?
    private let clock: any SRMClock
    public let timing: LeaseTiming
    public let namespaceKind: AuthorityNamespaceKind
    private let probe: any WorkloadProbe
    public let instanceId: String
    public let startedAt: MeasurementTimestamp
    public let restart: RestartSummary?

    private var recoveryState: Recovery?
    private var leaseDeadlines: [String: UInt64] = [:]
    private var queueDeadlines: [String: UInt64] = [:]
    private var sessionActivity: [String: UInt64] = [:]
    private var sessionIdleTimeout: [String: Int64] = [:]
    private var sessionPersistedAt: [String: UInt64] = [:]
    private var boundSessions: Set<String> = []
    private var reconcileStarted: [String: UInt64] = [:]
    private var reconcileLastCheck: [String: UInt64] = [:]
    private var lastTick: MeasurementTimestamp
    private var wallAdjustments = 0
    private var sleepIntervals = 0

    /// Persist `last_seen_at` at most this often per session (keeps writes bounded).
    static let touchIntervalNanoseconds: UInt64 = 5_000_000_000
    /// Wall-clock drift against the monotonic clock that counts as an adjustment.
    static let wallJumpToleranceNanoseconds: Int64 = 2_000_000_000

    public init(store: StateStore?, recovery: Recovery?, clock: any SRMClock, timing: LeaseTiming,
                namespaceKind: AuthorityNamespaceKind, probe: any WorkloadProbe, instanceId: String,
                restart: RestartSummary?) {
        self.store = store
        self.recoveryState = store == nil ? (recovery ?? Recovery(reason: .storeUnavailable, detail: "no store")) : recovery
        self.clock = clock
        self.timing = timing
        self.namespaceKind = namespaceKind
        self.probe = probe
        self.instanceId = instanceId
        self.restart = restart
        let now = clock.now()
        startedAt = now
        lastTick = now
    }

    public var recovery: Recovery? { lock.withLock { recoveryState } }

    public var clockStatus: ClockStatus {
        let now = clock.now()
        return lock.withLock {
            ClockStatus(wallClock: now.wallClock, monotonicNanoseconds: now.monotonicNanoseconds,
                        wallClockAdjustments: wallAdjustments, sleepIntervalsDetected: sleepIntervals)
        }
    }

    public var activeSessionCount: Int { lock.withLock { sessionActivity.count } }

    // MARK: - Error handling

    private func requireStore() throws -> StateStore {
        guard let store else { throw LeaseFailure(.storeUnavailable) }
        return store
    }

    private func requireNormalMode() throws {
        if let r = recoveryState { throw LeaseFailure(.recoveryMode, ["reason": r.reason.rawValue]) }
    }

    /// Runs a store operation and classifies failures. Persistence failures and violated invariants
    /// switch the authority into recovery mode (grants stop; state is preserved).
    private func guarded<T>(_ body: () throws -> T) throws -> T {
        do {
            return try body()
        } catch let f as LeaseFailure {
            if f.code == .invariantViolation { enterRecoveryLocked(.invariantViolation, detail: "store_guard") }
            throw f
        } catch let e as SQLiteError {
            if e.kind == .busy { throw LeaseFailure(.storeBusy) }
            if e.kind == .constraint {
                // The database refused a write that would break an invariant; state is unchanged.
                throw LeaseFailure(.invariantViolation, ["source": "constraint"])
            }
            if e.isPersistenceFailure {
                enterRecoveryLocked(.persistenceFailure, detail: e.kind.rawValue)
                throw LeaseFailure(.persistenceFailure)
            }
            throw LeaseFailure(.internalError)
        } catch {
            throw LeaseFailure(.internalError)
        }
    }

    private func enterRecoveryLocked(_ reason: LeaseReasonCode, detail: String) {
        guard recoveryState == nil else { return }
        recoveryState = Recovery(reason: reason, detail: detail)
        _ = store?.enterRecovery(reason, detail: detail, now: clock.now().wallClock)
        leaseDeadlines.removeAll()
        queueDeadlines.removeAll()
    }

    /// Enters recovery from outside (for example a failed periodic invariant check).
    public func enterRecovery(_ reason: LeaseReasonCode, detail: String) {
        lock.withLock { enterRecoveryLocked(reason, detail: detail) }
    }

    // MARK: - Tokens

    static func newToken() -> String {
        var g = SystemRandomNumberGenerator()
        var s = ""
        for _ in 0..<4 {
            let v = g.next() as UInt64
            let h = String(v, radix: 16)
            s += String(repeating: "0", count: 16 - h.count) + h
        }
        return s
    }

    static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { b in
            let h = String(b, radix: 16)
            return h.count == 1 ? "0" + h : h
        }.joined()
    }

    static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8)
        let y = Array(b.utf8)
        guard x.count == y.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<x.count { diff |= x[i] ^ y[i] }
        return diff == 0
    }

    // MARK: - Sessions

    public func openSession(_ params: SessionOpenParams, peer: PeerCredentials) throws -> SessionOpenResult {
        if let label = params.label, !LeaseIdentifiers.isSafeToken(label) {
            throw LeaseFailure(.invalidIdentifier, ["field": "label"])
        }
        if let kind = params.clientKind, !LeaseIdentifiers.isSafeToken(kind, maxLength: 32) {
            throw LeaseFailure(.invalidIdentifier, ["field": "client_kind"])
        }
        return try lock.withLock {
            let store = try requireStore()
            let token = Self.newToken()
            let idle = timing.sessionIdleTimeoutMilliseconds
            let session = try guarded {
                try store.openSession(instanceId: instanceId, clientKind: params.clientKind ?? "unspecified",
                                      label: params.label, bound: params.bindToConnection,
                                      peer: .init(uid: peer.uid, pid: peer.pid, pidStartMicroseconds: peer.pidStartMicroseconds),
                                      tokenHash: Self.digest(token), idleTimeoutMilliseconds: idle,
                                      now: clock.now().wallClock)
            }
            let mono = clock.now().monotonicNanoseconds
            sessionActivity[session.id] = mono
            sessionPersistedAt[session.id] = mono
            sessionIdleTimeout[session.id] = idle
            if params.bindToConnection { boundSessions.insert(session.id) }
            return SessionOpenResult(session: session, token: token, heartbeatIntervalMilliseconds: max(idle / 3, 1_000))
        }
    }

    /// Re-attaches an existing, still active, unbound session to a new connection. Expired, closed
    /// or lost sessions never come back: the client must open a new session (no inherited authority).
    public func resumeSession(_ params: SessionResumeParams) throws -> SessionRecord {
        guard LeaseIdentifiers.isServerIdentifier(params.sessionId, prefix: LeaseIdentifiers.sessionPrefix) else {
            throw LeaseFailure(.invalidIdentifier, ["field": "session_id"])
        }
        return try lock.withLock {
            let store = try requireStore()
            guard let credentials = try guarded({ try store.sessionCredentials(params.sessionId) }) else {
                throw LeaseFailure(.sessionNotFound)
            }
            let (session, hash) = credentials
            guard Self.constantTimeEqual(hash, Self.digest(params.token)) else { throw LeaseFailure(.sessionTokenMismatch) }
            guard session.state == .active, session.instanceId == instanceId, sessionActivity[session.id] != nil else {
                throw LeaseFailure(.sessionNotActive, ["state": session.state.rawValue])
            }
            guard !session.boundToConnection else { throw LeaseFailure(.invalidParams, ["reason": "bound_session"]) }
            try touchLocked(session.id, force: true)
            return session
        }
    }

    private func touchLocked(_ sessionId: String, force: Bool) throws {
        let mono = clock.now().monotonicNanoseconds
        sessionActivity[sessionId] = mono
        let last = sessionPersistedAt[sessionId] ?? 0
        if force || mono &- last >= Self.touchIntervalNanoseconds, let store {
            try guarded { try store.touchSession(sessionId, now: clock.now().wallClock) }
            sessionPersistedAt[sessionId] = mono
        }
    }

    /// Any authenticated request counts as activity.
    public func noteActivity(sessionId: String) {
        lock.withLock {
            guard sessionActivity[sessionId] != nil else { return }
            try? touchLocked(sessionId, force: false)
        }
    }

    public func heartbeat(sessionId: String) throws -> SessionRecord {
        try lock.withLock {
            let store = try requireStore()
            guard sessionActivity[sessionId] != nil else { throw LeaseFailure(.sessionNotActive) }
            try touchLocked(sessionId, force: true)
            guard let s = try guarded({ try store.session(sessionId) }) else { throw LeaseFailure(.sessionNotFound) }
            return s
        }
    }

    public func closeSession(sessionId: String) throws -> SessionRecord {
        try lock.withLock {
            let store = try requireStore()
            try endSessionLocked(sessionId, state: .closed, reason: .sessionClosed)
            guard let s = try guarded({ try store.session(sessionId) }) else { throw LeaseFailure(.sessionNotFound) }
            return s
        }
    }

    /// Connection closed: a bound session ends as `holder_lost` (its leases end and their devices go
    /// to reconciliation). An unbound session stays until its idle timeout.
    public func connectionClosed(sessionId: String) {
        lock.withLock {
            guard boundSessions.contains(sessionId) else { return }
            try? endSessionLocked(sessionId, state: .holderLost, reason: .holderLost)
        }
    }

    public func isSessionActive(_ sessionId: String) -> Bool { lock.withLock { sessionActivity[sessionId] != nil } }

    private func endSessionLocked(_ sessionId: String, state: SessionState, reason: LeaseReasonCode) throws {
        let store = try requireStore()
        let leases = (try? store.leases(state: .active, sessionId: sessionId, limit: 64)) ?? []
        if recoveryState == nil {
            let result = try guarded { try store.endSession(sessionId, state: state, reason: reason, now: clock.now().wallClock) }
            for pool in result.affectedPools { grantQueuedLocked(pool: pool) }
        }
        for l in leases { leaseDeadlines[l.id] = nil }
        sessionActivity[sessionId] = nil
        sessionPersistedAt[sessionId] = nil
        sessionIdleTimeout[sessionId] = nil
        boundSessions.remove(sessionId)
    }

    // MARK: - Idempotency

    private func replay<R: Codable>(_ sessionId: String, _ requestId: String, _ method: IPCMethod, digest: String,
                                    as _: R.Type) throws -> R? {
        guard let store else { return nil }
        guard let entry = try guarded({ try store.idempotentResponse(sessionId: sessionId, requestId: requestId) }) else {
            return nil
        }
        guard entry.method == method.rawValue, entry.paramsDigest == digest else {
            throw LeaseFailure(.idempotencyConflict, ["request_id": requestId])
        }
        guard let value = try? SRMJSON.decoder().decode(R.self, from: Data(entry.response.utf8)) else {
            throw LeaseFailure(.idempotencyConflict, ["request_id": requestId])
        }
        return value
    }

    private func remember<R: Codable>(_ sessionId: String, _ requestId: String, _ method: IPCMethod, digest: String,
                                      _ value: R) {
        guard let store, let data = try? SRMJSON.encoder(pretty: false).encode(value) else { return }
        try? store.recordIdempotentResponse(sessionId: sessionId, requestId: requestId, method: method.rawValue,
                                            paramsDigest: digest, response: String(decoding: data, as: UTF8.self),
                                            now: clock.now().wallClock)
    }

    static func paramsDigest<P: Encodable>(_ params: P) -> String {
        let data = (try? SRMJSON.encoder(pretty: false).encode(params)) ?? Data()
        return digest(String(decoding: data, as: UTF8.self))
    }

    private func validateCommon(requestId: String, project: String? = nil) throws {
        guard LeaseIdentifiers.isSafeToken(requestId) else { throw LeaseFailure(.invalidIdentifier, ["field": "request_id"]) }
        if let project, !LeaseIdentifiers.isSafeToken(project) {
            throw LeaseFailure(.invalidIdentifier, ["field": "project"])
        }
    }

    // MARK: - Leases

    public func acquire(sessionId: String, _ params: AcquireParams) throws -> LeaseGrantResult {
        try validateCommon(requestId: params.requestId, project: params.project)
        if let pool = params.pool, !LeaseIdentifiers.isSafeToken(pool) { throw LeaseFailure(.invalidIdentifier, ["field": "pool"]) }
        if let d = params.deviceId, !LeaseIdentifiers.isSafeToken(d) { throw LeaseFailure(.invalidIdentifier, ["field": "device_id"]) }
        guard (params.pool == nil) != (params.deviceId == nil) else {
            throw LeaseFailure(.invalidParams, ["reason": "exactly_one_of_pool_device"])
        }
        if params.deviceId != nil, params.wait == true {
            throw LeaseFailure(.invalidParams, ["reason": "wait_requires_pool"])
        }
        let ttl = try timing.resolveTTL(params.ttlMilliseconds).get()
        let wait = try timing.resolveQueueWait(params.waitMilliseconds).get()
        let digest = Self.paramsDigest(params)
        return try lock.withLock {
            try requireNormalMode()
            guard namespaceKind == .test else { throw LeaseFailure(.notTestNamespace) }
            let store = try requireStore()
            guard sessionActivity[sessionId] != nil else { throw LeaseFailure(.sessionNotActive) }
            if var replayed = try replay(sessionId, params.requestId, .leaseAcquire, digest: digest, as: LeaseGrantResult.self) {
                replayed.replayed = true
                return replayed
            }
            let outcome = try guarded {
                try store.acquire(AcquireRequest(sessionId: sessionId, deviceId: params.deviceId, pool: params.pool,
                                                 project: params.project, ttlMilliseconds: ttl, wait: params.wait ?? false,
                                                 waitMilliseconds: wait), now: clock.now().wallClock)
            }
            let mono = clock.now().monotonicNanoseconds
            let result: LeaseGrantResult
            switch outcome {
            case .granted(let lease, let token):
                leaseDeadlines[lease.id] = mono &+ UInt64(ttl) &* 1_000_000
                result = LeaseGrantResult(status: .granted, lease: lease, fence: token, queue: nil, replayed: false)
            case .queued(let q):
                if queueDeadlines[q.id] == nil { queueDeadlines[q.id] = mono &+ UInt64(wait) &* 1_000_000 }
                result = LeaseGrantResult(status: .queued, lease: nil, fence: nil, queue: q, replayed: false)
            }
            try touchLocked(sessionId, force: false)
            remember(sessionId, params.requestId, .leaseAcquire, digest: digest, result)
            return result
        }
    }

    public func renew(sessionId: String, _ params: LeaseFenceParams) throws -> LeaseResult {
        try validateCommon(requestId: params.requestId)
        let ttl = try timing.resolveTTL(params.ttlMilliseconds).get()
        let digest = Self.paramsDigest(params)
        return try lock.withLock {
            try requireNormalMode()
            guard namespaceKind == .test else { throw LeaseFailure(.notTestNamespace) }
            let store = try requireStore()
            guard sessionActivity[sessionId] != nil else { throw LeaseFailure(.sessionNotActive) }
            if var replayed = try replay(sessionId, params.requestId, .leaseRenew, digest: digest, as: LeaseResult.self) {
                replayed.replayed = true
                return replayed
            }
            let lease = try guarded {
                try store.renew(sessionId: sessionId, leaseId: params.leaseId, token: params.fence, ttlMilliseconds: ttl,
                                now: clock.now().wallClock)
            }
            leaseDeadlines[lease.id] = clock.now().monotonicNanoseconds &+ UInt64(ttl) &* 1_000_000
            try touchLocked(sessionId, force: false)
            let result = LeaseResult(lease: lease, fence: params.fence, replayed: false)
            remember(sessionId, params.requestId, .leaseRenew, digest: digest, result)
            return result
        }
    }

    public func release(sessionId: String, _ params: LeaseFenceParams) throws -> LeaseResult {
        try validateCommon(requestId: params.requestId)
        let digest = Self.paramsDigest(params)
        return try lock.withLock {
            try requireNormalMode()
            guard namespaceKind == .test else { throw LeaseFailure(.notTestNamespace) }
            let store = try requireStore()
            guard sessionActivity[sessionId] != nil else { throw LeaseFailure(.sessionNotActive) }
            if var replayed = try replay(sessionId, params.requestId, .leaseRelease, digest: digest, as: LeaseResult.self) {
                replayed.replayed = true
                return replayed
            }
            let lease = try guarded {
                try store.release(sessionId: sessionId, leaseId: params.leaseId, token: params.fence, now: clock.now().wallClock)
            }
            leaseDeadlines[lease.id] = nil
            try touchLocked(sessionId, force: false)
            let result = LeaseResult(lease: lease, fence: nil, replayed: false)
            remember(sessionId, params.requestId, .leaseRelease, digest: digest, result)
            return result
        }
    }

    public func queueStatus(sessionId: String, queueId: String) throws -> QueueResult {
        guard LeaseIdentifiers.isServerIdentifier(queueId, prefix: LeaseIdentifiers.queuePrefix) else {
            throw LeaseFailure(.invalidIdentifier, ["field": "queue_id"])
        }
        return try lock.withLock {
            let store = try requireStore()
            guard let q = try guarded({ try store.queueRequest(queueId) }), q.sessionId == sessionId else {
                throw LeaseFailure(.queueNotFound)
            }
            var lease: LeaseRecord?
            var fence: FencingToken?
            if q.state == .granted, let leaseId = q.leaseId, let l = try guarded({ try store.lease(leaseId) }) {
                lease = l
                if l.state == .active, let auth = try? store.authority() {
                    fence = FencingToken(namespaceId: auth.namespaceId, epoch: l.epoch, deviceId: l.deviceId, generation: l.fence)
                }
            }
            var position: Int?
            if q.state == .waiting {
                let waiting = (try? store.queueRequests(state: .waiting, limit: 500)) ?? []
                position = waiting.filter { $0.pool == q.pool && $0.sequence <= q.sequence }.count
            }
            try touchLocked(sessionId, force: false)
            return QueueResult(queue: q, lease: lease, fence: fence, position: position)
        }
    }

    public func queueCancel(sessionId: String, queueId: String) throws -> QueueResult {
        guard LeaseIdentifiers.isServerIdentifier(queueId, prefix: LeaseIdentifiers.queuePrefix) else {
            throw LeaseFailure(.invalidIdentifier, ["field": "queue_id"])
        }
        return try lock.withLock {
            try requireNormalMode()
            let store = try requireStore()
            let q = try guarded {
                try store.endQueueRequest(queueId, sessionId: sessionId, state: .cancelled, reason: .queueCancelled,
                                          now: clock.now().wallClock)
            }
            queueDeadlines[queueId] = nil
            return QueueResult(queue: q, lease: nil, fence: nil, position: nil)
        }
    }

    public func resolveQuarantine(deviceId: String) throws -> ManagedDevice {
        guard LeaseIdentifiers.isSafeToken(deviceId) else { throw LeaseFailure(.invalidIdentifier, ["field": "device_id"]) }
        return try lock.withLock {
            try requireNormalMode()
            guard namespaceKind == .test else { throw LeaseFailure(.notTestNamespace) }
            let store = try requireStore()
            let device = try guarded { try store.resolveQuarantineForTest(deviceId: deviceId, now: clock.now().wallClock) }
            grantQueuedLocked(pool: device.pool)
            return device
        }
    }

    // MARK: - Reads

    public func poolDevices() throws -> ([PoolRecord], [PoolDeviceView]) {
        let store = try requireStore()
        let recovery = self.recovery
        return try lock.withLock {
            let pools = try guarded { try store.pools() }
            let devices = try guarded { try store.devices() }
            let active = try guarded { try store.leases(state: .active, limit: store.options.limits.maxListLimit) }
            let byDevice = Dictionary(active.map { ($0.deviceId, $0.id) }, uniquingKeysWith: { a, _ in a })
            let views = devices.map { d in
                PoolDeviceView(device: d, effectiveAvailability: recovery == nil ? d.availability : .quarantined,
                               effectiveReason: recovery == nil ? d.availabilityReason : .recoveryMode,
                               activeLeaseId: byDevice[d.id])
            }
            return (pools, views)
        }
    }

    // MARK: - Periodic work

    /// Expiry, idle sessions, queue waits, reconciliation and queued grants. Called by the daemon's
    /// tick thread; deterministic in tests with a `ManualClock`.
    public func tick() {
        lock.withLock {
            let now = clock.now()
            detectClockAnomaliesLocked(now)
            guard recoveryState == nil, let store else { return }
            let mono = now.monotonicNanoseconds
            let wall = now.wallClock
            var pools: Set<String> = []
            // 1. Lease expiry (TTL + grace).
            let grace = UInt64(max(timing.graceMilliseconds, 0)) &* 1_000_000
            for (leaseId, deadline) in leaseDeadlines.sorted(by: { $0.key < $1.key }) where mono >= deadline &+ grace {
                leaseDeadlines[leaseId] = nil
                if let ended = try? guarded({ try store.endLease(leaseId, reason: .leaseExpired, now: wall) }),
                   let device = try? store.device(ended.deviceId) {
                    pools.insert(device.pool)
                }
                if recoveryState != nil { return }
            }
            // 2. Idle sessions.
            for (sessionId, last) in sessionActivity.sorted(by: { $0.key < $1.key }) {
                let idle = UInt64(max(sessionIdleTimeout[sessionId] ?? timing.sessionIdleTimeoutMilliseconds, 1)) &* 1_000_000
                if mono >= last &+ idle {
                    try? endSessionLocked(sessionId, state: .expired, reason: .sessionExpired)
                    if recoveryState != nil { return }
                }
            }
            // 3. Queue wait expiry.
            for (queueId, deadline) in queueDeadlines.sorted(by: { $0.key < $1.key }) where mono >= deadline {
                queueDeadlines[queueId] = nil
                _ = try? guarded { try store.endQueueRequest(queueId, sessionId: nil, state: .expired, reason: .queueWaitExpired,
                                                             now: wall) }
            }
            // 4. Reconciliation: reconciling → available only on a confirmed idle observation.
            let reconciling = (try? guarded { try store.devices(in: .reconciling) }) ?? []
            let interval = UInt64(max(timing.reconcileIntervalMilliseconds, 0)) &* 1_000_000
            let bound = UInt64(max(timing.reconcileBoundMilliseconds, 0)) &* 1_000_000
            for device in reconciling {
                let started = reconcileStarted[device.id] ?? mono
                reconcileStarted[device.id] = started
                if let last = reconcileLastCheck[device.id], mono &- last < interval { continue }
                reconcileLastCheck[device.id] = mono
                let observation = probe.observe(deviceId: device.id)
                switch observation {
                case .idle:
                    if (try? guarded({ try store.transition(deviceId: device.id, from: .reconciling, to: .available,
                                                            reason: .reconcileIdleConfirmed, now: wall) })) == true {
                        pools.insert(device.pool)
                    }
                    clearReconcile(device.id)
                case .unknown:
                    // Missing attribution is not inactivity (S-01): quarantine, never release.
                    _ = try? guarded { try store.transition(deviceId: device.id, from: .reconciling, to: .quarantined,
                                                            reason: .workloadUnknown, now: wall) }
                    clearReconcile(device.id)
                case .busy:
                    if mono &- started >= bound {
                        _ = try? guarded { try store.transition(deviceId: device.id, from: .reconciling, to: .quarantined,
                                                                reason: .reconcileTimeout, now: wall) }
                        clearReconcile(device.id)
                    } else {
                        try? store.recordReconcileAttempt(deviceId: device.id, observation: .busy, now: wall)
                    }
                }
                if recoveryState != nil { return }
            }
            // 5. FIFO grants for pools that may have capacity now.
            if let all = try? store.pools() {
                for p in all where p.waitingCount > 0 && p.availableCount > 0 { pools.insert(p.name) }
            }
            for pool in pools.sorted() { grantQueuedLocked(pool: pool) }
        }
    }

    private func clearReconcile(_ deviceId: String) {
        reconcileStarted[deviceId] = nil
        reconcileLastCheck[deviceId] = nil
    }

    private func grantQueuedLocked(pool: String) {
        guard recoveryState == nil, let store else { return }
        for _ in 0..<64 {
            guard let granted = try? guarded({ try store.grantNextQueued(pool: pool, now: clock.now().wallClock) }) else {
                return
            }
            let (queue, lease, _) = granted
            queueDeadlines[queue.id] = nil
            leaseDeadlines[lease.id] = clock.now().monotonicNanoseconds &+ UInt64(lease.ttlMilliseconds) &* 1_000_000
        }
    }

    private func detectClockAnomaliesLocked(_ now: MeasurementTimestamp) {
        let monoDelta = Int64(bitPattern: now.monotonicNanoseconds &- lastTick.monotonicNanoseconds)
        let wallDelta = Int64((now.wallClock.timeIntervalSince(lastTick.wallClock) * 1e9).rounded())
        if abs(wallDelta - monoDelta) > Self.wallJumpToleranceNanoseconds {
            wallAdjustments += 1
            try? store?.appendAudit(kind: "clock.wall_adjusted", subject: nil, reason: nil,
                                    detail: "delta_ms=\((wallDelta - monoDelta) / 1_000_000)", now: now.wallClock)
        }
        if let u0 = lastTick.uptimeNanoseconds, let u1 = now.uptimeNanoseconds {
            let uptimeDelta = Int64(bitPattern: u1 &- u0)
            if monoDelta - uptimeDelta > Self.wallJumpToleranceNanoseconds {
                sleepIntervals += 1
                try? store?.appendAudit(kind: "clock.sleep_detected", subject: nil, reason: nil,
                                        detail: "slept_ms=\((monoDelta - uptimeDelta) / 1_000_000)", now: now.wallClock)
            }
        }
        lastTick = now
    }

    /// Diagnostic snapshot of in-memory deadlines (tests).
    public var pendingDeadlineCounts: (leases: Int, queue: Int, sessions: Int) {
        lock.withLock { (leaseDeadlines.count, queueDeadlines.count, sessionActivity.count) }
    }
}
