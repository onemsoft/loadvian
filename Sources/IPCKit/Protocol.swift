import Foundation
import LeaseKit
import SRMCore

/// Versioned local IPC contract. One Unix domain socket, length-prefixed JSON frames: a 4-byte
/// big-endian unsigned payload length followed by one UTF-8 JSON object.
/// Version 2 (Phase 04-A) changes the fencing token (authority instance id), requires mutation
/// sequence numbers and namespace expectations, and adds `lease.validate`. Version 1 is refused:
/// no released client speaks it. Version 3 (Phase 05, D-078) is additive: it adds the policy and
/// workload methods, which require `v: 3`; every v2 method keeps its v2 semantics for v2 and v3.
/// Version 4 (M4-B) is additive: production activation, approvals, device power and workload
/// attachment require `v: 4`; earlier methods keep their semantics.
/// Version 5 (M7-B, lifecycle M7-B.1) is additive: the cleanup reservation lifecycle (reserve, begin,
/// finish, reconcile, release, list; trusted app surface only) requires `v: 5`. Error codes introduced
/// by v5 are mapped to a retryable `server_busy` for older requests (`IPCErrorBody.compatible`).
/// Version 6 (M8-F.2A, D-205) is additive: AI storage history and the AI project registry (save, list,
/// reset, register, unregister; Loadvian's own app and `loadvian storage` CLI only) require `v: 6`. They
/// introduce no reason code: refusals use `invalid_params` with a `reason` argument, `untrusted_approval_surface`,
/// `recovery_mode` and `store_unavailable`, which every supported client already decodes.
/// Version 7 (M9, D-216) is additive: simulator optimization holds (reserve, begin, finish, reconcile, list;
/// Loadvian's own app and the interactive `loadvian optimize` CLI only) require `v: 7`. No new reason code:
/// participating work on a held simulator gets the existing retryable `device_busy` with a `reason` argument.
/// Version 8 (M12, D-269) is additive: `ai_history.summary` requires `v: 8`. It is read-only, returns totals without
/// paths or saved payloads, and is the only AI history method that `loadvian mcp` may call.
public enum IPCProtocol {
    public static let version = 8
    public static let minimumSupportedVersion = 2
    public static let maximumSupportedVersion = 8
    public static let headerBytes = 4
    /// Requests are small (identifiers and numbers), except `ai_history.save`: up to three family snapshots
    /// of at most 64 KiB each, sent as JSON strings (escaping overhead). 320 KiB bounds that request.
    public static let defaultMaxRequestFrameBytes = 320 * 1024
    /// Responses are bounded by list limits; 1 MiB covers `leases.list` at its 500-row maximum.
    public static let defaultMaxResponseFrameBytes = 1024 * 1024

    public static func supports(_ v: Int) -> Bool { (minimumSupportedVersion...maximumSupportedVersion).contains(v) }
}

/// Server-side resource limits. Values are hypotheses measured in Phase 04 (see ipc-protocol.md).
public struct IPCLimits: Sendable, Hashable, Codable {
    public var maxConnections: Int
    public var maxRequestFrameBytes: Int
    public var maxResponseFrameBytes: Int
    /// Close a connection that sends no request for this long.
    public var idleTimeoutMilliseconds: Int
    /// Once a frame has started, the rest must arrive within this time.
    public var frameTimeoutMilliseconds: Int
    public var writeTimeoutMilliseconds: Int
    public var rateLimitPerSecond: Double
    public var rateLimitBurst: Double
    /// Daemon-wide request budget across all connections (F-09).
    public var globalRateLimitPerSecond: Double
    public var globalRateLimitBurst: Double
    /// Connections one client process (pid + start time; uid when unknown) may hold at once.
    public var maxConnectionsPerPeer: Int
    /// Connection attempts per client process (reconnect-loop protection).
    public var peerConnectRatePerSecond: Double
    public var peerConnectBurst: Double
    /// Concurrent expensive reads (lists, status) daemon-wide; excess gets `server_busy`.
    public var maxConcurrentExpensiveReads: Int

    public init(maxConnections: Int = 32, maxRequestFrameBytes: Int = IPCProtocol.defaultMaxRequestFrameBytes,
                maxResponseFrameBytes: Int = IPCProtocol.defaultMaxResponseFrameBytes,
                idleTimeoutMilliseconds: Int = 30_000, frameTimeoutMilliseconds: Int = 5_000,
                writeTimeoutMilliseconds: Int = 5_000, rateLimitPerSecond: Double = 20, rateLimitBurst: Double = 50,
                globalRateLimitPerSecond: Double = 200, globalRateLimitBurst: Double = 400, maxConnectionsPerPeer: Int = 8,
                peerConnectRatePerSecond: Double = 10, peerConnectBurst: Double = 20, maxConcurrentExpensiveReads: Int = 4) {
        self.globalRateLimitPerSecond = globalRateLimitPerSecond
        self.globalRateLimitBurst = globalRateLimitBurst
        self.maxConnectionsPerPeer = maxConnectionsPerPeer
        self.peerConnectRatePerSecond = peerConnectRatePerSecond
        self.peerConnectBurst = peerConnectBurst
        self.maxConcurrentExpensiveReads = maxConcurrentExpensiveReads
        self.maxConnections = maxConnections
        self.maxRequestFrameBytes = maxRequestFrameBytes
        self.maxResponseFrameBytes = maxResponseFrameBytes
        self.idleTimeoutMilliseconds = idleTimeoutMilliseconds
        self.frameTimeoutMilliseconds = frameTimeoutMilliseconds
        self.writeTimeoutMilliseconds = writeTimeoutMilliseconds
        self.rateLimitPerSecond = rateLimitPerSecond
        self.rateLimitBurst = rateLimitBurst
    }

    public static let standard = IPCLimits()
}

/// Every method of the protocol. There is no generic "execute" or "invoke" method and no method
/// that runs an external command, touches a real simulator or deletes anything. Workload methods
/// coordinate admission only: execution stays with the client (no command crosses the socket).
public enum IPCMethod: String, Codable, Sendable, CaseIterable {
    case daemonHello = "daemon.hello"
    case daemonStatus = "daemon.status"
    case sessionOpen = "session.open"
    case sessionResume = "session.resume"
    case sessionHeartbeat = "session.heartbeat"
    case sessionClose = "session.close"
    case sessionsList = "sessions.list"
    case poolList = "pool.list"
    case leasesList = "leases.list"
    case leasesInspect = "leases.inspect"
    case leaseAcquire = "lease.acquire"
    case leaseRenew = "lease.renew"
    case leaseRelease = "lease.release"
    case leaseValidate = "lease.validate"
    case queueStatus = "queue.status"
    case queueCancel = "queue.cancel"
    case resourcesSnapshot = "resources.snapshot"
    /// Test namespace only: explicit per-device quarantine resolution for synthetic devices.
    case poolResolveQuarantine = "pool.resolve_quarantine"
    // Protocol v3 (Phase 05): resource policy and workload coordination.
    case policyStatus = "policy.status"
    case policyEvaluate = "policy.evaluate"
    case workloadsList = "workloads.list"
    case workloadInspect = "workload.inspect"
    case workloadSubmit = "workload.submit"
    case workloadStart = "workload.start"
    case workloadComplete = "workload.complete"
    case workloadCancel = "workload.cancel"
    // Protocol v4 (M4-B): production activation, approvals, managed device power, execution attach.
    case productionStatus = "production.status"
    case approvalRequest = "approval.request"
    case approvalList = "approval.list"
    /// Trusted local approval surface only (verified peer executable); never an MCP tool.
    case approvalDecide = "approval.decide"
    case devicePower = "device.power"
    case workloadAttach = "workload.attach"
    // Protocol v5 (M7-B): cleanup reservations. Trusted app surface only; never an MCP tool or CLI command.
    case cleanupReserve = "cleanup.reserve"
    case cleanupRelease = "cleanup.release"
    // M7-B.1: the operation lifecycle (reserved → executing → completed | uncertain → reconciled).
    case cleanupBegin = "cleanup.begin"
    case cleanupFinish = "cleanup.finish"
    case cleanupReconcile = "cleanup.reconcile"
    case cleanupList = "cleanup.list"
    // Protocol v6 (M8-F.2A): AI storage history and project registry. Loadvian app and `loadvian storage` CLI only.
    case aiHistorySave = "ai_history.save"
    case aiHistoryList = "ai_history.list"
    case aiHistoryReset = "ai_history.reset"
    case aiProjectsList = "ai_projects.list"
    case aiProjectRegister = "ai_projects.register"
    case aiProjectUnregister = "ai_projects.unregister"
    // Protocol v7 (M9): simulator optimization holds. Loadvian app and `loadvian optimize` CLI only; never MCP.
    case optimizationReserve = "optimization.reserve"
    case optimizationBegin = "optimization.begin"
    case optimizationFinish = "optimization.finish"
    case optimizationReconcile = "optimization.reconcile"
    case optimizationList = "optimization.list"
    // Protocol v8 (M12): totals of the AI storage history. Read-only, no paths.
    case aiHistorySummary = "ai_history.summary"

    /// Lowest request version that may call this method.
    public var minimumVersion: Int {
        switch self {
        case .policyStatus, .policyEvaluate, .workloadsList, .workloadInspect, .workloadSubmit, .workloadStart,
             .workloadComplete, .workloadCancel: 3
        case .productionStatus, .approvalRequest, .approvalList, .approvalDecide, .devicePower, .workloadAttach: 4
        case .cleanupReserve, .cleanupRelease, .cleanupBegin, .cleanupFinish, .cleanupReconcile, .cleanupList: 5
        case .aiHistorySave, .aiHistoryList, .aiHistoryReset, .aiProjectsList, .aiProjectRegister, .aiProjectUnregister: 6
        case .optimizationReserve, .optimizationBegin, .optimizationFinish, .optimizationReconcile, .optimizationList: 7
        case .aiHistorySummary: 8
        default: 2
        }
    }

    /// Production scope a default-namespace daemon must have activated for this method (M4-B).
    public var productionScope: ProductionScope? {
        switch self {
        // Give-backs and accounting (release, queue cancel, complete, cancel, attach, power report)
        // are never gated: deactivation must not strand a running workload. `device.power`
        // authorization checks its scope inside the authority.
        case .leaseAcquire, .leaseRenew: .simulators
        case .workloadSubmit, .workloadStart: .workloads
        default: nil
        }
    }

    /// Changes coordinator state. Accepted only by a test-namespace daemon in Phase 05.
    public var isWorkloadMutation: Bool {
        switch self {
        case .workloadSubmit, .workloadStart, .workloadComplete, .workloadCancel, .workloadAttach: true
        default: false
        }
    }

    /// Needs a session attached to the connection (`session.open` or `session.resume` first).
    public var requiresSession: Bool {
        switch self {
        case .sessionHeartbeat, .sessionClose, .leaseAcquire, .leaseRenew, .leaseRelease, .leaseValidate, .queueStatus,
             .queueCancel, .poolResolveQuarantine, .workloadSubmit, .workloadStart, .workloadComplete, .workloadCancel,
             .approvalRequest, .devicePower, .workloadAttach: true
        default: false
        }
    }

    /// Changes lease authority state. Accepted only by a test-namespace daemon in Phase 04.
    public var isLeaseMutation: Bool {
        switch self {
        case .leaseAcquire, .leaseRenew, .leaseRelease, .queueCancel, .poolResolveQuarantine: true
        default: false
        }
    }

    /// Reads that scan tables or collect statistics. Bounded by a daemon-wide concurrency limit (F-09).
    public var isExpensiveRead: Bool {
        switch self {
        case .daemonStatus, .sessionsList, .poolList, .leasesList, .leasesInspect, .workloadsList, .policyStatus,
             .approvalList, .productionStatus, .aiHistoryList, .aiProjectsList, .aiHistorySummary: true
        default: false
        }
    }

    /// M8-F.2A: AI history and project registry methods (trusted Loadvian surfaces only, never MCP).
    public var isAIHistory: Bool { minimumVersion == 6 }
}

public struct IPCRequestHeader: Decodable, Sendable {
    public var v: Int
    public var id: String
    public var method: String
}

public struct IPCRequest<Params: Encodable>: Encodable {
    public var v: Int
    public var id: String
    public var method: String
    public var params: Params

    public init(v: Int = IPCProtocol.version, id: String, method: IPCMethod, params: Params) {
        self.v = v
        self.id = id
        self.method = method.rawValue
        self.params = params
    }
}

/// Decodes only the `params` member of a request (the header is decoded separately).
public struct IPCParamsEnvelope<Params: Decodable>: Decodable {
    public var params: Params
}

/// Structured, language-independent error. No free text: clients render `code` themselves.
public struct IPCErrorBody: Codable, Sendable, Hashable, Error {
    public var code: LeaseReasonCode
    public var args: [String: String]
    /// True when retrying the same request later may succeed (busy store, rate limit, queue).
    public var retryable: Bool

    public init(code: LeaseReasonCode, args: [String: String] = [:], retryable: Bool = false) {
        self.code = code
        self.args = args
        self.retryable = retryable
    }

    public init(_ failure: LeaseFailure) {
        self.init(code: failure.code, args: failure.args, retryable: IPCErrorBody.isRetryable(failure.code))
    }

    /// M7-B.1: reason codes first sent in protocol v5. A v2–v4 client decodes `LeaseReasonCode` as a closed
    /// enum, so it could not decode them (`invalidResponse` instead of a retryable refusal).
    public static let protocol5Codes: Set<LeaseReasonCode> = [
        .cleanupReserved, .cleanupReservationConflict, .cleanupTargetManaged, .cleanupActiveWork,
        .cleanupReservationNotFound, .cleanupOwnerMismatch, .cleanupGenerationMismatch, .cleanupStateConflict,
        .cleanupOwnerActive, .cleanupNamespaceRefused,
    ]

    /// The same refusal in a form an older client can decode: a v5-only code becomes the retryable
    /// `server_busy` it already knows, with the original code kept as an argument.
    public func compatible(withProtocol version: Int) -> IPCErrorBody {
        guard version < 5, Self.protocol5Codes.contains(code) else { return self }
        var a = args
        if let detail = a["cause"] { a["detail"] = detail }
        a["cause"] = code.rawValue
        return IPCErrorBody(code: .serverBusy, args: a, retryable: true)
    }

    public static func isRetryable(_ code: LeaseReasonCode) -> Bool {
        switch code {
        case .storeBusy, .rateLimited, .connectionLimit, .noDeviceAvailable, .queueHasWaiters, .queueFull, .requestTimeout,
             .serverBusy, .peerConnectionLimit, .shuttingDown, .workloadQueueFull, .deviceUnverified, .deviceBusy,
             .executionStillRunning, .cleanupReserved, .cleanupActiveWork, .cleanupReservationConflict:
            true
        default: false
        }
    }
}

public struct IPCResponse<Result: Encodable>: Encodable {
    public var v: Int
    /// Echoes the request's correlation id (nil when the request could not be parsed).
    public var id: String?
    public var ok: Bool
    public var result: Result?
    public var error: IPCErrorBody?

    public init(id: String?, result: Result) {
        v = IPCProtocol.version
        self.id = id
        ok = true
        self.result = result
        error = nil
    }

    public init(id: String?, error: IPCErrorBody) {
        v = IPCProtocol.version
        self.id = id
        ok = false
        result = nil
        self.error = error
    }
}

public struct IPCDecodedResponse<Result: Decodable>: Decodable {
    public var v: Int
    public var id: String?
    public var ok: Bool
    public var result: Result?
    public var error: IPCErrorBody?
}

public struct EmptyParams: Codable, Sendable, Hashable {
    public init() {}
}

/// Opaque JSON value for read-only snapshots passed through the daemon unchanged.
public indirect enum JSONValue: Codable, Sendable, Hashable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let b = try? c.decode(Bool.self) {
            self = .bool(b)
        } else if let n = try? c.decode(Double.self) {
            self = .number(n)
        } else if let s = try? c.decode(String.self) {
            self = .string(s)
        } else if let a = try? c.decode([JSONValue].self) {
            self = .array(a)
        } else {
            self = .object(try c.decode([String: JSONValue].self))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .number(let n): try c.encode(n)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }

    /// Converts any Encodable value through the canonical JSON coder.
    public static func from<T: Encodable>(_ value: T) -> JSONValue? {
        guard let data = try? SRMJSON.encoder(pretty: false).encode(value) else { return nil }
        return try? SRMJSON.decoder().decode(JSONValue.self, from: data)
    }
}
