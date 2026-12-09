import Foundation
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

    override func setUp() {
        dirs = DaemonDirs()
        clock = ManualClock()
        probe = FixtureWorkloadProbe()
        faults = StoreFaults()
        timing = LeaseTiming.standard
        timing.reconcileIntervalMilliseconds = 0
    }

    override func tearDown() { dirs = nil }

    func makeAuthority(kind: AuthorityNamespaceKind = .test, devices: Int = 2) throws -> LeaseAuthority {
        try FileManager.default.createDirectory(atPath: dirs.state, withIntermediateDirectories: true)
        guard case .ready(let store) = StateStore.open(path: dirs.database, namespaceKind: kind, now: clock.now().wallClock,
                                                       options: .init(faults: faults)) else {
            XCTFail("store")
            throw LeaseFailure(.internalError)
        }
        let restart = try store.registerInstance(id: "ins_test", pid: getpid(), bootSession: nil, now: clock.now().wallClock)
        if kind == .test { _ = try store.enrollFixture(Fixtures.pool(devices).specs, now: clock.now().wallClock) }
        return LeaseAuthority(store: store, recovery: nil, clock: clock, timing: timing, namespaceKind: kind, probe: probe,
                              instanceId: "ins_test", restart: restart)
    }

    let peer = PeerCredentials(uid: getuid(), gid: getgid(), pid: getpid(), pidStartMicroseconds: nil)

    func session(_ a: LeaseAuthority, bound: Bool = false) throws -> SessionOpenResult {
        try a.openSession(SessionOpenParams(label: "test", clientKind: "test", bindToConnection: bound), peer: peer)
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
                 wait: Bool? = nil, request: String = UUID().uuidString) throws -> LeaseGrantResult {
        try a.acquire(sessionId: s, AcquireParams(requestId: request, pool: device == nil ? pool : nil, deviceId: device,
                                                  project: "proj", ttlMilliseconds: ttl, wait: wait,
                                                  waitMilliseconds: wait == true ? 30_000 : nil))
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
        _ = try a.release(sessionId: s, LeaseFenceParams(requestId: "r0", leaseId: g0.lease!.id, fence: g0.fence!))
        _ = try a.release(sessionId: s, LeaseFenceParams(requestId: "r1", leaseId: g1.lease!.id, fence: g1.fence!))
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

    func testRenewKeepsLeaseAliveAndStaleFenceIsRejected() throws {
        let a = try makeAuthority()
        let s = try session(a).session.id
        let g = try acquire(a, s, device: "synthetic-0", ttl: 30_000)
        clock.advance(seconds: 25)
        _ = try a.renew(sessionId: s, LeaseFenceParams(requestId: "renew-1", leaseId: g.lease!.id, fence: g.fence!,
                                                       ttlMilliseconds: 30_000))
        clock.advance(seconds: 25 + 120)
        a.tick()
        XCTAssertEqual(try a.store?.lease(g.lease!.id)?.state, .active)
        var stale = g.fence!
        stale.generation -= 1
        XCTAssertEqual(code { _ = try a.release(sessionId: s, LeaseFenceParams(requestId: "x", leaseId: g.lease!.id,
                                                                                fence: stale)) }, .staleFence)
    }

    func testIdempotentReplayAndConflict() throws {
        let a = try makeAuthority()
        let s = try session(a).session.id
        let first = try acquire(a, s, request: "req-1")
        let replay = try acquire(a, s, request: "req-1")
        XCTAssertTrue(replay.replayed)
        XCTAssertEqual(replay.lease?.id, first.lease?.id)
        XCTAssertEqual(try a.store?.leases(state: .active, limit: 10).count, 1)
        XCTAssertEqual(code { _ = try self.acquire(a, s, device: "synthetic-1", request: "req-1") }, .idempotencyConflict)
        let r1 = try a.release(sessionId: s, LeaseFenceParams(requestId: "rel-1", leaseId: first.lease!.id, fence: first.fence!))
        let r2 = try a.release(sessionId: s, LeaseFenceParams(requestId: "rel-1", leaseId: first.lease!.id, fence: first.fence!))
        XCTAssertFalse(r1.replayed)
        XCTAssertTrue(r2.replayed)
        XCTAssertEqual(code { _ = try a.release(sessionId: s, LeaseFenceParams(requestId: "rel-2", leaseId: first.lease!.id,
                                                                                fence: first.fence!)) }, .leaseNotActive)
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
        XCTAssertEqual(code { _ = try a.resumeSession(SessionResumeParams(sessionId: s, token: opened.token)) },
                       .sessionNotActive)
        XCTAssertEqual(code { _ = try self.acquire(a, s) }, .sessionNotActive)
    }

    func testResumeRequiresTokenAndRefusesBoundSessions() throws {
        let a = try makeAuthority()
        let opened = try session(a)
        XCTAssertEqual(code { _ = try a.resumeSession(SessionResumeParams(sessionId: opened.session.id, token: "wrong")) },
                       .sessionTokenMismatch)
        XCTAssertEqual(try a.resumeSession(SessionResumeParams(sessionId: opened.session.id, token: opened.token)).id,
                       opened.session.id)
        let bound = try session(a, bound: true)
        XCTAssertEqual(code { _ = try a.resumeSession(SessionResumeParams(sessionId: bound.session.id, token: bound.token)) },
                       .invalidParams)
        XCTAssertEqual(code { _ = try a.resumeSession(SessionResumeParams(sessionId: "bogus", token: "x")) },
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
        _ = try a.release(sessionId: s1, LeaseFenceParams(requestId: "rel", leaseId: g.lease!.id, fence: g.fence!))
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
        XCTAssertEqual(code { _ = try self.acquire(a, s) }, .notTestNamespace)
        let (_, views) = try a.poolDevices()
        XCTAssertEqual(views, [])
    }

    func testParameterValidation() throws {
        let a = try makeAuthority()
        let s = try session(a).session.id
        XCTAssertEqual(code { _ = try a.acquire(sessionId: s, AcquireParams(requestId: "x y", pool: "p", project: "p")) },
                       .invalidIdentifier)
        XCTAssertEqual(code { _ = try a.acquire(sessionId: s, AcquireParams(requestId: "a", pool: "p", deviceId: "synthetic-0",
                                                                            project: "p")) }, .invalidParams)
        XCTAssertEqual(code { _ = try a.acquire(sessionId: s, AcquireParams(requestId: "a", pool: "p", project: "p",
                                                                            ttlMilliseconds: 9 * 3_600_000)) }, .ttlOutOfRange)
        XCTAssertEqual(code { _ = try a.acquire(sessionId: s, AcquireParams(requestId: "a", deviceId: "synthetic-0",
                                                                            project: "p", wait: true)) }, .invalidParams)
        XCTAssertEqual(code { _ = try a.openSession(SessionOpenParams(label: "bad label", bindToConnection: false),
                                                    peer: self.peer) }, .invalidIdentifier)
    }
}
