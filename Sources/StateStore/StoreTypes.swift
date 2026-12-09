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

    public init(sessionId: String, deviceId: String?, pool: String?, project: String, ttlMilliseconds: Int64,
                wait: Bool, waitMilliseconds: Int64) {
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

/// Test-only fault injection: the next N write transactions fail with a simulated I/O error
/// right before COMMIT (the transaction is rolled back).
public final class StoreFaults: @unchecked Sendable {
    private let lock = NSLock()
    private var failWrites = 0

    public init() {}

    public func failNextWrites(_ n: Int) { lock.withLock { failWrites = n } }

    func consumeWriteFailure() -> Bool {
        lock.withLock {
            guard failWrites > 0 else { return false }
            failWrites -= 1
            return true
        }
    }
}
