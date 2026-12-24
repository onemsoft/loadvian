import CryptoKit
import Foundation
import IPCKit
import LeaseKit
import SRMCore
import StateStore

/// The single in-process authority over sessions, leases, queue and reconciliation.
///
/// - Every state change goes through `StateStore` transactions (the database enforces I1 and fencing).
/// - Deadlines (lease TTL/grace, session idle and lifetime, queue wait, reconcile bound) are monotonic
///   and in memory only; persisted wall-clock values are informational. A restart ends all authority.
/// - Phase 04-A (F-01): validity is decided at every operation boundary from the monotonic clock.
///   `tick()` only cleans up: it ends what has expired and retries failed transitions with bounded
///   backoff (F-02). A missing deadline for active authority fails closed.
/// - Phase 04-A (F-10): workload probes run outside the authority lock; results are applied only if
///   the device is still in the same reconciliation episode.
/// - In recovery mode nothing is granted, renewed or released; reads continue.
///
/// Lock order: `LeaseAuthority.lock` → `StateStore.lock`. Nothing else is taken under it.
public final class LeaseAuthority: @unchecked Sendable {
    public struct Recovery: Sendable, Hashable {
        public var reason: LeaseReasonCode
        public var detail: String
    }

    /// How reconciliation probe batches run. Never under the authority lock.
    public enum ProbeExecution: Sendable {
        /// In the calling thread (`tick()`), after the lock is released. Deterministic tests.
        case inline
        /// On a dedicated serial queue; `tick()` never waits for it (daemon).
        case queue(DispatchQueue)
    }

    struct ProbeJob: Sendable {
        var deviceId: String
        var pool: String
        var since: Date
        var fence: Int64
        /// M4-B: re-verification of an `available` real device (grants need fresh idle evidence).
        var verify = false
    }

    let lock = NSLock()
    /// Direct store access is for tests and diagnostics only; daemon code goes through `read`.
    public let store: StateStore?
    let clock: any SRMClock
    public let timing: LeaseTiming
    public let namespaceKind: AuthorityNamespaceKind
    private let probe: any WorkloadProbe
    private let probeExecution: ProbeExecution
    public let instanceId: String
    public let startedAt: MeasurementTimestamp
    public let restart: RestartSummary?
    public let maxSessionsPerPeer: Int
    let legacyAuthorityCheck: (@Sendable () -> String?)?
    /// M7-B.1 (H3): simulator cleanup reservations are checked at every device state transition under this
    /// lock, and created under it (managed/leased/power facts read atomically with the reservation).
    let cleanup: CleanupReservationBook?
    let log: @Sendable (String) -> Void

    private var recoveryState: Recovery?
    var shuttingDown = false
    private var closed = false
    private var leaseDeadlines: [String: UInt64] = [:]
    private var queueDeadlines: [String: UInt64] = [:]
    private var sessionActivity: [String: UInt64] = [:]
    private var sessionCreated: [String: UInt64] = [:]
    private var sessionIdleTimeout: [String: Int64] = [:]
    private var sessionPersistedAt: [String: UInt64] = [:]
    private var sessionPeer: [String: String] = [:]
    private var boundSessions: Set<String> = []
    private var reconcileStarted: [String: UInt64] = [:]
    private var reconcileLastCheck: [String: UInt64] = [:]
    private var probeBatchStarted: UInt64?
    private var staleObservations = 0
    /// Failed deadline transitions: key → (attempts, next retry at monotonic ns).
    private var retries: [String: (attempts: Int, at: UInt64)] = [:]
    private var deadlineFailures = 0
    private var lastDeadlineFailure: LeaseReasonCode?
    private var lastTick: MeasurementTimestamp
    private var wallAdjustments = 0
    private var sleepIntervals = 0
    // M4-B production state (guarded by `lock`).
    var activationState: ProductionActivation = .disabled
    /// M14 (D-278): release gate for optimizing in the default namespace. Fixed after construction.
    let optimizeInDefaultNamespace: Bool
    /// Release gate for deleting build output in the default namespace (D-290). Fixed after construction.
    let cleanupInDefaultNamespace: Bool
    let packageCachesInDefaultNamespace: Set<String>
    /// Last positive idle evidence per available real device (monotonic ns).
    var verifiedIdle: [String: UInt64] = [:]
    var lastVerifyCheck: [String: UInt64] = [:]
    /// In-flight client-executed power operations per device (deadline, session, action).
    var powerInFlight: [String: (deadline: UInt64, sessionId: String, action: DevicePowerAction)] = [:]
    var powerReplies: [String: DevicePowerResult] = [:]

    /// Grants of real devices need idle evidence at most this old.
    static let verificationMaxAgeNanoseconds: UInt64 = 30_000_000_000
    /// Available real devices are re-verified this often.
    static let verifyIntervalNanoseconds: UInt64 = 10_000_000_000
    /// A client-executed boot/shutdown must report within this time (it stays "busy" meanwhile).
    static let powerDeadlineNanoseconds: UInt64 = 180_000_000_000

    /// Persist `last_seen_at` at most this often per session (keeps writes bounded).
    static let touchIntervalNanoseconds: UInt64 = 5_000_000_000
    /// Wall-clock drift against the monotonic clock that counts as an adjustment.
    static let wallJumpToleranceNanoseconds: Int64 = 2_000_000_000
    /// Bounded backoff for failed deadline transitions: 250 ms doubling up to 30 s.
    static let retryBaseNanoseconds: UInt64 = 250_000_000
    static let retryMaxNanoseconds: UInt64 = 30_000_000_000

    public init(store: StateStore?, recovery: Recovery?, clock: any SRMClock, timing: LeaseTiming,
                namespaceKind: AuthorityNamespaceKind, probe: any WorkloadProbe, instanceId: String,
                restart: RestartSummary?, probeExecution: ProbeExecution = .inline, maxSessionsPerPeer: Int = 32,
                legacyAuthorityCheck: (@Sendable () -> String?)? = nil, cleanup: CleanupReservationBook? = nil,
                optimizeInDefaultNamespace: Bool = OptimizationReleaseGate.defaultNamespaceExecution,
                cleanupInDefaultNamespace: Bool = CleanupReleaseGate.defaultNamespaceExecution,
                packageCachesInDefaultNamespace: Set<String> = CleanupReleaseGate.packageCaches,
                log: @escaping @Sendable (String) -> Void = { _ in }) {
        self.optimizeInDefaultNamespace = optimizeInDefaultNamespace
        self.cleanupInDefaultNamespace = cleanupInDefaultNamespace
        self.packageCachesInDefaultNamespace = packageCachesInDefaultNamespace
        self.cleanup = cleanup
        self.legacyAuthorityCheck = legacyAuthorityCheck
        self.store = store
        self.recoveryState = store == nil ? (recovery ?? Recovery(reason: .storeUnavailable, detail: "no store")) : recovery
        self.clock = clock
        self.timing = timing
        self.namespaceKind = namespaceKind
        self.probe = probe
        self.probeExecution = probeExecution
        self.instanceId = instanceId
        self.restart = restart
        self.maxSessionsPerPeer = max(maxSessionsPerPeer, 1)
        self.log = log
        let now = clock.now()
        startedAt = now
        lastTick = now
        if namespaceKind == .default, let store, let a = try? store.activation() { activationState = a }
    }

    /// M5-C (C-2): conservative gate. A pre-rename `srmd` cannot be changed retroactively to refuse
    /// Loadvian, so exclusion is one-sided: while a legacy authority is detected, this authority
    /// refuses activation and every activated-scope mutation (fail closed); observation continues.
    /// Evidence of a running legacy authority (default namespace only); nil when none is detected.
    public func legacyAuthorityEvidence() -> String? {
        namespaceKind == .default ? legacyAuthorityCheck?() : nil
    }

    func requireNoLegacyAuthority() throws {
        if let evidence = legacyAuthorityCheck?() {
            throw LeaseFailure(.legacyAuthorityRunning, ["evidence": evidence])
        }
    }

    public var recovery: Recovery? { lock.withLock { recoveryState } }

    public var clockStatus: ClockStatus {
        let now = clock.now()
        return lock.withLock {
            ClockStatus(wallClock: now.wallClock, monotonicNanoseconds: now.monotonicNanoseconds,
                        wallClockAdjustments: wallAdjustments, sleepIntervalsDetected: sleepIntervals)
        }
    }

    public var health: AuthorityHealth {
        let mono = clock.now().monotonicNanoseconds
        return lock.withLock {
            AuthorityHealth(shuttingDown: shuttingDown, pendingDeadlineRetries: retries.count,
                            deadlineTransitionFailures: deadlineFailures, lastDeadlineFailure: lastDeadlineFailure,
                            probeBatchInFlight: probeBatchStarted != nil,
                            probeBatchAgeMilliseconds: probeBatchStarted.map { Int64((mono &- $0) / 1_000_000) },
                            staleObservationsRejected: staleObservations)
        }
    }

    public var activeSessionCount: Int { lock.withLock { sessionActivity.count } }

    // MARK: - Lifecycle (F-08)

    /// Shutdown has begun: new mutations and new sessions are refused with `shutting_down`, and no
    /// lease or fencing token is issued anymore by any path (C-003: queue promotion after a release,
    /// session end, reconciliation or tick; idle probe results are not applied).
    public func beginShutdown() { lock.withLock { shuttingDown = true } }

    /// Phase 05: the workload coordinator grants nothing once shutdown has begun.
    public var isShuttingDown: Bool { lock.withLock { shuttingDown || closed } }

    /// Stops all store access and closes the store. Later calls get `store_unavailable`; no caller can
    /// reach a closed store through the authority. Records the instance stop first (clean or not).
    public func close(recordStop clean: Bool) {
        lock.withLock {
            guard !closed else { return }
            shuttingDown = true
            closed = true
            if let store {
                if recoveryState == nil {
                    try? store.markInstanceStopped(id: instanceId, clean: clean, now: clock.now().wallClock)
                }
                store.close()
            }
        }
    }

    // MARK: - Error handling

    func requireStore() throws -> StateStore {
        guard !closed, let store else { throw LeaseFailure(.storeUnavailable) }
        return store
    }

    func requireNormalMode() throws {
        if let r = recoveryState { throw LeaseFailure(.recoveryMode, ["reason": r.reason.rawValue]) }
    }

    /// Mutations need normal mode, an open store and no shutdown in progress. In the default
    /// namespace (M4-B) the persisted production activation must include `scope`; nil means the
    /// call only gives authority back (surrender, cancel) and needs no activation.
    func requireMutable(scope: ProductionScope?) throws -> StateStore {
        if shuttingDown { throw LeaseFailure(.shuttingDown) }
        try requireNormalMode()
        if namespaceKind == .default, let scope, !activationState.allows(scope) {
            throw LeaseFailure(.productionNotActivated, ["scope": scope.rawValue])
        }
        if namespaceKind == .default, scope != nil { try requireNoLegacyAuthority() }
        return try requireStore()
    }

    /// Runs a store operation and classifies failures. Persistence failures and violated invariants
    /// switch the authority into recovery mode (grants stop; state is preserved).
    func guarded<T>(_ body: () throws -> T) throws -> T {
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
        if !closed { _ = store?.enterRecovery(reason, detail: detail, now: clock.now().wallClock) }
        // Recovery revokes all authority at every boundary (requireNormalMode), so the deadlines are
        // no longer needed to fail closed.
        leaseDeadlines.removeAll()
        queueDeadlines.removeAll()
        retries.removeAll()
        log("authority entered recovery reason=\(reason.rawValue)")
    }

    /// Enters recovery from outside (for example a failed periodic invariant check).
    public func enterRecovery(_ reason: LeaseReasonCode, detail: String) {
        lock.withLock { enterRecoveryLocked(reason, detail: detail) }
    }

    /// Read-only store access for the router and status (F-08): never reaches a closed store.
    public func read<T>(_ body: (StateStore) throws -> T) throws -> T {
        try lock.withLock {
            let store = try requireStore()
            do {
                return try body(store)
            } catch let f as LeaseFailure {
                throw f
            } catch let e as SQLiteError {
                throw LeaseFailure(e.kind == .busy ? .storeBusy : .internalError)
            } catch {
                throw LeaseFailure(.internalError)
            }
        }
    }

    // MARK: - Deadline failure bookkeeping (F-02)

    private func retryDue(_ key: String, _ mono: UInt64) -> Bool {
        guard let r = retries[key] else { return true }
        return mono >= r.at
    }

    private func noteDeadlineFailureLocked(_ key: String, _ error: any Error, _ mono: UInt64) {
        let code = (error as? LeaseFailure)?.code ?? .internalError
        let attempts = (retries[key]?.attempts ?? 0) + 1
        let delay = min(Self.retryBaseNanoseconds &<< UInt64(min(attempts - 1, 16)), Self.retryMaxNanoseconds)
        retries[key] = (attempts, mono &+ delay)
        deadlineFailures += 1
        lastDeadlineFailure = code
        log("deadline transition failed key=\(key) code=\(code.rawValue) attempt=\(attempts)")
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
        guard params.expectedNamespaceKind == namespaceKind else {
            throw LeaseFailure(.namespaceMismatch, ["actual": namespaceKind.rawValue])
        }
        return try lock.withLock {
            if shuttingDown { throw LeaseFailure(.shuttingDown) }
            let store = try requireStore()
            let key = peer.processKey
            guard sessionPeer.values.filter({ $0 == key }).count < maxSessionsPerPeer else {
                throw LeaseFailure(.peerSessionLimit, ["max": String(maxSessionsPerPeer)])
            }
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
            sessionCreated[session.id] = mono
            sessionPersistedAt[session.id] = mono
            sessionIdleTimeout[session.id] = idle
            sessionPeer[session.id] = key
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
        guard params.expectedNamespaceKind == namespaceKind else {
            throw LeaseFailure(.namespaceMismatch, ["actual": namespaceKind.rawValue])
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
            try requireLiveSessionLocked(session.id, clock.now().monotonicNanoseconds)
            try touchLocked(session.id, force: true)
            return try guarded { try store.session(session.id) } ?? session
        }
    }

    /// Operation-boundary session check (F-01): idle timeout and absolute lifetime are evaluated now,
    /// not when the next tick runs. An expired session is ended here; if ending fails the session
    /// still fails closed and the transition is retried by `tick()`.
    func requireLiveSessionLocked(_ sessionId: String, _ mono: UInt64) throws {
        guard let last = sessionActivity[sessionId] else { throw LeaseFailure(.sessionNotActive) }
        let idle = UInt64(max(sessionIdleTimeout[sessionId] ?? timing.sessionIdleTimeoutMilliseconds, 1)) &* 1_000_000
        if mono >= last &+ idle {
            expireSessionLocked(sessionId, reason: .sessionExpired, mono)
            throw LeaseFailure(.sessionNotActive, ["reason": LeaseReasonCode.sessionExpired.rawValue])
        }
        let lifetime = UInt64(max(timing.maxSessionLifetimeMilliseconds, 1)) &* 1_000_000
        if let created = sessionCreated[sessionId], mono >= created &+ lifetime {
            expireSessionLocked(sessionId, reason: .sessionLifetimeExceeded, mono)
            throw LeaseFailure(.sessionLifetimeExceeded)
        }
    }

    private func sessionDue(_ sessionId: String, _ mono: UInt64) -> LeaseReasonCode? {
        guard let last = sessionActivity[sessionId] else { return nil }
        let idle = UInt64(max(sessionIdleTimeout[sessionId] ?? timing.sessionIdleTimeoutMilliseconds, 1)) &* 1_000_000
        if mono >= last &+ idle { return .sessionExpired }
        let lifetime = UInt64(max(timing.maxSessionLifetimeMilliseconds, 1)) &* 1_000_000
        if let created = sessionCreated[sessionId], mono >= created &+ lifetime { return .sessionLifetimeExceeded }
        return nil
    }

    private func expireSessionLocked(_ sessionId: String, reason: LeaseReasonCode, _ mono: UInt64) {
        let key = "session:" + sessionId
        do {
            try endSessionLocked(sessionId, state: .expired, reason: reason)
            retries[key] = nil
        } catch {
            noteDeadlineFailureLocked(key, error, mono)
        }
    }

    func touchLocked(_ sessionId: String, force: Bool) throws {
        let mono = clock.now().monotonicNanoseconds
        sessionActivity[sessionId] = mono
        let last = sessionPersistedAt[sessionId] ?? 0
        if force || mono &- last >= Self.touchIntervalNanoseconds, let store, !closed {
            try guarded { try store.touchSession(sessionId, now: clock.now().wallClock) }
            sessionPersistedAt[sessionId] = mono
        }
    }

    /// Any authenticated request counts as activity, but only for a session that is still live:
    /// activity never revives an expired session.
    public func noteActivity(sessionId: String) {
        lock.withLock {
            guard sessionActivity[sessionId] != nil, sessionDue(sessionId, clock.now().monotonicNanoseconds) == nil
            else { return }
            try? touchLocked(sessionId, force: false)
        }
    }

    public func heartbeat(sessionId: String) throws -> SessionRecord {
        try lock.withLock {
            let store = try requireStore()
            try requireLiveSessionLocked(sessionId, clock.now().monotonicNanoseconds)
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
    /// to reconciliation). An unbound session stays until its idle timeout or lifetime.
    public func connectionClosed(sessionId: String) {
        lock.withLock {
            guard boundSessions.contains(sessionId), !closed else { return }
            do {
                try endSessionLocked(sessionId, state: .holderLost, reason: .holderLost)
            } catch {
                // Fail closed: mark it due now so tick retries; boundary checks refuse it meanwhile.
                sessionActivity[sessionId] = 0
                sessionIdleTimeout[sessionId] = 1
                noteDeadlineFailureLocked("session:" + sessionId, error, clock.now().monotonicNanoseconds)
            }
        }
    }

    public func isSessionActive(_ sessionId: String) -> Bool {
        lock.withLock {
            sessionActivity[sessionId] != nil && sessionDue(sessionId, clock.now().monotonicNanoseconds) == nil
        }
    }

    /// Ends a session in the store first; in-memory state is dropped only after the commit (F-02).
    private func endSessionLocked(_ sessionId: String, state: SessionState, reason: LeaseReasonCode) throws {
        let store = try requireStore()
        let leases = try guarded { try store.leases(state: .active, sessionId: sessionId, limit: 64) }
        if recoveryState == nil {
            let result = try guarded { try store.endSession(sessionId, state: state, reason: reason, now: clock.now().wallClock) }
            for pool in result.affectedPools { grantQueuedLocked(pool: pool) }
        }
        for l in leases {
            leaseDeadlines[l.id] = nil
            retries["lease:" + l.id] = nil
        }
        sessionActivity[sessionId] = nil
        sessionCreated[sessionId] = nil
        sessionPersistedAt[sessionId] = nil
        sessionIdleTimeout[sessionId] = nil
        sessionPeer[sessionId] = nil
        boundSessions.remove(sessionId)
    }

    // MARK: - Lease phase (F-01)

    /// A deadline of 0 marks active authority whose deadline was missing: expired (fail closed).
    private func leasePhase(_ deadline: UInt64?, _ mono: UInt64) -> LeasePhase {
        guard let deadline, deadline > 0 else { return .expired }
        return timing.phase(now: mono, deadline: deadline)
    }

    func viewLocked(_ lease: LeaseRecord, _ mono: UInt64) -> LeaseAuthorityView {
        guard lease.state == .active else { return LeaseAuthorityView(phase: .ended) }
        let deadline = leaseDeadlines[lease.id]
        let phase = leasePhase(deadline, mono)
        guard let deadline, deadline > 0 else { return LeaseAuthorityView(phase: phase) }
        let grace = UInt64(max(timing.graceMilliseconds, 0)) &* 1_000_000
        let ttlLeft = mono < deadline ? Int64((deadline - mono) / 1_000_000) : 0
        let graceEnd = deadline &+ grace
        let graceLeft = mono < graceEnd ? Int64((graceEnd - mono) / 1_000_000) : 0
        return LeaseAuthorityView(phase: phase, ttlRemainingMilliseconds: ttlLeft,
                                  graceRemainingMilliseconds: phase == .active ? Int64(grace / 1_000_000) : graceLeft)
    }

    /// Ends an expired lease now. On failure the deadline stays and the transition is retried (F-02).
    @discardableResult
    private func expireLeaseLocked(_ leaseId: String, _ mono: UInt64) -> String? {
        let key = "lease:" + leaseId
        guard let store = try? requireStore() else { return nil }
        do {
            let ended = try guarded { try store.endLease(leaseId, reason: .leaseExpired, now: clock.now().wallClock) }
            leaseDeadlines[leaseId] = nil
            retries[key] = nil
            guard let ended else { return nil }
            return try? store.device(ended.deviceId)?.pool
        } catch {
            if recoveryState == nil { noteDeadlineFailureLocked(key, error, mono) }
            return nil
        }
    }

    /// Fails closed for an active lease that is expired or has no deadline: ends it (best effort,
    /// retried by tick on failure) and throws the matching code.
    private func refuseExpiredLocked(_ lease: LeaseRecord, _ mono: UInt64) throws -> Never {
        let missing = leaseDeadlines[lease.id] == nil
        if missing { leaseDeadlines[lease.id] = 0 } // keep a record so tick retries the transition
        if let pool = expireLeaseLocked(lease.id, mono) { grantQueuedLocked(pool: pool) }
        throw LeaseFailure(missing ? .leaseDeadlineMissing : .leaseExpired, ["lease_id": lease.id])
    }

    // MARK: - Idempotency (F-03, F-04, F-15)

    private func replayEntry<R: Codable>(_ store: StateStore, _ sessionId: String, _ requestId: String,
                                         _ method: IPCMethod, digest: String, as _: R.Type) throws -> R? {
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

    static func encodeResponse<R: Encodable>(_ value: R) throws -> String {
        let data = try SRMJSON.encoder(pretty: false).encode(value)
        return String(decoding: data, as: UTF8.self)
    }

    static func paramsDigest<P: Encodable>(_ params: P) -> String {
        let data = (try? SRMJSON.encoder(pretty: false).encode(params)) ?? Data()
        return digest(String(decoding: data, as: UTF8.self))
    }

    private func validateCommon(requestId: String, sequence: Int64, project: String? = nil) throws {
        guard LeaseIdentifiers.isSafeToken(requestId) else { throw LeaseFailure(.invalidIdentifier, ["field": "request_id"]) }
        guard sequence >= 1 else { throw LeaseFailure(.invalidParams, ["field": "sequence"]) }
        if let project, !LeaseIdentifiers.isSafeToken(project) {
            throw LeaseFailure(.invalidIdentifier, ["field": "project"])
        }
    }

    /// Current lease plus present authority for a replayed response. The historical fence is
    /// returned only while the lease can still be renewed by this session (F-04).
    private func presentLocked(_ store: StateStore, leaseId: String, fence: FencingToken?, sessionId: String,
                               _ mono: UInt64) -> (LeaseRecord?, FencingToken?, LeaseAuthorityView?) {
        guard let lease = try? store.lease(leaseId) else { return (nil, nil, LeaseAuthorityView(phase: .ended)) }
        let view = viewLocked(lease, mono)
        let usable = lease.sessionId == sessionId && view.phase.allowsRenewal
        return (lease, usable ? fence : nil, view)
    }

    // MARK: - Leases

    public func acquire(sessionId: String, _ params: AcquireParams) throws -> LeaseGrantResult {
        try validateCommon(requestId: params.requestId, sequence: params.sequence, project: params.project)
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
            let store = try requireMutable(scope: .simulators)
            let mono = clock.now().monotonicNanoseconds
            try requireLiveSessionLocked(sessionId, mono)
            if var replayed = try replayEntry(store, sessionId, params.requestId, .leaseAcquire, digest: digest,
                                              as: LeaseGrantResult.self) {
                replayed.replayed = true
                if let leaseId = replayed.lease?.id {
                    let (lease, fence, view) = presentLocked(store, leaseId: leaseId, fence: replayed.fence,
                                                             sessionId: sessionId, mono)
                    replayed.lease = lease ?? replayed.lease
                    replayed.fence = fence
                    replayed.current = view
                }
                if let q = replayed.queue, let current = try? store.queueRequest(q.id) { replayed.queue = current }
                return replayed
            }
            let ctx = IdempotencyContext(requestId: params.requestId, method: IPCMethod.leaseAcquire.rawValue,
                                         paramsDigest: digest, sequence: params.sequence)
            let fresh = LeaseAuthorityView(phase: .active, ttlRemainingMilliseconds: ttl,
                                           graceRemainingMilliseconds: max(timing.graceMilliseconds, 0))
            if let d = params.deviceId, let held = cleanup?.deviceFailure(d) { throw held }
            let outcome = try guarded {
                try store.acquire(AcquireRequest(sessionId: sessionId, deviceId: params.deviceId, pool: params.pool,
                                                 project: params.project, ttlMilliseconds: ttl, wait: params.wait ?? false,
                                                 waitMilliseconds: wait, unverified: excludedLocked(store, mono)),
                                  idempotency: ctx, encode: { try Self.encodeResponse(Self.grantResult($0, fresh)) },
                                  now: clock.now().wallClock)
            }
            switch outcome {
            case .granted(let lease, _):
                leaseDeadlines[lease.id] = mono &+ UInt64(ttl) &* 1_000_000
                verifiedIdle[lease.deviceId] = nil
            case .queued(let q):
                if queueDeadlines[q.id] == nil { queueDeadlines[q.id] = mono &+ UInt64(wait) &* 1_000_000 }
            }
            try touchLocked(sessionId, force: false)
            return Self.grantResult(outcome, fresh)
        }
    }

    static func grantResult(_ outcome: AcquireOutcome, _ fresh: LeaseAuthorityView) -> LeaseGrantResult {
        switch outcome {
        case .granted(let lease, let token):
            LeaseGrantResult(status: .granted, lease: lease, fence: token, queue: nil, replayed: false, current: fresh)
        case .queued(let q):
            LeaseGrantResult(status: .queued, lease: nil, fence: nil, queue: q, replayed: false, current: nil)
        }
    }

    public func renew(sessionId: String, _ params: LeaseFenceParams) throws -> LeaseResult {
        try validateCommon(requestId: params.requestId, sequence: params.sequence)
        let ttl = try timing.resolveTTL(params.ttlMilliseconds).get()
        return try leaseMutation(sessionId: sessionId, params, method: .leaseRenew) { store, lease, ctx, mono in
            if let held = self.cleanup?.deviceFailure(lease.deviceId, whenUnavailable: false) { throw held }
            let fresh = LeaseAuthorityView(phase: .active, ttlRemainingMilliseconds: ttl,
                                           graceRemainingMilliseconds: max(self.timing.graceMilliseconds, 0))
            let renewed = try self.guarded {
                try store.renew(sessionId: sessionId, leaseId: lease.id, token: params.fence, ttlMilliseconds: ttl,
                                idempotency: ctx,
                                encode: { try Self.encodeResponse(LeaseResult(lease: $0, fence: params.fence, replayed: false,
                                                                          current: fresh)) },
                                now: self.clock.now().wallClock)
            }
            self.leaseDeadlines[renewed.id] = mono &+ UInt64(ttl) &* 1_000_000
            self.retries["lease:" + renewed.id] = nil
            return LeaseResult(lease: renewed, fence: params.fence, replayed: false, current: fresh)
        }
    }

    /// Explicit surrender. Allowed in the active and grace phases; non-authorizing.
    public func release(sessionId: String, _ params: LeaseFenceParams) throws -> LeaseResult {
        try validateCommon(requestId: params.requestId, sequence: params.sequence)
        return try leaseMutation(sessionId: sessionId, params, method: .leaseRelease) { store, lease, ctx, _ in
            let ended = LeaseAuthorityView(phase: .ended)
            let released = try self.guarded {
                try store.release(sessionId: sessionId, leaseId: lease.id, token: params.fence, idempotency: ctx,
                                  encode: { try Self.encodeResponse(LeaseResult(lease: $0, fence: nil, replayed: false,
                                                                            current: ended)) },
                                  now: self.clock.now().wallClock)
            }
            self.leaseDeadlines[released.id] = nil
            self.retries["lease:" + released.id] = nil
            if let pool = try? store.device(released.deviceId)?.pool { self.grantQueuedLocked(pool: pool) }
            return LeaseResult(lease: released, fence: nil, replayed: false, current: ended)
        }
    }

    /// Shared boundary for renew/release: session live → replay → lease phase → mutation.
    private func leaseMutation(sessionId: String, _ params: LeaseFenceParams, method: IPCMethod,
                               _ apply: (StateStore, LeaseRecord, IdempotencyContext, UInt64) throws -> LeaseResult)
        throws -> LeaseResult {
        guard LeaseIdentifiers.isServerIdentifier(params.leaseId, prefix: LeaseIdentifiers.leasePrefix) else {
            throw LeaseFailure(.invalidIdentifier, ["field": "lease_id"])
        }
        let digest = Self.paramsDigest(params)
        return try lock.withLock {
            let store = try requireMutable(scope: method == .leaseRelease ? nil : .simulators)
            let mono = clock.now().monotonicNanoseconds
            try requireLiveSessionLocked(sessionId, mono)
            if var replayed = try replayEntry(store, sessionId, params.requestId, method, digest: digest,
                                              as: LeaseResult.self) {
                let (lease, fence, view) = presentLocked(store, leaseId: replayed.lease.id, fence: replayed.fence,
                                                         sessionId: sessionId, mono)
                replayed.replayed = true
                replayed.lease = lease ?? replayed.lease
                replayed.fence = fence
                replayed.current = view ?? LeaseAuthorityView(phase: .ended)
                return replayed
            }
            guard let lease = try guarded({ try store.lease(params.leaseId) }) else { throw LeaseFailure(.leaseNotFound) }
            guard lease.sessionId == sessionId else { throw LeaseFailure(.leaseSessionMismatch, ["lease_id": lease.id]) }
            if lease.state == .active, !viewLocked(lease, mono).phase.allowsRenewal {
                try refuseExpiredLocked(lease, mono)
            }
            let ctx = IdempotencyContext(requestId: params.requestId, method: method.rawValue, paramsDigest: digest,
                                         sequence: params.sequence)
            let result = try apply(store, lease, ctx, mono)
            try touchLocked(sessionId, force: false)
            return result
        }
    }

    /// Operation-boundary authorization check for managed work (F-01). Fence, lease and session
    /// identity are verified; only the active phase authorizes. An expired lease is ended here.
    public func validate(sessionId: String, _ params: LeaseValidateParams) throws -> LeaseValidateResult {
        guard LeaseIdentifiers.isServerIdentifier(params.leaseId, prefix: LeaseIdentifiers.leasePrefix) else {
            throw LeaseFailure(.invalidIdentifier, ["field": "lease_id"])
        }
        return try lock.withLock {
            try requireNormalMode()
            let store = try requireStore()
            let mono = clock.now().monotonicNanoseconds
            try requireLiveSessionLocked(sessionId, mono)
            let lease = try guarded {
                try store.validateLease(sessionId: sessionId, leaseId: params.leaseId, token: params.fence)
            }
            let view = viewLocked(lease, mono)
            if view.phase == .expired { try refuseExpiredLocked(lease, mono) }
            return LeaseValidateResult(lease: lease, current: view)
        }
    }

    public func queueStatus(sessionId: String, queueId: String) throws -> QueueResult {
        guard LeaseIdentifiers.isServerIdentifier(queueId, prefix: LeaseIdentifiers.queuePrefix) else {
            throw LeaseFailure(.invalidIdentifier, ["field": "queue_id"])
        }
        return try lock.withLock {
            let store = try requireStore()
            let mono = clock.now().monotonicNanoseconds
            try requireLiveSessionLocked(sessionId, mono)
            if let deadline = queueDeadlines[queueId], mono >= deadline { expireQueueLocked(queueId, mono) }
            guard var q = try guarded({ try store.queueRequest(queueId) }), q.sessionId == sessionId else {
                throw LeaseFailure(.queueNotFound)
            }
            if q.state == .waiting, queueDeadlines[queueId] == nil, recoveryState == nil {
                // No deadline for a waiting request: fail closed (expire it).
                queueDeadlines[queueId] = 0
                expireQueueLocked(queueId, mono)
                q = try guarded({ try store.queueRequest(queueId) }) ?? q
            }
            var lease: LeaseRecord?
            var fence: FencingToken?
            if q.state == .granted, let leaseId = q.leaseId, let l = try guarded({ try store.lease(leaseId) }) {
                lease = l
                if viewLocked(l, mono).phase.allowsRenewal, let auth = try? store.authority() {
                    fence = FencingToken(namespaceId: auth.namespaceId, authorityInstanceId: l.authorityInstanceId,
                                         epoch: l.epoch, deviceId: l.deviceId, generation: l.fence)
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
            let store = try requireMutable(scope: nil)
            try requireLiveSessionLocked(sessionId, clock.now().monotonicNanoseconds)
            let q = try guarded {
                try store.endQueueRequest(queueId, sessionId: sessionId, state: .cancelled, reason: .queueCancelled,
                                          now: clock.now().wallClock)
            }
            queueDeadlines[queueId] = nil
            retries["queue:" + queueId] = nil
            return QueueResult(queue: q, lease: nil, fence: nil, position: nil)
        }
    }

    private func expireQueueLocked(_ queueId: String, _ mono: UInt64) {
        let key = "queue:" + queueId
        guard let store = try? requireStore() else { return }
        do {
            _ = try guarded { try store.endQueueRequest(queueId, sessionId: nil, state: .expired, reason: .queueWaitExpired,
                                                        now: clock.now().wallClock) }
            queueDeadlines[queueId] = nil
            retries[key] = nil
        } catch let f as LeaseFailure where f.code == .queueNotWaiting || f.code == .queueNotFound {
            queueDeadlines[queueId] = nil // already granted, cancelled or expired: nothing left to do
            retries[key] = nil
        } catch {
            if recoveryState == nil { noteDeadlineFailureLocked(key, error, mono) }
        }
    }

    public func resolveQuarantine(deviceId: String) throws -> ManagedDevice {
        guard LeaseIdentifiers.isSafeToken(deviceId) else { throw LeaseFailure(.invalidIdentifier, ["field": "device_id"]) }
        return try lock.withLock {
            guard namespaceKind == .test else { throw LeaseFailure(.notTestNamespace) }
            if let held = cleanup?.deviceFailure(deviceId) { throw held }
            let store = try requireMutable(scope: nil)
            let device = try guarded { try store.resolveQuarantineForTest(deviceId: deviceId, now: clock.now().wallClock) }
            clearReconcile(device.id)
            grantQueuedLocked(pool: device.pool)
            return device
        }
    }

    // MARK: - Reads

    public func poolDevices() throws -> ([PoolRecord], [PoolDeviceView]) {
        try lock.withLock {
            let store = try requireStore()
            let recovery = recoveryState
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

    /// Cleanup only (validity is decided at operation boundaries): ends expired leases, sessions and
    /// queue waits (retrying failed transitions with bounded backoff), runs one bounded batch of
    /// workload probes outside the lock, and grants queued requests. Deterministic with `ManualClock`.
    public func tick() {
        let jobs: [ProbeJob] = lock.withLock {
            let now = clock.now()
            detectClockAnomaliesLocked(now)
            guard recoveryState == nil, !closed, store != nil else { return [] }
            let mono = now.monotonicNanoseconds
            var pools: Set<String> = []
            // 1. Lease expiry (TTL + grace), including deadlines kept after a failed transition.
            for (leaseId, deadline) in leaseDeadlines.sorted(by: { $0.key < $1.key })
            where leasePhase(deadline, mono) == .expired && retryDue("lease:" + leaseId, mono) {
                if let pool = expireLeaseLocked(leaseId, mono) { pools.insert(pool) }
                if recoveryState != nil { return [] }
            }
            // 2. Idle and over-lifetime sessions.
            for sessionId in sessionActivity.keys.sorted() {
                guard let reason = sessionDue(sessionId, mono), retryDue("session:" + sessionId, mono) else { continue }
                expireSessionLocked(sessionId, reason: reason, mono)
                if recoveryState != nil { return [] }
            }
            // 3. Queue wait expiry.
            for (queueId, deadline) in queueDeadlines.sorted(by: { $0.key < $1.key })
            where mono >= deadline && retryDue("queue:" + queueId, mono) {
                expireQueueLocked(queueId, mono)
                if recoveryState != nil { return [] }
            }
            // 4. FIFO grants for pools that may have capacity now.
            if let all = try? store?.pools() {
                for p in all where p.waitingCount > 0 && p.availableCount > 0 { pools.insert(p.name) }
            }
            for pool in pools.sorted() { grantQueuedLocked(pool: pool) }
            // 5. Reconciliation: collect one probe batch (none while a batch is still running).
            return collectProbeJobsLocked(mono)
        }
        guard !jobs.isEmpty else { return }
        switch probeExecution {
        case .inline:
            runProbes(jobs)
        case .queue(let q):
            q.async { [self] in runProbes(jobs) }
        }
    }

    private func collectProbeJobsLocked(_ mono: UInt64) -> [ProbeJob] {
        guard let store else { return [] }
        let batchInFlight = probeBatchStarted != nil
        let reconciling = (try? guarded { try store.devices(in: .reconciling) }) ?? []
        let interval = UInt64(max(timing.reconcileIntervalMilliseconds, 0)) &* 1_000_000
        let bound = UInt64(max(timing.reconcileBoundMilliseconds, 0)) &* 1_000_000
        let wall = clock.now().wallClock
        var jobs: [ProbeJob] = []
        for device in reconciling {
            let started = reconcileStarted[device.id] ?? mono
            reconcileStarted[device.id] = started
            // The bound applies even if no observation ever completes (hung probe): quarantine.
            if mono &- started >= bound, bound > 0 {
                quarantineReconcilingLocked(store, device.id, .reconcileTimeout, wall)
                continue
            }
            // No overlapping probes: while a batch runs, only the bound is enforced.
            if batchInFlight { continue }
            if let last = reconcileLastCheck[device.id], mono &- last < interval { continue }
            reconcileLastCheck[device.id] = mono
            jobs.append(ProbeJob(deviceId: device.id, pool: device.pool, since: device.availabilitySince,
                                 fence: device.fenceGeneration))
        }
        // M4-B: available real devices are re-verified so that grants rest on fresh idle evidence.
        if namespaceKind == .default, !batchInFlight,
           let available = try? guarded({ try store.devices(in: .available) }) {
            for device in available where device.ownership == .userEnrolled {
                if let last = lastVerifyCheck[device.id], mono &- last < Self.verifyIntervalNanoseconds { continue }
                lastVerifyCheck[device.id] = mono
                jobs.append(ProbeJob(deviceId: device.id, pool: device.pool, since: device.availabilitySince,
                                     fence: device.fenceGeneration, verify: true))
            }
        }
        if !jobs.isEmpty { probeBatchStarted = mono }
        return jobs
    }

    /// Runs the probes with no lock held, then applies the results under the lock.
    private func runProbes(_ jobs: [ProbeJob]) {
        let observations = jobs.map { probe.observe(deviceId: $0.deviceId) }
        applyObservations(jobs, observations)
    }

    private func applyObservations(_ jobs: [ProbeJob], _ observations: [WorkloadObservation]) {
        lock.withLock {
            probeBatchStarted = nil
            guard recoveryState == nil, !closed, let store else { return }
            let wall = clock.now().wallClock
            let mono = clock.now().monotonicNanoseconds
            var pools: Set<String> = []
            for (job, observation) in zip(jobs, observations) {
                if job.verify {
                    // Re-verification of an available real device: evidence only, never a transition.
                    if observation == .idle, let d = try? store.device(job.deviceId), d.availability == .available,
                       d.fenceGeneration == job.fence {
                        verifiedIdle[job.deviceId] = mono
                        pools.insert(d.pool)
                    } else {
                        verifiedIdle[job.deviceId] = nil
                    }
                    continue
                }
                // Apply only to the same reconciliation episode (state, since, fence unchanged).
                guard let device = try? store.device(job.deviceId), device.availability == .reconciling,
                      device.availabilitySince == job.since, device.fenceGeneration == job.fence else {
                    staleObservations += 1
                    continue
                }
                switch observation {
                case .idle where shuttingDown:
                    // C-003: a delayed probe result never returns capacity while draining. The device
                    // stays `reconciling` (never granted) and is reconciled again after restart.
                    staleObservations += 1
                    continue
                case .idle:
                    if (try? guarded({ try store.transition(deviceId: device.id, from: .reconciling, to: .available,
                                                            reason: .reconcileIdleConfirmed, now: wall) })) == true {
                        pools.insert(device.pool)
                        if device.ownership == .userEnrolled { verifiedIdle[device.id] = mono }
                    }
                    clearReconcile(device.id)
                case .unknown:
                    // Missing attribution is not inactivity (S-01): quarantine, never release.
                    quarantineReconcilingLocked(store, device.id, .workloadUnknown, wall)
                case .busy:
                    let started = reconcileStarted[device.id] ?? mono
                    let bound = UInt64(max(timing.reconcileBoundMilliseconds, 0)) &* 1_000_000
                    if mono &- started >= bound {
                        quarantineReconcilingLocked(store, device.id, .reconcileTimeout, wall)
                    } else {
                        try? store.recordReconcileAttempt(deviceId: device.id, observation: .busy, now: wall)
                    }
                }
                if recoveryState != nil { return }
            }
            for pool in pools.sorted() { grantQueuedLocked(pool: pool) }
        }
    }

    /// Moves a reconciling device to quarantine. A failed transition is counted and logged, never
    /// swallowed, and the reconcile timer is kept so the bound fires again on the next tick; meanwhile the
    /// device stays `reconciling`, which is never granted (fail closed).
    private func quarantineReconcilingLocked(_ store: StateStore, _ deviceId: String, _ reason: LeaseReasonCode,
                                             _ wall: Date) {
        do {
            _ = try guarded { try store.transition(deviceId: deviceId, from: .reconciling, to: .quarantined,
                                                   reason: reason, now: wall) }
            clearReconcile(deviceId)
        } catch {
            deadlineFailures += 1
            lastDeadlineFailure = (error as? LeaseFailure)?.code ?? .internalError
            log("quarantine transition failed device=\(deviceId) code=\(lastDeadlineFailure?.rawValue ?? "unknown")")
        }
    }

    func clearReconcile(_ deviceId: String) {
        reconcileStarted[deviceId] = nil
        reconcileLastCheck[deviceId] = nil
    }

    /// Queue promotion (C-001, C-003). Authorization is decided for the exact request the store selects
    /// as FIFO head, inside the grant transaction (`queueGrantDecisionLocked`); it does not depend on a
    /// bounded pre-scan or on `tick()`. Nothing is granted once shutdown has begun.
    func grantQueuedLocked(pool: String) {
        guard recoveryState == nil, !closed, !shuttingDown, let store else { return }
        // M5-C: no grant from the queue while a legacy authority runs; requests keep waiting and expire normally.
        if namespaceKind == .default, legacyAuthorityCheck?() != nil { return }
        for _ in 0..<64 {
            var ended: [String] = []
            let result = try? guarded {
                try store.grantNextQueued(pool: pool, now: clock.now().wallClock,
                                          excluding: excludedLocked(store, clock.now().monotonicNanoseconds)) { head in
                    let decision = self.queueGrantDecisionLocked(head)
                    if case .end = decision { ended.append(head.id) }
                    return decision
                }
            }
            // Ended requests commit only with the transaction; after a rollback they stay waiting with
            // their deadlines and are refused again at the next grant boundary.
            for id in ended {
                if let state = (try? store.queueRequest(id))?.state, state != .waiting {
                    queueDeadlines[id] = nil
                    retries["queue:" + id] = nil
                }
            }
            guard let granted = result else { return }
            let (queue, lease, _) = granted
            verifiedIdle[lease.deviceId] = nil
            queueDeadlines[queue.id] = nil
            leaseDeadlines[lease.id] = clock.now().monotonicNanoseconds &+ UInt64(lease.ttlMilliseconds) &* 1_000_000
        }
    }

    /// Grant-boundary check for one selected queue request, evaluated now from the monotonic clock:
    /// shutdown stops all grants; a missing or passed wait deadline, or a session that is unknown to
    /// this authority, idle-expired or past its lifetime, ends the request without a lease or fence.
    /// Called under the authority lock (from inside the store transaction); takes no lock itself.
    private func queueGrantDecisionLocked(_ head: QueueRecord) -> QueueGrantDecision {
        if shuttingDown || closed || recoveryState != nil { return .stop }
        let mono = clock.now().monotonicNanoseconds
        guard let deadline = queueDeadlines[head.id], deadline > 0 else {
            return .end(.expired, .queueWaitExpired)
        }
        if mono >= deadline { return .end(.expired, .queueWaitExpired) }
        guard sessionActivity[head.sessionId] != nil else { return .end(.cancelled, .sessionNotActive) }
        if let reason = sessionDue(head.sessionId, mono) { return .end(.cancelled, reason) }
        return .grant
    }

    private func detectClockAnomaliesLocked(_ now: MeasurementTimestamp) {
        let monoDelta = Int64(bitPattern: now.monotonicNanoseconds &- lastTick.monotonicNanoseconds)
        let wallDelta = Int64((now.wallClock.timeIntervalSince(lastTick.wallClock) * 1e9).rounded())
        if abs(wallDelta - monoDelta) > Self.wallJumpToleranceNanoseconds {
            wallAdjustments += 1
            if !closed {
                try? store?.appendAudit(kind: "clock.wall_adjusted", subject: nil, reason: nil,
                                        detail: "delta_ms=\((wallDelta - monoDelta) / 1_000_000)", now: now.wallClock)
            }
        }
        if let u0 = lastTick.uptimeNanoseconds, let u1 = now.uptimeNanoseconds {
            let uptimeDelta = Int64(bitPattern: u1 &- u0)
            if monoDelta - uptimeDelta > Self.wallJumpToleranceNanoseconds {
                sleepIntervals += 1
                if !closed {
                    try? store?.appendAudit(kind: "clock.sleep_detected", subject: nil, reason: nil,
                                            detail: "slept_ms=\((monoDelta - uptimeDelta) / 1_000_000)", now: now.wallClock)
                }
            }
        }
        lastTick = now
    }

    /// Diagnostic snapshot of in-memory deadlines (tests).
    public var pendingDeadlineCounts: (leases: Int, queue: Int, sessions: Int) {
        lock.withLock { (leaseDeadlines.count, queueDeadlines.count, sessionActivity.count) }
    }

    /// Test hook: forgets a lease deadline to exercise the fail-closed path.
    func forgetDeadlineForTesting(leaseId: String) { lock.withLock { leaseDeadlines[leaseId] = nil } }

    /// Test hook: forgets a queue wait deadline to exercise the fail-closed grant boundary (C-001).
    func forgetQueueDeadlineForTesting(queueId: String) { lock.withLock { queueDeadlines[queueId] = nil } }
}
