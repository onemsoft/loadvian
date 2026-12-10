import Foundation
import IPCKit
import LeaseKit
import SRMCore

/// In-memory approvals (M4-B, Q-036). A request can come from any session (an agent may ask); only
/// the trusted local surface can decide. Approvals are bound to one operation, one exact target, an
/// exact scope and a monotonic validity; single-use approvals are consumed atomically by the
/// operation they authorize. Nothing is persisted: a daemon restart ends every approval (fail closed,
/// like every other authority, D-051).
///
/// Lock: a leaf lock. Nothing else is called while it is held.
public final class ApprovalBook: @unchecked Sendable {
    public struct Limits: Sendable {
        public var maxPending: Int
        public var maxPendingPerSession: Int
        /// A pending request that nobody decides expires after this time.
        public var pendingTimeoutMilliseconds: Int64
        public var retention: Int

        public init(maxPending: Int = 32, maxPendingPerSession: Int = 4, pendingTimeoutMilliseconds: Int64 = 900_000,
                    retention: Int = 128) {
            self.maxPending = maxPending
            self.maxPendingPerSession = maxPendingPerSession
            self.pendingTimeoutMilliseconds = pendingTimeoutMilliseconds
            self.retention = retention
        }
    }

    public static let prefix = "apr_"

    private let lock = NSLock()
    private let clock: any SRMClock
    public let limits: Limits
    private var records: [String: ApprovalRecord] = [:]
    private var order: [String] = []
    private var deadlines: [String: UInt64] = [:]
    /// Approvals being applied right now (decision in progress): never decided twice.
    private var applying: Set<String> = []
    private var idempotency: [String: String] = [:]

    public init(clock: any SRMClock, limits: Limits = Limits()) {
        self.clock = clock
        self.limits = limits
    }

    // MARK: - Validation

    /// Validates the shape of a request for its operation. Targets are exact (no wildcards).
    public static func validate(_ p: ApprovalRequestParams) throws {
        guard LeaseIdentifiers.isSafeToken(p.requestId) else { throw LeaseFailure(.invalidIdentifier, ["field": "request_id"]) }
        let s = p.scope
        switch p.operation {
        case .activateProduction:
            guard p.target == "production", let scopes = s.scopes, !scopes.isEmpty else {
                throw LeaseFailure(.invalidParams, ["field": "scope.scopes"])
            }
        case .deactivateProduction:
            guard p.target == "production" else { throw LeaseFailure(.invalidParams, ["field": "target"]) }
        case .enrollDevice:
            guard isUDID(p.target) else { throw LeaseFailure(.invalidIdentifier, ["field": "target"]) }
            guard let pool = s.pool, LeaseIdentifiers.isSafeToken(pool) else {
                throw LeaseFailure(.invalidParams, ["field": "scope.pool"])
            }
        case .unenrollDevice, .resolveQuarantine, .bootDevice, .shutdownDevice:
            guard isUDID(p.target) || LeaseIdentifiers.isSafeToken(p.target) else {
                throw LeaseFailure(.invalidIdentifier, ["field": "target"])
            }
        case .authorizeProject:
            guard p.target.hasPrefix("/"), p.target.count <= 1_024,
                  let schemes = s.schemes, !schemes.isEmpty, schemes.count <= 8,
                  schemes.allSatisfy(ExecutionValidation.isSafeName),
                  let configs = s.configurations, !configs.isEmpty, configs.count <= 8,
                  configs.allSatisfy(ExecutionValidation.isSafeName),
                  let actions = s.actions, !actions.isEmpty else {
                throw LeaseFailure(.invalidParams, ["field": "scope"])
            }
        case .admitWorkload:
            guard LeaseIdentifiers.isServerIdentifier(p.target, prefix: WorkloadCoordinator.workloadPrefix) else {
                throw LeaseFailure(.invalidIdentifier, ["field": "target"])
            }
        }
        if let v = p.validityMilliseconds, v < 1_000 || v > p.operation.validityBounds.max {
            throw LeaseFailure(.invalidParams, ["field": "validity_milliseconds"])
        }
    }

    public static func isUDID(_ s: String) -> Bool {
        guard let u = UUID(uuidString: s) else { return false }
        return u.uuidString == s
    }

    // MARK: - Requests and decisions

    /// A session asks for an approval. Creates a pending record; never grants anything.
    public func request(_ p: ApprovalRequestParams, sessionId: String?, requesterKind: String?) throws -> ApprovalRecord {
        try Self.validate(p)
        return try lock.withLock {
            expireLocked()
            if let sessionId, let id = idempotency[sessionId + "|" + p.requestId], let r = records[id] { return r }
            let pending = records.values.filter { $0.state == .pending }
            guard pending.count < limits.maxPending else { throw LeaseFailure(.approvalLimit, ["max": String(limits.maxPending)]) }
            if let sessionId {
                guard pending.filter({ $0.requestedBySession == sessionId }).count < limits.maxPendingPerSession else {
                    throw LeaseFailure(.approvalLimit, ["session_max": String(limits.maxPendingPerSession)])
                }
            }
            let now = clock.now()
            let validity = p.validityMilliseconds ?? p.operation.validityBounds.default
            let record = ApprovalRecord(id: LeaseIdentifiers.generate(prefix: Self.prefix), operation: p.operation,
                                        target: p.target, scope: p.scope, state: .pending, requestedBySession: sessionId,
                                        requesterKind: requesterKind, createdAt: now.wallClock,
                                        validityMilliseconds: validity)
            insertLocked(record)
            deadlines[record.id] = now.monotonicNanoseconds &+ UInt64(limits.pendingTimeoutMilliseconds) &* 1_000_000
            if let sessionId { idempotency[sessionId + "|" + p.requestId] = record.id }
            return record
        }
    }

    /// First step of a decision on the trusted surface: the pending record (or a new one created by
    /// the user) is reserved so it cannot be decided twice. `finish` completes it.
    public func beginDecision(_ p: ApprovalDecideParams) throws -> ApprovalRecord {
        if let r = p.request { try Self.validate(r) }
        return try lock.withLock {
            expireLocked()
            let record: ApprovalRecord
            if let id = p.approvalId {
                guard p.request == nil else { throw LeaseFailure(.invalidParams, ["reason": "approval_id_or_request"]) }
                guard let r = records[id] else { throw LeaseFailure(.approvalNotFound) }
                guard r.state == .pending, !applying.contains(id) else {
                    throw LeaseFailure(.approvalNotGranted, ["state": r.state.rawValue])
                }
                record = r
            } else if let req = p.request {
                let now = clock.now()
                record = ApprovalRecord(id: LeaseIdentifiers.generate(prefix: Self.prefix), operation: req.operation,
                                        target: req.target, scope: req.scope, state: .pending, requestedBySession: nil,
                                        requesterKind: "user", createdAt: now.wallClock,
                                        validityMilliseconds: req.validityMilliseconds ?? req.operation.validityBounds.default)
                insertLocked(record)
            } else {
                throw LeaseFailure(.invalidParams, ["reason": "approval_id_or_request"])
            }
            applying.insert(record.id)
            return record
        }
    }

    /// Completes a decision: `applied` for operations the daemon applied, `granted` (with a monotonic
    /// validity) for operations a later call consumes, `denied`, or `revoked` when application failed.
    @discardableResult
    public func finish(_ id: String, state: ApprovalState, surface: ApprovalSurface, reason: LeaseReasonCode? = nil)
        -> ApprovalRecord? {
        lock.withLock {
            applying.remove(id)
            guard var r = records[id] else { return nil }
            let now = clock.now()
            r.state = state
            r.decidedAt = now.wallClock
            r.surface = surface
            r.reason = reason
            if state == .granted {
                deadlines[id] = now.monotonicNanoseconds &+ UInt64(r.validityMilliseconds) &* 1_000_000
                r.expiresAt = now.wallClock.addingTimeInterval(Double(r.validityMilliseconds) / 1_000)
            } else {
                deadlines[id] = nil
            }
            records[id] = r
            return r
        }
    }

    // MARK: - Use

    /// Consumes a single-use approval for exactly (operation, target) if it is granted, unexpired and
    /// was requested by `sessionId` (or created by the user on the trusted surface).
    public func consume(_ id: String, operation: ApprovalOperation, target: String, sessionId: String?) throws -> ApprovalRecord {
        try lock.withLock {
            expireLocked()
            guard let r = records[id] else { throw LeaseFailure(.approvalNotFound) }
            guard r.operation == operation, r.target == target else {
                throw LeaseFailure(.approvalMismatch, ["operation": r.operation.rawValue])
            }
            if let requester = r.requestedBySession, requester != sessionId {
                throw LeaseFailure(.approvalMismatch, ["field": "session"])
            }
            guard r.state == .granted else { throw LeaseFailure(.approvalNotGranted, ["state": r.state.rawValue]) }
            var used = r
            used.state = .consumed
            used.reason = nil
            records[id] = used
            deadlines[id] = nil
            return used
        }
    }

    /// Standing project authorization covering exactly this request (granted and unexpired).
    public func projectAuthorization(container: String, scheme: String, configuration: String,
                                     action: BuildAction) -> ApprovalRecord? {
        lock.withLock {
            expireLocked()
            return records.values.filter {
                $0.operation == .authorizeProject && $0.state == .granted && $0.target == container
                    && ExecutionValidation.covers($0.scope, scheme: scheme, configuration: configuration, action: action)
            }.sorted { $0.id < $1.id }.first
        }
    }

    /// A granted, unconsumed admission approval for a workload (consumed by the coordinator).
    public func admissionGranted(workloadId: String) -> String? {
        lock.withLock {
            expireLocked()
            return records.values.first { $0.operation == .admitWorkload && $0.target == workloadId && $0.state == .granted }?.id
        }
    }

    public func list(state: ApprovalState?, limit: Int) -> [ApprovalRecord] {
        lock.withLock {
            expireLocked()
            return order.reversed().compactMap { records[$0] }.filter { state == nil || $0.state == state }
                .prefix(max(limit, 1)).map { $0 }
        }
    }

    public func get(_ id: String) -> ApprovalRecord? { lock.withLock { expireLocked(); return records[id] } }

    public func counts() -> (pending: Int, granted: Int) {
        lock.withLock {
            expireLocked()
            return (records.values.filter { $0.state == .pending }.count, records.values.filter { $0.state == .granted }.count)
        }
    }

    /// Ends every open approval (deactivation, shutdown): nothing granted survives.
    public func revokeAll(reason: LeaseReasonCode) {
        lock.withLock {
            for (id, r) in records where !r.state.isFinal && !applying.contains(id) {
                var x = r
                x.state = .revoked
                x.reason = reason
                records[id] = x
                deadlines[id] = nil
            }
        }
    }

    // MARK: - Internals

    private func insertLocked(_ r: ApprovalRecord) {
        records[r.id] = r
        order.append(r.id)
        while order.count > max(limits.retention, limits.maxPending + 8) {
            let old = order.removeFirst()
            if let x = records[old], x.state.isFinal || applying.contains(old) == false && x.state != .pending
                && x.state != .granted {
                records[old] = nil
                deadlines[old] = nil
            } else {
                order.append(old)
                break
            }
        }
        if idempotency.count > 512 { idempotency.removeAll() }
    }

    /// Pending and granted approvals past their monotonic deadline expire (a missing deadline expires).
    private func expireLocked() {
        let mono = clock.now().monotonicNanoseconds
        for (id, r) in records where (r.state == .pending || r.state == .granted) && !applying.contains(id) {
            if let d = deadlines[id], mono < d { continue }
            var x = r
            x.state = .expired
            records[id] = x
            deadlines[id] = nil
        }
    }
}
