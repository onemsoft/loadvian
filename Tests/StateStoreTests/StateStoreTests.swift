import Foundation
import XCTest
import LeaseKit
@testable import StateStore

/// Creates an isolated 0700 directory under /tmp and removes it afterwards (test-owned files only).
final class TempDir {
    let path: String

    init() {
        var template = Array("/tmp/srmt.XXXXXX".utf8CString)
        let p = template.withUnsafeMutableBufferPointer { mkdtemp($0.baseAddress!) }
        path = p.map { String(cString: $0) } ?? "/tmp/srmt.fallback.\(getpid())"
    }

    func file(_ name: String) -> String { path + "/" + name }

    deinit { try? FileManager.default.removeItem(atPath: path) }
}

final class StateStoreTests: XCTestCase {
    var dir: TempDir!
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    let specs = [FixtureDeviceSpec(id: "synthetic-a", name: "A", pool: "p"),
                 FixtureDeviceSpec(id: "synthetic-b", name: "B", pool: "p")]

    override func setUp() { dir = TempDir() }
    override func tearDown() { dir = nil }

    var dbPath: String { dir.file("authority.sqlite3") }

    func openReady(_ kind: AuthorityNamespaceKind = .test, options: StateStore.Options = .init(),
                   file: StaticString = #filePath, line: UInt = #line) throws -> StateStore {
        switch StateStore.open(path: dbPath, namespaceKind: kind, now: now, options: options) {
        case .ready(let s): return s
        case .recovery(_, let r, let d): XCTFail("recovery \(r) \(d)", file: file, line: line)
        case .unavailable(let r, let d): XCTFail("unavailable \(r) \(d)", file: file, line: line)
        case .refused(let f): XCTFail("refused \(f)", file: file, line: line)
        }
        throw LeaseFailure(.internalError)
    }

    /// Store with an instance, fixture devices and one session.
    func prepared(options: StateStore.Options = .init()) throws -> (StateStore, String) {
        let s = try openReady(options: options)
        _ = try s.registerInstance(id: "ins_1", pid: 1, bootSession: "boot-1", now: now)
        XCTAssertEqual(try s.enrollFixture(specs, now: now), 2)
        let session = try openSession(s)
        return (s, session)
    }

    func openSession(_ s: StateStore, instance: String = "ins_1") throws -> String {
        try s.openSession(instanceId: instance, clientKind: "test", label: "t", bound: false,
                          peer: .init(uid: getuid(), pid: nil, pidStartMicroseconds: nil), tokenHash: "h",
                          idleTimeoutMilliseconds: 60_000, now: now).id
    }

    func acquire(_ s: StateStore, _ session: String, device: String? = nil, pool: String? = "p", wait: Bool = false)
        throws -> AcquireOutcome {
        try s.acquire(AcquireRequest(sessionId: session, deviceId: device, pool: device == nil ? pool : nil,
                                     project: "proj", ttlMilliseconds: 60_000, wait: wait, waitMilliseconds: 60_000), now: now)
    }

    func granted(_ o: AcquireOutcome, file: StaticString = #filePath, line: UInt = #line) throws -> (LeaseRecord, FencingToken) {
        guard case .granted(let l, let t) = o else {
            XCTFail("expected grant, got \(o)", file: file, line: line)
            throw LeaseFailure(.internalError)
        }
        return (l, t)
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

    func sha(_ path: String) -> Data { FileManager.default.contents(atPath: path) ?? Data() }

    // MARK: - Opening and migration

    func testFreshStoreIsWALCurrentSchemaWithFullSync() throws {
        let s = try openReady()
        let stats = try s.statistics()
        XCTAssertEqual(stats.schemaVersion, StoreSchema.currentVersion)
        XCTAssertEqual(stats.journalMode, "wal")
        let a = try s.authority()
        XCTAssertEqual(a.epoch, 1)
        XCTAssertEqual(a.namespaceKind, .test)
        XCTAssertTrue(a.namespaceId.hasPrefix("ns_"))
        XCTAssertNil(a.recoveryReason)
        XCTAssertEqual(try s.integrityCheck(), ["ok"])
        s.close()
        // Reopen: same namespace id, not re-migrated.
        let again = try openReady()
        XCTAssertEqual(try again.authority().namespaceId, a.namespaceId)
    }

    func testNamespaceKindMismatchIsRefused() throws {
        try openReady(.test).close()
        guard case .refused(let f) = StateStore.open(path: dbPath, namespaceKind: .default, now: now) else {
            return XCTFail("expected refusal")
        }
        XCTAssertEqual(f.code, .notTestNamespace)
    }

    func testUnsupportedSchemaIsNotModified() throws {
        let c = try SQLiteConnection(path: dbPath, create: true)
        try c.execute("CREATE TABLE something (x INTEGER); PRAGMA user_version = 7;")
        c.close()
        let before = sha(dbPath)
        guard case .unavailable(let r, _) = StateStore.open(path: dbPath, namespaceKind: .test, now: now) else {
            return XCTFail("expected unavailable")
        }
        XCTAssertEqual(r, .unsupportedSchema)
        XCTAssertEqual(sha(dbPath), before)
    }

    func testForeignUnversionedDatabaseIsRefused() throws {
        let c = try SQLiteConnection(path: dbPath, create: true)
        try c.execute("CREATE TABLE other (x INTEGER)")
        c.close()
        guard case .unavailable(let r, _) = StateStore.open(path: dbPath, namespaceKind: .test, now: now) else {
            return XCTFail("expected unavailable")
        }
        XCTAssertEqual(r, .unsupportedSchema)
    }

    func testCorruptFileIsUnavailableAndUntouched() throws {
        let garbage = Data(repeating: 0x5A, count: 8192)
        FileManager.default.createFile(atPath: dbPath, contents: garbage)
        guard case .unavailable(let r, _) = StateStore.open(path: dbPath, namespaceKind: .test, now: now) else {
            return XCTFail("expected unavailable")
        }
        XCTAssertEqual(r, .storeCorrupt)
        XCTAssertEqual(sha(dbPath), garbage)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dbPath + "-wal"))
    }

    func testDamagedPagesFailIntegrityCheck() throws {
        let s = try openReady()
        _ = try s.registerInstance(id: "ins_1", pid: 1, bootSession: nil, now: now)
        _ = try s.enrollFixture(specs, now: now)
        for i in 0..<200 { try s.appendAudit(kind: "filler", subject: "s\(i)", reason: nil,
                                             detail: String(repeating: "x", count: 200), now: now) }
        s.close()
        // Checkpoint WAL into the main file, then overwrite bytes in the middle of the file.
        let c = try SQLiteConnection(path: dbPath, create: false)
        try c.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        c.close()
        var bytes = sha(dbPath)
        XCTAssertGreaterThan(bytes.count, 16_384)
        for i in 8_192..<(bytes.count - 100) where i % 7 == 0 { bytes[i] = 0xFF }
        FileManager.default.createFile(atPath: dbPath, contents: bytes)
        switch StateStore.open(path: dbPath, namespaceKind: .test, now: now) {
        case .unavailable(let r, _): XCTAssertTrue([.integrityCheckFailed, .storeCorrupt].contains(r), "\(r)")
        default: XCTFail("damaged store must not open")
        }
    }

    func testMigrationFailureRollsBackCompletely() throws {
        let faults = StoreFaults()
        faults.failNextWrites(1)
        guard case .unavailable(let r, _) = StateStore.open(path: dbPath, namespaceKind: .test, now: now,
                                                             options: .init(faults: faults)) else {
            return XCTFail("expected migration failure")
        }
        XCTAssertEqual(r, .migrationFailed)
        let c = try SQLiteConnection(path: dbPath, create: false)
        XCTAssertEqual(try c.scalarInt("PRAGMA user_version"), 0)
        XCTAssertEqual(try c.scalarInt("SELECT COUNT(*) FROM sqlite_master WHERE type = 'table'"), 0)
        c.close()
        _ = try openReady()
    }

    // MARK: - Leasing

    func testAcquireReleaseReconcileAndFenceGrowth() throws {
        let (s, session) = try prepared()
        let (l1, t1) = try granted(acquire(s, session, device: "synthetic-a"))
        XCTAssertEqual(l1.fence, 1)
        XCTAssertEqual(t1.generation, 1)
        XCTAssertEqual(try s.device("synthetic-a")?.availability, .leased)
        let released = try s.release(sessionId: session, leaseId: l1.id, token: t1, now: now)
        XCTAssertEqual(released.state, .ended)
        XCTAssertEqual(released.endReason, .leaseReleased)
        // Released is not available.
        XCTAssertEqual(try s.device("synthetic-a")?.availability, .reconciling)
        XCTAssertEqual(code { _ = try self.acquire(s, session, device: "synthetic-a") }, .deviceNotAvailable)
        XCTAssertTrue(try s.transition(deviceId: "synthetic-a", from: .reconciling, to: .available,
                                       reason: .reconcileIdleConfirmed, now: now))
        let (l2, t2) = try granted(acquire(s, session, device: "synthetic-a"))
        XCTAssertEqual(l2.fence, 2)
        // The first token is stale now.
        XCTAssertEqual(code { _ = try s.renew(sessionId: session, leaseId: l1.id, token: t1, ttlMilliseconds: 1_000,
                                              now: self.now) }, .leaseNotActive)
        XCTAssertEqual(code { _ = try s.release(sessionId: session, leaseId: l2.id, token: t1, now: self.now) }, .staleFence)
        let renewed = try s.renew(sessionId: session, leaseId: l2.id, token: t2, ttlMilliseconds: 120_000, now: now)
        XCTAssertEqual(renewed.renewCount, 1)
        XCTAssertEqual(renewed.expiresAt.milliseconds, now.milliseconds + 120_000)
        XCTAssertEqual(try s.invariantViolations(), [])
    }

    func testDefaultNamespaceRefusesMutationsAndFixtures() throws {
        let s = try openReady(.default)
        _ = try s.registerInstance(id: "ins_1", pid: 1, bootSession: nil, now: now)
        XCTAssertEqual(code { _ = try s.enrollFixture(self.specs, now: self.now) }, .notTestNamespace)
        let session = try openSession(s)
        XCTAssertEqual(code { _ = try self.acquire(s, session) }, .productionNotActivated)
        XCTAssertEqual(try s.devices(), [])
    }

    func testUnmanagedDeviceAndSessionChecks() throws {
        let (s, session) = try prepared()
        XCTAssertEqual(code { _ = try self.acquire(s, session, device: "synthetic-zzz") }, .deviceNotManaged)
        XCTAssertEqual(code { _ = try self.acquire(s, session, pool: "nope") }, .poolNotFound)
        XCTAssertEqual(code { _ = try self.acquire(s, "ses_00000000000000000000000000000000") }, .sessionNotFound)
        try s.endSession(session, state: .closed, reason: .sessionClosed, now: now)
        XCTAssertEqual(code { _ = try self.acquire(s, session) }, .sessionNotActive)
    }

    func testSessionMismatchCannotRenewOrRelease() throws {
        let (s, a) = try prepared()
        let b = try openSession(s)
        let (l, t) = try granted(acquire(s, a))
        XCTAssertEqual(code { _ = try s.release(sessionId: b, leaseId: l.id, token: t, now: self.now) }, .leaseSessionMismatch)
        XCTAssertEqual(code { _ = try s.renew(sessionId: b, leaseId: l.id, token: t, ttlMilliseconds: 1_000, now: self.now) },
                       .leaseSessionMismatch)
    }

    func testEndingSessionEndsLeasesAndCancelsQueue() throws {
        let (s, a) = try prepared()
        _ = try granted(acquire(s, a))
        _ = try granted(acquire(s, a))
        let b = try openSession(s)
        guard case .queued = try acquire(s, b, wait: true) else { return XCTFail("expected queue") }
        let r = try s.endSession(a, state: .holderLost, reason: .holderLost, now: now)
        XCTAssertEqual(r.leases, 2)
        XCTAssertEqual(try s.devices(in: .reconciling).count, 2)
        let r2 = try s.endSession(b, state: .expired, reason: .sessionExpired, now: now)
        XCTAssertEqual(r2.queue, 1)
        XCTAssertEqual(try s.leases(state: .active, limit: 10), [])
        XCTAssertEqual(try s.leases(state: .ended, limit: 10).compactMap(\.endReason), [.holderLost, .holderLost])
    }

    // MARK: - Database-level guarantees

    func testDatabaseRejectsSecondActiveLeaseEvenWhenBypassingTheStore() throws {
        let (s, session) = try prepared()
        let (l, _) = try granted(acquire(s, session, device: "synthetic-a"))
        let c = try SQLiteConnection(path: dbPath, create: false)
        defer { c.close() }
        XCTAssertThrowsError(try c.run("""
            INSERT INTO leases (id, device_id, session_id, project, epoch, fence, state, created_at_ms, expires_at_ms, ttl_ms)
            VALUES ('lea_rogue', 'synthetic-a', ?, 'x', 1, 99, 'active', 0, 0, 1)
            """, [.text(session)])) { e in
            XCTAssertEqual((e as? SQLiteError)?.kind, .constraint)
        }
        XCTAssertThrowsError(try c.run("UPDATE managed_devices SET fence_generation = 0 WHERE id = 'synthetic-a'"))
        XCTAssertThrowsError(try c.run("UPDATE authority SET epoch = 0"))
        XCTAssertThrowsError(try c.run("UPDATE authority SET namespace_id = 'ns_other'"))
        XCTAssertThrowsError(try c.run("DELETE FROM ownership_evidence"))
        XCTAssertThrowsError(try c.run("UPDATE ownership_evidence SET detail = 'x'"))
        XCTAssertThrowsError(try c.run("UPDATE leases SET fence = 5 WHERE id = ?", [.text(l.id)]))
        _ = try s.endLease(l.id, reason: .leaseExpired, now: now)
        XCTAssertThrowsError(try c.run("UPDATE leases SET state = 'active', end_reason = NULL, ended_at_ms = NULL WHERE id = ?",
                                       [.text(l.id)]))
        let ended = try openSession(s)
        _ = try s.endSession(ended, state: .closed, reason: .sessionClosed, now: now)
        XCTAssertThrowsError(try c.run("UPDATE sessions SET state = 'active', end_reason = NULL, ended_at_ms = NULL WHERE id = ?",
                                       [.text(ended)]))
    }

    func testTwoConnectionsRacingForOneDeviceGrantExactlyOnce() throws {
        let (a, sessionA) = try prepared(options: .init(busyTimeoutMilliseconds: 5_000))
        let b = try openReady(options: .init(busyTimeoutMilliseconds: 5_000))
        b.adoptInstanceForTesting("ins_1")
        var opened = [sessionA]
        for _ in 0..<7 { opened.append(try openSession(a)) }
        let sessions = opened
        let granted = LockedBox(0)
        let refused = LockedBox<[LeaseReasonCode]>([])
        let stores = [a, b]
        let now = self.now
        DispatchQueue.concurrentPerform(iterations: 8) { i in
            let store = stores[i % 2]
            do {
                let o = try store.acquire(AcquireRequest(sessionId: sessions[i], deviceId: "synthetic-a", pool: nil,
                                                         project: "race", ttlMilliseconds: 60_000, wait: false,
                                                         waitMilliseconds: 1), now: now)
                if case .granted = o { granted.mutate { $0 += 1 } }
            } catch let f as LeaseFailure {
                refused.mutate { $0.append(f.code) }
            } catch {
                refused.mutate { $0.append(.internalError) }
            }
        }
        XCTAssertEqual(granted.current, 1)
        XCTAssertEqual(refused.current.count, 7)
        XCTAssertEqual(Set(refused.current), [.deviceNotAvailable])
        XCTAssertEqual(try a.leases(state: .active, limit: 10).count, 1)
        XCTAssertEqual(try b.invariantViolations(), [])
    }

    func testBusyStoreReportsBusyWithinTimeout() throws {
        let (s, session) = try prepared(options: .init(busyTimeoutMilliseconds: 100))
        let c = try SQLiteConnection(path: dbPath, create: false)
        try c.execute("BEGIN IMMEDIATE")
        let start = Date()
        XCTAssertThrowsError(try acquire(s, session)) { e in
            XCTAssertEqual((e as? SQLiteError)?.kind, .busy)
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
        try c.execute("ROLLBACK")
        c.close()
        _ = try granted(acquire(s, session))
    }

    func testWriteFailureRollsBackTheWholeTransition() throws {
        let faults = StoreFaults()
        let (s, session) = try prepared(options: .init(faults: faults))
        faults.failNextWrites(1)
        XCTAssertThrowsError(try acquire(s, session, device: "synthetic-a")) { e in
            XCTAssertEqual((e as? SQLiteError)?.kind, .ioError)
        }
        XCTAssertEqual(try s.device("synthetic-a")?.availability, .available)
        XCTAssertEqual(try s.device("synthetic-a")?.fenceGeneration, 0)
        XCTAssertEqual(try s.leases(limit: 10), [])
        _ = try granted(acquire(s, session, device: "synthetic-a"))
    }

    // MARK: - Restart, recovery

    func testRestartEndsAllAuthorityAndReconcilesDevices() throws {
        let (s, session) = try prepared()
        _ = try granted(acquire(s, session))
        s.close()
        now += 60
        let s2 = try openReady()
        let summary = try s2.registerInstance(id: "ins_2", pid: 2, bootSession: "boot-2", now: now)
        XCTAssertEqual(summary.previousInstanceId, "ins_1")
        XCTAssertEqual(summary.previousShutdownClean, false)
        XCTAssertEqual(summary.bootSessionChanged, true)
        XCTAssertEqual(summary.sessionsEnded, 1)
        XCTAssertEqual(summary.leasesEnded, 1)
        XCTAssertEqual(try s2.session(session)?.state, .authorityLost)
        XCTAssertEqual(try s2.leases(limit: 5).first?.endReason, .authorityLostRestart)
        XCTAssertEqual(try s2.devices(in: .reconciling).map(\.id), ["synthetic-a"])
        // Fixture re-enrollment never resets availability or fences.
        XCTAssertEqual(try s2.enrollFixture(specs, now: now), 0)
        XCTAssertEqual(try s2.device("synthetic-a")?.availability, .reconciling)
        XCTAssertEqual(try s2.device("synthetic-a")?.fenceGeneration, 1)
    }

    func testCleanStopIsRecorded() throws {
        let (s, _) = try prepared()
        try s.markInstanceStopped(id: "ins_1", clean: true, now: now)
        s.close()
        let s2 = try openReady()
        XCTAssertEqual(try s2.registerInstance(id: "ins_2", pid: 2, bootSession: "boot-1", now: now).previousShutdownClean, true)
    }

    func testInconsistentStateEntersRecoveryAndIsPreserved() throws {
        let (s, session) = try prepared()
        let (l, t) = try granted(acquire(s, session, device: "synthetic-a"))
        s.close()
        // Simulate an external edit that breaks I2 (active lease, device not leased).
        let c = try SQLiteConnection(path: dbPath, create: false)
        try c.run("UPDATE device_availability SET state = 'available' WHERE device_id = 'synthetic-a'")
        c.close()
        guard case .recovery(let s2, let reason, _) = StateStore.open(path: dbPath, namespaceKind: .test, now: now) else {
            return XCTFail("expected recovery")
        }
        XCTAssertEqual(reason, .invariantViolation)
        XCTAssertEqual(try s2.authority().recoveryReason, .invariantViolation)
        // State preserved: the lease is still recorded as it was.
        XCTAssertEqual(try s2.lease(l.id)?.state, .active)
        // No grants, renewals or releases in recovery.
        XCTAssertEqual(code { _ = try self.acquire(s2, session, device: "synthetic-b") }, .recoveryMode)
        XCTAssertEqual(code { _ = try s2.release(sessionId: session, leaseId: l.id, token: t, now: self.now) }, .recoveryMode)
        s2.close()
        // Recovery persists across reopen until acknowledged.
        guard case .recovery(let s3, _, let detail) = StateStore.open(path: dbPath, namespaceKind: .test, now: now) else {
            return XCTFail("expected persisted recovery")
        }
        XCTAssertEqual(detail, "persisted")
        let ack = try s3.acknowledgeRecovery(now: now)
        XCTAssertEqual(ack.previousReason, .invariantViolation)
        XCTAssertEqual(ack.newEpoch, 2)
        XCTAssertEqual(ack.leasesRevoked, 1)
        XCTAssertEqual(ack.remainingViolations, [])
        XCTAssertEqual(try s3.device("synthetic-a")?.availability, .quarantined)
        XCTAssertEqual(try s3.device("synthetic-b")?.availability, .quarantined)
        XCTAssertEqual(try s3.lease(l.id)?.endReason, .revokedRecovery)
        s3.close()
        let s4 = try openReady()
        XCTAssertEqual(try s4.authority().epoch, 2)
        // No automatic reassignment: quarantined devices stay quarantined.
        _ = try s4.registerInstance(id: "ins_9", pid: 9, bootSession: nil, now: now)
        let fresh = try openSession(s4, instance: "ins_9")
        XCTAssertEqual(code { _ = try self.acquire(s4, fresh) }, .noDeviceAvailable)
        // Old token from epoch 1 can never validate again.
        let d = try s4.resolveQuarantineForTest(deviceId: "synthetic-a", now: now)
        XCTAssertEqual(d.availability, .available)
        let (l2, t2) = try granted(acquire(s4, fresh, device: "synthetic-a"))
        XCTAssertEqual(t2.epoch, 2)
        XCTAssertGreaterThan(l2.fence, l.fence)
        var oldStyle = t2
        oldStyle.epoch = 1
        XCTAssertEqual(code { _ = try s4.release(sessionId: fresh, leaseId: l2.id, token: oldStyle, now: self.now) }, .staleEpoch)
    }

    func testFenceContinuityLossIsDetected() throws {
        let (s, session) = try prepared()
        _ = try granted(acquire(s, session, device: "synthetic-a"))
        s.close()
        // Simulate a restored older copy of managed_devices: drop and recreate the trigger-protected
        // table is not possible through normal writes, so lower the fence with triggers disabled.
        let c = try SQLiteConnection(path: dbPath, create: false)
        try c.execute("DROP TRIGGER fence_never_decreases")
        try c.run("UPDATE managed_devices SET fence_generation = 0 WHERE id = 'synthetic-a'")
        c.close()
        switch StateStore.open(path: dbPath, namespaceKind: .test, now: now) {
        case .recovery(_, let r, _): XCTAssertTrue([.fencingContinuityLost, .invariantViolation].contains(r), "\(r)")
        case .unavailable(let r, _): XCTAssertEqual(r, .unsupportedSchema) // schema object missing is also refused
        default: XCTFail("fence regression must not open normally")
        }
    }

    // MARK: - Queue

    func testQueueIsFIFOWithoutBypassAndDuplicatesAreCoalesced() throws {
        let (s, a) = try prepared()
        _ = try granted(acquire(s, a))
        _ = try granted(acquire(s, a))
        let b = try openSession(s)
        let c = try openSession(s)
        guard case .queued(let qb) = try acquire(s, b, wait: true) else { return XCTFail("queue b") }
        guard case .queued(let qb2) = try acquire(s, b, wait: true) else { return XCTFail("dup b") }
        XCTAssertEqual(qb.id, qb2.id)
        guard case .queued(let qc) = try acquire(s, c, wait: true) else { return XCTFail("queue c") }
        XCTAssertLessThan(qb.sequence, qc.sequence)
        // Free one device: a direct acquire may not overtake the waiters.
        let first = try s.leases(state: .active, limit: 10).last!
        try s.endSession(a, state: .closed, reason: .sessionClosed, now: now)
        _ = first
        for d in try s.devices(in: .reconciling) {
            try s.transition(deviceId: d.id, from: .reconciling, to: .available, reason: .reconcileIdleConfirmed, now: now)
        }
        let d = try openSession(s)
        XCTAssertEqual(code { _ = try self.acquire(s, d) }, .queueHasWaiters)
        let g1 = try XCTUnwrap(try s.grantNextQueued(pool: "p", now: now, authorize: { _ in .grant }))
        XCTAssertEqual(g1.0.id, qb.id)
        XCTAssertEqual(g1.0.state, .granted)
        XCTAssertEqual(g1.1.queueRequestId, qb.id)
        let g2 = try XCTUnwrap(try s.grantNextQueued(pool: "p", now: now, authorize: { _ in .grant }))
        XCTAssertEqual(g2.0.id, qc.id)
        XCTAssertNil(try s.grantNextQueued(pool: "p", now: now, authorize: { _ in .grant }))
        XCTAssertEqual(try s.invariantViolations(), [])
    }

    func testQueueBoundsAndCancellation() throws {
        var limits = LeaseLimits.standard
        limits.maxQueueLengthPerPool = 2
        let (s, a) = try prepared(options: .init(limits: limits))
        _ = try granted(acquire(s, a))
        _ = try granted(acquire(s, a))
        let b = try openSession(s), c = try openSession(s), d = try openSession(s)
        guard case .queued(let qb) = try acquire(s, b, wait: true) else { return XCTFail() }
        guard case .queued = try acquire(s, c, wait: true) else { return XCTFail() }
        XCTAssertEqual(code { _ = try self.acquire(s, d, wait: true) }, .queueFull)
        let cancelled = try s.endQueueRequest(qb.id, sessionId: b, state: .cancelled, reason: .queueCancelled, now: now)
        XCTAssertEqual(cancelled.state, .cancelled)
        XCTAssertEqual(code { _ = try s.endQueueRequest(qb.id, sessionId: b, state: .cancelled, reason: .queueCancelled,
                                                        now: self.now) }, .queueNotWaiting)
        XCTAssertEqual(code { _ = try s.endQueueRequest(qb.id, sessionId: c, state: .cancelled, reason: .queueCancelled,
                                                        now: self.now) }, .queueNotFound)
        guard case .queued = try acquire(s, d, wait: true) else { return XCTFail("space after cancel") }
    }

    // MARK: - Phase 04-A: migration, fencing instance, atomic idempotency

    /// Builds a genuine v1 store (Phase 04 layout) without going through the current migration.
    func makeV1Store(namespaceKind: String = "test") throws {
        let c = try SQLiteConnection(path: dbPath, create: true)
        _ = try c.scalarText("PRAGMA journal_mode = WAL")
        try c.execute("BEGIN IMMEDIATE")
        for statement in StoreSchema.v1 { try c.execute(statement) }
        _ = try c.run("INSERT INTO schema_meta (key, value) VALUES ('application', ?), ('schema_version', '1'), ('created_at_ms', '0')",
                      [.text(StoreSchema.applicationTag)])
        _ = try c.run("INSERT INTO authority (id, namespace_id, namespace_kind, epoch, recovery_reason, recovery_since_ms, "
                      + "updated_at_ms) VALUES (1, 'ns_v1store', '\(namespaceKind)', 1, NULL, NULL, 0)")
        try c.execute("PRAGMA user_version = 1")
        try c.execute("COMMIT")
        c.close()
    }

    func testV1StoreMigratesToCurrentInOneTransaction() throws {
        try makeV1Store()
        let s = try openReady()
        XCTAssertEqual(try s.statistics().schemaVersion, StoreSchema.currentVersion)
        XCTAssertEqual(try s.authority().namespaceId, "ns_v1store", "migration keeps the namespace")
        _ = try s.registerInstance(id: "ins_1", pid: 1, bootSession: nil, now: now)
        XCTAssertEqual(try s.enrollFixture(specs, now: now), 2)
        let session = try openSession(s)
        let (lease, token) = try granted(acquire(s, session, device: "synthetic-a"))
        XCTAssertEqual(lease.authorityInstanceId, "ins_1")
        XCTAssertEqual(token.authorityInstanceId, "ins_1")
        s.close()
        // The new columns are protected by triggers.
        let c = try SQLiteConnection(path: dbPath, create: false)
        XCTAssertThrowsError(try c.run("UPDATE leases SET authority_instance_id = 'ins_x'"))
        XCTAssertNoThrow(try c.run("UPDATE sessions SET last_request_seq = 10"))
        XCTAssertThrowsError(try c.run("UPDATE sessions SET last_request_seq = 9"))
        c.close()
    }

    /// C-002: a v1 production store opened by a test daemon is refused before WAL, pragmas or
    /// migration: the file stays a byte-identical v1 production store.
    func testMismatchedV1ProductionStoreIsRefusedWithoutMigration() throws {
        try makeV1Store(namespaceKind: "default")
        let before = sha(dbPath)
        guard case .refused(let f) = StateStore.open(path: dbPath, namespaceKind: .test, now: now) else {
            return XCTFail("expected refusal")
        }
        XCTAssertEqual(f.code, .notTestNamespace)
        XCTAssertEqual(sha(dbPath), before, "the production store is not modified")
        let c = try SQLiteConnection(path: dbPath, create: false)
        XCTAssertEqual(try c.scalarInt("PRAGMA user_version"), 1, "not migrated")
        XCTAssertEqual(try c.scalarInt("SELECT COUNT(*) FROM pragma_table_info('leases') WHERE name = 'authority_instance_id'"), 0)
        XCTAssertEqual(try c.scalarText("SELECT namespace_kind FROM authority"), "default")
        c.close()
    }

    /// C-002: a test-owned production store whose namespace exists only in committed, uncheckpointed
    /// WAL frames is refused by the preflight; the database, `-wal` and `-shm` keep existence and bytes.
    func testNamespacePreflightReadsWALAndLeavesAllFilesUntouched() throws {
        let writer = try SQLiteConnection(path: dbPath, create: true)
        _ = try writer.scalarText("PRAGMA journal_mode = WAL")
        try writer.execute("PRAGMA wal_autocheckpoint = 0")
        try writer.execute("BEGIN IMMEDIATE")
        for statement in StoreSchema.v1 + StoreSchema.v2 { try writer.execute(statement) }
        _ = try writer.run("INSERT INTO schema_meta (key, value) VALUES ('application', ?), ('schema_version', '2'), ('created_at_ms', '0')",
                           [.text(StoreSchema.applicationTag)])
        try writer.execute("PRAGMA user_version = \(StoreSchema.currentVersion)")
        try writer.execute("COMMIT")
        _ = try writer.query("PRAGMA wal_checkpoint(TRUNCATE)") { $0.int(0) }
        // The production namespace is committed to the WAL only (no checkpoint; writer stays open).
        _ = try writer.run("INSERT INTO authority (id, namespace_id, namespace_kind, epoch, recovery_reason, recovery_since_ms, "
                           + "updated_at_ms) VALUES (1, 'ns_prod', 'default', 1, NULL, NULL, 0)")
        let files = [dbPath, dbPath + "-wal", dbPath + "-shm"]
        for f in files { XCTAssertTrue(FileManager.default.fileExists(atPath: f), f) }
        XCTAssertGreaterThan(sha(dbPath + "-wal").count, 0, "committed frames are still in the WAL")
        let before = files.map { sha($0) }

        guard case .refused(let f) = StateStore.open(path: dbPath, namespaceKind: .test, now: now) else {
            writer.close()
            return XCTFail("expected refusal from the WAL-resident namespace")
        }
        XCTAssertEqual(f.code, .notTestNamespace)
        XCTAssertEqual(f.args["stored"], AuthorityNamespaceKind.default.rawValue)
        for (path, bytes) in zip(files, before) {
            XCTAssertTrue(FileManager.default.fileExists(atPath: path), path)
            XCTAssertEqual(sha(path), bytes, "\(path) unchanged")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: dbPath + "-journal"))
        writer.close()
    }

    func testFailedV1MigrationLeavesTheV1StoreUntouched() throws {
        try makeV1Store()
        let faults = StoreFaults()
        faults.failNextWrites(1)
        guard case .unavailable(let r, _) = StateStore.open(path: dbPath, namespaceKind: .test, now: now,
                                                             options: .init(faults: faults)) else {
            return XCTFail("expected migration failure")
        }
        XCTAssertEqual(r, .migrationFailed)
        let c = try SQLiteConnection(path: dbPath, create: false)
        XCTAssertEqual(try c.scalarInt("PRAGMA user_version"), 1)
        XCTAssertEqual(try c.scalarInt("SELECT COUNT(*) FROM pragma_table_info('leases') WHERE name = 'authority_instance_id'"), 0)
        c.close()
        XCTAssertEqual(try openReady().statistics().schemaVersion, StoreSchema.currentVersion)
    }

    /// F-06: restoring an older copy of the database repeats (namespace, epoch, device, generation).
    /// A token from the lifetime before the restore must never validate against the new grant.
    func testRestoredDatabaseNeverRevalidatesAnOldToken() throws {
        let (s, session) = try prepared()
        s.close()
        let backup = dir.file("backup.sqlite3")
        let c = try SQLiteConnection(path: dbPath, create: false)
        try c.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        c.close()
        try FileManager.default.copyItem(atPath: dbPath, toPath: backup)

        let s1 = try openReady()
        s1.adoptInstanceForTesting("ins_1")
        let (lease1, token1) = try granted(acquire(s1, session, device: "synthetic-a"))
        s1.close()

        // Restore the backup (isolated test files only) and start a new daemon lifetime.
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: dbPath + suffix) }
        try FileManager.default.copyItem(atPath: backup, toPath: dbPath)
        let s2 = try openReady()
        _ = try s2.registerInstance(id: "ins_2", pid: 2, bootSession: nil, now: now)
        let session2 = try openSession(s2, instance: "ins_2")
        let (lease2, token2) = try granted(acquire(s2, session2, device: "synthetic-a"))
        XCTAssertEqual(token2.generation, token1.generation, "the restore repeats the generation")
        XCTAssertEqual(token2.epoch, token1.epoch)
        XCTAssertEqual(token2.namespaceId, token1.namespaceId)
        XCTAssertNotEqual(token2.authorityInstanceId, token1.authorityInstanceId)
        XCTAssertNil(try s2.lease(lease1.id), "the old lease does not exist in the restored copy")
        // The old token, even with the new lease id and the session that holds it now: refused.
        XCTAssertEqual(code { _ = try s2.validateLease(sessionId: session2, leaseId: lease2.id, token: token1) },
                       .staleAuthorityInstance)
        XCTAssertEqual(code { _ = try s2.renew(sessionId: session2, leaseId: lease2.id, token: token1, ttlMilliseconds: 60_000,
                                               now: self.now) }, .staleAuthorityInstance)
        XCTAssertEqual(code { _ = try s2.release(sessionId: session2, leaseId: lease2.id, token: token1, now: self.now) },
                       .staleAuthorityInstance)
        XCTAssertEqual(try s2.validateLease(sessionId: session2, leaseId: lease2.id, token: token2).id, lease2.id)
    }

    func ctx(_ request: String, _ seq: Int64, digest: String = "d") -> IdempotencyContext {
        IdempotencyContext(requestId: request, method: "lease.acquire", paramsDigest: digest, sequence: seq)
    }

    func idemAcquire(_ s: StateStore, _ session: String, _ c: IdempotencyContext) throws -> AcquireOutcome {
        try s.acquire(AcquireRequest(sessionId: session, deviceId: nil, pool: "p", project: "proj", ttlMilliseconds: 60_000,
                                     wait: false, waitMilliseconds: 60_000),
                      idempotency: c,
                      encode: { o -> String in
                          if case .granted(let l, _) = o { return l.id }
                          return "queued"
                      },
                      now: now)
    }

    /// F-03: a failure while recording the idempotency entry rolls back the grant and the sequence;
    /// the retry grants exactly one device.
    func testIdempotencyRecordFailureRollsBackTheGrant() throws {
        let faults = StoreFaults()
        let (s, session) = try prepared(options: .init(faults: faults))
        for kind in [StoreFaults.Kind.busy, .io] {
            faults.fail(at: "idempotency.record", kind: kind)
            XCTAssertThrowsError(try idemAcquire(s, session, ctx("r1", 1)))
            XCTAssertEqual(try s.leases(state: .active, limit: 10), [])
            XCTAssertEqual(try s.device("synthetic-a")?.availability, .available)
            XCTAssertEqual(try s.device("synthetic-a")?.fenceGeneration, 0)
            XCTAssertNil(try s.idempotentResponse(sessionId: session, requestId: "r1"))
            XCTAssertEqual(try s.session(session)?.lastRequestSequence, 0)
        }
        guard case .granted(let lease, _) = try idemAcquire(s, session, ctx("r1", 1)) else { return XCTFail("grant") }
        XCTAssertEqual(try s.idempotentResponse(sessionId: session, requestId: "r1")?.response, lease.id)
        XCTAssertEqual(try s.leases(state: .active, limit: 10).count, 1)
        // A duplicate of the same request can never grant again at the store level.
        XCTAssertEqual(code { _ = try self.idemAcquire(s, session, self.ctx("r1", 1)) }, .idempotencyConflict)
        XCTAssertEqual(try s.leases(state: .active, limit: 10).count, 1)
        XCTAssertEqual(try s.invariantViolations(), [])
    }

    /// F-03: a failure right before COMMIT (busy) also leaves nothing behind.
    func testBusyCommitLeavesNoGrantOrRecord() throws {
        let faults = StoreFaults()
        let (s, session) = try prepared(options: .init(faults: faults))
        faults.failNextWritesBusy(1, operation: "lease.acquire")
        XCTAssertThrowsError(try idemAcquire(s, session, ctx("r1", 1))) { e in
            XCTAssertEqual((e as? SQLiteError)?.kind, .busy)
        }
        XCTAssertEqual(try s.leases(limit: 10), [])
        XCTAssertNil(try s.idempotentResponse(sessionId: session, requestId: "r1"))
        _ = try idemAcquire(s, session, ctx("r1", 1))
        XCTAssertEqual(try s.leases(state: .active, limit: 10).count, 1)
    }

    /// F-15: after the record window, an evicted request cannot be replayed into a new mutation
    /// because its sequence number is not above the session's high-water mark.
    func testEvictedRequestCannotBeReexecuted() throws {
        var limits = LeaseLimits.standard
        limits.maxIdempotencyEntriesPerSession = 2
        limits.maxLeasesPerSession = 8
        let (s, session) = try prepared(options: .init(limits: limits))
        _ = try s.enrollFixture((0..<6).map { FixtureDeviceSpec(id: "synthetic-x\($0)", name: "X\($0)", pool: "p") }, now: now)
        _ = try idemAcquire(s, session, ctx("r1", 1))
        _ = try idemAcquire(s, session, ctx("r2", 2))
        _ = try idemAcquire(s, session, ctx("r3", 3))
        XCTAssertNil(try s.idempotentResponse(sessionId: session, requestId: "r1"), "evicted")
        XCTAssertEqual(code { _ = try self.idemAcquire(s, session, self.ctx("r1", 1)) }, .requestSequenceStale)
        XCTAssertEqual(code { _ = try self.idemAcquire(s, session, self.ctx("r9", 3)) }, .requestSequenceStale)
        XCTAssertEqual(code { _ = try self.idemAcquire(s, session, self.ctx("r0", 0)) }, .invalidParams)
        XCTAssertEqual(try s.leases(state: .active, limit: 20).count, 3)
        XCTAssertEqual(try s.session(session)?.lastRequestSequence, 3)
        _ = try idemAcquire(s, session, ctx("r4", 10))
        XCTAssertEqual(try s.session(session)?.lastRequestSequence, 10)
    }

    // MARK: - Idempotency, audit

    func testIdempotencyRecordsAreBoundedPerSession() throws {
        var limits = LeaseLimits.standard
        limits.maxIdempotencyEntriesPerSession = 3
        let (s, a) = try prepared(options: .init(limits: limits))
        for i in 0..<6 {
            try s.recordIdempotentResponse(sessionId: a, requestId: "r\(i)", method: "lease.acquire", paramsDigest: "d",
                                           response: "{}", now: now)
        }
        XCTAssertNil(try s.idempotentResponse(sessionId: a, requestId: "r0"))
        XCTAssertEqual(try s.idempotentResponse(sessionId: a, requestId: "r5")?.paramsDigest, "d")
    }

    func testAuditIsBounded() throws {
        var limits = LeaseLimits.standard
        limits.maxAuditEvents = 100
        let s = try openReady(options: .init(limits: limits))
        for i in 0..<500 { try s.appendAudit(kind: "k", subject: "\(i)", reason: nil, detail: nil, now: now) }
        let count = try s.statistics().auditEvents
        XCTAssertLessThanOrEqual(count, 100 + 64)
        XCTAssertEqual(try s.auditEvents(limit: 1).first?.subject, "499")
    }
}

/// Lock-protected mutable value for counters shared with `concurrentPerform` closures (Swift 6).
final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func mutate(_ body: (inout Value) -> Void) { lock.withLock { body(&value) } }
    var current: Value { lock.withLock { value } }
}
