// PolicyKit (Phase 05): pure, deterministic admission policy. No I/O, no clocks, no locks.
// Every value here is part of the JSON/IPC contract: raw values are stable snake_case English
// identifiers that are never translated (D-045). Human text lives in presentation layers only.

/// What a cooperating client wants to start. Categories map to the request kinds of
/// `docs/resource-policy.md` §2 (`BUILD`, `START_ON_BOOTED`, light work).
public enum WorkloadCategory: String, Codable, Sendable, CaseIterable, Hashable {
    /// Compile/link (xcodebuild build). High CPU, medium–high memory.
    case build
    /// Test run (xcodebuild test and similar). Treated like a build for slot accounting.
    case test
    /// Work on an already leased managed simulator (install, launch, UI test on a held device).
    case simulatorDependent = "simulator_dependent"
    /// Light development work that needs no simulator and no build slot (lint, codegen, edits).
    case simulatorIndependent = "simulator_independent"

    /// Heavy work consumes a build slot (`maxConcurrentHeavyWorkloads`).
    public var isHeavy: Bool { self == .build || self == .test }
    public var requiresDeviceLease: Bool { self == .simulatorDependent }
    /// Light work is still refused under critical or unknown conditions, but tolerated at warning pressure.
    public var isLight: Bool { self == .simulatorIndependent }
}

/// Admission decisions (`docs/resource-policy.md` §4).
public enum PolicyDecision: String, Codable, Sendable, CaseIterable, Hashable {
    /// Admit now: a reservation is created.
    case allow
    /// Admit now on an already leased managed device (reuse instead of booting another one).
    case reuse
    /// Not now: conditions may improve; a waiting request stays queued.
    case wait
    /// Not now: retry after `retryAfterMilliseconds` (cooldown, saturated CPU, missing lease).
    case `defer`
    /// Never for this request as submitted.
    case deny
    /// Policy would admit only with an explicit user decision. There is no approval surface yet
    /// (Q-016, M3): such requests behave like `wait`.
    case requestUserApproval = "request_user_approval"

    public var admits: Bool { self == .allow || self == .reuse }
    /// May wait in the FIFO queue when the client asked to wait.
    public var isQueueable: Bool { self == .wait || self == .defer || self == .requestUserApproval }
}

/// Stable machine-readable reasons. Arguments carry identifiers and numbers only.
public enum PolicyReasonCode: String, Codable, Sendable, CaseIterable, Hashable {
    // Engine health
    case engineRecoveryMode = "engine_recovery_mode"
    case engineShuttingDown = "engine_shutting_down"
    // Request validity and duplicates
    case invalidRequest = "invalid_request"
    case duplicateWorkload = "duplicate_workload"
    case sessionWorkloadLimit = "session_workload_limit"
    // Observation validity (fail safe)
    case observationUnavailable = "observation_unavailable"
    case observationStale = "observation_stale"
    case pressureUnknown = "pressure_unknown"
    case swapRateUnknown = "swap_rate_unknown"
    case diskCapacityUnknown = "disk_capacity_unknown"
    // Device certainty (leases)
    case leaseRequired = "lease_required"
    case leaseInvalid = "lease_invalid"
    case leaseNotAuthorizing = "lease_not_authorizing"
    case noManagedDeviceAvailable = "no_managed_device_available"
    case simulatorBootNotAuthorized = "simulator_boot_not_authorized"
    // Pressure
    case memoryPressureCritical = "memory_pressure_critical"
    case swapActivityCritical = "swap_activity_critical"
    case memoryPressureWarning = "memory_pressure_warning"
    case swapActivityHigh = "swap_activity_high"
    case constrainedHysteresis = "constrained_hysteresis"
    case startupWarmup = "startup_warmup"
    // Disk
    case diskBelowFloor = "disk_below_floor"
    // Concurrency
    case heavySlotsFull = "heavy_slots_full"
    case workloadLimitReached = "workload_limit_reached"
    case projectQuotaReached = "project_quota_reached"
    case buildIdentityBusy = "build_identity_busy"
    case queueHasWaiters = "queue_has_waiters"
    // Pacing
    case heavyAdmissionCooldown = "heavy_admission_cooldown"
    case cpuSaturated = "cpu_saturated"
    // Positive outcomes and informational notes
    case admitted = "admitted"
    case deviceReused = "device_reused"
    case cpuUnknown = "cpu_unknown"
    case swapOccupancyIgnored = "swap_occupancy_ignored"
    case optimizationOpportunity = "optimization_opportunity"
    // Workload lifecycle end reasons
    case workloadCompleted = "workload_completed"
    case workloadFailed = "workload_failed"
    case workloadCancelled = "workload_cancelled"
    case queueWaitExpired = "queue_wait_expired"
    case admissionStartTimeout = "admission_start_timeout"
    case runDeadlineExceeded = "run_deadline_exceeded"
    case sessionEnded = "session_ended"
    case leaseLost = "lease_lost"
    case deniedOnReevaluation = "denied_on_reevaluation"
    // M4-B: real execution accounting (positive completion evidence only).
    /// No process with the workload's marker appeared before the launch deadline (positive absence).
    case launchUnconfirmed = "launch_unconfirmed"
    /// The tracked process exited without a completion report (observed by the daemon).
    case processExited = "process_exited"
    /// A still-running Loadvian build found after a daemon restart; accounted until it exits.
    case survivingWorkload = "surviving_workload"
    /// A user approval admitted a `request_user_approval` workload (Q-036).
    case userApproved = "user_approved"
    case unrecognized = "unrecognized"

    public init(stored raw: String) { self = PolicyReasonCode(rawValue: raw) ?? .unrecognized }
}

public struct PolicyReason: Codable, Sendable, Hashable {
    public var code: PolicyReasonCode
    /// Machine-readable context (identifiers, integers). Never free text.
    public var args: [String: String]
    /// True when this reason prevents admission; false for informational notes.
    public var blocking: Bool

    public init(_ code: PolicyReasonCode, _ args: [String: String] = [:], blocking: Bool = true) {
        self.code = code
        self.args = args
        self.blocking = blocking
    }
}

/// Kernel memory pressure level: the primary admission signal (`resource-policy.md` §3).
public enum PressureLevel: String, Codable, Sendable, Hashable {
    case normal
    case warning
    case critical
    case unknown
}

/// Host signals consumed by the policy. Every optional field is `nil` when not measured; nil is
/// never treated as zero. Free RAM and swap occupancy are deliberately absent from admission.
public struct HostSignals: Codable, Sendable, Hashable {
    public var pressure: PressureLevel
    /// Swap-out rate over the last sampling interval (bytes/s). nil on the first sample or after a
    /// counter discontinuity.
    public var swapOutBytesPerSecond: Double?
    /// Host CPU busy percentage (100 − idle) over the last interval; secondary signal.
    public var cpuBusyPercent: Double?
    /// Available capacity of the volume holding the user's home (important-usage capacity when known).
    public var diskAvailableBytes: Int64?
    /// Swap occupancy, informational only (stays high long after pressure ends).
    public var swapUsedBytes: UInt64?
    /// Physical memory that is neither active, wired nor held by the compressor. Compared only with itself over a short time;
    /// it is no "free memory" and not shown to the user. nil from a service before 1.6.0.
    public var memoryAvailableBytes: Int64?

    public init(pressure: PressureLevel, swapOutBytesPerSecond: Double? = nil, cpuBusyPercent: Double? = nil,
                diskAvailableBytes: Int64? = nil, swapUsedBytes: UInt64? = nil, memoryAvailableBytes: Int64? = nil) {
        self.memoryAvailableBytes = memoryAvailableBytes
        self.pressure = pressure
        self.swapOutBytesPerSecond = swapOutBytesPerSecond
        self.cpuBusyPercent = cpuBusyPercent
        self.diskAvailableBytes = diskAvailableBytes
        self.swapUsedBytes = swapUsedBytes
    }
}

/// Signals plus their freshness as seen by the coordinator at evaluation time.
public struct PolicyObservation: Codable, Sendable, Hashable {
    public enum Status: String, Codable, Sendable { case fresh, stale, unavailable, disabled }

    public var status: Status
    public var signals: HostSignals?
    /// Age of `signals` in milliseconds (monotonic); nil when there is no value.
    public var ageMilliseconds: Int64?

    public init(status: Status, signals: HostSignals?, ageMilliseconds: Int64?) {
        self.status = status
        self.signals = signals
        self.ageMilliseconds = ageMilliseconds
    }

    public static let unavailable = PolicyObservation(status: .unavailable, signals: nil, ageMilliseconds: nil)
}

/// Authorization state of the device lease named by a simulator-dependent request, as validated by
/// the lease authority at this boundary.
public enum DeviceLeaseState: Sendable, Hashable {
    case none
    /// Active phase: authorizes new work on `deviceId`.
    case active(deviceId: String)
    /// Grace phase: reservation kept, renewal possible, no new work.
    case grace(deviceId: String)
    /// Validation failed (stale fence, ended lease, other session, ...): the lease reason code.
    case invalid(code: String)
}

public struct WorkloadRequest: Sendable, Hashable {
    public var category: WorkloadCategory
    public var projectId: String
    /// Stable build identity (DerivedData isolation, `resource-policy.md` §10.1). Two non-terminal
    /// workloads never share one.
    public var buildIdentity: String?
    public var lease: DeviceLeaseState

    public init(category: WorkloadCategory, projectId: String, buildIdentity: String? = nil, lease: DeviceLeaseState = .none) {
        self.category = category
        self.projectId = projectId
        self.buildIdentity = buildIdentity
        self.lease = lease
    }
}

/// Managed load and queue context. Unknown external workloads are part of host pressure only.
public struct CoordinatorLoad: Sendable, Hashable {
    /// Reserved (admitted or running) workloads by category.
    public var reserved: [WorkloadCategory: Int]
    /// Reserved heavy workloads per project.
    public var reservedHeavyByProject: [String: Int]
    /// Build identities held by a non-terminal workload of another session.
    public var busyBuildIdentities: Set<String>
    /// Build identities held by a non-terminal workload of the requesting session.
    public var ownBuildIdentities: Set<String>
    /// Non-terminal workloads of the requesting session (queued or reserved).
    public var sessionNonTerminal: Int
    /// Waiting requests ahead of this one (0 = head of queue or empty queue).
    public var queuedAhead: Int
    /// Managed devices that are effectively available (only consulted for simulator-dependent hints).
    public var availableManagedDevices: Int?

    public init(reserved: [WorkloadCategory: Int] = [:], reservedHeavyByProject: [String: Int] = [:],
                busyBuildIdentities: Set<String> = [], ownBuildIdentities: Set<String> = [], sessionNonTerminal: Int = 0,
                queuedAhead: Int = 0, availableManagedDevices: Int? = nil) {
        self.reserved = reserved
        self.reservedHeavyByProject = reservedHeavyByProject
        self.busyBuildIdentities = busyBuildIdentities
        self.ownBuildIdentities = ownBuildIdentities
        self.sessionNonTerminal = sessionNonTerminal
        self.queuedAhead = queuedAhead
        self.availableManagedDevices = availableManagedDevices
    }

    public var reservedHeavy: Int { reserved.filter { $0.key.isHeavy }.reduce(0) { $0 + $1.value } }
    public var reservedTotal: Int { reserved.values.reduce(0, +) }
}

public enum EngineHealth: String, Codable, Sendable, Hashable {
    case normal
    case recovery
    case shuttingDown = "shutting_down"
}

/// Time-dependent engine state, supplied by the coordinator (monotonic milliseconds).
public struct PolicyEngineState: Sendable, Hashable {
    public var health: EngineHealth
    public var nowMilliseconds: Int64
    public var startedMilliseconds: Int64
    /// Last time a non-normal (or unknown) pressure or high swap activity was observed.
    public var lastConstrainedMilliseconds: Int64?
    public var lastHeavyAdmissionMilliseconds: Int64?
    /// What the only running build has been seen to take.
    public var runningBuild: BuildMeasurement?

    public init(health: EngineHealth, nowMilliseconds: Int64, startedMilliseconds: Int64,
                lastConstrainedMilliseconds: Int64? = nil, lastHeavyAdmissionMilliseconds: Int64? = nil, runningBuild: BuildMeasurement? = nil) {
        self.runningBuild = runningBuild
        self.health = health
        self.nowMilliseconds = nowMilliseconds
        self.startedMilliseconds = startedMilliseconds
        self.lastConstrainedMilliseconds = lastConstrainedMilliseconds
        self.lastHeavyAdmissionMilliseconds = lastHeavyAdmissionMilliseconds
    }
}

/// What this Mac lost in available memory since a build was admitted, measured only while that build is the one heavy workload.
/// Other programs count as well, so it is an upper hint for the build and never shown as its size.
public struct BuildMeasurement: Sendable, Hashable {
    public var runningMilliseconds: Int64
    public var peakBytes: Int64

    public init(runningMilliseconds: Int64, peakBytes: Int64) { (self.runningMilliseconds, self.peakBytes) = (runningMilliseconds, peakBytes) }
}

/// When a second small build may run beside the first (D-456). Not used by default since D-462: its benefit is not proven. Hypotheses for the 16 GB reference host, from the trial V-4017:
/// two builds of a small package took about 1.2 GB together, with 4.2 to 5.2 GB available before.
public struct SmallBuildRule: Codable, Sendable, Hashable {
    /// Builds at the same time, the first included.
    public var maxBuilds = 2
    /// The first must have run this long, so that its size was seen.
    public var minRunningMilliseconds: Int64 = 15_000
    /// And must not have taken more than this.
    public var maxBuildBytes: Int64 = 1_073_741_824
    /// What has to stay available after the second took as much as allowed.
    public var reserveBytes: Int64 = 2_684_354_560

    public init() {}

    func admits(running: BuildMeasurement?, available: Int64?) -> Bool {
        guard let running, let available else { return false }
        return running.runningMilliseconds >= minRunningMilliseconds && running.peakBytes <= maxBuildBytes && available - maxBuildBytes >= reserveBytes
    }
}

/// How warning pressure treats simulator-dependent work (`resource-policy.md` §5 step 8).
public enum WarnDeviceWorkMode: String, Codable, Sendable, Hashable {
    case requestUserApproval = "request_user_approval"
    case wait
}

/// Conservative, configurable defaults. **Every number is an unvalidated hypothesis** for the
/// 16 GB reference host (`resource-policy.md` §8); none is a measured or scientifically verified
/// threshold. Calibration belongs to M5 benchmarks.
public struct PolicyConfiguration: Codable, Sendable, Hashable {
    public var maxObservationAgeMilliseconds: Int64
    public var maxConcurrentHeavyWorkloads: Int
    public var maxConcurrentWorkloads: Int
    public var maxHeavyWorkloadsPerProject: Int
    public var maxNonTerminalWorkloadsPerSession: Int
    public var minFreeDiskBytes: Int64
    /// 200 / 1,000 swap-outs per second at 16 KiB pages (hypotheses, §8).
    public var swapOutWarnBytesPerSecond: Double
    public var swapOutCriticalBytesPerSecond: Double
    /// Heavy work is deferred while the host CPU is at least this busy (secondary signal).
    public var cpuBusyDeferPercent: Double
    public var heavyAdmissionCooldownMilliseconds: Int64
    /// The constrained state is left only after this long without a non-normal observation.
    public var constrainedExitHoldMilliseconds: Int64
    /// After daemon start the history is unknown: constrained rules apply for this long.
    public var startupWarmupMilliseconds: Int64
    public var warnDeviceWork: WarnDeviceWorkMode
    /// Retry hint for `defer` without a better estimate.
    public var defaultRetryAfterMilliseconds: Int64
    /// nil: only `maxConcurrentHeavyWorkloads` counts, as in every service before 1.6.0.
    public var smallBuilds: SmallBuildRule?

    public init(maxObservationAgeMilliseconds: Int64 = 15_000, maxConcurrentHeavyWorkloads: Int = 1,
                maxConcurrentWorkloads: Int = 4, maxHeavyWorkloadsPerProject: Int = 1,
                maxNonTerminalWorkloadsPerSession: Int = 4, minFreeDiskBytes: Int64 = 10 * 1_073_741_824,
                swapOutWarnBytesPerSecond: Double = 200 * 16_384, swapOutCriticalBytesPerSecond: Double = 1_000 * 16_384,
                cpuBusyDeferPercent: Double = 95, heavyAdmissionCooldownMilliseconds: Int64 = 45_000,
                constrainedExitHoldMilliseconds: Int64 = 120_000, startupWarmupMilliseconds: Int64 = 30_000,
                warnDeviceWork: WarnDeviceWorkMode = .requestUserApproval, defaultRetryAfterMilliseconds: Int64 = 5_000,
                smallBuilds: SmallBuildRule? = nil) {
        self.smallBuilds = smallBuilds
        self.maxObservationAgeMilliseconds = maxObservationAgeMilliseconds
        self.maxConcurrentHeavyWorkloads = maxConcurrentHeavyWorkloads
        self.maxConcurrentWorkloads = maxConcurrentWorkloads
        self.maxHeavyWorkloadsPerProject = maxHeavyWorkloadsPerProject
        self.maxNonTerminalWorkloadsPerSession = maxNonTerminalWorkloadsPerSession
        self.minFreeDiskBytes = minFreeDiskBytes
        self.swapOutWarnBytesPerSecond = swapOutWarnBytesPerSecond
        self.swapOutCriticalBytesPerSecond = swapOutCriticalBytesPerSecond
        self.cpuBusyDeferPercent = cpuBusyDeferPercent
        self.heavyAdmissionCooldownMilliseconds = heavyAdmissionCooldownMilliseconds
        self.constrainedExitHoldMilliseconds = constrainedExitHoldMilliseconds
        self.startupWarmupMilliseconds = startupWarmupMilliseconds
        self.warnDeviceWork = warnDeviceWork
        self.defaultRetryAfterMilliseconds = defaultRetryAfterMilliseconds
    }

    public static let standard = PolicyConfiguration()
}

/// The explainable result of one evaluation.
public struct PolicyEvaluation: Codable, Sendable, Hashable {
    public var decision: PolicyDecision
    /// Deciding reason first, then every other blocking reason in evaluation order, then notes.
    public var reasons: [PolicyReason]
    public var retryAfterMilliseconds: Int64?
    /// The signals the decision was based on (nil when unavailable).
    public var signals: HostSignals?
    public var observationAgeMilliseconds: Int64?
    public var constrained: Bool

    public init(decision: PolicyDecision, reasons: [PolicyReason], retryAfterMilliseconds: Int64? = nil,
                signals: HostSignals? = nil, observationAgeMilliseconds: Int64? = nil, constrained: Bool = false) {
        self.decision = decision
        self.reasons = reasons
        self.retryAfterMilliseconds = retryAfterMilliseconds
        self.signals = signals
        self.observationAgeMilliseconds = observationAgeMilliseconds
        self.constrained = constrained
    }
}
