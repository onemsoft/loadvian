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
///   survive a crash or restart.
/// Lock order: coordinator → authority. The authority never calls the coordinator.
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

    public init(authority: LeaseAuthority, clock: any SRMClock, configuration: PolicyConfiguration = .standard,
                limits: CoordinatorLimits = .standard, observe: @escaping @Sendable () -> PolicyObservation) {
        self.authority = authority
        self.clock = clock
        self.configuration = configuration
        self.limits = limits
        self.observe = observe
        startedMilliseconds = Self.ms(clock.now().monotonicNanoseconds)
    }

    static func ms(_ nanoseconds: UInt64) -> Int64 { Int64(nanoseconds / 1_000_000) }

    private var health: EngineHealth {
        if authority.isShuttingDown { return .shuttingDown }
        if authority.recovery != nil { return .recovery }
        return .normal
    }

    // MARK: - Validation helpers

    private func requireMutableLocked() throws {
        if authority.isShuttingDown { throw LeaseFailure(.shuttingDown) }
        if let r = authority.recovery { throw LeaseFailure(.recoveryMode, ["reason": r.reason.rawValue]) }
        guard authority.namespaceKind == .test else { throw LeaseFailure(.notTestNamespace) }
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
    }

    private func evaluateLocked(_ request: WorkloadRequest, load: CoordinatorLoad, nowMs: Int64) -> PolicyEvaluation {
        let observation = observe()
        noteObservationLocked(observation, nowMs: nowMs)
        let state = PolicyEngineState(health: health, nowMilliseconds: nowMs, startedMilliseconds: startedMilliseconds,
                                      lastConstrainedMilliseconds: lastConstrainedMilliseconds,
                                      lastHeavyAdmissionMilliseconds: lastHeavyAdmissionMilliseconds)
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
                                          lastHeavyAdmissionMilliseconds: lastHeavyAdmissionMilliseconds)
            var reserved: [String: Int] = [:]
            for w in active.values where w.state.holdsReservation { reserved[w.category.rawValue, default: 0] += 1 }
            return PolicyStatusResult(
                namespaceKind: authority.namespaceKind, health: health, mutationsEnabled: authority.namespaceKind == .test,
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
        if p.leaseId != nil, !p.category.requiresDeviceLease {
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
            let now = clock.now()
            let nowMs = Self.ms(now.monotonicNanoseconds)
            let lease = leaseState(sessionId: sessionId, leaseId: p.leaseId, fence: p.fence)
            let request = WorkloadRequest(category: p.category, projectId: p.project, buildIdentity: p.buildIdentity,
                                          lease: lease)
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
                                        buildIdentity: p.buildIdentity, leaseId: p.leaseId, deviceId: deviceId,
                                        label: p.label, state: .queued, lastEvaluation: evaluation, createdAt: now.wallClock)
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
        if w.category.isHeavy { lastHeavyAdmissionMilliseconds = Self.ms(now.monotonicNanoseconds) }
    }

    /// `admitted → running`. A new-work boundary: refused during shutdown and recovery; simulator work
    /// needs its lease in the active phase now (grace keeps the reservation but authorizes nothing).
    public func start(sessionId: String, _ p: WorkloadMutationParams) throws -> WorkloadResult {
        try mutate(sessionId: sessionId, p, method: .workloadStart, newWork: true) { w, now in
            guard w.state == .admitted else {
                throw LeaseFailure(.workloadStateConflict, ["state": w.state.rawValue])
            }
            if w.category.requiresDeviceLease {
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
            self.active[w.id] = w
            return w
        }
    }

    /// Completion report: releases the reservation. Allowed while draining or in recovery (it only
    /// gives authority back, like a lease surrender).
    public func complete(sessionId: String, _ p: WorkloadMutationParams) throws -> WorkloadResult {
        guard let outcome = p.outcome else { throw LeaseFailure(.invalidParams, ["field": "outcome"]) }
        return try mutate(sessionId: sessionId, p, method: .workloadComplete, newWork: false) { w, now in
            guard w.state.holdsReservation else { throw LeaseFailure(.workloadStateConflict, ["state": w.state.rawValue]) }
            return self.endLocked(w.id, outcome == .succeeded ? .completed : .failed,
                                  outcome == .succeeded ? .workloadCompleted : .workloadFailed, now: now) ?? w
        }
    }

    public func cancel(sessionId: String, _ p: WorkloadMutationParams) throws -> WorkloadResult {
        try mutate(sessionId: sessionId, p, method: .workloadCancel, newWork: false) { w, now in
            guard !w.state.isTerminal else { throw LeaseFailure(.workloadStateConflict, ["state": w.state.rawValue]) }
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
            } else {
                guard authority.namespaceKind == .test else { throw LeaseFailure(.notTestNamespace) }
            }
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

    /// Test support: counts of reserved and queued workloads.
    var countsForTesting: (reserved: Int, queued: Int) {
        lock.withLock { (active.values.filter(\.state.holdsReservation).count, queue.count) }
    }
}
