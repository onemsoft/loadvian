import Foundation
import LeaseKit
import PolicyKit

// Phase 05 (protocol v3, additive): resource policy and workload coordination messages.
// Every method here requires request version 3; v2 clients keep every v2 method unchanged.

/// Workload lifecycle. Only `admitted` and `running` hold a reservation.
public enum WorkloadState: String, Codable, Sendable, CaseIterable, Hashable {
    case queued
    case admitted
    case running
    case completed
    case failed
    case cancelled
    /// Queue wait, admission-to-start or run deadline elapsed.
    case expired
    /// Ended by the coordinator (session ended, lease lost, denied on re-evaluation).
    case ended

    public var isTerminal: Bool {
        switch self {
        case .queued, .admitted, .running: false
        default: true
        }
    }

    public var holdsReservation: Bool { self == .admitted || self == .running }
}

public enum WorkloadOutcome: String, Codable, Sendable, Hashable {
    case succeeded
    case failed
}

public struct WorkloadRecord: Codable, Sendable, Hashable {
    public var id: String
    public var sessionId: String
    public var requestId: String
    public var category: WorkloadCategory
    public var projectId: String
    public var buildIdentity: String?
    public var leaseId: String?
    public var deviceId: String?
    public var label: String?
    public var state: WorkloadState
    public var endReason: PolicyReasonCode?
    /// The latest policy evaluation (admission or queue re-evaluation).
    public var lastEvaluation: PolicyEvaluation
    public var evaluationCount: Int
    public var createdAt: Date
    public var admittedAt: Date?
    public var startedAt: Date?
    public var endedAt: Date?
    /// 1-based FIFO position while queued.
    public var queuePosition: Int?
    /// M4-B: real execution through the controlled adapter (nil for fixture/cooperative work).
    public var execution: ExecutionInfo?

    public init(id: String, sessionId: String, requestId: String, category: WorkloadCategory, projectId: String,
                buildIdentity: String?, leaseId: String?, deviceId: String?, label: String?, state: WorkloadState,
                endReason: PolicyReasonCode? = nil, lastEvaluation: PolicyEvaluation, evaluationCount: Int = 1,
                createdAt: Date, admittedAt: Date? = nil, startedAt: Date? = nil, endedAt: Date? = nil,
                queuePosition: Int? = nil, execution: ExecutionInfo? = nil) {
        self.execution = execution
        self.id = id
        self.sessionId = sessionId
        self.requestId = requestId
        self.category = category
        self.projectId = projectId
        self.buildIdentity = buildIdentity
        self.leaseId = leaseId
        self.deviceId = deviceId
        self.label = label
        self.state = state
        self.endReason = endReason
        self.lastEvaluation = lastEvaluation
        self.evaluationCount = evaluationCount
        self.createdAt = createdAt
        self.admittedAt = admittedAt
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.queuePosition = queuePosition
    }
}

public struct WorkloadSubmitParams: Codable, Sendable, Hashable {
    /// Idempotency key: a retry with the same id and parameters returns the original outcome.
    public var requestId: String
    public var category: WorkloadCategory
    public var project: String
    public var buildIdentity: String?
    /// Simulator-dependent work: the lease (held by this session) and its fence.
    public var leaseId: String?
    public var fence: FencingToken?
    /// Queue when not admitted now (0 or nil: do not queue).
    public var waitMilliseconds: Int64?
    /// Descriptive label; not authenticated.
    public var label: String?
    /// M4-B (v4): a real build through the controlled adapter. The daemon derives the build
    /// identity and the managed DerivedData path; the project must be user-authorized.
    public var execution: ExecutionRequest?

    public init(requestId: String, category: WorkloadCategory, project: String, buildIdentity: String? = nil,
                leaseId: String? = nil, fence: FencingToken? = nil, waitMilliseconds: Int64? = nil, label: String? = nil,
                execution: ExecutionRequest? = nil) {
        self.execution = execution
        self.requestId = requestId
        self.category = category
        self.project = project
        self.buildIdentity = buildIdentity
        self.leaseId = leaseId
        self.fence = fence
        self.waitMilliseconds = waitMilliseconds
        self.label = label
    }
}

public enum WorkloadSubmitStatus: String, Codable, Sendable, Hashable {
    /// Reservation created (`allow` or `reuse`).
    case admitted
    /// Waiting in the FIFO queue.
    case queued
    /// Not admitted and not queued; nothing was created.
    case rejected
}

public struct WorkloadSubmitResult: Codable, Sendable, Hashable {
    public var status: WorkloadSubmitStatus
    public var evaluation: PolicyEvaluation
    public var workload: WorkloadRecord?
    public var replayed: Bool

    public init(status: WorkloadSubmitStatus, evaluation: PolicyEvaluation, workload: WorkloadRecord?, replayed: Bool) {
        self.status = status
        self.evaluation = evaluation
        self.workload = workload
        self.replayed = replayed
    }
}

/// `workload.start`, `workload.complete`, `workload.cancel`.
public struct WorkloadMutationParams: Codable, Sendable, Hashable {
    public var requestId: String
    public var workloadId: String
    /// `workload.complete` only.
    public var outcome: WorkloadOutcome?
    /// `workload.complete` of a real execution: the exit status the client observed.
    public var exitStatus: Int32?

    public init(requestId: String, workloadId: String, outcome: WorkloadOutcome? = nil, exitStatus: Int32? = nil) {
        self.exitStatus = exitStatus
        self.requestId = requestId
        self.workloadId = workloadId
        self.outcome = outcome
    }
}

public struct WorkloadResult: Codable, Sendable, Hashable {
    public var workload: WorkloadRecord
    public var replayed: Bool
    /// `workload.start` of a real execution: true only on the first, non-replayed start. A client
    /// must launch only then; a replayed start never authorizes a second launch.
    public var launchAuthorized: Bool?

    public init(workload: WorkloadRecord, replayed: Bool, launchAuthorized: Bool? = nil) {
        self.workload = workload
        self.replayed = replayed
        self.launchAuthorized = launchAuthorized
    }
}

public struct WorkloadInspectParams: Codable, Sendable, Hashable {
    public var workloadId: String
    public init(workloadId: String) { self.workloadId = workloadId }
}

public struct WorkloadsListParams: Codable, Sendable, Hashable {
    public var state: String?
    public var limit: Int?

    public init(state: String? = nil, limit: Int? = nil) {
        self.state = state
        self.limit = limit
    }
}

public struct WorkloadsListResult: Codable, Sendable, Hashable {
    public var workloads: [WorkloadRecord]
    public var queueLength: Int

    public init(workloads: [WorkloadRecord], queueLength: Int) {
        self.workloads = workloads
        self.queueLength = queueLength
    }
}

/// Dry run: evaluates a hypothetical request against the current observation and load. Creates
/// nothing, needs no session, and is available in every namespace (real-host observation).
public struct PolicyEvaluateParams: Codable, Sendable, Hashable {
    public var category: WorkloadCategory
    public var project: String
    public var buildIdentity: String?

    public init(category: WorkloadCategory, project: String, buildIdentity: String? = nil) {
        self.category = category
        self.project = project
        self.buildIdentity = buildIdentity
    }
}

public struct PolicyEvaluateResult: Codable, Sendable, Hashable {
    public var dryRun: Bool
    public var evaluation: PolicyEvaluation

    public init(evaluation: PolicyEvaluation) {
        dryRun = true
        self.evaluation = evaluation
    }
}

/// Coordinator bounds (hypotheses; documented in `docs/build-coordinator.md`).
public struct CoordinatorLimits: Codable, Sendable, Hashable {
    public var maxQueueLength: Int
    public var defaultMaxWaitMilliseconds: Int64
    public var maxWaitMilliseconds: Int64
    /// An admitted workload must be started within this time, or its reservation is released.
    public var admissionStartTimeoutMilliseconds: Int64
    /// A running workload's reservation is released after this time (the work itself is never touched).
    public var maxRunMilliseconds: Int64
    /// Terminal workloads kept in memory for inspection.
    public var terminalRetention: Int
    /// Idempotency records per session.
    public var idempotencyPerSession: Int

    public init(maxQueueLength: Int = 32, defaultMaxWaitMilliseconds: Int64 = 900_000,
                maxWaitMilliseconds: Int64 = 3_600_000, admissionStartTimeoutMilliseconds: Int64 = 60_000,
                maxRunMilliseconds: Int64 = 14_400_000, terminalRetention: Int = 256, idempotencyPerSession: Int = 64) {
        self.maxQueueLength = maxQueueLength
        self.defaultMaxWaitMilliseconds = defaultMaxWaitMilliseconds
        self.maxWaitMilliseconds = maxWaitMilliseconds
        self.admissionStartTimeoutMilliseconds = admissionStartTimeoutMilliseconds
        self.maxRunMilliseconds = maxRunMilliseconds
        self.terminalRetention = terminalRetention
        self.idempotencyPerSession = idempotencyPerSession
    }

    public static let standard = CoordinatorLimits()
}

public struct PolicyStatusResult: Codable, Sendable, Hashable {
    public var namespaceKind: AuthorityNamespaceKind?
    public var health: EngineHealth
    /// Workload mutations are accepted only by a test-namespace daemon in Phase 05.
    public var mutationsEnabled: Bool
    public var observation: PolicyObservation
    public var constrained: Bool
    /// Reserved (admitted + running) workloads by category raw value.
    public var reserved: [String: Int]
    public var queueLength: Int
    public var lastHeavyAdmissionAgoMilliseconds: Int64?
    public var configuration: PolicyConfiguration
    public var limits: CoordinatorLimits

    public init(namespaceKind: AuthorityNamespaceKind?, health: EngineHealth, mutationsEnabled: Bool,
                observation: PolicyObservation, constrained: Bool, reserved: [String: Int], queueLength: Int,
                lastHeavyAdmissionAgoMilliseconds: Int64?, configuration: PolicyConfiguration, limits: CoordinatorLimits) {
        self.namespaceKind = namespaceKind
        self.health = health
        self.mutationsEnabled = mutationsEnabled
        self.observation = observation
        self.constrained = constrained
        self.reserved = reserved
        self.queueLength = queueLength
        self.lastHeavyAdmissionAgoMilliseconds = lastHeavyAdmissionAgoMilliseconds
        self.configuration = configuration
        self.limits = limits
    }
}
