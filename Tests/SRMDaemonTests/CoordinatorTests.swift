import Foundation
import XCTest
import IPCKit
import LeaseKit
import PolicyKit
import SRMCore
import StateStore
@testable import SRMDaemon

/// Mutable observation for deterministic coordinator tests.
final class ObservationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: PolicyObservation
    init(_ v: PolicyObservation) { value = v }
    func set(_ v: PolicyObservation) { lock.withLock { value = v } }
    func get() -> PolicyObservation { lock.withLock { value } }

    static func signals(_ p: PressureLevel = .normal) -> PolicyObservation {
        PolicyObservation(status: .fresh, signals: HostSignals(pressure: p, swapOutBytesPerSecond: 0, cpuBusyPercent: 10,
                                                               diskAvailableBytes: 200 * 1_073_741_824),
                          ageMilliseconds: 500)
    }
}

/// Phase 05 coordinator: ManualClock, real StateStore and LeaseAuthority, injected observations.
final class CoordinatorTests: XCTestCase {
    var dirs: DaemonDirs!
    var clock: ManualClock!
    var observation: ObservationBox!
    var authority: LeaseAuthority!
    var coordinator: WorkloadCoordinator!
    var sequences: [String: Int64] = [:]
    let peer = PeerCredentials(uid: getuid(), gid: getgid(), pid: getpid(), pidStartMicroseconds: nil)

    /// Tests isolate one rule at a time: no warm-up, no cooldown unless a test sets them.
    var policy = PolicyConfiguration(heavyAdmissionCooldownMilliseconds: 0, constrainedExitHoldMilliseconds: 1_000,
                                     startupWarmupMilliseconds: 0)

    override func setUp() {
        dirs = DaemonDirs()
        clock = ManualClock()
        observation = ObservationBox(ObservationBox.signals())
        sequences = [:]
    }

    override func tearDown() {
        authority?.close(recordStop: true)
        dirs = nil
    }

    func make(limits: CoordinatorLimits = .standard) throws {
        try FileManager.default.createDirectory(atPath: dirs.state, withIntermediateDirectories: true)
        guard case .ready(let store) = StateStore.open(path: dirs.database, namespaceKind: .test,
                                                       now: clock.now().wallClock) else {
            throw LeaseFailure(.internalError)
        }
        let restart = try store.registerInstance(id: "ins_test", pid: getpid(), bootSession: nil, now: clock.now().wallClock)
        _ = try store.enrollFixture(Fixtures.pool(2).specs, now: clock.now().wallClock)
        var timing = LeaseTiming.standard
        timing.reconcileIntervalMilliseconds = 0
        authority = LeaseAuthority(store: store, recovery: nil, clock: clock, timing: timing, namespaceKind: .test,
                                   probe: FixtureWorkloadProbe(), instanceId: "ins_test", restart: restart)
        let box = observation!
        coordinator = WorkloadCoordinator(authority: authority, clock: clock, configuration: policy, limits: limits,
                                          observe: { box.get() })
    }

    func session() throws -> String {
        try authority.openSession(SessionOpenParams(label: "t", clientKind: "test", bindToConnection: false,
                                                    expectedNamespaceKind: .test), peer: peer).session.id
    }

    func submit(_ s: String, _ category: WorkloadCategory = .build, project: String = "proj", identity: String? = nil,
                wait: Int64? = nil, request: String = UUID().uuidString, lease: LeaseGrantResult? = nil,
                fence: FencingToken? = nil) throws -> WorkloadSubmitResult {
        try coordinator.submit(sessionId: s, WorkloadSubmitParams(requestId: request, category: category, project: project,
                                                                  buildIdentity: identity, leaseId: lease?.lease?.id,
                                                                  fence: fence ?? lease?.fence, waitMilliseconds: wait))
    }

    func op(_ s: String, _ w: WorkloadRecord?, outcome: WorkloadOutcome? = nil) -> WorkloadMutationParams {
        WorkloadMutationParams(requestId: UUID().uuidString, workloadId: w?.id ?? "", outcome: outcome)
    }

    func code(_ body: () throws -> Void) -> LeaseReasonCode? {
        do {
            try body()
            return nil
        } catch let f as LeaseFailure {
            return f.code
        } catch {
            return .internalError
        }
    }

    func state(_ w: WorkloadRecord?) throws -> WorkloadState { try coordinator.inspect(w!.id).state }

    func acquire(_ s: String, ttl: Int64 = 60_000) throws -> LeaseGrantResult {
        let n = (sequences[s] ?? 0) + 1
        sequences[s] = n
        return try authority.acquire(sessionId: s, AcquireParams(requestId: UUID().uuidString, sequence: n, pool: "p",
                                                                 project: "proj", ttlMilliseconds: ttl))
    }

    // MARK: -

    func testNormalAdmissionLifecycleReleasesReservation() throws {
        try make()
        let s = try session()
        let r = try submit(s)
        XCTAssertEqual(r.status, .admitted)
        XCTAssertEqual(r.evaluation.decision, .allow)
        XCTAssertEqual(coordinator.countsForTesting.reserved, 1)
        XCTAssertEqual(try coordinator.start(sessionId: s, op(s, r.workload)).workload.state, .running)
        let done = try coordinator.complete(sessionId: s, op(s, r.workload, outcome: .succeeded)).workload
        XCTAssertEqual(done.state, .completed)
        XCTAssertEqual(done.endReason, .workloadCompleted)
        XCTAssertEqual(coordinator.countsForTesting.reserved, 0)
        // A terminal workload cannot be completed again.
        XCTAssertEqual(code { _ = try self.coordinator.complete(sessionId: s, self.op(s, r.workload, outcome: .failed)) },
                       .workloadStateConflict)
    }

    /// D-456: the first build is measured from its admission; the queued second one starts as soon as that is known to be little.
    func testASecondBuildStartsBesideASmallOne() throws {
        policy = PolicyConfiguration(startupWarmupMilliseconds: 0, smallBuilds: SmallBuildRule())
        try make()
        func available(_ gb: Double) {
            var o = ObservationBox.signals()
            o.signals?.memoryAvailableBytes = Int64(gb * 1_073_741_824)
            observation.set(o)
        }
        available(5)
        let (a, b, c) = (try session(), try session(), try session())
        let first = try submit(a, project: "one")
        XCTAssertEqual(first.status, .admitted)
        let second = try submit(b, project: "two", wait: 120_000)
        XCTAssertEqual(second.status, .queued)
        clock.advance(seconds: 20)
        coordinator.tick()
        XCTAssertEqual(try state(second.workload), .queued, "admitted is not running: nothing was measured")
        _ = try coordinator.start(sessionId: a, op(a, first.workload))
        coordinator.tick()
        available(4.4)
        clock.advance(seconds: 14)
        coordinator.tick()
        XCTAssertEqual(try state(second.workload), .queued)
        clock.advance(seconds: 2)
        coordinator.tick()
        XCTAssertEqual(try state(second.workload), .admitted)
        _ = try coordinator.start(sessionId: b, op(b, second.workload))
        // A third waits for both, also when one of them ends: what the rest takes was not measured.
        let third = try submit(c, project: "three", wait: 300_000)
        _ = try coordinator.complete(sessionId: a, op(a, first.workload, outcome: .succeeded))
        clock.advance(seconds: 60)
        coordinator.tick()
        XCTAssertEqual(try state(third.workload), .queued)
        _ = try coordinator.complete(sessionId: b, op(b, second.workload, outcome: .succeeded))
        coordinator.tick()
        XCTAssertEqual(try state(third.workload), .admitted)
    }

    func testASecondBuildWaitsForALargeOne() throws {
        policy = PolicyConfiguration(startupWarmupMilliseconds: 0, smallBuilds: SmallBuildRule())
        try make()
        var o = ObservationBox.signals()
        o.signals?.memoryAvailableBytes = 8 * 1_073_741_824
        observation.set(o)
        let (a, b) = (try session(), try session())
        let first = try submit(a, project: "one")
        _ = try coordinator.start(sessionId: a, op(a, first.workload))
        o.signals?.memoryAvailableBytes = 6 * 1_073_741_824
        observation.set(o)
        coordinator.tick()
        // It gives the memory back, but it was large once.
        o.signals?.memoryAvailableBytes = 8 * 1_073_741_824
        observation.set(o)
        let second = try submit(b, project: "two", wait: 120_000)
        clock.advance(seconds: 60)
        coordinator.tick()
        XCTAssertEqual(try state(second.workload), .queued)
    }

    func testUnknownObservationWaitsInQueueUntilFresh() throws {
        try make()
        let s = try session()
        observation.set(.unavailable)
        let rejected = try submit(s)
        XCTAssertEqual(rejected.status, .rejected)
        XCTAssertEqual(rejected.evaluation.reasons.first?.code, .observationUnavailable)
        let queued = try submit(s, wait: 60_000)
        XCTAssertEqual(queued.status, .queued)
        XCTAssertEqual(queued.workload?.queuePosition, 1)
        // Stale is just as unsafe as missing.
        observation.set(PolicyObservation(status: .stale, signals: ObservationBox.signals().signals, ageMilliseconds: 40_000))
        coordinator.tick()
        XCTAssertEqual(try state(queued.workload), .queued)
        XCTAssertEqual(try coordinator.inspect(queued.workload!.id).lastEvaluation.reasons.first?.code, .observationStale)
        // An observed warning starts the hysteresis hold; missing or stale readings never extend it.
        observation.set(ObservationBox.signals(.warning))
        coordinator.tick()
        XCTAssertEqual(try coordinator.inspect(queued.workload!.id).lastEvaluation.reasons.first?.code,
                       .memoryPressureWarning)
        observation.set(ObservationBox.signals())
        coordinator.tick()
        XCTAssertEqual(try coordinator.inspect(queued.workload!.id).lastEvaluation.reasons.first?.code,
                       .constrainedHysteresis)
        clock.advance(seconds: 2)
        coordinator.tick()
        XCTAssertEqual(try state(queued.workload), .admitted)
    }

    /// Regression (Phase 05 test-namespace run): a stale reading after an idle period must not hold a
    /// queued request for the whole hysteresis window once fresh normal signals arrive.
    func testStaleObservationDoesNotExtendHysteresis() throws {
        policy.constrainedExitHoldMilliseconds = 120_000
        try make()
        let s = try session()
        observation.set(PolicyObservation(status: .stale, signals: ObservationBox.signals().signals, ageMilliseconds: 31_000))
        let queued = try submit(s, wait: 120_000)
        XCTAssertEqual(queued.status, .queued)
        XCTAssertEqual(queued.evaluation.reasons.first?.code, .observationStale)
        observation.set(ObservationBox.signals())
        coordinator.tick()
        XCTAssertEqual(try state(queued.workload), .admitted)
    }

    func testConcurrentSubmissionsNeverOvercommit() throws {
        try make()
        let sessions = try (0..<4).map { _ in try session() }
        final class Collector: @unchecked Sendable {
            let lock = NSLock()
            var statuses: [WorkloadSubmitStatus] = []
        }
        let collector = Collector()
        let coordinator = self.coordinator!
        DispatchQueue.concurrentPerform(iterations: 32) { i in
            let s = sessions[i % sessions.count]
            let r = try? coordinator.submit(sessionId: s, WorkloadSubmitParams(
                requestId: "r\(i)", category: .build, project: "proj\(i)", buildIdentity: "id\(i)"))
            collector.lock.withLock { collector.statuses.append(r?.status ?? .rejected) }
        }
        let statuses = collector.statuses
        XCTAssertEqual(statuses.count, 32)
        XCTAssertEqual(statuses.filter { $0 == .admitted }.count, 1)
        XCTAssertEqual(coordinator.countsForTesting.reserved, 1)
        let rejected = coordinator.list(state: nil, limit: 100).workloads
        XCTAssertEqual(rejected.count, 1)
    }

    func testDuplicateIdentityAndIdempotentReplay() throws {
        try make()
        let a = try session()
        let b = try session()
        let first = try submit(a, identity: "app-debug", request: "req-1")
        XCTAssertEqual(first.status, .admitted)
        let replay = try submit(a, identity: "app-debug", request: "req-1")
        XCTAssertTrue(replay.replayed)
        XCTAssertEqual(replay.workload?.id, first.workload?.id)
        XCTAssertEqual(code { _ = try self.submit(a, identity: "other", request: "req-1") }, .idempotencyConflict)
        let dup = try submit(a, .test, identity: "app-debug")
        XCTAssertEqual(dup.evaluation.decision, .deny)
        XCTAssertEqual(dup.evaluation.reasons.first?.code, .duplicateWorkload)
        // Another session waits for the same build identity (it is never shared).
        let other = try submit(b, .simulatorIndependent, identity: "app-debug", wait: 10_000)
        XCTAssertEqual(other.status, .queued)
        XCTAssertTrue(other.evaluation.reasons.contains { $0.code == .buildIdentityBusy })
        XCTAssertEqual(code { _ = try self.coordinator.cancel(sessionId: b, self.op(b, first.workload)) },
                       .workloadSessionMismatch)
    }

    func testQueueFIFOCancellationAndExpiration() throws {
        try make()
        let s = [try session(), try session(), try session()]
        let holder = try submit(s[0])
        XCTAssertEqual(holder.status, .admitted)
        let q1 = try submit(s[1], project: "p1", wait: 600_000)
        let q2 = try submit(s[2], project: "p2", wait: 30_000)
        XCTAssertEqual(q1.workload?.queuePosition, 1)
        XCTAssertEqual(q2.workload?.queuePosition, 2)
        // Light work does not jump the FIFO queue.
        let light = try submit(s[0], .simulatorIndependent, project: "p3")
        XCTAssertEqual(light.status, .rejected)
        XCTAssertEqual(light.evaluation.reasons.first?.code, .queueHasWaiters)
        // Cancel the head: q2 moves up.
        XCTAssertEqual(try coordinator.cancel(sessionId: s[1], op(s[1], q1.workload)).workload.state, .cancelled)
        XCTAssertEqual(try coordinator.inspect(q2.workload!.id).queuePosition, 1)
        // q2's wait expires while the slot is still held.
        clock.advance(seconds: 31)
        coordinator.tick()
        let expired = try coordinator.inspect(q2.workload!.id)
        XCTAssertEqual(expired.state, .expired)
        XCTAssertEqual(expired.endReason, .queueWaitExpired)
        // Releasing the holder admits the next queued request.
        let q3 = try submit(s[1], project: "p4", wait: 600_000)
        XCTAssertEqual(q3.status, .queued)
        _ = try coordinator.start(sessionId: s[0], op(s[0], holder.workload))
        _ = try coordinator.complete(sessionId: s[0], op(s[0], holder.workload, outcome: .failed))
        XCTAssertEqual(try state(holder.workload), .failed)
        XCTAssertEqual(try state(q3.workload), .admitted)
    }

    func testLeaseFenceAndGraceAtEveryBoundary() throws {
        try make()
        let a = try session()
        let b = try session()
        let grant = try acquire(a)
        // Valid lease and fence: reuse of the leased device.
        let ok = try submit(a, .simulatorDependent, lease: grant)
        XCTAssertEqual(ok.status, .admitted)
        XCTAssertEqual(ok.evaluation.decision, .reuse)
        XCTAssertEqual(ok.workload?.deviceId, grant.lease?.deviceId)
        // Stale fence and another session's lease are denied, never queued.
        var stale = grant.fence!
        stale.generation -= 1
        let denied = try submit(a, .simulatorDependent, wait: 10_000, lease: grant, fence: stale)
        XCTAssertEqual(denied.status, .rejected)
        XCTAssertEqual(denied.evaluation.reasons.first?.code, .leaseInvalid)
        XCTAssertEqual(denied.evaluation.reasons.first?.args["lease_reason"], "stale_fence")
        let foreign = try submit(b, .simulatorDependent, lease: grant)
        XCTAssertEqual(foreign.evaluation.reasons.first?.args["lease_reason"], "lease_session_mismatch")
        // Without a lease: deferred, no device is booted or adopted.
        let none = try submit(b, .simulatorDependent)
        XCTAssertEqual(none.evaluation.decision, .defer)
        // Grace: the reservation stays, but starting new work is refused.
        clock.advance(seconds: 61)
        XCTAssertEqual(code { _ = try self.coordinator.start(sessionId: a, self.op(a, ok.workload)) }, .leaseNotActive)
        XCTAssertEqual(try state(ok.workload), .admitted)
        XCTAssertEqual(try submit(a, .simulatorDependent, lease: grant).evaluation.reasons.first?.code, .leaseNotAuthorizing)
        // After grace the lease ends and the reservation is released.
        clock.advance(seconds: 121)
        authority.tick()
        coordinator.tick()
        let lost = try coordinator.inspect(ok.workload!.id)
        XCTAssertEqual(lost.state, .ended)
        XCTAssertEqual(lost.endReason, .leaseLost)
    }

    func testReservationReleasedOnSessionEndAndStartTimeout() throws {
        try make()
        let a = try session()
        let b = try session()
        let r = try submit(a)
        _ = try authority.closeSession(sessionId: a)
        coordinator.tick()
        XCTAssertEqual(try coordinator.inspect(r.workload!.id).endReason, .sessionEnded)
        XCTAssertEqual(coordinator.countsForTesting.reserved, 0)
        let late = try submit(b)
        XCTAssertEqual(late.status, .admitted)
        clock.advance(seconds: 61)
        coordinator.tick()
        XCTAssertEqual(try coordinator.inspect(late.workload!.id).endReason, .admissionStartTimeout)
        XCTAssertEqual(coordinator.countsForTesting.reserved, 0)
    }

    func testShutdownGrantsNothingButAllowsRelease() throws {
        try make()
        let a = try session()
        let b = try session()
        let holder = try submit(a)
        let queued = try submit(b, project: "p2", wait: 600_000)
        let admittedLight = try submit(a, .simulatorIndependent, project: "p3")
        XCTAssertEqual(admittedLight.status, .rejected) // queue has a waiter
        authority.beginShutdown()
        XCTAssertEqual(code { _ = try self.submit(b, .simulatorIndependent, project: "p4") }, .shuttingDown)
        XCTAssertEqual(code { _ = try self.coordinator.start(sessionId: a, self.op(a, holder.workload)) }, .shuttingDown)
        XCTAssertEqual(try coordinator.complete(sessionId: a, op(a, holder.workload, outcome: .succeeded)).workload.state,
                       .completed)
        coordinator.tick()
        XCTAssertEqual(try state(queued.workload), .queued)
        XCTAssertEqual(coordinator.status().health, .shuttingDown)
    }

    func testRecoveryRefusesNewWorkAndRevokesDeviceReservations() throws {
        try make()
        let a = try session()
        let grant = try acquire(a)
        let device = try submit(a, .simulatorDependent, lease: grant)
        let build = try submit(a, project: "p2")
        XCTAssertEqual(build.status, .admitted)
        authority.enterRecovery(.invariantViolation, detail: "test")
        XCTAssertEqual(code { _ = try self.submit(a, .simulatorIndependent, project: "p3") }, .recoveryMode)
        coordinator.tick()
        XCTAssertEqual(try coordinator.inspect(device.workload!.id).endReason, .leaseLost)
        // Existing non-device work is never terminated; only new work is refused.
        XCTAssertEqual(try state(build.workload), .admitted)
        XCTAssertEqual(try coordinator.cancel(sessionId: a, op(a, build.workload)).workload.state, .cancelled)
    }

    func testPressureNeverTerminatesRunningWork() throws {
        try make()
        let a = try session()
        let r = try submit(a)
        _ = try coordinator.start(sessionId: a, op(a, r.workload))
        observation.set(ObservationBox.signals(.critical))
        coordinator.tick()
        XCTAssertEqual(try state(r.workload), .running)
        let next = try submit(a, .simulatorIndependent, project: "p2")
        XCTAssertEqual(next.status, .rejected)
        XCTAssertEqual(next.evaluation.reasons.first?.code, .memoryPressureCritical)
    }
}
