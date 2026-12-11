import Foundation
import LeaseKit

/// A synthetic device declared by a test-namespace fixture. Never a real simulator.
public struct FixtureDeviceSpec: Codable, Sendable, Hashable {
    public var id: String
    public var name: String
    public var pool: String
    public var deviceType: String?
    public var runtime: String?

    public init(id: String, name: String, pool: String, deviceType: String? = nil, runtime: String? = nil) {
        self.id = id
        self.name = name
        self.pool = pool
        self.deviceType = deviceType
        self.runtime = runtime
    }
}

public struct AcquireRequest: Sendable, Hashable {
    public var sessionId: String
    public var deviceId: String?
    public var pool: String?
    public var project: String
    public var ttlMilliseconds: Int64
    /// If no device can be granted now, enqueue (FIFO) instead of failing.
    public var wait: Bool
    public var waitMilliseconds: Int64
    /// M4-B: available real devices without fresh idle evidence; never granted (`device_unverified`).
    public var unverified: Set<String>

    public init(sessionId: String, deviceId: String?, pool: String?, project: String, ttlMilliseconds: Int64,
                wait: Bool, waitMilliseconds: Int64, unverified: Set<String> = []) {
        self.unverified = unverified
        self.sessionId = sessionId
        self.deviceId = deviceId
        self.pool = pool
        self.project = project
        self.ttlMilliseconds = ttlMilliseconds
        self.wait = wait
        self.waitMilliseconds = waitMilliseconds
    }
}

public enum AcquireOutcome: Sendable, Hashable {
    case granted(LeaseRecord, FencingToken)
    case queued(QueueRecord)
}

/// Idempotency context of one mutation (F-03, F-15). The store records the response in the same
/// transaction as the mutation and advances the session's request sequence high-water mark.
public struct IdempotencyContext: Sendable, Hashable {
    public var requestId: String
    public var method: String
    public var paramsDigest: String
    public var sequence: Int64

    public init(requestId: String, method: String, paramsDigest: String, sequence: Int64) {
        self.requestId = requestId
        self.method = method
        self.paramsDigest = paramsDigest
        self.sequence = sequence
    }
}

/// Test-only fault injection. Write faults fail the next N write transactions right before COMMIT
/// (the transaction is rolled back); point faults fail at a named step inside a transaction.
public final class StoreFaults: @unchecked Sendable {
    public enum Kind: Sendable { case io, busy }

    private let lock = NSLock()
    private var failWrites: [(Kind, String?)] = []
    private var points: [String: [Kind]] = [:]

    public init() {}

    /// The next `n` write transactions fail with an I/O error (persistence failure).
    public func failNextWrites(_ n: Int) { lock.withLock { failWrites = Array(repeating: (.io, nil), count: n) } }

    /// The next `n` write transactions whose operation name equals `operation` (or any write when
    /// nil) fail with `SQLITE_BUSY` (transient).
    public func failNextWritesBusy(_ n: Int, operation: String? = nil) {
        lock.withLock { failWrites = Array(repeating: (.busy, operation), count: n) }
    }

    /// Fails once at the named step (for example `idempotency.record`).
    public func fail(at point: String, kind: Kind = .io) { lock.withLock { points[point, default: []].append(kind) } }

    func consumeWriteFailure(operation: String = "") -> Kind? {
        lock.withLock {
            guard let first = failWrites.first, first.1 == nil || first.1 == operation else { return nil }
            failWrites.removeFirst()
            return first.0
        }
    }

    func consumePoint(_ point: String) -> Kind? {
        lock.withLock {
            guard var list = points[point], !list.isEmpty else { return nil }
            let k = list.removeFirst()
            points[point] = list
            return k
        }
    }
}

/// One stored cleanup operation (M7-B.1). Raw strings: the store does not depend on the IPC types.
public struct CleanupOperationRow: Sendable, Hashable {
    public var id: String
    public var kind: String
    public var target: String
    public var planId: String
    public var operation: String
    public var state: String
    public var generation: String
    public var appInstanceId: String
    public var ownerPid: Int32?
    public var ownerStartMicroseconds: Int64?
    public var uncertainReason: String?
    public var createdAt: Date
    public var updatedAt: Date
    /// Schema v5 (M7-B.2): identity bound at `begin`; nil for simulators and v4 rows.
    public var identity: Identity?

    public struct Identity: Sendable, Hashable {
        public var rootDevice: UInt64
        public var rootInode: UInt64
        public var targetDevice: UInt64
        public var targetInode: UInt64

        public init(rootDevice: UInt64, rootInode: UInt64, targetDevice: UInt64, targetInode: UInt64) {
            self.rootDevice = rootDevice
            self.rootInode = rootInode
            self.targetDevice = targetDevice
            self.targetInode = targetInode
        }
    }

    public init(id: String, kind: String, target: String, planId: String, operation: String, state: String,
                generation: String, appInstanceId: String, ownerPid: Int32?, ownerStartMicroseconds: Int64?,
                uncertainReason: String?, createdAt: Date, updatedAt: Date, identity: Identity? = nil) {
        self.id = id
        self.kind = kind
        self.target = target
        self.planId = planId
        self.operation = operation
        self.state = state
        self.generation = generation
        self.appInstanceId = appInstanceId
        self.ownerPid = ownerPid
        self.ownerStartMicroseconds = ownerStartMicroseconds
        self.uncertainReason = uncertainReason
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.identity = identity
    }
}
