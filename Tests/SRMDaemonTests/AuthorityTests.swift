import Foundation
import SQLite3
import XCTest
import IPCKit
import LeaseKit
import SRMCore
import StateStore
@testable import SRMDaemon

/// Deterministic authority tests: ManualClock, in-process StateStore, fixture workload probe.
final class AuthorityTests: XCTestCase {
    var dirs: DaemonDirs!
    var clock: ManualClock!
    var probe: FixtureWorkloadProbe!
    var faults: StoreFaults!
    var timing = LeaseTiming.standard
    var maxSessionsPerPeer = 32
    /// Per-session mutation sequence numbers (protocol v2, F-15).
    var sequences: [String: Int64] = [:]

    func next(_ session: String) -> Int64 {
        let n = (sequences[session] ?? 0) + 1
        sequences[session] = n
        return n
    }

    override func setUp() {
        dirs = DaemonDirs()
        clock = ManualClock()
        probe = FixtureWorkloadProbe()
        faults = StoreFaults()
        timing = LeaseTiming.standard
        timing.reconcileIntervalMilliseconds = 0
        maxSessionsPerPeer = 32
        sequences = [:]
    }

    override func tearDown() { dirs = nil }

    func makeAuthority(kind: AuthorityNamespaceKind = .test, devices: Int = 2,
                       probeExecution: LeaseAuthority.ProbeExecution = .inline) throws -> LeaseAuthority {
        try FileManager.default.createDirectory(atPath: dirs.state, withIntermediateDirectories: true)
        guard case .ready(let store) = StateStore.open(path: dirs.database, namespaceKind: kind, now: clock.now().wallClock,
                                                       options: .init(faults: faults)) else {
            XCTFail("store")
            throw LeaseFailure(.internalError)
        }
        let restart = try store.registerInstance(id: "ins_test", pid: getpid(), bootSession: nil, now: clock.now().wallClock)
        if kind == .test { _ = try store.enrollFixture(Fixtures.pool(devices).specs, now: clock.now().wallClock) }
        return LeaseAuthority(store: store, recovery: nil, clock: clock, timing: timing, namespaceKind: kind, probe: probe,
                              instanceId: "ins_test", restart: restart, probeExecution: probeExecution,
                              maxSessionsPerPeer: maxSessionsPerPeer)
    }

    let peer = PeerCredentials(uid: getuid(), gid: getgid(), pid: getpid(), pidStartMicroseconds: nil)

    func session(_ a: LeaseAuthority, bound: Bool = false) throws -> SessionOpenResult {
        try a.openSession(SessionOpenParams(label: "test", clientKind: "test", bindToConnection: bound,
                                            expectedNamespaceKind: a.namespaceKind), peer: peer)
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

    func acquire(_ a: LeaseAuthority, _ s: String, device: String? = nil, pool: String? = "p", ttl: Int64 = 60_000,
                 wait: Bool? = nil, request: String = UUID().uuidString, seq: Int64? = nil) throws -> LeaseGrantResult {
        if let seq { sequences[s] = max(sequences[s] ?? 0, seq) }
        return try a.acquire(sessionId: s, AcquireParams(requestId: request, sequence: seq ?? next(s),
                                                  pool: device == nil ? pool : nil, deviceId: device,
                                                  project: "proj", ttlMilliseconds: ttl, wait: wait,
                                                  waitMilliseconds: wait == true ? 30_000 : nil))
    }

    func fence(_ s: String, _ g: LeaseGrantResult, request: String = UUID().uuidString, seq: Int64? = nil,
               ttl: Int64? = nil, token: FencingToken? = nil) -> LeaseFenceParams {
        if let seq { sequences[s] = max(sequences[s] ?? 0, seq) }
        return LeaseFenceParams(requestId: request, sequence: seq ?? next(s), leaseId: g.lease!.id, fence: token ?? g.fence!,
                         ttlMilliseconds: ttl)
    }

    func validate(_ a: LeaseAuthority, _ s: String, _ g: LeaseGrantResult) throws -> LeaseValidateResult {
        try a.validate(sessionId: s, LeaseValidateParams(leaseId: g.lease!.id, fence: g.fence!))
    }

    func availability(_ a: LeaseAuthority, _ id: String) throws -> DeviceAvailability? { try a.store?.device(id)?.availability }

    // MARK: -

    func testExpiryUsesMonotonicDeadlinePlusGraceThenReconciles() throws {
        let a = try makeAuthority()
        let s = try session(a).session.id
        let g = try acquire(a, s, device: "synthetic-0", ttl: 10_000)
        XCTAssertEqual(g.status, .granted)
        probe.set("synthetic-0", .idle)
        clock.advance(seconds: 10 + 119)
        a.tick()
        XCTAssertEqual(try a.store?.lease(g.lease!.id)?.state, .active, "grace not over yet")
        clock.advance(seconds: 2)
        a.tick()
        XCTAssertEqual(try a.store?.lease(g.lease!.id)?.endReason, .leaseExpired)
        // Same tick reconciled with an idle observation → available.
        XCTAssertEqual(try availability(a, "synthetic-0"), .available)
    }

    func testWallClockAdjustmentDoesNotChangeExpiry() throws {
        let a = try makeAuthority()
        let s = try session(a).session.id
        let g = try acquire(a, s, device: "synthetic-0", ttl: 60_000)
        clock.adjustWallClock(seconds: 3 * 3_600)
        a.tick()
        XCTAssertEqual(try a.store?.lease(g.lease!.id)?.state, .active)
        XCTAssertEqual(a.clockStatus.wallClockAdjustments, 1)
        clock.adjustWallClock(seconds: -7 * 3_600)
        clock.advance(seconds: 30)
        a.tick()
        XCTAssertEqual(try a.store?.lease(g.lease!.id)?.state, .active)
        XCTAssertEqual(a.clockStatus.wallClockAdjustments, 2)
    }

    func testSleepCountsTowardsExpiry() throws {
        let a = try makeAuthority()
        let s = try session(a).session.id
        let g = try acquire(a, s, device: "synthetic-0", ttl: 60_000)
        clock.sleep(seconds: 3_600)
        a.tick()
        XCTAssertEqual(try a.store?.lease(g.lease!.id)?.endReason, .leaseExpired)
        XCTAssertEqual(a.clockStatus.sleepIntervalsDetected, 1)
        // The idle session also expired during the sleep (conservative).
        XCTAssertFalse(a.isSessionActive(s))
    }

    func testUnknownWorkloadQuarantinesAndBusyIsBounded() throws {
        let a = try makeAuthority()
        let s = try session(a).session.id
        let g0 = try acquire(a, s, device: "synthetic-0")
        let g1 = try acquire(a, s, device: "synthetic-1")
        probe.set("synthetic-0", .unknown)
        probe.set("synthetic-1", .busy)
        _ = try a.release(sessionId: s, fence(s, g0))
        _ = try a.release(sessionId: s, fence(s, g1))
        a.tick()
        XCTAssertEqual(try availability(a, "synthetic-0"), .quarantined)
        XCTAssertEqual(try a.store?.device("synthetic-0")?.availabilityReason, .workloadUnknown)
        XCTAssertEqual(try availability(a, "synthetic-1"), .reconciling)
        clock.advance(seconds: 599)
        a.tick()
        XCTAssertEqual(try availability(a, "synthetic-1"), .reconciling)
        clock.advance(seconds: 2)
        a.tick()
        XCTAssertEqual(try availability(a, "synthetic-1"), .quarantined)
        XCTAssertEqual(try a.store?.device("synthetic-1")?.availabilityReason, .reconcileTimeout)
        // Quarantine is never left automatically, even if the workload later looks idle.
        probe.set("synthetic-0", .idle)
        clock.advance(seconds: 60)
        a.tick()
        XCTAssertEqual(try availability(a, "synthetic-0"), .quarantined)
    }

    /// A failed quarantine transition is never swallowed: the device stays `reconciling` (never granted),
    /// the failure is visible in health, and the reconcile bound fires again on the next tick.
    func testFailedQuarantineTransitionIsRetriedAndStaysFailClosed() throws {
        let a = try makeAuthority()
        let s = try session(a).session.id
        let g = try acquire(a, s, device: "synthetic-1")
        probe.set("synthetic-1", .busy)
        _ = try a.release(sessionId: s, fence(s, g))
        a.tick()
        XCTAssertEqual(try availability(a, "synthetic-1"), .reconciling)
        clock.advance(seconds: 601)
        faults.failNextWritesBusy(1, operation: "availability.transition")
        a.tick()
        XCTAssertEqual(try availability(a, "synthetic-1"), .reconciling, "the busy transition rolled back")
        XCTAssertEqual(a.health.lastDeadlineFailure, .storeBusy)
        XCTAssertNil(a.recovery, "busy is transient")
        a.tick() // no clock advance: the bound must still be known and fire again
        XCTAssertEqual(try availability(a, "synthetic-1"), .quarantined)
        XCTAssertEqual(try a.store?.device("synthetic-1")?.availabilityReason, .reconcileTimeout)
    }

    func testRenewKeepsLeaseAliveAndStaleFenceIsRejected() throws {
        let a = try makeAuthority()
        let s = try session(a).session.id
        let g = try acquire(a, s, device: "synthetic-0", ttl: 30_000)
        clock.advance(seconds: 25)
        _ = try a.renew(sessionId: s, fence(s, g, ttl: 30_000))
        clock.advance(seconds: 25 + 120)
        a.tick()
        XCTAssertEqual(try a.store?.lease(g.lease!.id)?.state, .active)
        var stale = g.fence!
        stale.generation -= 1
        XCTAssertEqual(code { _ = try a.release(sessionId: s, self.fence(s, g, token: stale)) }, .staleFence)
    }

    func testIdempotentReplayAndConflict() throws {
        let a = try makeAuthority()
        let s = try session(a).session.id
        let first = try acquire(a, s, request: "req-1", seq: 1)
        let replay = try acquire(a, s, request: "req-1", seq: 1)
        XCTAssertTrue(replay.replayed)
        XCTAssertEqual(replay.lease?.id, first.lease?.id)
        XCTAssertEqual(try a.store?.leases(state: .active, limit: 10).count, 1)
        XCTAssertNotNil(replay.fence, "active lease of the same session: the fence is still usable")
        XCTAssertEqual(replay.current?.phase, .active)
        XCTAssertEqual(code { _ = try self.acquire(a, s, device: "synthetic-1", request: "req-1", seq: 1) },
                       .idempotencyConflict)
        sequences[s] = 1
        let r1 = try a.release(sessionId: s, fence(s, first, request: "rel-1", seq: 2))
        let r2 = try a.release(sessionId: s, fence(s, first, request: "rel-1", seq: 2))
        XCTAssertFalse(r1.replayed)
        XCTAssertTrue(r2.replayed)
        XCTAssertNil(r2.fence)
        XCTAssertEqual(r2.current.phase, .ended)
        XCTAssertEqual(code { _ = try a.release(sessionId: s, self.fence(s, first, request: "rel-2", seq: 3)) },
                       .leaseNotActive)
    }

    func testSessionIdleExpiryEndsLeasesAndReconnectCannotRestoreAuthority() throws {
        let a = try makeAuthority()
        let opened = try session(a)
        let s = opened.session.id
        let g = try acquire(a, s, ttl: 8 * 3_600_000)
        clock.advance(seconds: 15 * 60 + 1)
        a.tick()
        XCTAssertFalse(a.isSessionActive(s))
        XCTAssertEqual(try a.store?.lease(g.lease!.id)?.endReason, .sessionExpired)
        XCTAssertEqual(code { _ = try a.resumeSession(SessionResumeParams(sessionId: s, token: opened.token, expectedNamespaceKind: .test)) },
                       .sessionNotActive)
        XCTAssertEqual(code { _ = try self.acquire(a, s) }, .sessionNotActive)
    }

    func testResumeRequiresTokenAndRefusesBoundSessions() throws {
        let a = try makeAuthority()
        let opened = try session(a)
        XCTAssertEqual(code { _ = try a.resumeSession(SessionResumeParams(sessionId: opened.session.id, token: "wrong", expectedNamespaceKind: .test)) },
                       .sessionTokenMismatch)
        XCTAssertEqual(try a.resumeSession(SessionResumeParams(sessionId: opened.session.id, token: opened.token, expectedNamespaceKind: .test)).id,
                       opened.session.id)
        let bound = try session(a, bound: true)
        XCTAssertEqual(code { _ = try a.resumeSession(SessionResumeParams(sessionId: bound.session.id, token: bound.token, expectedNamespaceKind: .test)) },
                       .invalidParams)
        XCTAssertEqual(code { _ = try a.resumeSession(SessionResumeParams(sessionId: "bogus", token: "x", expectedNamespaceKind: .test)) },
                       .invalidIdentifier)
    }

    func testBoundSessionConnectionLossIsHolderLost() throws {
        let a = try makeAuthority()
        let s = try session(a, bound: true).session.id
        let g = try acquire(a, s)
        a.connectionClosed(sessionId: s)
        XCTAssertEqual(try a.store?.lease(g.lease!.id)?.endReason, .holderLost)
        XCTAssertEqual(try a.store?.session(s)?.state, .holderLost)
        // An unbound session survives a disconnect.
        let u = try session(a).session.id
        a.connectionClosed(sessionId: u)
        XCTAssertTrue(a.isSessionActive(u))
    }

    func testQueueGrantFIFOAfterReconcileAndWaitExpiry() throws {
        let a = try makeAuthority(devices: 1)
        let s1 = try session(a).session.id
        let s2 = try session(a).session.id
        let s3 = try session(a).session.id
        let g = try acquire(a, s1)
        let q2 = try acquire(a, s2, wait: true)
        XCTAssertEqual(q2.status, .queued)
        clock.advance(seconds: 1)
        let q3 = try acquire(a, s3, wait: true)
        XCTAssertEqual(try a.queueStatus(sessionId: s3, queueId: q3.queue!.id).position, 2)
        probe.set("synthetic-0", .idle)
        _ = try a.release(sessionId: s1, fence(s1, g))
        a.tick()
        let st2 = try a.queueStatus(sessionId: s2, queueId: q2.queue!.id)
        XCTAssertEqual(st2.queue.state, .granted)
        XCTAssertNotNil(st2.fence)
        XCTAssertEqual(st2.lease?.state, .active)
        // Another session cannot read someone else's queue entry (and never its fence).
        XCTAssertEqual(code { _ = try a.queueStatus(sessionId: s3, queueId: q2.queue!.id) }, .queueNotFound)
        // s3 keeps waiting until its wait deadline (30 s) passes.
        clock.advance(seconds: 30)
        a.tick()
        XCTAssertEqual(try a.queueStatus(sessionId: s3, queueId: q3.queue!.id).queue.state, .expired)
    }

    func testPersistenceFailureEntersRecoveryAndStopsGrants() throws {
        let a = try makeAuthority()
        let s = try session(a).session.id
        faults.failNextWrites(1)
        XCTAssertEqual(code { _ = try self.acquire(a, s) }, .persistenceFailure)
        XCTAssertEqual(a.recovery?.reason, .persistenceFailure)
        XCTAssertEqual(code { _ = try self.acquire(a, s) }, .recoveryMode)
        XCTAssertEqual(try a.store?.authority().recoveryReason, .persistenceFailure)
        let (_, views) = try a.poolDevices()
        XCTAssertTrue(views.allSatisfy { $0.effectiveAvailability == .quarantined && $0.effectiveReason == .recoveryMode })
        // Ticks do nothing in recovery.
        clock.advance(seconds: 10_000)
        a.tick()
        XCTAssertEqual(try a.store?.leases(state: .active, limit: 10).count, 0)
    }

    func testDefaultNamespaceRefusesLeaseMutations() throws {
        let a = try makeAuthority(kind: .default)
        let s = try session(a).session.id
        // M4-B: refused until the user activates production (disabled by default).
        XCTAssertEqual(code { _ = try self.acquire(a, s) }, .productionNotActivated)
        let (_, views) = try a.poolDevices()
        XCTAssertEqual(views, [])
    }

    func testParameterValidation() throws {
        let a = try makeAuthority()
        let s = try session(a).session.id
        XCTAssertEqual(code { _ = try a.acquire(sessionId: s, AcquireParams(requestId: "x y", sequence: 1, pool: "p", project: "p")) },
                       .invalidIdentifier)
        XCTAssertEqual(code { _ = try a.acquire(sessionId: s, AcquireParams(requestId: "a", sequence: 1, pool: "p", deviceId: "synthetic-0",
                                                                            project: "p")) }, .invalidParams)
        XCTAssertEqual(code { _ = try a.acquire(sessionId: s, AcquireParams(requestId: "a", sequence: 1, pool: "p", project: "p",
                                                                            ttlMilliseconds: 9 * 3_600_000)) }, .ttlOutOfRange)
        XCTAssertEqual(code { _ = try a.acquire(sessionId: s, AcquireParams(requestId: "a", sequence: 1, deviceId: "synthetic-0",
                                                                            project: "p", wait: true)) }, .invalidParams)
        XCTAssertEqual(code { _ = try a.openSession(SessionOpenParams(label: "bad label", bindToConnection: false, expectedNamespaceKind: .test),
                                                    peer: self.peer) }, .invalidIdentifier)
    }

    // MARK: - Phase 04-A (F-01, F-02, F-04, F-05, F-08, F-10, F-15)

    /// F-01: validity is decided at the operation boundary from the monotonic clock; no tick runs.
    func testLeasePhasesAreEnforcedAtTheBoundaryWithoutTick() throws {
        timing.graceMilliseconds = 5_000
        let a = try makeAuthority()
        let s = try session(a).session.id
        let g = try acquire(a, s, device: "synthetic-0", ttl: 10_000)
        clock.advance(nanoseconds: 10_000_000_000 - 1)
        XCTAssertEqual(try validate(a, s, g).current.phase, .active)
        XCTAssertTrue(try validate(a, s, g).current.authorized)
        clock.advance(nanoseconds: 1) // exactly at the TTL deadline
        let atDeadline = try validate(a, s, g)
        XCTAssertEqual(atDeadline.current.phase, .grace)
        XCTAssertFalse(atDeadline.current.authorized, "grace never authorizes new work")
        XCTAssertEqual(try a.store?.device("synthetic-0")?.availability, .leased, "grace keeps the reservation")
        // Renewal by the owning session is allowed in grace and restores the active phase.
        let renewed = try a.renew(sessionId: s, fence(s, g, ttl: 10_000))
        XCTAssertEqual(renewed.current.phase, .active)
        XCTAssertTrue(try validate(a, s, g).current.authorized)
        // TTL + grace elapses: renewal fails and the lease ends at that boundary (no tick).
        clock.advance(nanoseconds: 15_000_000_000)
        XCTAssertEqual(code { _ = try a.renew(sessionId: s, self.fence(s, g, ttl: 10_000)) }, .leaseExpired)
        XCTAssertEqual(try a.store?.lease(g.lease!.id)?.endReason, .leaseExpired)
        XCTAssertEqual(try availability(a, "synthetic-0"), .reconciling, "never available directly")
        XCTAssertEqual(code { _ = try self.validate(a, s, g) }, .leaseNotActive)
    }

    func testExactGraceBoundaryAndSurrenderInGrace() throws {
        timing.graceMilliseconds = 5_000
        let a = try makeAuthority()
        let s = try session(a).session.id
        let g0 = try acquire(a, s, device: "synthetic-0", ttl: 10_000)
        let g1 = try acquire(a, s, device: "synthetic-1", ttl: 10_000)
        clock.advance(nanoseconds: 15_000_000_000 - 1) // last nanosecond of grace
        let surrendered = try a.release(sessionId: s, fence(s, g0))
        XCTAssertEqual(surrendered.lease.endReason, .leaseReleased)
        XCTAssertNil(surrendered.fence)
        XCTAssertEqual(surrendered.current.phase, .ended)
        clock.advance(nanoseconds: 1) // TTL + grace reached exactly
        XCTAssertEqual(code { _ = try self.validate(a, s, g1) }, .leaseExpired)
        XCTAssertEqual(try a.store?.lease(g1.lease!.id)?.endReason, .leaseExpired)
    }

    /// F-01: a lease without a deadline fails closed and is ended.
    func testMissingDeadlineFailsClosed() throws {
        let a = try makeAuthority()
        let s = try session(a).session.id
        let g = try acquire(a, s, device: "synthetic-0")
        a.forgetDeadlineForTesting(leaseId: g.lease!.id)
        XCTAssertEqual(code { _ = try self.validate(a, s, g) }, .leaseDeadlineMissing)
        XCTAssertEqual(try a.store?.lease(g.lease!.id)?.state, .ended)
        let g2 = try acquire(a, s, device: "synthetic-1")
        a.forgetDeadlineForTesting(leaseId: g2.lease!.id)
        XCTAssertEqual(code { _ = try a.renew(sessionId: s, self.fence(s, g2)) }, .leaseDeadlineMissing)
        XCTAssertEqual(try a.store?.lease(g2.lease!.id)?.state, .ended)
    }

    /// F-01: session idle timeout and absolute lifetime are checked at the boundary.
    func testSessionIdleAndLifetimeAreCheckedAtTheBoundary() throws {
        timing.maxSessionLifetimeMilliseconds = 20 * 60_000
        let a = try makeAuthority()
        let idle = try session(a).session.id
        let g = try acquire(a, idle, device: "synthetic-0", ttl: 8 * 3_600_000)
        clock.advance(seconds: 15 * 60)
        XCTAssertEqual(code { _ = try self.validate(a, idle, g) }, .sessionNotActive)
        XCTAssertEqual(try a.store?.session(idle)?.state, .expired)
        XCTAssertEqual(try a.store?.lease(g.lease!.id)?.endReason, .sessionExpired)
        // Activity keeps a session alive, but never past its absolute lifetime.
        let busy = try session(a).session.id
        for _ in 0..<3 {
            clock.advance(seconds: 6 * 60)
            _ = try a.heartbeat(sessionId: busy)
        }
        clock.advance(seconds: 2 * 60) // 20 minutes since open
        XCTAssertEqual(code { _ = try a.heartbeat(sessionId: busy) }, .sessionLifetimeExceeded)
        XCTAssertFalse(a.isSessionActive(busy))
        XCTAssertEqual(try a.store?.session(busy)?.endReason, .sessionLifetimeExceeded)
    }

    /// F-02: a failed expiry transition keeps its deadline, is retried with backoff and never lets
    /// the lease authorize anything meanwhile.
    func testFailedExpiryIsRetriedAndStaysFailClosed() throws {
        timing.graceMilliseconds = 0
        let a = try makeAuthority()
        let s = try session(a).session.id
        let g = try acquire(a, s, device: "synthetic-0", ttl: 10_000)
        clock.advance(seconds: 10)
        faults.failNextWritesBusy(1, operation: "lease.end")
        a.tick()
        XCTAssertEqual(try a.store?.lease(g.lease!.id)?.state, .active, "the busy transition rolled back")
        XCTAssertEqual(a.pendingDeadlineCounts.leases, 1, "deadline kept for the retry")
        XCTAssertEqual(a.health.pendingDeadlineRetries, 1)
        XCTAssertEqual(a.health.lastDeadlineFailure, .storeBusy)
        XCTAssertNil(a.recovery, "busy is transient, not a persistence failure")
        a.tick() // retry not due yet (250 ms backoff)
        XCTAssertEqual(try a.store?.lease(g.lease!.id)?.state, .active)
        clock.advance(nanoseconds: 300_000_000)
        a.tick()
        XCTAssertEqual(try a.store?.lease(g.lease!.id)?.endReason, .leaseExpired)
        XCTAssertEqual(a.pendingDeadlineCounts.leases, 0)
        XCTAssertEqual(a.health.pendingDeadlineRetries, 0)
    }

    func testFailedExpiryAtTheBoundaryStillRefuses() throws {
        timing.graceMilliseconds = 0
        let a = try makeAuthority()
        let s = try session(a).session.id
        let g = try acquire(a, s, device: "synthetic-0", ttl: 10_000)
        clock.advance(seconds: 10)
        faults.failNextWritesBusy(1, operation: "lease.end")
        XCTAssertEqual(code { _ = try a.renew(sessionId: s, self.fence(s, g)) }, .leaseExpired)
        XCTAssertEqual(try a.store?.lease(g.lease!.id)?.state, .active)
        XCTAssertEqual(code { _ = try self.validate(a, s, g) }, .leaseExpired, "still refused while the end is pending")
        XCTAssertEqual(try a.store?.lease(g.lease!.id)?.endReason, .leaseExpired)
    }

    /// F-04: a replay reports the original outcome but never returns usable authority for an
    /// ended or expired lease.
    func testReplayNeverReturnsAuthorityForEndedOrExpiredLeases() throws {
        timing.graceMilliseconds = 5_000
        let a = try makeAuthority()
        let s = try session(a).session.id
        let released = try acquire(a, s, device: "synthetic-0", request: "acq-0", seq: 1)
        let expiring = try acquire(a, s, device: "synthetic-1", ttl: 10_000, request: "acq-1", seq: 2)
        sequences[s] = 2
        _ = try a.release(sessionId: s, fence(s, released))
        let r0 = try acquire(a, s, device: "synthetic-0", request: "acq-0", seq: 1)
        XCTAssertTrue(r0.replayed)
        XCTAssertEqual(r0.status, .granted, "original outcome")
        XCTAssertNil(r0.fence)
        XCTAssertEqual(r0.lease?.state, .ended)
        XCTAssertEqual(r0.current?.phase, .ended)
        XCTAssertEqual(r0.current?.authorized, false)
        clock.advance(seconds: 11) // grace
        let inGrace = try acquire(a, s, device: "synthetic-1", ttl: 10_000, request: "acq-1", seq: 2)
        XCTAssertEqual(inGrace.current?.phase, .grace)
        XCTAssertEqual(inGrace.current?.authorized, false)
        XCTAssertNotNil(inGrace.fence, "renewal/surrender still possible in grace")
        clock.advance(seconds: 5) // expired
        a.tick()
        let r1 = try acquire(a, s, device: "synthetic-1", ttl: 10_000, request: "acq-1", seq: 2)
        XCTAssertNil(r1.fence)
        XCTAssertEqual(r1.current?.phase, .ended)
        XCTAssertEqual(r1.lease?.endReason, .leaseExpired)
        XCTAssertEqual(r1.lease?.id, expiring.lease?.id)
        // Conflicting parameters under the same request id are refused.
        XCTAssertEqual(code { _ = try self.acquire(a, s, device: "synthetic-0", ttl: 10_000, request: "acq-1", seq: 2) },
                       .idempotencyConflict)
    }

    func testReplayAfterSessionEndIsRefused() throws {
        let a = try makeAuthority()
        let s = try session(a).session.id
        _ = try acquire(a, s, request: "acq", seq: 1)
        _ = try a.closeSession(sessionId: s)
        XCTAssertEqual(code { _ = try self.acquire(a, s, request: "acq", seq: 1) }, .sessionNotActive)
    }

    /// F-15: evicted request ids cannot be re-executed (sequence high-water mark).
    func testEvictedRequestIsRefusedBySequence() throws {
        let a = try makeAuthority(devices: 1)
        let s = try session(a).session.id
        let g = try acquire(a, s, request: "acq", seq: 1)
        for i in 0..<70 { _ = try a.renew(sessionId: s, fence(s, g, request: "renew-\(i)")) }
        XCTAssertNil(try a.store?.idempotentResponse(sessionId: s, requestId: "acq"), "evicted after 64 records")
        _ = try a.release(sessionId: s, fence(s, g))
        XCTAssertEqual(code { _ = try self.acquire(a, s, request: "acq", seq: 1) }, .requestSequenceStale)
        probe.set("synthetic-0", .idle)
        a.tick()
        XCTAssertEqual(try availability(a, "synthetic-0"), .available)
        XCTAssertEqual(code { _ = try self.acquire(a, s, request: "acq", seq: 1) }, .requestSequenceStale)
        XCTAssertEqual(try a.store?.leases(state: .active, limit: 10).count, 0, "no extra device was granted")
    }

    /// F-01/F-03: concurrent renewals at the TTL boundary never break the single-holder invariant.
    func testConcurrentRenewalsAtTheBoundary() throws {
        timing.graceMilliseconds = 5_000
        let a = try makeAuthority()
        let s = try session(a).session.id
        let g = try acquire(a, s, device: "synthetic-0", ttl: 10_000)
        clock.advance(seconds: 10) // exactly at the deadline: grace
        let base = next(s)
        let ok = LockedBox(0)
        let refused = LockedBox<[LeaseReasonCode]>([])
        let params = (0..<8).map { i in
            LeaseFenceParams(requestId: "c\(i)", sequence: base + Int64(i), leaseId: g.lease!.id, fence: g.fence!,
                             ttlMilliseconds: 10_000)
        }
        DispatchQueue.concurrentPerform(iterations: 8) { i in
            do {
                _ = try a.renew(sessionId: s, params[i])
                ok.mutate { $0 += 1 }
            } catch let f as LeaseFailure {
                refused.mutate { $0.append(f.code) }
            } catch {
                refused.mutate { $0.append(.internalError) }
            }
        }
        XCTAssertGreaterThanOrEqual(ok.current, 1)
        XCTAssertEqual(ok.current + refused.current.count, 8)
        XCTAssertTrue(Set(refused.current).isSubset(of: [.requestSequenceStale]), "\(refused.current)")
        XCTAssertEqual(try a.store?.lease(g.lease!.id)?.renewCount, Int64(ok.current))
        XCTAssertEqual(try a.store?.leases(state: .active, limit: 10).count, 1)
        XCTAssertEqual(try a.store?.invariantViolations(), [])
    }

    /// F-05: the handshake states the expected namespace; a mismatch fails closed.
    func testNamespaceMismatchFailsClosed() throws {
        let a = try makeAuthority()
        XCTAssertEqual(code {
            _ = try a.openSession(SessionOpenParams(bindToConnection: false, expectedNamespaceKind: .default), peer: self.peer)
        }, .namespaceMismatch)
        let opened = try session(a)
        XCTAssertEqual(code {
            _ = try a.resumeSession(SessionResumeParams(sessionId: opened.session.id, token: opened.token,
                                                        expectedNamespaceKind: .default))
        }, .namespaceMismatch)
    }

    /// F-09: sessions per client process are bounded.
    func testSessionsPerPeerAreBounded() throws {
        maxSessionsPerPeer = 2
        let a = try makeAuthority()
        let first = try session(a).session.id
        _ = try session(a)
        XCTAssertEqual(code { _ = try self.session(a) }, .peerSessionLimit)
        _ = try a.closeSession(sessionId: first)
        XCTAssertNoThrow(try session(a))
    }

    /// F-08: after close nothing reaches the store; mutations are refused, ticks are no-ops.
    func testClosedAuthorityNeverTouchesTheStore() throws {
        let a = try makeAuthority()
        let s = try session(a).session.id
        let g = try acquire(a, s)
        a.beginShutdown()
        XCTAssertEqual(code { _ = try self.acquire(a, s) }, .shuttingDown)
        XCTAssertEqual(code { _ = try self.session(a) }, .shuttingDown)
        a.close(recordStop: true)
        XCTAssertEqual(code { _ = try a.read { try $0.authority() } }, .storeUnavailable)
        XCTAssertEqual(code { _ = try self.validate(a, s, g) }, .storeUnavailable)
        a.tick()
        a.connectionClosed(sessionId: s)
        a.close(recordStop: true) // idempotent
        XCTAssertTrue(a.health.shuttingDown)
    }

    /// F-10: probes run outside the authority lock, never overlap, and a result for an episode that
    /// changed meanwhile is discarded (unknown/late never becomes available).
    func testSlowProbeRunsOutsideTheLockAndStaleResultsAreRejected() throws {
        timing.reconcileBoundMilliseconds = 60_000
        let slow = BlockingProbe()
        let queue = DispatchQueue(label: "test.probes")
        let a = try LeaseAuthorityFactory.make(self, probe: slow, queue: queue)
        let s = try session(a).session.id
        let g0 = try acquire(a, s, device: "synthetic-0")
        _ = try a.release(sessionId: s, fence(s, g0))
        a.tick() // dispatches one probe batch, which blocks
        XCTAssertTrue(slow.waitStarted(timeout: 5))
        XCTAssertTrue(a.health.probeBatchInFlight)
        // The authority lock is free: other work proceeds while the probe blocks.
        let g1 = try acquire(a, s, device: "synthetic-1")
        _ = try a.renew(sessionId: s, fence(s, g1))
        a.tick() // no overlapping batch
        XCTAssertEqual(slow.calls, 1)
        // The reconcile bound passes while the probe hangs: quarantine without an observation.
        clock.advance(seconds: 61)
        a.tick()
        XCTAssertEqual(try availability(a, "synthetic-0"), .quarantined)
        // The late "idle" result belongs to an earlier episode and is rejected.
        slow.finish(.idle)
        XCTAssertTrue(waitUntil { !a.health.probeBatchInFlight })
        XCTAssertEqual(a.health.staleObservationsRejected, 1)
        XCTAssertEqual(try availability(a, "synthetic-0"), .quarantined)
    }
}

extension AuthorityTests {
    // MARK: - M2 blocker fixes (C-001, C-003)

    /// Inserts `count` waiting queue rows for `session` in filler pools straight into the database,
    /// ahead (by `seq`) of anything enqueued later. The authority holds no deadline for them.
    func insertFillerWaiting(_ count: Int, session: String) throws {
        var db: OpaquePointer?
        guard sqlite3_open_v2(dirs.database, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
            sqlite3_close(db)
            throw LeaseFailure(.internalError)
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 2_000)
        var sql = "BEGIN IMMEDIATE;"
        for i in 0..<count {
            let pool = String(format: "filler%03d", i)
            sql += "INSERT INTO pools (name, created_at_ms) VALUES ('\(pool)', 0);"
            sql += "INSERT INTO queue_requests (id, session_id, pool, project, ttl_ms, state, lease_id, enqueued_at_ms, "
                + "wait_deadline_ms, ended_at_ms, end_reason) VALUES ('q_filler\(i)', '\(session)', '\(pool)', 'proj', "
                + "60000, 'waiting', NULL, 0, 0, NULL, NULL);"
        }
        sql += "COMMIT;"
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw LeaseFailure(.internalError) }
    }

    /// Releases the only device and lets reconciliation quarantine it (probe `unknown`), so that a
    /// later `resolveQuarantine` is a grant boundary that runs without `tick()`.
    func quarantineOnlyDevice(_ a: LeaseAuthority, _ holder: String, _ g: LeaseGrantResult) throws {
        probe.set("synthetic-0", .unknown)
        _ = try a.release(sessionId: holder, fence(holder, g))
        a.tick()
        XCTAssertEqual(try availability(a, "synthetic-0"), .quarantined)
    }

    /// C-001: an expired queue request that is not among the first 500 waiting records is refused at
    /// the grant boundary itself (no tick in between): no lease, no fencing generation.
    func testExpiredQueueRequestOutsideFirst500IsNeverGranted() throws {
        let a = try makeAuthority(devices: 1)
        let holder = try session(a).session.id
        let waiter = try session(a).session.id
        let g = try acquire(a, holder, device: "synthetic-0")
        try insertFillerWaiting(500, session: holder)
        let q = try acquire(a, waiter, wait: true) // 30 s wait
        XCTAssertEqual(q.status, .queued)
        let firstPage = try XCTUnwrap(a.store?.queueRequests(state: .waiting, limit: 500))
        XCTAssertFalse(firstPage.contains { $0.id == q.queue!.id }, "the request is outside the first 500")
        try quarantineOnlyDevice(a, holder, g)
        let fenceBefore = try XCTUnwrap(a.store?.device("synthetic-0")?.fenceGeneration)
        clock.advance(seconds: 31) // wait deadline passed; no tick runs
        _ = try a.heartbeat(sessionId: waiter)
        _ = try a.resolveQuarantine(deviceId: "synthetic-0")
        let record = try XCTUnwrap(a.store?.queueRequest(q.queue!.id))
        XCTAssertEqual(record.state, .expired)
        XCTAssertEqual(record.endReason, .queueWaitExpired)
        XCTAssertNil(record.leaseId)
        XCTAssertEqual(try a.store?.leases(state: .active, limit: 10).count, 0)
        XCTAssertEqual(try a.store?.device("synthetic-0")?.fenceGeneration, fenceBefore, "no fencing token issued")
        XCTAssertEqual(try availability(a, "synthetic-0"), .available)
        XCTAssertEqual(a.pendingDeadlineCounts.queue, 0)
        // FIFO and exclusivity still hold for a live request after the refused one.
        let next = try acquire(a, waiter, wait: true)
        XCTAssertEqual(next.status, .granted)
    }

    /// C-001: a session that is idle-expired by the monotonic clock, but not yet ended by a tick, never
    /// receives a lease through queue promotion; a missing wait deadline is refused too.
    func testExpiredSessionAndMissingDeadlineAreRefusedAtQueuePromotion() throws {
        timing.sessionIdleTimeoutMilliseconds = 10_000
        let a = try makeAuthority(devices: 1)
        let holder = try session(a).session.id
        let waiter = try session(a).session.id
        let g = try acquire(a, holder, device: "synthetic-0")
        let q = try acquire(a, waiter, wait: true) // 30 s wait, longer than the 10 s idle timeout
        try quarantineOnlyDevice(a, holder, g)
        let fenceBefore = try XCTUnwrap(a.store?.device("synthetic-0")?.fenceGeneration)
        clock.advance(seconds: 15) // waiter idle-expired; queue wait still open; no tick runs
        XCTAssertEqual(try a.store?.session(waiter)?.state, .active, "not yet ended in the store")
        _ = try a.resolveQuarantine(deviceId: "synthetic-0")
        let record = try XCTUnwrap(a.store?.queueRequest(q.queue!.id))
        XCTAssertEqual(record.state, .cancelled)
        XCTAssertEqual(record.endReason, .sessionExpired)
        XCTAssertNil(record.leaseId)
        XCTAssertEqual(try a.store?.leases(state: .active, limit: 10).count, 0)
        XCTAssertEqual(try a.store?.device("synthetic-0")?.fenceGeneration, fenceBefore)

        // Missing deadline: a waiting request the authority has no deadline for is never granted.
        let b = try session(a).session.id
        let c = try session(a).session.id
        let gb = try acquire(a, b, device: "synthetic-0")
        let qc = try acquire(a, c, wait: true)
        a.forgetQueueDeadlineForTesting(queueId: qc.queue!.id)
        try quarantineOnlyDevice(a, b, gb)
        _ = try a.resolveQuarantine(deviceId: "synthetic-0")
        let missing = try XCTUnwrap(a.store?.queueRequest(qc.queue!.id))
        XCTAssertEqual(missing.state, .expired)
        XCTAssertNil(missing.leaseId)
        XCTAssertEqual(try a.store?.leases(state: .active, limit: 10).count, 0)
    }

    /// C-003: an in-flight probe that reports `idle` after shutdown began, with a queued request
    /// waiting, creates no capacity, no lease and no fencing token; nor does any later boundary.
    func testShutdownDuringInFlightProbeGrantsNothing() throws {
        timing.reconcileBoundMilliseconds = 60_000
        let slow = BlockingProbe()
        let queue = DispatchQueue(label: "test.probes.shutdown")
        let a = try LeaseAuthorityFactory.make(self, probe: slow, queue: queue)
        let holder = try session(a).session.id
        let waiter = try session(a).session.id
        let g0 = try acquire(a, holder, device: "synthetic-0")
        _ = try acquire(a, holder, device: "synthetic-1")
        let q = try acquire(a, waiter, wait: true)
        XCTAssertEqual(q.status, .queued)
        _ = try a.release(sessionId: holder, fence(holder, g0))
        a.tick() // dispatches the probe batch, which blocks
        XCTAssertTrue(slow.waitStarted(timeout: 5))
        let fenceBefore = try XCTUnwrap(a.store?.device("synthetic-0")?.fenceGeneration)
        // Shutdown races with the in-flight probe.
        let shutdown = DispatchGroup()
        DispatchQueue.global().async(group: shutdown) { a.beginShutdown() }
        XCTAssertEqual(shutdown.wait(timeout: .now() + 5), .success)
        slow.finish(.idle)
        XCTAssertTrue(waitUntil { !a.health.probeBatchInFlight })
        XCTAssertEqual(a.health.staleObservationsRejected, 1, "the late idle result is not applied")
        XCTAssertEqual(try availability(a, "synthetic-0"), .reconciling)
        // Other paths that used to promote the queue: ending the holder's session and tick (whose
        // probe batch, now for both reconciling devices, again reports idle while draining).
        _ = try a.closeSession(sessionId: holder)
        a.tick()
        XCTAssertTrue(slow.waitStarted(timeout: 5))
        slow.finish(.idle)
        slow.finish(.idle)
        XCTAssertTrue(waitUntil { !a.health.probeBatchInFlight })
        XCTAssertEqual(a.health.staleObservationsRejected, 3)
        XCTAssertEqual(try availability(a, "synthetic-0"), .reconciling)
        XCTAssertEqual(try availability(a, "synthetic-1"), .reconciling)
        let record = try XCTUnwrap(a.store?.queueRequest(q.queue!.id))
        XCTAssertEqual(record.state, .waiting)
        XCTAssertNil(record.leaseId)
        XCTAssertEqual(try a.store?.leases(state: .active, limit: 10).count, 0)
        XCTAssertEqual(try a.store?.device("synthetic-0")?.fenceGeneration, fenceBefore, "no fencing token issued")
        XCTAssertEqual(code { _ = try self.acquire(a, waiter, wait: true) }, .shuttingDown)
        a.close(recordStop: true)
    }
}

/// Probe that blocks until the test releases it (F-10). Counts calls.
final class BlockingProbe: WorkloadProbe, @unchecked Sendable {
    private let lock = NSLock()
    private let started = DispatchSemaphore(value: 0)
    private let release = DispatchSemaphore(value: 0)
    private var result = WorkloadObservation.unknown
    private var count = 0

    var calls: Int { lock.withLock { count } }

    func observe(deviceId: String) -> WorkloadObservation {
        lock.withLock { count += 1 }
        started.signal()
        release.wait()
        return lock.withLock { result }
    }

    func waitStarted(timeout: TimeInterval) -> Bool { started.wait(timeout: .now() + timeout) == .success }

    func finish(_ value: WorkloadObservation) {
        lock.withLock { result = value }
        release.signal()
    }
}

enum LeaseAuthorityFactory {
    /// Authority on the test's store with a custom probe running on `queue`.
    static func make(_ t: AuthorityTests, probe: any WorkloadProbe, queue: DispatchQueue) throws -> LeaseAuthority {
        try FileManager.default.createDirectory(atPath: t.dirs.state, withIntermediateDirectories: true)
        guard case .ready(let store) = StateStore.open(path: t.dirs.database, namespaceKind: .test,
                                                       now: t.clock.now().wallClock) else {
            throw LeaseFailure(.internalError)
        }
        let restart = try store.registerInstance(id: "ins_test", pid: getpid(), bootSession: nil, now: t.clock.now().wallClock)
        _ = try store.enrollFixture(Fixtures.pool(2).specs, now: t.clock.now().wallClock)
        return LeaseAuthority(store: store, recovery: nil, clock: t.clock, timing: t.timing, namespaceKind: .test,
                              probe: probe, instanceId: "ins_test", restart: restart, probeExecution: .queue(queue))
    }
}
