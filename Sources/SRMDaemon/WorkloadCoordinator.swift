import Foundation
import IPCKit
import LeaseKit
import PolicyKit
import SRMCore

/// Phase 05 build/workload coordinator: the daemon's single admission authority.
///
/// - Admission, reservation and FIFO queue changes happen under one lock, so concurrent requests
///   from cooperating clients can never overcommit a limit or hold one build identity twice.
/// - Policy decisions come from the pure `PolicyEngine`; observations are read from the snapshot
///   cache without waiting (a missing or stale observation fails safe).
/// - Simulator-dependent work is authorized through the existing `LeaseAuthority`: fence, lease,
///   session and monotonic deadline are validated at submit, at every queue re-evaluation and at
///   start. Grace keeps a reservation but authorizes no new work.
/// - Execution is the client's: no command crosses the socket, nothing is ever terminated. A
///   released reservation never stops the work itself.
/// - State is in memory only. A daemon restart ends all authority (D-051), so no reservation can
///   survive a crash or restart — except that real builds still running after a restart are found
///   again from their process markers and stay accounted until they exit (M4-B).
/// - M4-B real execution (`ExecutionRequest`): the client launches `xcodebuild` itself (D-081) after a
///   one-time start authorization and attaches the process (pid + start time + `SRM_WORKLOAD_ID`
///   marker). A reservation of a real execution is released only on positive evidence that the
///   process is gone; session loss, lease loss, run deadline or a disconnected client mark it
///   `orphaned` instead, and it stays accounted. Nothing is ever signalled or terminated.
/// Lock order: coordinator → authority → store; the approval book and process observer are leaves.
public final class WorkloadCoordinator: @unchecked Sendable {
    public static let workloadPrefix = "wkl_"

    struct IdempotencyEntry {
        var requestId: String
        var method: IPCMethod
        var digest: String
        var workloadId: String?
        var submit: WorkloadSubmitResult?
    }

    private let lock = NSLock()
    /// M7-B.1 (H2): DerivedData cleanup reservations share this lock as their coordination boundary. Every
    /// transition into `admitted` or `running` checks them here, and reservations are created here.
    let cleanup: CleanupReservationBook?
    private let authority: LeaseAuthority
    private let clock: any SRMClock
    private let observe: @Sendable () -> PolicyObservation
    public let configuration: PolicyConfiguration
    public let limits: CoordinatorLimits
    private let startedMilliseconds: Int64

    private var active: [String: WorkloadRecord] = [:]
    private var queue: [String] = []
    private var terminal: [WorkloadRecord] = []
    private var queueDeadline: [String: UInt64] = [:]
    private var startDeadline: [String: UInt64] = [:]
    private var runDeadline: [String: UInt64] = [:]
    private var fences: [String: FencingToken] = [:]
    private var idempotency: [String: [IdempotencyEntry]] = [:]
    private var lastConstrainedMilliseconds: Int64?
    private var lastHeavyAdmissionMilliseconds: Int64?
    /// The one build whose size is being measured (D-456). Dropped as soon as anything else heavy is reserved beside it.
    private var measured: (id: String, available: Int64, peak: Int64, runningSince: Int64?)?
    // M4-B real execution support.
    private let approvals: ApprovalBook?
    private let processes: (any ProcessObserving)?
    private let inventory: @Sendable () -> DeviceInventoryView?
    private let derivedDataRoot: String?
    private var launchDeadline: [String: UInt64] = [:]
    private var lastScanMono: UInt64 = 0
    private var cachedScan: [ObservedProcess]?
    /// Descendants of a running primary build process (pilot finding 2), per workload.
    private var related: [String: Set<ProcessKey>] = [:]
    /// Monotonic time the primary was first observed gone while descendants survived.
    private var primaryGoneAt: [String: UInt64] = [:]

    struct ProcessKey: Hashable {
        var pid: Int32
        var start: Int64
    }

    /// A launched process must be attached within this time, or a marker scan decides.
    public static let launchAttachNanoseconds: UInt64 = 60_000_000_000
    /// Marker scans (process enumeration) at most this often.
    static let scanIntervalNanoseconds: UInt64 = 5_000_000_000

    public init(authority: LeaseAuthority, clock: any SRMClock, configuration: PolicyConfiguration = .standard,
                limits: CoordinatorLimits = .standard, observe: @escaping @Sendable () -> PolicyObservation,
                approvals: ApprovalBook? = nil, processes: (any ProcessObserving)? = nil,
                inventory: @escaping @Sendable () -> DeviceInventoryView? = { nil }, derivedDataRoot: String? = nil,
                cleanup: CleanupReservationBook? = nil) {
        self.cleanup = cleanup
        self.authority = authority
        self.clock = clock
        self.configuration = configuration
        self.limits = limits
        self.observe = observe
        self.approvals = approvals
        self.processes = processes
        self.inventory = inventory
        self.derivedDataRoot = derivedDataRoot
        startedMilliseconds = Self.ms(clock.now().monotonicNanoseconds)
        recoverSurvivingExecutions()
    }

    static func ms(_ nanoseconds: UInt64) -> Int64 { Int64(nanoseconds / 1_000_000) }

    private var health: EngineHealth {
        if authority.isShuttingDown { return .shuttingDown }
        if authority.recovery != nil { return .recovery }
        return .normal
    }

    // MARK: - Validation helpers

    /// New work: no shutdown, no recovery, and in the default namespace an activated `workloads`
    /// scope (M4-B; Phase 05 accepted the test namespace only).
    private func requireMutableLocked() throws {
        if authority.isShuttingDown { throw LeaseFailure(.shuttingDown) }
        if let r = authority.recovery { throw LeaseFailure(.recoveryMode, ["reason": r.reason.rawValue]) }
        try authority.requireScope(.workloads)
    }

    private func requireSession(_ sessionId: String) throws {
        guard authority.isSessionActive(sessionId) else { throw LeaseFailure(.sessionNotActive) }
    }

    private static func validateRequestId(_ id: String) throws {
        guard LeaseIdentifiers.isSafeToken(id) else { throw LeaseFailure(.invalidIdentifier, ["field": "request_id"]) }
    }

    private static func validateWorkloadId(_ id: String) throws {
        guard LeaseIdentifiers.isServerIdentifier(id, prefix: workloadPrefix) else {
            throw LeaseFailure(.invalidIdentifier, ["field": "workload_id"])
        }
    }

    private func replayLocked(_ sessionId: String, _ requestId: String, _ method: IPCMethod,
                              _ digest: String) throws -> IdempotencyEntry? {
        guard let entry = idempotency[sessionId]?.first(where: { $0.requestId == requestId }) else { return nil }
        guard entry.method == method, entry.digest == digest else {
            throw LeaseFailure(.idempotencyConflict, ["request_id": requestId])
        }
        return entry
    }

    private func rememberLocked(_ sessionId: String, _ entry: IdempotencyEntry) {
        var list = idempotency[sessionId] ?? []
        list.append(entry)
        if list.count > max(limits.idempotencyPerSession, 1) { list.removeFirst(list.count - limits.idempotencyPerSession) }
        idempotency[sessionId] = list
    }

    private func lookupLocked(_ id: String) -> WorkloadRecord? {
        active[id] ?? terminal.last(where: { $0.id == id })
    }

    // MARK: - Policy inputs

    /// Validates the lease at this boundary through the lease authority (never a cached answer).
    private func leaseState(sessionId: String, leaseId: String?, fence: FencingToken?) -> DeviceLeaseState {
        guard let leaseId, let fence else { return .none }
        do {
            let r = try authority.validate(sessionId: sessionId, LeaseValidateParams(leaseId: leaseId, fence: fence))
            switch r.current.phase {
            case .active: return .active(deviceId: r.lease.deviceId)
            case .grace: return .grace(deviceId: r.lease.deviceId)
            case .expired, .ended: return .invalid(code: LeaseReasonCode.leaseNotActive.rawValue)
            }
        } catch let f as LeaseFailure {
            return .invalid(code: f.code.rawValue)
        } catch {
            return .invalid(code: LeaseReasonCode.internalError.rawValue)
        }
    }

    private func loadLocked(sessionId: String?, excluding: String?, queuedAhead: Int,
                            needsDeviceCount: Bool) -> CoordinatorLoad {
        var load = CoordinatorLoad(queuedAhead: queuedAhead)
        for w in active.values where w.id != excluding {
            if w.state.holdsReservation {
                load.reserved[w.category, default: 0] += 1
                if w.category.isHeavy { load.reservedHeavyByProject[w.projectId, default: 0] += 1 }
            }
            if let b = w.buildIdentity {
                if w.sessionId == sessionId { load.ownBuildIdentities.insert(b) } else { load.busyBuildIdentities.insert(b) }
            }
            if w.sessionId == sessionId { load.sessionNonTerminal += 1 }
        }
        if needsDeviceCount, let (_, devices) = try? authority.poolDevices() {
            load.availableManagedDevices = devices.filter { $0.effectiveAvailability == .available }.count
        }
        return load
    }

    /// Hysteresis memory: only an actually observed non-normal host (fresh signals with warning,
    /// critical or unreadable pressure, or high swap-out) extends the constrained hold. Missing or
    /// stale observations block admission through their own gate but say nothing about the host,
    /// so they do not extend the hold (found in the Phase 05 test-namespace run: a stale reading
    /// after an idle period otherwise blocked a queued build for the whole hold).
    private func noteObservationLocked(_ observation: PolicyObservation, nowMs: Int64) {
        guard let signals = observation.signals,
              let age = observation.ageMilliseconds, age <= configuration.maxObservationAgeMilliseconds else { return }
        if PolicyEngine.isNonNormal(signals, configuration: configuration) { lastConstrainedMilliseconds = nowMs }
        guard let m = measured, let available = signals.memoryAvailableBytes else { return }
        measured?.peak = max(m.peak, m.available - available)
        if m.runningSince == nil, active[m.id]?.state == .running { measured?.runningSince = nowMs }
    }

    /// Only for a build that runs alone. Builds that Loadvian itself starts for the user (Xcode) are never taken for small ones.
    private func measurementLocked(nowMs: Int64) -> BuildMeasurement? {
        let heavy = active.values.filter { $0.category.isHeavy && $0.state.holdsReservation }
        guard let m = measured, let since = m.runningSince, heavy.count == 1, let w = heavy.first, w.id == m.id, w.state == .running, w.execution == nil else { return nil }
        return BuildMeasurement(runningMilliseconds: nowMs - since, peakBytes: m.peak)
    }

    private func evaluateLocked(_ request: WorkloadRequest, load: CoordinatorLoad, nowMs: Int64) -> PolicyEvaluation {
        let observation = observe()
        noteObservationLocked(observation, nowMs: nowMs)
        let state = PolicyEngineState(health: health, nowMilliseconds: nowMs, startedMilliseconds: startedMilliseconds,
                                      lastConstrainedMilliseconds: lastConstrainedMilliseconds,
                                      lastHeavyAdmissionMilliseconds: lastHeavyAdmissionMilliseconds, runningBuild: measurementLocked(nowMs: nowMs))
        return PolicyEngine.evaluate(request, observation: observation, load: load, state: state,
                                     configuration: configuration)
    }

    // MARK: - Dry run and status (any namespace, no session)

    public func evaluate(_ p: PolicyEvaluateParams) throws -> PolicyEvaluateResult {
        guard LeaseIdentifiers.isSafeToken(p.project) else { throw LeaseFailure(.invalidIdentifier, ["field": "project"]) }
        if let b = p.buildIdentity, !LeaseIdentifiers.isSafeToken(b) {
            throw LeaseFailure(.invalidIdentifier, ["field": "build_identity"])
        }
        return lock.withLock {
            let nowMs = Self.ms(clock.now().monotonicNanoseconds)
            let request = WorkloadRequest(category: p.category, projectId: p.project, buildIdentity: p.buildIdentity)
            let load = loadLocked(sessionId: nil, excluding: nil, queuedAhead: queue.count,
                                  needsDeviceCount: p.category.requiresDeviceLease)
            return PolicyEvaluateResult(evaluation: evaluateLocked(request, load: load, nowMs: nowMs))
        }
    }

    public func status() -> PolicyStatusResult {
        lock.withLock {
            let nowMs = Self.ms(clock.now().monotonicNanoseconds)
            let observation = observe()
            let usable = observation.ageMilliseconds.map { $0 <= configuration.maxObservationAgeMilliseconds } ?? false
            let state = PolicyEngineState(health: health, nowMilliseconds: nowMs, startedMilliseconds: startedMilliseconds,
                                          lastConstrainedMilliseconds: lastConstrainedMilliseconds,
                                          lastHeavyAdmissionMilliseconds: lastHeavyAdmissionMilliseconds, runningBuild: measurementLocked(nowMs: nowMs))
            var reserved: [String: Int] = [:]
            for w in active.values where w.state.holdsReservation { reserved[w.category.rawValue, default: 0] += 1 }
            return PolicyStatusResult(
                namespaceKind: authority.namespaceKind, health: health,
                mutationsEnabled: authority.namespaceKind == .test || authority.activation().allows(.workloads),
                observation: observation,
                constrained: PolicyEngine.isConstrained(signals: usable ? observation.signals : nil, state: state,
                                                        configuration: configuration),
                reserved: reserved, queueLength: queue.count,
                lastHeavyAdmissionAgoMilliseconds: lastHeavyAdmissionMilliseconds.map { nowMs - $0 },
                configuration: configuration, limits: limits)
        }
    }

    public func list(state: WorkloadState?, limit: Int) -> WorkloadsListResult {
        lock.withLock {
            let all = (Array(active.values) + terminal).filter { state == nil || $0.state == state }
                .sorted { ($0.createdAt, $0.id) > ($1.createdAt, $1.id) }
            return WorkloadsListResult(workloads: Array(all.prefix(max(limit, 1))), queueLength: queue.count)
        }
    }

    public func inspect(_ workloadId: String) throws -> WorkloadRecord {
        try Self.validateWorkloadId(workloadId)
        return try lock.withLock {
            guard let w = lookupLocked(workloadId) else { throw LeaseFailure(.workloadNotFound) }
            return w
        }
    }

    // MARK: - Mutations (test namespace only in Phase 05)

    public func submit(sessionId: String, _ p: WorkloadSubmitParams) throws -> WorkloadSubmitResult {
        try Self.validateRequestId(p.requestId)
        guard LeaseIdentifiers.isSafeToken(p.project) else { throw LeaseFailure(.invalidIdentifier, ["field": "project"]) }
        if let b = p.buildIdentity, !LeaseIdentifiers.isSafeToken(b) {
            throw LeaseFailure(.invalidIdentifier, ["field": "build_identity"])
        }
        if let l = p.label, !LeaseIdentifiers.isSafeDisplayName(l) {
            throw LeaseFailure(.invalidIdentifier, ["field": "label"])
        }
        if let l = p.leaseId, !LeaseIdentifiers.isServerIdentifier(l, prefix: LeaseIdentifiers.leasePrefix) {
            throw LeaseFailure(.invalidIdentifier, ["field": "lease_id"])
        }
        guard (p.leaseId == nil) == (p.fence == nil) else {
            throw LeaseFailure(.invalidParams, ["reason": "lease_id_and_fence_together"])
        }
        if p.leaseId != nil, !p.category.requiresDeviceLease, p.execution?.destination != .leasedDevice {
            throw LeaseFailure(.invalidParams, ["reason": "lease_only_for_simulator_dependent"])
        }
        let wait = p.waitMilliseconds ?? 0
        guard (0...limits.maxWaitMilliseconds).contains(wait) else {
            throw LeaseFailure(.invalidParams, ["field": "wait_milliseconds"])
        }
        let digest = LeaseAuthority.paramsDigest(p)
        return try lock.withLock {
            try requireMutableLocked()
            try requireSession(sessionId)
            if let replay = try replayLocked(sessionId, p.requestId, .workloadSubmit, digest), var result = replay.submit {
                result.replayed = true
                if let id = replay.workloadId { result.workload = lookupLocked(id) ?? result.workload }
                return result
            }
            // H2: a submit that passed an earlier router check cannot be admitted or queued under a reservation.
            if let cause = cleanup?.workloadBlockReason() { throw LeaseFailure(.cleanupReserved, ["cause": cause]) }
            let now = clock.now()
            let nowMs = Self.ms(now.monotonicNanoseconds)
            let lease = leaseState(sessionId: sessionId, leaseId: p.leaseId, fence: p.fence)
            var execution: ExecutionInfo?
            var buildIdentity = p.buildIdentity
            if let e = p.execution {
                execution = try validateExecutionLocked(e, category: p.category, lease: lease, buildIdentity: p.buildIdentity)
                buildIdentity = (execution?.derivedDataPath as NSString?)?.lastPathComponent
            }
            // Policy sees the lease only for simulator-dependent work; a build's lease is checked above.
            let request = WorkloadRequest(category: p.category, projectId: p.project, buildIdentity: buildIdentity,
                                          lease: p.category.requiresDeviceLease ? lease : .none)
            let load = loadLocked(sessionId: sessionId, excluding: nil, queuedAhead: queue.count,
                                  needsDeviceCount: p.category.requiresDeviceLease && p.leaseId == nil)
            let evaluation = evaluateLocked(request, load: load, nowMs: nowMs)
            var deviceId: String?
            switch lease {
            case .active(let d), .grace(let d): deviceId = d
            default: break
            }
            var record = WorkloadRecord(id: LeaseIdentifiers.generate(prefix: Self.workloadPrefix), sessionId: sessionId,
                                        requestId: p.requestId, category: p.category, projectId: p.project,
                                        buildIdentity: buildIdentity, leaseId: p.leaseId, deviceId: deviceId,
                                        label: p.label, state: .queued, lastEvaluation: evaluation, createdAt: now.wallClock,
                                        execution: execution)
            let status: WorkloadSubmitStatus
            if evaluation.decision.admits {
                admitLocked(&record, now: now)
                status = .admitted
            } else if evaluation.decision.isQueueable, wait > 0 {
                guard queue.count < limits.maxQueueLength else {
                    throw LeaseFailure(.workloadQueueFull, ["limit": String(limits.maxQueueLength)])
                }
                queue.append(record.id)
                record.queuePosition = queue.count
                queueDeadline[record.id] = now.monotonicNanoseconds &+ UInt64(wait) &* 1_000_000
                status = .queued
            } else {
                status = .rejected
            }
            if status != .rejected {
                active[record.id] = record
                if let f = p.fence { fences[record.id] = f }
            }
            let result = WorkloadSubmitResult(status: status, evaluation: evaluation,
                                              workload: status == .rejected ? nil : record, replayed: false)
            rememberLocked(sessionId, IdempotencyEntry(requestId: p.requestId, method: .workloadSubmit, digest: digest,
                                                       workloadId: status == .rejected ? nil : record.id, submit: result))
            return result
        }
    }

    /// Creates the reservation. Called with the lock held, only after an admitting decision.
    private func admitLocked(_ w: inout WorkloadRecord, now: MeasurementTimestamp) {
        w.state = .admitted
        w.admittedAt = now.wallClock
        w.queuePosition = nil
        startDeadline[w.id] = now.monotonicNanoseconds &+ UInt64(max(limits.admissionStartTimeoutMilliseconds, 1)) &* 1_000_000
        queueDeadline[w.id] = nil
        guard w.category.isHeavy else { return }
        lastHeavyAdmissionMilliseconds = Self.ms(now.monotonicNanoseconds)
        // With another one running, what each takes cannot be told apart: no measurement, and so no further build beside it.
        let id = w.id
        let alone = !active.values.contains { $0.id != id && $0.category.isHeavy && $0.state.holdsReservation }
        let o = observe()
        let known = o.ageMilliseconds.map { $0 <= configuration.maxObservationAgeMilliseconds } == true ? o.signals?.memoryAvailableBytes : nil
        measured = alone ? known.map { (id, $0, 0, nil) } : nil
    }

    /// `admitted → running`. A new-work boundary: refused during shutdown and recovery; simulator work
    /// needs its lease in the active phase now (grace keeps the reservation but authorizes nothing).
    public func start(sessionId: String, _ p: WorkloadMutationParams) throws -> WorkloadResult {
        var fresh = false
        var result = try mutate(sessionId: sessionId, p, method: .workloadStart, newWork: true) { w, now in
            guard w.state == .admitted else {
                throw LeaseFailure(.workloadStateConflict, ["state": w.state.rawValue])
            }
            // H2: decided under the same lock that creates DerivedData cleanup reservations.
            if let cause = self.cleanup?.workloadBlockReason() { throw LeaseFailure(.cleanupReserved, ["cause": cause]) }
            if let e = w.execution {
                // Validated again immediately before launch: authorization, observed device state.
                try self.revalidateExecutionLocked(e)
            }
            if w.category.requiresDeviceLease || w.leaseId != nil {
                switch self.leaseState(sessionId: sessionId, leaseId: w.leaseId, fence: self.fences[w.id]) {
                case .active:
                    break
                case .grace(let device):
                    throw LeaseFailure(.leaseNotActive, ["phase": "grace", "device_id": device])
                case .none, .invalid:
                    self.endLocked(w.id, .ended, .leaseLost, now: now)
                    throw LeaseFailure(.leaseNotActive, ["workload_state": WorkloadState.ended.rawValue])
                }
            }
            w.state = .running
            w.startedAt = now.wallClock
            self.startDeadline[w.id] = nil
            self.runDeadline[w.id] = now.monotonicNanoseconds &+ UInt64(max(self.limits.maxRunMilliseconds, 1)) &* 1_000_000
            if w.execution != nil {
                w.execution?.phase = .launching
                self.launchDeadline[w.id] = now.monotonicNanoseconds &+ Self.launchAttachNanoseconds
            }
            self.active[w.id] = w
            fresh = true
            return w
        }
        if result.workload.execution != nil { result.launchAuthorized = fresh && !result.replayed }
        return result
    }

    /// Completion report: releases the reservation. Allowed while draining or in recovery (it only
    /// gives authority back, like a lease surrender).
    public func complete(sessionId: String, _ p: WorkloadMutationParams) throws -> WorkloadResult {
        guard let outcome = p.outcome else { throw LeaseFailure(.invalidParams, ["field": "outcome"]) }
        return try mutate(sessionId: sessionId, p, method: .workloadComplete, newWork: false) { w, now in
            guard w.state.holdsReservation else { throw LeaseFailure(.workloadStateConflict, ["state": w.state.rawValue]) }
            if w.execution != nil, w.state == .running {
                // Positive evidence only: the attached process must be gone (or never have started).
                try self.requireExecutionGoneLocked(&w)
                w.execution?.phase = .exited
                w.execution?.exitStatus = p.exitStatus
                self.active[w.id] = w
            }
            return self.endLocked(w.id, outcome == .succeeded ? .completed : .failed,
                                  outcome == .succeeded ? .workloadCompleted : .workloadFailed, now: now) ?? w
        }
    }

    public func cancel(sessionId: String, _ p: WorkloadMutationParams) throws -> WorkloadResult {
        try mutate(sessionId: sessionId, p, method: .workloadCancel, newWork: false) { w, now in
            guard !w.state.isTerminal else { throw LeaseFailure(.workloadStateConflict, ["state": w.state.rawValue]) }
            if w.execution != nil, w.state == .running {
                // A started build is never assumed stopped by a cancellation.
                try self.requireExecutionGoneLocked(&w)
                w.execution?.phase = .exited
                self.active[w.id] = w
            }
            return self.endLocked(w.id, .cancelled, .workloadCancelled, now: now) ?? w
        }
    }

    private func mutate(sessionId: String, _ p: WorkloadMutationParams, method: IPCMethod, newWork: Bool,
                        _ apply: (inout WorkloadRecord, MeasurementTimestamp) throws -> WorkloadRecord) throws
        -> WorkloadResult {
        try Self.validateRequestId(p.requestId)
        try Self.validateWorkloadId(p.workloadId)
        let digest = LeaseAuthority.paramsDigest(p)
        return try lock.withLock {
            if newWork {
                try requireMutableLocked()
            }
            // Completion and cancellation only give authority back: allowed without activation.
            try requireSession(sessionId)
            if let replay = try replayLocked(sessionId, p.requestId, method, digest) {
                guard let id = replay.workloadId, let w = lookupLocked(id) else { throw LeaseFailure(.workloadNotFound) }
                return WorkloadResult(workload: w, replayed: true)
            }
            guard var w = lookupLocked(p.workloadId) else { throw LeaseFailure(.workloadNotFound) }
            guard w.sessionId == sessionId else { throw LeaseFailure(.workloadSessionMismatch) }
            let now = clock.now()
            let result = try apply(&w, now)
            rememberLocked(sessionId, IdempotencyEntry(requestId: p.requestId, method: method, digest: digest,
                                                       workloadId: w.id, submit: nil))
            if !newWork { reevaluateQueueLocked(now) }
            return WorkloadResult(workload: result, replayed: false)
        }
    }

    /// Ends a non-terminal workload and releases its reservation or queue slot.
    @discardableResult
    private func endLocked(_ id: String, _ state: WorkloadState, _ reason: PolicyReasonCode,
                           now: MeasurementTimestamp) -> WorkloadRecord? {
        guard var w = active.removeValue(forKey: id) else { return nil }
        w.state = state
        w.endReason = reason
        w.endedAt = now.wallClock
        w.queuePosition = nil
        queue.removeAll { $0 == id }
        queueDeadline[id] = nil
        startDeadline[id] = nil
        runDeadline[id] = nil
        launchDeadline[id] = nil
        related[id] = nil
        primaryGoneAt[id] = nil
        fences[id] = nil
        terminal.append(w)
        if terminal.count > max(limits.terminalRetention, 1) { terminal.removeFirst(terminal.count - limits.terminalRetention) }
        renumberQueueLocked()
        return w
    }

    private func renumberQueueLocked() {
        for (i, id) in queue.enumerated() { active[id]?.queuePosition = i + 1 }
    }

    // MARK: - Periodic work and re-evaluation

    /// Cleanup and strict FIFO re-evaluation. Called by the daemon tick (and tests with ManualClock).
    public func tick() {
        lock.withLock {
            let now = clock.now()
            let mono = now.monotonicNanoseconds
            let recovery = authority.recovery != nil
            // Keeps the admission signals warm (the cache refreshes at most every 5 s; reads never
            // wait) and the hysteresis memory current even while nothing is queued.
            noteObservationLocked(observe(), nowMs: Self.ms(mono))
            for w in active.values.sorted(by: { $0.id < $1.id }) {
                // M4-B: a started real execution ends only on positive evidence that it is gone.
                if w.execution != nil, w.state == .running {
                    superviseExecutionLocked(w, now: now)
                    continue
                }
                // Session ended (closed, expired, holder lost, restart): its workloads end.
                if !authority.isSessionActive(w.sessionId) {
                    endLocked(w.id, .ended, .sessionEnded, now: now)
                    continue
                }
                // Reserved simulator work whose lease ended (or any authority lost to recovery).
                if w.state.holdsReservation, w.category.requiresDeviceLease, let leaseId = w.leaseId {
                    let leaseActive = !recovery && (try? authority.read { try $0.lease(leaseId) })?.state == .active
                    if !leaseActive {
                        endLocked(w.id, .ended, .leaseLost, now: now)
                        continue
                    }
                }
                if let d = queueDeadline[w.id], mono >= d {
                    endLocked(w.id, .expired, .queueWaitExpired, now: now)
                } else if let d = startDeadline[w.id], mono >= d {
                    endLocked(w.id, .expired, .admissionStartTimeout, now: now)
                } else if let d = runDeadline[w.id], mono >= d {
                    endLocked(w.id, .expired, .runDeadlineExceeded, now: now)
                }
            }
            reevaluateQueueLocked(now)
        }
    }

    /// Strict FIFO: the head is evaluated first; nothing behind it is admitted while it waits.
    /// No grants during shutdown or recovery.
    private func reevaluateQueueLocked(_ now: MeasurementTimestamp) {
        guard health == .normal else { return }
        // M7-B.1 (H2): no FIFO admission (tick, completion or cancellation) while a DerivedData cleanup is
        // reserved, executing or uncertain; queued work keeps waiting and expires by its own deadline.
        if cleanup?.blocksWorkloads() == true { return }
        // M5-C: no admission without the workloads scope or beside a legacy authority; queued work keeps
        // waiting (and expires by its own deadline) instead of reserving capacity it cannot use.
        guard (try? authority.requireScope(.workloads)) != nil else { return }
        let nowMs = Self.ms(now.monotonicNanoseconds)
        while let head = queue.first {
            guard var w = active[head] else {
                queue.removeFirst()
                continue
            }
            let lease = w.category.requiresDeviceLease
                ? leaseState(sessionId: w.sessionId, leaseId: w.leaseId, fence: fences[w.id]) : .none
            let request = WorkloadRequest(category: w.category, projectId: w.projectId, buildIdentity: w.buildIdentity,
                                          lease: lease)
            let load = loadLocked(sessionId: w.sessionId, excluding: w.id, queuedAhead: 0,
                                  needsDeviceCount: w.category.requiresDeviceLease && w.leaseId == nil)
            let evaluation = evaluateLocked(request, load: load, nowMs: nowMs)
            w.lastEvaluation = evaluation
            w.evaluationCount += 1
            // Q-036: an explicit user approval admits exactly this workload when policy asks for one.
            if evaluation.decision == .requestUserApproval, let approvals,
               let approvalId = approvals.admissionGranted(workloadId: w.id),
               (try? approvals.consume(approvalId, operation: .admitWorkload, target: w.id, sessionId: w.sessionId)) != nil {
                queue.removeFirst()
                w.lastEvaluation.reasons.append(PolicyReason(.userApproved, ["approval_id": approvalId], blocking: false))
                admitLocked(&w, now: now)
                active[head] = w
                continue
            }
            if evaluation.decision.admits {
                queue.removeFirst()
                admitLocked(&w, now: now)
                active[head] = w
                continue
            }
            active[head] = w
            if evaluation.decision == .deny {
                endLocked(head, .ended, .deniedOnReevaluation, now: now)
                continue
            }
            break
        }
        renumberQueueLocked()
    }

    // MARK: - Real execution (M4-B)

    /// Submit-time validation of a real execution. Returns the execution with the canonical container
    /// path and the managed DerivedData path of its build identity.
    private func validateExecutionLocked(_ e: ExecutionRequest, category: WorkloadCategory, lease: DeviceLeaseState,
                                         buildIdentity: String?) throws -> ExecutionInfo {
        guard category == (e.action == .build ? .build : .test) else {
            throw LeaseFailure(.executionInvalid, ["field": "category"])
        }
        guard ExecutionValidation.isSafeName(e.scheme), ExecutionValidation.isSafeName(e.configuration) else {
            throw LeaseFailure(.executionInvalid, ["field": "scheme_or_configuration"])
        }
        guard let container = ExecutionValidation.canonicalContainer(e.containerPath, kind: e.containerKind) else {
            throw LeaseFailure(.executionInvalid, ["field": "container_path"])
        }
        guard ExecutionValidation.schemeExists(container: container, scheme: e.scheme) else {
            throw LeaseFailure(.executionInvalid, ["field": "scheme"])
        }
        guard approvals?.projectAuthorization(container: container, scheme: e.scheme, configuration: e.configuration,
                                              action: e.action) != nil else {
            throw LeaseFailure(.projectNotAuthorized, ["action": e.action.rawValue])
        }
        var deviceId: String?
        switch e.destination {
        case .genericSimulator:
            guard e.action == .build else { throw LeaseFailure(.executionInvalid, ["field": "destination"]) }
            if case .none = lease {} else { throw LeaseFailure(.executionInvalid, ["field": "lease"]) }
        case .leasedDevice:
            guard case .active(let d) = lease else {
                throw LeaseFailure(.leaseNotActive, ["reason": "leased_destination_requires_active_lease"])
            }
            deviceId = d
        }
        guard let root = derivedDataRoot else { throw LeaseFailure(.executionInvalid, ["field": "derived_data_root"]) }
        let identity = ExecutionValidation.buildIdentity(container: container, scheme: e.scheme,
                                                         configuration: e.configuration)
        if let b = buildIdentity, b != identity { throw LeaseFailure(.executionInvalid, ["field": "build_identity"]) }
        var canonical = e
        canonical.containerPath = container
        let namespaceId = try authority.read { try $0.authority().namespaceId }
        return ExecutionInfo(request: canonical, derivedDataPath: root + "/" + identity, destinationDeviceId: deviceId,
                             phase: .launching, namespaceId: namespaceId)
    }

    /// Start-time checks: the project authorization still covers the request, and a test destination
    /// is observed booted (xcodebuild would otherwise boot it implicitly; booting needs its own approval).
    private func revalidateExecutionLocked(_ e: ExecutionInfo) throws {
        let r = e.request
        guard approvals?.projectAuthorization(container: r.containerPath, scheme: r.scheme, configuration: r.configuration,
                                              action: r.action) != nil else {
            throw LeaseFailure(.projectNotAuthorized, ["action": r.action.rawValue])
        }
        if r.action == .test, let device = e.destinationDeviceId {
            guard let inv = inventory(), inv.fresh, let state = inv.states[device] else {
                throw LeaseFailure(.deviceNotObserved, ["device_id": device])
            }
            guard state == "Booted" else { throw LeaseFailure(.deviceStateConflict, ["boot_state": state]) }
        }
    }

    /// The client attaches the process it launched. The daemon verifies the identity itself (pilot
    /// finding 1): same pid and start time, same user, an `xcrun`/`xcodebuild` executable whose
    /// `-derivedDataPath` is this execution's managed directory, and, when the caller's pid is known,
    /// that the process is the caller's child. Environment markers are not used: macOS does not expose
    /// the environment of `xcrun`/`xcodebuild`. While the identity is momentarily unreadable (during
    /// `exec`), the answer is `execution_identity_pending` (retry), never a silent success.
    public func attach(sessionId: String, _ p: WorkloadAttachParams, callerPid: Int32? = nil) throws -> WorkloadResult {
        try Self.validateRequestId(p.requestId)
        try Self.validateWorkloadId(p.workloadId)
        guard let processes else { throw LeaseFailure(.executionInvalid, ["reason": "process_observation_unavailable"]) }
        return try lock.withLock {
            try requireSession(sessionId)
            guard var w = active[p.workloadId] else { throw LeaseFailure(.workloadNotFound) }
            guard w.sessionId == sessionId else { throw LeaseFailure(.workloadSessionMismatch) }
            guard w.state == .running, let e = w.execution else {
                throw LeaseFailure(.workloadStateConflict, ["state": w.state.rawValue])
            }
            if e.pid == p.pid, e.pidStartMicroseconds == p.pidStartMicroseconds {
                return WorkloadResult(workload: w, replayed: true)
            }
            guard e.phase == .launching, e.pid == nil else {
                throw LeaseFailure(.workloadStateConflict, ["phase": e.phase.rawValue])
            }
            switch processes.liveness(pid: p.pid, startMicroseconds: p.pidStartMicroseconds) {
            case .gone: throw LeaseFailure(.executionProcessMismatch, ["pid": String(p.pid), "reason": "not_running"])
            case .unknown: throw LeaseFailure(.executionIdentityPending, ["pid": String(p.pid)])
            case .alive: break
            }
            guard processes.owner(pid: p.pid) == getuid() else {
                throw LeaseFailure(.executionProcessMismatch, ["pid": String(p.pid), "reason": "owner"])
            }
            guard let proc = processes.inspect(pid: p.pid), proc.startMicroseconds == p.pidStartMicroseconds,
                  proc.executablePath != nil else {
                throw LeaseFailure(.executionIdentityPending, ["pid": String(p.pid)])
            }
            guard ExecutionIdentity.isPrimary(proc, derivedDataPath: e.derivedDataPath) else {
                throw LeaseFailure(.executionProcessMismatch, ["pid": String(p.pid), "reason": "executable_or_arguments"])
            }
            if let callerPid, let parent = proc.parentPid, parent != callerPid {
                throw LeaseFailure(.executionProcessMismatch, ["pid": String(p.pid), "reason": "not_a_child_of_the_caller"])
            }
            w.execution?.pid = p.pid
            w.execution?.pidStartMicroseconds = p.pidStartMicroseconds
            w.execution?.phase = .running
            launchDeadline[w.id] = nil
            active[w.id] = w
            return WorkloadResult(workload: w, replayed: false)
        }
    }

    /// Process scan, rate-limited; nil when enumeration failed (never treated as "no process").
    private func scanLocked(force: Bool = false) -> [ObservedProcess]? {
        guard let processes else { return nil }
        let mono = clock.now().monotonicNanoseconds
        if !force, mono &- lastScanMono < Self.scanIntervalNanoseconds, lastScanMono != 0 { return cachedScan }
        lastScanMono = mono
        cachedScan = processes.scan()
        return cachedScan
    }

    /// The primary build process of an unattached execution, by verified executable and arguments only.
    private func primaryProcess(_ e: ExecutionInfo, force: Bool) -> (found: ObservedProcess?, known: Bool) {
        guard let list = scanLocked(force: force) else { return (nil, false) }
        return (list.first { ExecutionIdentity.isPrimary($0, derivedDataPath: e.derivedDataPath) }, true)
    }

    /// Records descendants of a running primary (process tree, or inherited marker). Pilot finding 2:
    /// they are related activity, never the primary.
    private func trackDescendantsLocked(_ w: inout WorkloadRecord, primaryPid: Int32) {
        guard let e = w.execution, let list = scanLocked() else { return }
        let tree = Set(ExecutionIdentity.descendants(of: primaryPid, in: list).map(\.pid))
        var set = related[w.id] ?? []
        for p in list where p.pid != primaryPid {
            if ExecutionIdentity.classify(p, primaryPid: primaryPid, derivedDataPath: e.derivedDataPath, workloadId: w.id,
                                          treeMembers: tree) == .descendant, set.count < 256 {
                set.insert(ProcessKey(pid: p.pid, start: p.startMicroseconds))
            }
        }
        related[w.id] = set
    }

    /// Tracked descendants still alive (unknown counts as alive).
    private func liveDescendantsLocked(_ id: String) -> Set<ProcessKey> {
        guard let processes else { return related[id] ?? [] }
        let live = (related[id] ?? []).filter { processes.liveness(pid: $0.pid, startMicroseconds: $0.start) != .gone }
        related[id] = live
        return live
    }

    /// After the primary exited: surviving descendants keep the reservation for a bounded grace; then
    /// they are reported as detached helpers. Returns true when the execution may end.
    private func descendantsSettledLocked(_ w: inout WorkloadRecord, mono: UInt64) -> Bool {
        let live = liveDescendantsLocked(w.id)
        if live.isEmpty {
            w.execution?.relatedProcessCount = nil
            return true
        }
        let goneAt = primaryGoneAt[w.id] ?? mono
        primaryGoneAt[w.id] = goneAt
        if mono &- goneAt >= ExecutionIdentity.descendantGraceNanoseconds {
            w.execution?.relatedProcessCount = nil
            w.execution?.detachedHelperCount = live.count
            return true
        }
        w.execution?.relatedProcessCount = live.count
        return false
    }

    /// Completion and cancellation of a started execution need positive evidence that it is gone.
    private func requireExecutionGoneLocked(_ w: inout WorkloadRecord) throws {
        guard let e = w.execution else { return }
        if let pid = e.pid, let start = e.pidStartMicroseconds {
            guard let processes, processes.liveness(pid: pid, startMicroseconds: start) == .gone else {
                throw LeaseFailure(.executionStillRunning, ["pid": String(pid)])
            }
            guard descendantsSettledLocked(&w, mono: clock.now().monotonicNanoseconds) else {
                active[w.id] = w
                throw LeaseFailure(.executionStillRunning, ["reason": "related_processes_running",
                                                            "count": String(w.execution?.relatedProcessCount ?? 0)])
            }
            return
        }
        // Never attached: the client may have launched it anyway. A fresh scan must find no primary.
        let (found, known) = primaryProcess(e, force: true)
        if let found {
            w.execution?.pid = found.pid
            w.execution?.pidStartMicroseconds = found.startMicroseconds
            w.execution?.phase = .running
            launchDeadline[w.id] = nil
            active[w.id] = w
            throw LeaseFailure(.executionStillRunning, ["pid": String(found.pid)])
        }
        guard known else { throw LeaseFailure(.executionStillRunning, ["reason": "process_scan_unavailable"]) }
    }

    /// Tick supervision of one started execution. Positive "gone" evidence ends it; anything else keeps
    /// it accounted (orphaned when its session, lease or run deadline ended).
    private func superviseExecutionLocked(_ w0: WorkloadRecord, now: MeasurementTimestamp) {
        var w = w0
        guard let e = w.execution else { return }
        let mono = now.monotonicNanoseconds
        var orphan: PolicyReasonCode?
        if !authority.isSessionActive(w.sessionId) {
            orphan = e.recovered ? .survivingWorkload : .sessionEnded
        } else if let leaseId = w.leaseId,
                  authority.recovery != nil || (try? authority.read { try $0.lease(leaseId) })?.state != .active {
            orphan = .leaseLost
        } else if let d = runDeadline[w.id], mono >= d {
            orphan = .runDeadlineExceeded
        }
        if let pid = e.pid, let start = e.pidStartMicroseconds {
            switch processes?.liveness(pid: pid, startMicroseconds: start) ?? .unknown {
            case .gone:
                if descendantsSettledLocked(&w, mono: mono) {
                    w.execution?.phase = .exited
                    active[w.id] = w
                    endLocked(w.id, .ended, .processExited, now: now)
                    return
                }
                w.execution?.phase = .exited
                active[w.id] = w
                return
            case .alive:
                trackDescendantsLocked(&w, primaryPid: pid)
                let live = related[w.id]?.count ?? 0
                w.execution?.relatedProcessCount = live > 0 ? live : nil
            case .unknown:
                break
            }
        } else {
            // Not attached: decide only after the launch deadline (or once the session is gone).
            let due = (launchDeadline[w.id].map { mono >= $0 } ?? true) || orphan != nil
            if due {
                let (found, known) = primaryProcess(e, force: false)
                if let found {
                    w.execution?.pid = found.pid
                    w.execution?.pidStartMicroseconds = found.startMicroseconds
                    w.execution?.phase = orphan == nil ? .running : .orphaned
                    launchDeadline[w.id] = nil
                } else if known {
                    endLocked(w.id, .ended, .launchUnconfirmed, now: now)
                    return
                }
            }
        }
        if let orphan, w.execution?.phase != .orphaned || w.execution?.orphanReason != orphan {
            w.execution?.phase = .orphaned
            w.execution?.orphanReason = orphan
        }
        active[w.id] = w
    }

    /// After a restart: Loadvian builds of this namespace that are still running are recognized by their
    /// executable and their managed `-derivedDataPath` under this daemon's state directory, and are
    /// accounted again until they exit. They have no session and never get a new one.
    private func recoverSurvivingExecutions() {
        guard let processes, let root = derivedDataRoot, let list = processes.scan() else { return }
        let now = clock.now()
        lock.withLock {
            for proc in list {
                guard let r = ExecutionIdentity.recover(proc, derivedDataRoot: root),
                      !active.values.contains(where: { $0.execution?.derivedDataPath == r.derivedDataPath }) else { continue }
                let id = LeaseIdentifiers.generate(prefix: Self.workloadPrefix)
                let category: WorkloadCategory = r.request.action == .test ? .test : .build
                let evaluation = PolicyEvaluation(decision: .allow, reasons: [PolicyReason(.survivingWorkload, blocking: false)])
                let record = WorkloadRecord(
                    id: id, sessionId: "", requestId: "recovered", category: category, projectId: "unknown",
                    buildIdentity: r.buildIdentity, leaseId: nil, deviceId: r.destinationDeviceId, label: nil, state: .running,
                    lastEvaluation: evaluation, createdAt: now.wallClock, startedAt: now.wallClock,
                    execution: ExecutionInfo(request: r.request, derivedDataPath: r.derivedDataPath,
                                             destinationDeviceId: r.destinationDeviceId, phase: .orphaned, pid: proc.pid,
                                             pidStartMicroseconds: proc.startMicroseconds,
                                             orphanReason: .survivingWorkload, recovered: true))
                active[id] = record
            }
        }
    }

    /// Probe activity source: a started or admitted execution targets the device.
    public func isDeviceBusy(_ deviceId: String) -> Bool {
        lock.withLock {
            active.values.contains {
                $0.state.holdsReservation && ($0.execution?.destinationDeviceId == deviceId || $0.deviceId == deviceId)
                    && ($0.execution != nil || $0.state == .running)
            }
        }
    }

    /// Admitted or running workloads (M7-B cleanup reservations).
    /// M7-B.1 (H2): creates a DerivedData cleanup reservation atomically with the active-work check.
    public func reserveCleanup(_ p: CleanupReserveParams, owner: CleanupReservationBook.Owner,
                               book: CleanupReservationBook) throws -> CleanupReservation {
        try lock.withLock {
            let n = active.values.filter { $0.state == .admitted || $0.state == .running }.count
            return try book.reserve(p, owner: owner, facts: CleanupReservationBook.WorkFacts(
                managedDevices: [], leasedDevice: false, deviceBusy: false, activeWorkloads: n))
        }
    }

    public func activeWorkCount() -> Int {
        lock.withLock { active.values.filter { $0.state == .admitted || $0.state == .running }.count }
    }

    public func executionCounts() -> (running: Int, orphaned: Int) {
        lock.withLock {
            let started = active.values.compactMap { $0.state == .running ? $0.execution : nil }
            return (started.filter { $0.phase != .orphaned }.count, started.filter { $0.phase == .orphaned }.count)
        }
    }

    /// Test support: counts of reserved and queued workloads.
    var countsForTesting: (reserved: Int, queued: Int) {
        lock.withLock { (active.values.filter(\.state.holdsReservation).count, queue.count) }
    }
}
