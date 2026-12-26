import Foundation

// M11 (D-259–D-263): the result model of the resource advisor. Data only. A recommendation explains what was observed and
// names the existing screen or command where the user decides; it carries no authority and starts nothing.

public enum RecommendationCategory: String, Sendable, Hashable, Codable, CaseIterable {
    case memory, cpu, workloads, simulators, storage, cleanup, compatibility
    case aiStorage = "ai_storage"
}

/// Order of attention. There is no score: each rule states its priority and the condition for it.
public enum RecommendationPriority: String, Sendable, Hashable, Codable, CaseIterable, Comparable {
    case critical, high, medium, low

    var rank: Int { Self.allCases.firstIndex(of: self)! }
    public static func < (a: Self, b: Self) -> Bool { a.rank < b.rank }
}

/// How far the evidence supports the statement of the recommendation (not how much it would help).
public enum RecommendationConfidence: String, Sendable, Hashable, Codable, CaseIterable {
    case high, medium, low
}

public enum EvidenceKind: String, Sendable, Hashable, Codable, CaseIterable {
    /// Read or counted by Loadvian.
    case measured
    /// Stated by another tool (`simctl`) and not verified.
    case reported
    /// An upper bound or a heuristic assignment.
    case estimate
    /// Known to be missing. Never shown as zero.
    case unknown
}

/// A typed value, so that every surface formats it for its own language.
public enum EvidenceValue: Sendable, Hashable {
    case bytes(UInt64)
    case bytesPerSecond(Double)
    case percent(Double)
    case count(Int)
    case date(Date)
    /// A stable code with a text in every presentation layer.
    case code(String)
    /// A name, shown as it is.
    case text(String)
    case unavailable
}

extension EvidenceValue: Codable {
    private enum CodingKeys: String, CodingKey { case type, value }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        func put(_ type: String, _ v: some Encodable) throws {
            try c.encode(type, forKey: .type)
            try c.encode(v, forKey: .value)
        }
        switch self {
        case .bytes(let v): try put("bytes", v)
        case .bytesPerSecond(let v): try put("bytes_per_second", v)
        case .percent(let v): try put("percent", v)
        case .count(let v): try put("count", v)
        case .date(let v): try put("date", v)
        case .code(let v): try put("code", v)
        case .text(let v): try put("text", v)
        case .unavailable: try c.encode("unavailable", forKey: .type)
        }
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "bytes": self = .bytes(try c.decode(UInt64.self, forKey: .value))
        case "bytes_per_second": self = .bytesPerSecond(try c.decode(Double.self, forKey: .value))
        case "percent": self = .percent(try c.decode(Double.self, forKey: .value))
        case "count": self = .count(try c.decode(Int.self, forKey: .value))
        case "date": self = .date(try c.decode(Date.self, forKey: .value))
        case "code": self = .code(try c.decode(String.self, forKey: .value))
        case "text": self = .text(try c.decode(String.self, forKey: .value))
        default: self = .unavailable
        }
    }
}

public enum EvidenceKey: String, Sendable, Hashable, Codable, CaseIterable {
    case memoryPressure = "memory_pressure"
    case swapOutRate = "swap_out_rate"
    case swapUsed = "swap_used"
    case cpuBusy = "cpu_busy"
    case largestMemoryGroup = "largest_memory_group"
    /// Leads only among the processes that could be measured.
    case largestMeasuredMemoryGroup = "largest_measured_memory_group"
    case largestMemoryBytes = "largest_memory_bytes"
    case largestCPUGroup = "largest_cpu_group"
    case bootedSimulators = "booted_simulators"
    case leasedSimulators = "leased_simulators"
    case highestSimulatorCPU = "highest_simulator_cpu"
    case simulatorMemory = "simulator_memory"
    case lowestAppCPU = "lowest_app_cpu"
    case busyMinutes = "busy_minutes"
    case aiTemporarySize = "ai_temporary_size"
    case activeWorkloads = "active_workloads"
    case queuedWorkloads = "queued_workloads"
    case waitReason = "wait_reason"
    case pendingApprovals = "pending_approvals"
    case quarantinedDevices = "quarantined_devices"
    case eligibleSimulators = "eligible_simulators"
    case interruptedOperations = "interrupted_operations"
    case unavailableSimulators = "unavailable_simulators"
    case unusedSinceDays = "unused_since_days"
    case reportedSize = "reported_size"
    case runtimeCount = "runtime_count"
    case freeDisk = "free_disk"
    case freeDiskFloor = "free_disk_floor"
    case derivedDataSize = "derived_data_size"
    case largestCategory = "largest_category"
    case largestCategoryBytes = "largest_category_bytes"
    case cleanupProjects = "cleanup_projects"
    case reclaimableUpperBound = "reclaimable_upper_bound"
    case oldItems = "old_items"
    case oldItemsSize = "old_items_size"
    case aiStorageSize = "ai_storage_size"
    case aiProtectedSize = "ai_protected_size"
    case largestProvider = "largest_provider"
    case largestProviderBytes = "largest_provider_bytes"
    case projectName = "project_name"
    case projectBytes = "project_bytes"
    case growthBaseline = "growth_baseline"
    case growthCurrent = "growth_current"
    case growthDelta = "growth_delta"
    case growthSince = "growth_since"
    case unverifiedTools = "unverified_tools"
}

public struct RecommendationEvidence: Sendable, Hashable, Codable {
    public var key: EvidenceKey
    public var kind: EvidenceKind
    public var value: EvidenceValue

    public init(_ key: EvidenceKey, _ kind: EvidenceKind, _ value: EvidenceValue) {
        self.key = key
        self.kind = kind
        self.value = value
    }

    /// A missing size stays visible as unknown.
    static func bytes(_ key: EvidenceKey, _ kind: EvidenceKind, _ v: UInt64?) -> RecommendationEvidence {
        v.map { .init(key, kind, .bytes($0)) } ?? .init(key, .unknown, .unavailable)
    }
}

/// What following the recommendation can bring. A number appears only as an upper bound that a scan supports; memory and
/// speed gains are never predicted.
public enum BenefitCode: String, Sendable, Hashable, Codable, CaseIterable {
    case lessMemoryLoad = "less_memory_load"
    case lessCPULoad = "less_cpu_load"
    case waitingWorkStarts = "waiting_work_starts"
    case coordinationRecovers = "coordination_recovers"
    case deviceUsableAgain = "device_usable_again"
    case fewerBackgroundServices = "fewer_background_services"
    case freeSpaceUpTo = "free_space_up_to"
    case freeSpaceUnknown = "free_space_unknown"
    case knowWhatUsesSpace = "know_what_uses_space"
    case knowWhatIsVerified = "know_what_is_verified"
}

public struct ExpectedBenefit: Sendable, Hashable, Codable {
    public var code: BenefitCode
    /// Always an estimate, never a promise.
    public var upperBoundBytes: UInt64?

    public init(_ code: BenefitCode, upperBoundBytes: UInt64? = nil) {
        self.code = code
        self.upperBoundBytes = upperBoundBytes
    }
}

public enum LimitationCode: String, Sendable, Hashable, Codable, CaseIterable {
    case ageIsNotDisuse = "age_is_not_disuse"
    case upperBoundOnly = "upper_bound_only"
    case probableAttribution = "probable_attribution"
    case reportedNotMeasured = "reported_not_measured"
    case fewReadings = "few_readings"
    case gainNotPredictable = "gain_not_predictable"
    case stopsSimulatorFeatures = "stops_simulator_features"
    case untilNextStart = "until_next_start"
    case leasesUnknown = "leases_unknown"
    case simulatorMayBeInUse = "simulator_may_be_in_use"
    case appMayBeWorking = "app_may_be_working"
    case sessionMayNeedIt = "session_may_need_it"
    case processGroupsIncomplete = "process_groups_incomplete"
    case nextBuildIsSlower = "next_build_is_slower"
    case deletionIsFinal = "deletion_is_final"
    case simulatorDataIsLost = "simulator_data_is_lost"
    case runtimeMayBeNeeded = "runtime_may_be_needed"
    case protectedData = "protected_data"
    case clonesCountedTwice = "clones_counted_twice"
    case partialScan = "partial_scan"
    case versionNotVerified = "version_not_verified"
}

public enum ActionKind: String, Sendable, Hashable, Codable, CaseIterable {
    case reviewCleanupPlan = "review_cleanup_plan"
    /// The plan for a goal of free space. It can be shown at any memory pressure.
    case reviewRecoveryPlan = "review_recovery_plan"
    /// Build output and packages in folders the user names.
    case searchProjects = "search_projects"
    case reviewOptimization = "review_optimization"
    case reviewWorkloadPolicy = "review_workload_policy"
    case reviewSimulator = "review_simulator"
    case reviewAIStorage = "review_ai_storage"
    case runFreshScan = "run_fresh_scan"
    case reviewCompatibility = "review_compatibility"
    case reviewResources = "review_resources"
    case reviewApprovals = "review_approvals"
    case startService = "start_service"
}

public enum ActionAvailability: String, Sendable, Hashable, Codable, CaseIterable {
    /// The workflow can be started now. Its own plan, approval and checks still apply.
    case available
    /// The details can be opened, but Loadvian cannot carry out the change (see the reasons).
    case reviewOnly = "review_only"
    /// Cannot be started now (see the reasons).
    case blocked
}

public enum ActionReason: String, Sendable, Hashable, Codable, CaseIterable {
    case needsApproval = "needs_approval"
    case executionNotInThisBuild = "execution_not_in_this_build"
    case notDoneByLoadvian = "not_done_by_loadvian"
    case protectedData = "protected_data"
    case memoryPressure = "memory_pressure"
    case policyConstrained = "policy_constrained"
    case serviceNotConnected = "service_not_connected"
    case serviceDataIncomplete = "service_data_incomplete"
    case demo
}

/// Where the user continues. The app maps it to a screen, the CLI to a command.
public enum AdvisorDestination: String, Sendable, Hashable, Codable, CaseIterable {
    case resources, simulators, storage, production, queue, policies, integrations, overview
    case aiOverview = "ai_overview"
    case aiGrowth = "ai_growth"
    case aiProjects = "ai_projects"
    case aiCleanup = "ai_cleanup"
    case aiCompatibility = "ai_compatibility"

    /// The read-only command with the same information.
    public var command: String {
        switch self {
        case .resources: "loadvian host top"
        case .simulators: "loadvian devices list"
        case .storage: "loadvian cleanup plan"
        case .production: "loadvian approvals list"
        case .queue: "loadvian queue status"
        case .policies: "loadvian policy status"
        case .integrations: "loadvian providers simslim status"
        case .overview: "loadvian daemon status"
        case .aiOverview, .aiProjects: "loadvian storage ai scan"
        case .aiGrowth: "loadvian storage ai growth"
        case .aiCleanup: "loadvian storage ai review"
        case .aiCompatibility: "loadvian storage ai providers"
        }
    }
}

public struct RecommendedAction: Sendable, Hashable, Codable {
    public var kind: ActionKind
    public var availability: ActionAvailability
    public var reasons: [ActionReason]
    public var destination: AdvisorDestination
    public var command: String

    public init(_ kind: ActionKind, _ destination: AdvisorDestination, _ availability: ActionAvailability = .available,
                _ reasons: [ActionReason] = [], command: String? = nil) {
        self.kind = kind
        self.availability = availability
        self.reasons = reasons
        self.destination = destination
        self.command = command ?? destination.command
    }
}

/// Every rule of the engine. The raw value is part of the recommendation's stable id.
public enum AdvisorRule: String, Sendable, Hashable, Codable, CaseIterable {
    case memoryPressure = "memory.pressure"
    case swapActivity = "memory.swap_activity"
    case cpuSaturated = "cpu.saturated"
    case appBusy = "cpu.app_busy"
    case serviceRecovery = "workloads.service_recovery"
    case queueWaiting = "workloads.queue_waiting"
    case approvalsPending = "workloads.approvals_pending"
    case quarantined = "workloads.device_quarantined"
    case severalBooted = "simulators.several_booted"
    case simulatorIdle = "simulators.seems_idle"
    case optimizationPossible = "simulators.optimization_possible"
    case optimizationInterrupted = "simulators.optimization_interrupted"
    case simulatorsUnavailable = "simulators.unavailable"
    case simulatorsOld = "simulators.not_used_recently"
    case runtimesUnreferenced = "simulators.runtime_without_device"
    case diskLow = "storage.disk_low"
    case derivedDataLarge = "storage.derived_data_large"
    case oldItems = "storage.old_items"
    case placeGrowth = "storage.growth"
    case cleanupCandidates = "cleanup.candidates"
    case cleanupUnfinished = "cleanup.unfinished"
    case aiStorageLarge = "ai_storage.large"
    case aiProjectLarge = "ai_storage.project"
    case aiGrowth = "ai_storage.growth"
    case aiOld = "ai_storage.old_artifacts"
    case aiTemporary = "ai_storage.temporary"
    case aiVersionUnverified = "compatibility.ai_provider"
    case runtimeUnverified = "compatibility.runtime"

    public var category: RecommendationCategory {
        RecommendationCategory(rawValue: String(rawValue.prefix { $0 != "." }))!
    }
}

public struct RecommendationSubject: Sendable, Hashable, Codable {
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

public struct Recommendation: Sendable, Hashable, Codable, Identifiable {
    /// `<rule>` or `<rule>:<scope>`; the same situation always has the same id.
    public var id: String
    public var rule: AdvisorRule
    public var category: RecommendationCategory
    public var priority: RecommendationPriority
    public var confidence: RecommendationConfidence
    /// Time of the oldest observation the statement depends on.
    public var observedAt: Date
    public var evidence: [RecommendationEvidence]
    public var benefit: ExpectedBenefit
    public var limitations: [LimitationCode]
    public var action: RecommendedAction
    /// Named things it is about (bounded; `subjectCount` is the real number).
    public var subjects: [RecommendationSubject]
    public var subjectCount: Int
    /// Rules with the same cause that this recommendation stands for.
    public var includes: [AdvisorRule]
}

/// Something the advisor could not judge. Not a problem of the Mac, and never turned into a recommendation.
public enum AdvisorGapCode: String, Sendable, Hashable, Codable, CaseIterable {
    case hostUnavailable = "host_unavailable"
    case pressureUnknown = "pressure_unknown"
    case ratesPending = "rates_pending"
    case diskUnknown = "disk_unknown"
    case serviceNotObserved = "service_not_observed"
    case servicePartial = "service_partial"
    case optimizationUnknown = "optimization_unknown"
    case simulatorsUnavailable = "simulators_unavailable"
    case simulatorsPartial = "simulators_partial"
    case storageNotScanned = "storage_not_scanned"
    case storageStale = "storage_stale"
    case storagePartial = "storage_partial"
    case aiNotScanned = "ai_not_scanned"
    case aiStale = "ai_stale"
    case aiPartial = "ai_partial"
    case aiGrowthNotComparable = "ai_growth_not_comparable"
}

public struct AdvisorGap: Sendable, Hashable, Codable, Identifiable {
    public var id: String { code.rawValue }
    public var code: AdvisorGapCode
    /// Age of what is there, when there is something.
    public var observedAt: Date?
    public var action: RecommendedAction?
}

public enum AdvisorState: String, Sendable, Hashable, Codable, CaseIterable {
    /// At least one critical or high recommendation.
    case attention
    /// Without a current host reading nothing can be said about the Mac.
    case insufficient
    /// Only medium or low ones.
    case suggestions
    /// Nothing to recommend from what was measured (`gaps` says what was not).
    case healthy
}

public struct AdvisorReport: Sendable, Hashable, Codable {
    public var generatedAt: Date
    public var state: AdvisorState
    public var recommendations: [Recommendation]
    public var gaps: [AdvisorGap]
    /// Recommendations left out by the size limit.
    public var omitted: Int
}
