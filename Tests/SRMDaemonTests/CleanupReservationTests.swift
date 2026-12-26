import Foundation
import IPCKit
import LeaseKit
import PolicyKit
import SRMCore
import StorageKit
import StateStore
@testable import SRMDaemon
import Synchronization
import XCTest

/// In-memory stand-in for the authority store (one test also uses the real `StateStore`).
final class MemoryCleanupPersistence: CleanupPersistence, @unchecked Sendable {
    private let lock = NSLock()
    private var rows: [String: CleanupOperationRow] = [:]
    var failWrites = false

    func cleanupOperations() throws -> [CleanupOperationRow] { lock.withLock { Array(rows.values) } }
    func saveCleanupOperation(_ row: CleanupOperationRow) throws {
        try lock.withLock {
            if failWrites { throw LeaseFailure(.persistenceFailure) }
            rows[row.id] = row
        }
    }
    func deleteCleanupOperation(_ id: String) throws -> Bool {
        try lock.withLock {
            if failWrites { throw LeaseFailure(.persistenceFailure) }
            return rows.removeValue(forKey: id) != nil
        }
    }
    var states: [String] { lock.withLock { rows.values.map(\.state).sorted() } }
}

/// Ledger whose reads can fail (M7-B.2 ledger recovery state).
final class FlakyCleanupPersistence: CleanupPersistence, @unchecked Sendable {
    let inner = MemoryCleanupPersistence()
    var failReads = false
    var failSaves = false

    func cleanupOperations() throws -> [CleanupOperationRow] {
        if failReads { throw LeaseFailure(.storeUnavailable) }
        return try inner.cleanupOperations()
    }
    func saveCleanupOperation(_ row: CleanupOperationRow) throws {
        if failSaves { throw LeaseFailure(.persistenceFailure) }
        try inner.saveCleanupOperation(row)
    }
    func deleteCleanupOperation(_ id: String) throws -> Bool { try inner.deleteCleanupOperation(id) }
}

/// M7-B (protocol v5) cleanup reservations and the M7-B.1 lifecycle. The daemon deletes nothing.
final class CleanupReservationTests: XCTestCase {
    static let dd = "App-abcdefghijklmnopqrstuvwxyzab"
    static let udid = "5F1C0000-0000-4000-8000-00000000000A"
    let idle = CleanupReservationBook.WorkFacts(managedDevices: [], leasedDevice: false, deviceBusy: false, activeWorkloads: 0)
    let owner = CleanupReservationBook.Owner(appInstanceId: "app-1", pid: 100, startMicroseconds: 7)
    let stranger = CleanupReservationBook.Owner(appInstanceId: "app-1", pid: 101, startMicroseconds: 7)

    func failure(_ body: () throws -> Void) -> LeaseReasonCode? {
        do { try body(); return nil } catch { return (error as? LeaseFailure)?.code ?? .internalError }
    }

    func dd(_ app: String = "app-1") -> CleanupReserveParams {
        CleanupReserveParams(kind: .derivedData, target: Self.dd, planId: "plan-1", operation: .trashDerivedData, appInstanceId: app)
    }

    func sim(_ target: String = CleanupReservationTests.udid) -> CleanupReserveParams {
        CleanupReserveParams(kind: .simulator, target: target, planId: "plan-1", operation: .deleteUnavailableSimulator,
                             appInstanceId: "app-1")
    }

    static let ident = CleanupIdentityRecord(rootDevice: 1, rootInode: 2, targetDevice: 1, targetInode: 3)

    func begin(_ r: CleanupReservation, generation: String? = nil, app: String = "app-1",
               identity: CleanupIdentityRecord? = CleanupReservationTests.ident) -> CleanupBeginParams {
        CleanupBeginParams(reservationId: r.id, appInstanceId: app, generation: generation ?? r.generation, kind: r.kind,
                           target: r.target, operation: r.operation, identity: r.kind == .derivedData ? identity : nil)
    }

    func finishParams(_ r: CleanupReservation, _ outcome: CleanupFinishOutcome, reason: String? = nil) -> CleanupFinishParams {
        CleanupFinishParams(reservationId: r.id, appInstanceId: "app-1", outcome: outcome, reason: reason)
    }

    func reconcile(_ r: CleanupReservation, app: String = "app-9") -> CleanupReconcileParams {
        CleanupReconcileParams(reservationId: r.id, appInstanceId: app, resolution: .notApplied)
    }

    func book(_ clock: ManualClock, _ persistence: CleanupPersistence? = MemoryCleanupPersistence(), generation: String = "ins_1",
              state: CleanupOwnerState = .alive) -> CleanupReservationBook {
        CleanupReservationBook(clock: clock, generation: generation, persistence: persistence, ownerState: { _ in state })
    }

    func testReservationsRefuseActiveWorkManagedDevicesConflictsAndBadTargets() throws {
        let clock = ManualClock()
        let book = book(clock)
        var busy = idle
        busy.activeWorkloads = 1
        XCTAssertEqual(failure { _ = try book.reserve(dd(), owner: owner, facts: busy) }, .cleanupActiveWork)
        var leased = idle
        leased.leasedDevice = true
        XCTAssertEqual(failure { _ = try book.reserve(sim(), owner: owner, facts: leased) }, .cleanupActiveWork)
        let managed = CleanupReservationBook.WorkFacts(managedDevices: [Self.udid], leasedDevice: false, deviceBusy: false,
                                                       activeWorkloads: 0)
        XCTAssertEqual(failure { _ = try book.reserve(sim(), owner: owner, facts: managed) }, .cleanupTargetManaged)
        for bad in ["../x", "ModuleCache.noindex", ".hidden-abcdefghijklmnopqrstuvwxyzab", "A/B-abcdefghijklmnopqrstuvwxyzab"] {
            var p = dd()
            p.target = bad
            XCTAssertEqual(failure { _ = try book.reserve(p, owner: owner, facts: idle) }, .invalidIdentifier, bad)
        }
        XCTAssertEqual(failure { _ = try book.reserve(sim(Self.udid.lowercased()), owner: owner, facts: idle) }, .invalidIdentifier)
        var mismatched = dd()
        mismatched.operation = .deleteUnavailableSimulator
        XCTAssertEqual(failure { _ = try book.reserve(mismatched, owner: owner, facts: idle) }, .invalidParams)
        XCTAssertEqual(failure { _ = try self.book(clock, nil).reserve(dd(), owner: owner, facts: idle) }, .storeUnavailable,
                       "no persistence: nothing could survive a restart, so nothing starts")

        let r = try book.reserve(dd(), owner: owner, facts: idle)
        XCTAssertEqual(r.state, .reserved)
        XCTAssertEqual(r.generation, "ins_1")
        XCTAssertEqual(failure { _ = try book.reserve(dd(), owner: owner, facts: idle) }, .cleanupReservationConflict)
        XCTAssertTrue(book.blocksWorkloads())
        XCTAssertEqual(failure { try book.release(r.id, owner: stranger, appInstanceId: "app-1") }, .cleanupOwnerMismatch)
        XCTAssertNil(failure { try book.release(r.id, owner: owner, appInstanceId: "app-1") })
        XCTAssertEqual(failure { try book.release(r.id, owner: owner, appInstanceId: "app-1") }, .cleanupReservationNotFound)
        XCTAssertFalse(book.blocksWorkloads())
    }

    /// M21: a reset holds one simulator; the removal of a runtime excludes every simulator, lease and build.
    func testSimulatorMaintenanceExcludesWhatItMust() throws {
        let clock = ManualClock()
        func p(_ o: CleanupReservationOperation, _ target: String = Self.udid) -> CleanupReserveParams {
            CleanupReserveParams(kind: .simulator, target: target, planId: "plan-1", operation: o, appInstanceId: "app-1")
        }
        let other = "5F1C0000-0000-4000-8000-0000000000FF"
        let one = book(clock)
        let managed = CleanupReservationBook.WorkFacts(managedDevices: [Self.udid], leasedDevice: false, deviceBusy: false, activeWorkloads: 0)
        XCTAssertEqual(failure { _ = try one.reserve(p(.resetSimulator), owner: owner, facts: managed) }, .cleanupTargetManaged)
        _ = try one.reserve(p(.resetSimulator), owner: owner, facts: idle)
        XCTAssertNotNil(one.deviceFailure(Self.udid))
        XCTAssertNil(one.deviceFailure(other))
        XCTAssertFalse(one.blocksWorkloads())
        XCTAssertEqual(failure { _ = try one.reserve(p(.deleteSimulatorRuntime, other), owner: owner, facts: idle) }, .cleanupReservationConflict)
        XCTAssertNil(failure { _ = try one.reserve(p(.resetSimulator, other), owner: owner, facts: idle) })

        let all = book(clock)
        var building = idle
        building.activeWorkloads = 1
        XCTAssertEqual(failure { _ = try all.reserve(p(.deleteSimulatorRuntime), owner: owner, facts: building) }, .cleanupActiveWork)
        XCTAssertNil(failure { _ = try all.reserve(p(.deleteSimulatorRuntime), owner: owner, facts: idle) })
        XCTAssertNotNil(all.deviceFailure(other))
        XCTAssertTrue(all.blocksEveryDevice())
        XCTAssertTrue(all.blocksWorkloads())
        for o in [CleanupReservationOperation.resetSimulator, .optimizeSimulator, .deleteUnavailableSimulator] {
            XCTAssertEqual(failure { _ = try all.reserve(p(o, other), owner: owner, facts: idle) }, .cleanupReservationConflict)
        }
        for o in [CleanupReservationOperation.resetSimulator, .deleteSimulatorRuntime] {
            XCTAssertTrue(CleanupReleaseGate.grants(o, target: Self.udid, in: .default), "opened by D-438")
            XCTAssertTrue(CleanupReleaseGate.grants(o, target: Self.udid, in: .test))
        }
    }

    /// M21-F: the hold names a kind and a hash, never a path.
    func testArtifactTargetsAreKindsAndHashes() {
        let ok = "next_build:" + String(repeating: "a", count: 64)
        XCTAssertTrue(ArtifactTarget.isHoldTarget(ok))
        for bad in ["", "next_build", "next_build:", "next_build:/Users/x", "other:" + String(repeating: "a", count: 64), ok + "a", ok.uppercased(), ok + ":x"] {
            XCTAssertFalse(ArtifactTarget.isHoldTarget(bad), bad)
        }
    }

    func testMaintenanceNeedsQuietSimulators() {
        let other = "5F1C0000-0000-4000-8000-0000000000FF"
        func check(_ o: CleanupReservationOperation, _ states: [String: String]?, _ processes: [ObservedProcess]?) -> LeaseReasonCode? {
            failure { try DeviceEvidenceRules.requireQuiet(o, target: Self.udid, states: states, processes: processes, excludingPID: 7) }
        }
        func program(_ path: String, _ arguments: [String] = [], pid: Int32 = 50) -> ObservedProcess {
            ObservedProcess(pid: pid, startMicroseconds: 1, arguments: [path] + arguments, executablePath: path)
        }
        let off = [Self.udid: "Shutdown", other: "Shutdown"]
        let build = program("/Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild", ["build"])
        for o in [CleanupReservationOperation.resetSimulator, .deleteSimulatorRuntime] {
            XCTAssertNil(check(o, off, []))
            XCTAssertEqual(check(o, nil, []), .deviceNotObserved)
            XCTAssertEqual(check(o, off, nil), .deviceBusy)
            XCTAssertEqual(check(o, [Self.udid: "Booted", other: "Shutdown"], []), .deviceStateConflict)
            XCTAssertEqual(check(o, off, [program("/usr/bin/xcrun", ["simctl", "boot", Self.udid])]), .deviceBusy)
            XCTAssertNil(check(o, off, [program("/usr/bin/xcrun", ["simctl", "erase", Self.udid], pid: 7)]), "the caller itself")
        }
        let otherRuns = [Self.udid: "Shutdown", other: "Booted"]
        XCTAssertNil(check(.resetSimulator, otherRuns, []))
        XCTAssertEqual(check(.deleteSimulatorRuntime, otherRuns, []), .deviceStateConflict)
        XCTAssertNil(check(.resetSimulator, off, [build]))
        XCTAssertEqual(check(.deleteSimulatorRuntime, off, [build]), .deviceBusy)
        XCTAssertEqual(check(.resetSimulator, [other: "Shutdown"], []), .deviceNotObserved)
        // D-448: a shutdown needs a running simulator that no program uses.
        let on = [Self.udid: "Booted", other: "Booted"]
        XCTAssertNil(check(.shutDownSimulator, on, []))
        XCTAssertEqual(check(.shutDownSimulator, off, []), .deviceStateConflict)
        XCTAssertEqual(check(.shutDownSimulator, on, nil), .deviceBusy)
        XCTAssertEqual(check(.shutDownSimulator, on, [program("/usr/bin/xcrun", ["simctl", "launch", Self.udid, "x"])]), .deviceBusy)
        XCTAssertFalse(CleanupReleaseGate.grants(.shutDownSimulator, target: Self.udid, in: .default), "closed until the Product Owner decides")
    }

    /// H1: a started operation stays protected however long it runs; only an unstarted reservation expires.
    func testExecutingOperationOutlivesTheTTLAndOnlyAnUnstartedReservationExpires() throws {
        let clock = ManualClock()
        let store = MemoryCleanupPersistence()
        let book = book(clock, store)
        let r = try book.reserve(dd(), owner: owner, facts: idle)
        let executing = try book.begin(begin(r), owner: owner).reservation
        XCTAssertEqual(executing.state, .executing)
        XCTAssertEqual(executing.identity, Self.ident, "the identity is bound to the started operation")
        XCTAssertNil(executing.expiresAt)
        XCTAssertEqual(store.states, ["executing"], "persisted before begin succeeded")
        clock.advance(seconds: Double(CleanupReservationBook.maxTTLSeconds) * 10)
        XCTAssertTrue(book.blocksWorkloads(), "a long-running operation is never left unprotected by time")
        XCTAssertNil(try book.finish(CleanupFinishParams(reservationId: r.id, appInstanceId: "app-1", outcome: .completed),
                                     owner: owner).reservation)
        XCTAssertFalse(book.blocksWorkloads())
        XCTAssertEqual(store.states, [])

        let late = try book.reserve(dd(), owner: owner, facts: idle)
        clock.advance(seconds: Double(CleanupReservationBook.maxTTLSeconds) + 1)
        XCTAssertFalse(book.blocksWorkloads(), "never started: the hold expires")
        XCTAssertEqual(failure { _ = try book.begin(begin(late), owner: owner) }, .cleanupReservationNotFound,
                       "validated immediately before execution: an expired reservation cannot start")
    }

    /// H1: ownership (verified process + app instance), daemon generation and scope are all checked at begin.
    func testBeginChecksOwnerInstanceGenerationScopeAndState() throws {
        let book = book(ManualClock())
        let r = try book.reserve(dd(), owner: owner, facts: idle)
        XCTAssertEqual(failure { _ = try book.begin(begin(r), owner: stranger) }, .cleanupOwnerMismatch)
        XCTAssertEqual(failure { _ = try book.begin(begin(r, app: "app-2"), owner: owner) }, .cleanupOwnerMismatch)
        XCTAssertEqual(failure { _ = try book.begin(begin(r, generation: "ins_0"), owner: owner) }, .cleanupGenerationMismatch)
        var wrongTarget = begin(r)
        wrongTarget.target = "Other-abcdefghijklmnopqrstuvwxyzab"
        XCTAssertEqual(failure { _ = try book.begin(wrongTarget, owner: owner) }, .cleanupStateConflict)
        XCTAssertEqual(failure { _ = try book.begin(begin(r, identity: nil), owner: owner) }, .invalidParams,
                       "DerivedData cannot start without the identity recovery needs")
        _ = try book.begin(begin(r), owner: owner)
        XCTAssertEqual(failure { try book.release(r.id, owner: owner, appInstanceId: "app-1") }, .cleanupStateConflict,
                       "a started operation is finished, never silently released")
        XCTAssertEqual(failure { _ = try book.finish(CleanupFinishParams(reservationId: r.id, appInstanceId: "app-1",
                                                                         outcome: .completed), owner: stranger) },
                       .cleanupOwnerMismatch)
        XCTAssertEqual(failure { try book.reconcile(CleanupReconcileParams(reservationId: r.id, appInstanceId: "app-2",
                                                                           resolution: .completed), caller: stranger) },
                       .cleanupOwnerActive, "a live owner's operation cannot be reconciled by someone else")
        XCTAssertEqual(failure { try book.reconcile(CleanupReconcileParams(reservationId: r.id, appInstanceId: "app-1",
                                                                           resolution: .completed), caller: owner) },
                       .cleanupStateConflict, "the running owner reports through finish")
    }

    /// H1 (M7-B.2): daemon restart (new generation). Stored operations come back uncertain and keep blocking;
    /// while the previous-generation owner may still be running, nobody else can release them.
    func testRestartTurnsStartedOperationsUncertainUntilReconciled() throws {
        let clock = ManualClock()
        let store = MemoryCleanupPersistence()
        let first = book(clock, store, generation: "ins_1")
        let r = try first.reserve(dd(), owner: owner, facts: idle)
        _ = try first.reserve(sim(), owner: owner, facts: idle) // reserved only: not persisted, gone after restart
        _ = try first.begin(begin(r), owner: owner)

        let second = book(clock, store, generation: "ins_2", state: .alive)
        XCTAssertEqual(second.list().map(\.state), [.uncertain])
        XCTAssertEqual(second.list().first?.uncertainReason, "daemon_restart")
        XCTAssertEqual(second.list().first?.identity, Self.ident, "identity survives the restart")
        XCTAssertEqual(second.list().first?.ownerState, .alive)
        XCTAssertTrue(second.blocksWorkloads())
        XCTAssertFalse(second.blocksDevice(Self.udid), "an unstarted reservation does not survive a restart")
        XCTAssertEqual(store.states, ["uncertain"])
        XCTAssertEqual(failure { _ = try second.reserve(dd(), owner: owner, facts: idle) }, .cleanupReservationConflict)
        // Codex re-review H1: another app instance observing the filesystem must not lift the hold while the
        // original owner process is alive (it may still be moving the directory).
        XCTAssertEqual(failure { try second.reconcile(reconcile(r), caller: stranger) }, .cleanupOwnerActive)
        let unknown = book(clock, store, generation: "ins_3", state: .unknown)
        XCTAssertEqual(failure { try unknown.reconcile(reconcile(r), caller: stranger) }, .cleanupOwnerActive,
                       "unknown owner state is treated as alive")
        XCTAssertTrue(second.blocksWorkloads())
        XCTAssertEqual(store.states, ["uncertain"])
        // The original owner reports the outcome it observed (its report could not reach the previous daemon).
        XCTAssertNil(try second.finish(finishParams(r, .completed), owner: owner).reservation)
        XCTAssertFalse(second.blocksWorkloads())
        XCTAssertEqual(store.states, [])
    }

    /// H1 (M7-B.2): once the owner process verifiably ended, another app instance may reconcile.
    func testReconciliationAfterTheOwnerExited() throws {
        let clock = ManualClock()
        let store = MemoryCleanupPersistence()
        let first = book(clock, store)
        let r = try first.reserve(dd(), owner: owner, facts: idle)
        _ = try first.begin(begin(r), owner: owner)
        let second = book(clock, store, generation: "ins_2", state: .exited)
        XCTAssertEqual(second.list().first?.ownerState, .exited)
        XCTAssertNil(failure { try second.reconcile(reconcile(r), caller: stranger) })
        XCTAssertFalse(second.blocksWorkloads())
    }

    /// H1 (M7-B.2): `begin` committed but its answer was lost. Repeating it is idempotent for the exact
    /// operation (no second start); a different identity is refused; `not_started` ends it without `release`.
    func testLostBeginResponseIsIdempotentAndEndsWithNotStarted() throws {
        let store = MemoryCleanupPersistence()
        let book = book(ManualClock(), store)
        let r = try book.reserve(dd(), owner: owner, facts: idle)
        let first = try book.begin(begin(r), owner: owner)
        XCTAssertFalse(first.replayed)
        let again = try book.begin(begin(r), owner: owner)
        XCTAssertTrue(again.replayed)
        XCTAssertEqual(again.reservation, first.reservation)
        XCTAssertEqual(store.states, ["executing"], "recorded once")
        var other = begin(r)
        other.identity = CleanupIdentityRecord(rootDevice: 1, rootInode: 2, targetDevice: 1, targetInode: 99)
        XCTAssertEqual(failure { _ = try book.begin(other, owner: owner) }, .cleanupStateConflict, "not the same operation")
        XCTAssertEqual(failure { _ = try book.begin(begin(r), owner: stranger) }, .cleanupOwnerMismatch)
        XCTAssertEqual(failure { try book.release(r.id, owner: owner, appInstanceId: "app-1") }, .cleanupStateConflict,
                       "release cannot be relied on once begun")
        XCTAssertNil(try book.finish(finishParams(r, .notStarted), owner: owner).reservation)
        XCTAssertFalse(book.blocksWorkloads())
        XCTAssertEqual(store.states, [])

        // The answer was lost before `begin` was recorded: `not_started` also gives back a reserved entry.
        let r2 = try book.reserve(dd(), owner: owner, facts: idle)
        XCTAssertEqual(failure { _ = try book.finish(finishParams(r2, .completed), owner: owner) }, .cleanupStateConflict,
                       "nothing started cannot have completed")
        XCTAssertNil(try book.finish(finishParams(r2, .notStarted), owner: owner).reservation)
        XCTAssertFalse(book.blocksWorkloads())
    }

    /// H1 (M7-B.2): a completion report whose answer was lost can be repeated; it never changes the outcome.
    func testLostFinishResponseIsIdempotent() throws {
        let store = MemoryCleanupPersistence()
        let book = book(ManualClock(), store)
        let r = try book.reserve(dd(), owner: owner, facts: idle)
        _ = try book.begin(begin(r), owner: owner)
        XCTAssertFalse(try book.finish(finishParams(r, .completed), owner: owner).replayed)
        XCTAssertTrue(try book.finish(finishParams(r, .completed), owner: owner).replayed, "retry of an applied report")
        XCTAssertEqual(failure { _ = try book.finish(finishParams(r, .notStarted), owner: owner) }, .cleanupReservationNotFound,
                       "a different outcome is not a retry")

        let u = try book.reserve(dd(), owner: owner, facts: idle)
        _ = try book.begin(begin(u), owner: owner)
        let first = try book.finish(finishParams(u, .uncertain, reason: "trash_identity_unverified"), owner: owner)
        XCTAssertEqual(first.reservation?.state, .uncertain)
        XCTAssertTrue(try book.finish(finishParams(u, .uncertain, reason: "trash_identity_unverified"), owner: owner).replayed)
        XCTAssertEqual(failure { _ = try book.finish(finishParams(u, .completed), owner: owner) }, .cleanupStateConflict,
                       "an uncertain outcome is resolved by reconciliation, not by a later report")
        XCTAssertEqual(store.states, ["uncertain"])
        XCTAssertTrue(book.blocksWorkloads())
    }

    /// H1 (M7-B.2): an unreadable ledger is an explicit recovery state; nothing is cleared; reading is retried.
    func testLedgerLoadFailureIsExplicitAndFailsClosed() throws {
        let store = FlakyCleanupPersistence()
        let seed = book(ManualClock(), store.inner)
        let r = try seed.reserve(dd(), owner: owner, facts: idle)
        _ = try seed.begin(begin(r), owner: owner)
        store.failReads = true
        let book = book(ManualClock(), store, generation: "ins_2")
        XCTAssertEqual(book.workloadBlockReason(), "ledger_unavailable")
        let listed = book.listResult()
        XCTAssertEqual(listed.ledger, .unavailable)
        XCTAssertNotNil(listed.ledgerReason)
        XCTAssertEqual(listed.operations, [])
        XCTAssertEqual(failure { _ = try book.reserve(dd(), owner: owner, facts: idle) }, .storeUnavailable)
        XCTAssertEqual(store.inner.states, ["executing"], "nothing cleared")
        store.failReads = false
        let recovered = book.listResult()
        XCTAssertEqual(recovered.ledger, .ok)
        XCTAssertEqual(recovered.operations.map(\.id), [r.id])
        XCTAssertEqual(book.workloadBlockReason(), "cleanup_in_progress", "the recovered operation still blocks")
    }

    private func interrupted(_ store: CleanupPersistence) throws -> CleanupReservation {
        let seed = book(ManualClock(), store)
        var p = sim()
        p.operation = .optimizeSimulator
        let r = try seed.reserve(p, owner: owner, facts: idle)
        _ = try seed.begin(begin(r), owner: owner)
        return r
    }

    /// M9-R1 (H-03): unread rows may name any simulator, so all are blocked until the tick could read them.
    func testUnreadableLedgerBlocksEverySimulatorUntilItIsRead() throws {
        let store = FlakyCleanupPersistence()
        let r = try interrupted(store)
        store.failReads = true
        let clock = ManualClock()
        let book = book(clock, store, generation: "ins_2")
        let other = "5F1C0000-0000-4000-8000-00000000000B"
        XCTAssertTrue(book.isUnavailable)
        for udid in [Self.udid, other] {
            XCTAssertEqual(book.deviceFailure(udid)?.code, .deviceBusy)
            XCTAssertTrue(book.blocksDevice(udid))
            XCTAssertNil(book.deviceFailure(udid, whenUnavailable: false), "running leased work goes on")
        }
        book.tick()
        XCTAssertTrue(book.isUnavailable)
        store.failReads = false
        clock.advance(seconds: 6)
        book.tick()
        XCTAssertFalse(book.isUnavailable)
        XCTAssertFalse(book.blocksDevice(other))
        XCTAssertTrue(book.blocksDevice(r.target), "the recovered operation still blocks")
    }

    /// M9-R1 (H-03): recovery is take-over, then release; each step can crash.
    func testInterruptedOptimizationIsTakenOverBeforeItIsReleased() throws {
        let store = FlakyCleanupPersistence()
        let r = try interrupted(store)
        let a = CleanupReservationBook.Owner(appInstanceId: "opt-a", pid: 200, startMicroseconds: 1)
        let b = CleanupReservationBook.Owner(appInstanceId: "opt-b", pid: 201, startMicroseconds: 1)
        for state in [CleanupOwnerState.alive, .unknown] {
            let busy = book(ManualClock(), store, generation: "ins_2", state: state)
            XCTAssertEqual(failure { _ = try busy.takeOver(r.id, caller: a) }, .cleanupOwnerActive)
        }
        let book = book(ManualClock(), store, generation: "ins_2", state: .exited)
        XCTAssertEqual(failure { try book.reconcile(reconcile(r, app: "opt-a"), caller: a) }, .cleanupOwnerMismatch, "no release without take-over")
        XCTAssertEqual(failure { _ = try book.takeOver(r.id, caller: .init(appInstanceId: "opt-a", pid: nil, startMicroseconds: nil)) },
                       .cleanupOwnerMismatch)
        store.failSaves = true
        XCTAssertEqual(failure { _ = try book.takeOver(r.id, caller: a) }, .persistenceFailure)
        store.failSaves = false
        XCTAssertEqual(failure { try book.reconcile(reconcile(r, app: "opt-a"), caller: a) }, .cleanupOwnerMismatch)
        _ = try book.takeOver(r.id, caller: a)
        XCTAssertTrue(book.blocksDevice(r.target))
        // `a` crashed after its take-over, and the service restarted: the next process does the same.
        let next = self.book(ManualClock(), store, generation: "ins_3", state: .exited)
        XCTAssertTrue(next.blocksDevice(r.target))
        _ = try next.takeOver(r.id, caller: b)
        XCTAssertEqual(failure { try next.reconcile(reconcile(r, app: "opt-a"), caller: a) }, .cleanupOwnerMismatch)
        XCTAssertTrue(next.blocksDevice(r.target))
        try next.reconcile(reconcile(r, app: "opt-b"), caller: b)
        XCTAssertFalse(next.blocksDevice(r.target))
        XCTAssertEqual(store.inner.states, [])
    }

    /// H1 (M7-B.2): unknown owner state keeps an executing operation executing (the tick waits for evidence).
    func testUnknownOwnerStateKeepsTheOperationProtected() throws {
        let book = book(ManualClock(), MemoryCleanupPersistence(), state: .unknown)
        let r = try book.reserve(dd(), owner: owner, facts: idle)
        _ = try book.begin(begin(r), owner: owner)
        book.tick()
        XCTAssertEqual(book.list().first?.state, .executing)
        XCTAssertEqual(failure { try book.reconcile(reconcile(r), caller: stranger) }, .cleanupOwnerActive)
        XCTAssertEqual(failure { _ = try book.reserve(dd(), owner: CleanupReservationBook.Owner(appInstanceId: "app-1", pid: nil,
                                                                                                startMicroseconds: nil),
                                                      facts: idle) }, .cleanupOwnerMismatch, "no reservation for an unverified owner")
    }

    /// H1: the app process ending mid-operation is detected; uncertain outcomes persist; failed writes fail closed.
    func testOwnerExitUncertainReportsAndPersistenceFailures() throws {
        let clock = ManualClock()
        let store = MemoryCleanupPersistence()
        let dead = book(clock, store, state: .exited)
        let r = try dead.reserve(dd(), owner: owner, facts: idle)
        _ = try dead.begin(begin(r), owner: owner)
        dead.tick()
        XCTAssertEqual(dead.list().first?.state, .uncertain)
        XCTAssertEqual(dead.list().first?.uncertainReason, "owner_exited")
        XCTAssertTrue(dead.blocksWorkloads())

        let live = book(clock, MemoryCleanupPersistence())
        let r2 = try live.reserve(sim(), owner: owner, facts: idle)
        _ = try live.begin(begin(r2), owner: owner)
        let u = try live.finish(CleanupFinishParams(reservationId: r2.id, appInstanceId: "app-1", outcome: .uncertain,
                                                    reason: "../not a code"), owner: owner)
        XCTAssertEqual(u.reservation?.state, .uncertain)
        XCTAssertEqual(u.reservation?.uncertainReason, "unspecified", "reasons are stable codes only")
        XCTAssertTrue(live.blocksDevice(Self.udid))

        let failing = MemoryCleanupPersistence()
        let fb = book(clock, failing)
        let r3 = try fb.reserve(dd(), owner: owner, facts: idle)
        failing.failWrites = true
        XCTAssertEqual(failure { _ = try fb.begin(begin(r3), owner: owner) }, .persistenceFailure)
        XCTAssertEqual(fb.list().first?.state, .reserved, "not started when it could not be recorded")
        failing.failWrites = false
        _ = try fb.begin(begin(r3), owner: owner)
        failing.failWrites = true
        XCTAssertEqual(failure { _ = try fb.finish(CleanupFinishParams(reservationId: r3.id, appInstanceId: "app-1",
                                                                       outcome: .completed), owner: owner) }, .persistenceFailure)
        XCTAssertTrue(fb.blocksWorkloads(), "an unrecorded release keeps the hold; the owner retries")
    }

    /// Restart recovery with the real authority store (temporary directory, schema v4).
    func testStoredOperationsSurviveARealStoreReopen() throws {
        let dirs = DaemonDirs()
        try FileManager.default.createDirectory(atPath: dirs.state, withIntermediateDirectories: true)
        let clock = ManualClock()
        guard case .ready(let s1) = StateStore.open(path: dirs.database, namespaceKind: .test, now: clock.now().wallClock) else {
            return XCTFail("store")
        }
        let b1 = book(clock, s1)
        let r = try b1.reserve(dd(), owner: owner, facts: idle)
        _ = try b1.begin(begin(r), owner: owner)
        s1.close()
        guard case .ready(let s2) = StateStore.open(path: dirs.database, namespaceKind: .test, now: clock.now().wallClock) else {
            return XCTFail("store")
        }
        defer { s2.close() }
        let b2 = book(clock, s2, generation: "ins_2")
        XCTAssertEqual(b2.list().map(\.id), [r.id])
        XCTAssertEqual(b2.list().first?.state, .uncertain)
        XCTAssertEqual(b2.list().first?.identity, Self.ident, "schema v5 persists the identity")
        // TD-M7B-01: the owner may still run it. It says that it ended before anything is released.
        let done = CleanupReconcileParams(reservationId: r.id, appInstanceId: "app-1", resolution: .completed)
        XCTAssertEqual(failure { try b2.reconcile(done, caller: owner) }, .cleanupStateConflict)
        XCTAssertEqual(b2.list().count, 1)
        _ = try b2.finish(finishParams(r, .uncertain, reason: "owner_ended"), owner: owner)
        XCTAssertEqual(b2.list().first?.state, .uncertain, "still held")
        try b2.reconcile(done, caller: owner)
        XCTAssertEqual(try s2.cleanupOperations(), [])
    }

    // MARK: - Router

    func router(trusted: TrustedSurfacePolicy, book: CleanupReservationBook,
                coordinator: WorkloadCoordinator? = nil, namespace: AuthorityNamespaceKind = .test,
                released: Bool = CleanupReleaseGate.defaultNamespaceExecution, tools: Set<String> = CleanupReleaseGate.packageCaches) -> RequestRouter {
        let authority = LeaseAuthority(store: nil, recovery: nil, clock: ManualClock(), timing: .standard, namespaceKind: namespace,
                                       probe: FixtureWorkloadProbe(), instanceId: "ins_t", restart: nil, cleanupInDefaultNamespace: released,
                                       packageCachesInDefaultNamespace: tools)
        let c = coordinator ?? WorkloadCoordinator(authority: authority, clock: ManualClock(), observe: { ObservationBox.signals() },
                                                   cleanup: book)
        return RequestRouter(authority: authority, snapshots: SnapshotCache(sources: .none, clock: ManualClock()),
                             limits: .standard, coordinator: c, trustedSurface: trusted, cleanup: book,
                             status: { DaemonServer.placeholderStatus() })
    }

    func errorBody(_ data: Data) -> [String: Any]? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return obj["error"] as? [String: Any]
    }

    func code(_ data: Data) -> String? { errorBody(data)?["code"] as? String }

    let peer = PeerCredentials(uid: getuid(), gid: getgid(), pid: getpid(),
                               pidStartMicroseconds: DarwinProcessObserver.startMicroseconds(pid: getpid()))

    func reserveRequest(surface: String = "app", v: Int = 5, operation: String = "trash_derived_data", target: String = CleanupReservationTests.dd) -> Data {
        Data(#"{"v":\#(v),"id":"r1","method":"cleanup.reserve","params":{"kind":"derived_data","target":"\#(target)","planId":"plan-1","operation":"\#(operation)","appInstanceId":"app-1","surface":"\#(surface)"}}"#.utf8)
    }

    func testOnlyTheVerifiedAppCanReserveAndOlderClientsGetACodeTheyKnow() throws {
        let book = CleanupReservationBook(clock: ManualClock(), generation: "ins_t", persistence: MemoryCleanupPersistence())
        var ctx = ConnectionContext(id: 1, peer: peer)
        for policy in [TrustedSurfacePolicy.refuseAll, TrustedSurfacePolicy { _ in .trusted(.cli) }] {
            XCTAssertEqual(code(router(trusted: policy, book: book).handle(reserveRequest(), context: &ctx).payload),
                           "untrusted_approval_surface")
        }
        let app = router(trusted: TrustedSurfacePolicy { _ in .trusted(.app) }, book: book)
        XCTAssertEqual(code(app.handle(reserveRequest(surface: "cli"), context: &ctx).payload), "untrusted_approval_surface")
        XCTAssertEqual(code(app.handle(reserveRequest(v: 4), context: &ctx).payload), "method_requires_newer_protocol")
        XCTAssertEqual(book.count, 0)

        let out = app.handle(reserveRequest(), context: &ctx).payload
        XCTAssertNil(code(out))
        XCTAssertEqual(book.count, 1)
        let start5 = Data(#"{"v":5,"id":"w1","method":"workload.start","params":{"request_id":"q","workload_id":"wl_1"}}"#.utf8)
        XCTAssertEqual(code(app.handle(start5, context: &ctx).payload), "cleanup_reserved")
        // IPC v4/v5 (Medium): a v4 client cannot decode `cleanup_reserved`; it gets retryable `server_busy`.
        let start4 = Data(#"{"v":4,"id":"w2","method":"workload.start","params":{"request_id":"q","workload_id":"wl_1"}}"#.utf8)
        let e4 = try XCTUnwrap(errorBody(app.handle(start4, context: &ctx).payload))
        XCTAssertEqual(e4["code"] as? String, "server_busy")
        XCTAssertEqual(e4["retryable"] as? Bool, true)
        XCTAssertEqual((e4["args"] as? [String: String])?["cause"], "cleanup_reserved")
        let decoded = try SRMJSON.decoder().decode(IPCDecodedResponse<WorkloadResult>.self,
                                                   from: app.handle(start4, context: &ctx).payload)
        XCTAssertEqual(decoded.error?.code, .serverBusy, "decodable with the v4 reason-code set")
        let submit3 = Data(#"{"v":3,"id":"w3","method":"workload.submit","params":{}}"#.utf8)
        XCTAssertEqual(code(app.handle(submit3, context: &ctx).payload), "server_busy")

        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: out) as? [String: Any])
        let id = try XCTUnwrap(((obj["result"] as? [String: Any])?["reservation"] as? [String: Any])?["id"] as? String)
        let release = Data(#"{"v":5,"id":"x","method":"cleanup.release","params":{"reservationId":"\#(id)","appInstanceId":"app-1","surface":"app"}}"#.utf8)
        XCTAssertNil(code(app.handle(release, context: &ctx).payload))
        XCTAssertEqual(code(app.handle(release, context: &ctx).payload), "cleanup_reservation_not_found")
        XCTAssertEqual(code(app.handle(start5, context: &ctx).payload), "session_required", "no longer held back")
    }

    /// M10 (D-246): `loadvian cleanup` may hold work when the service verified it, and only under its own name.
    func testTheVerifiedCleanupCommandCanReserveAsItself() throws {
        let book = CleanupReservationBook(clock: ManualClock(), generation: "ins_t", persistence: MemoryCleanupPersistence())
        var ctx = ConnectionContext(id: 1, peer: peer)
        let cli = router(trusted: TrustedSurfacePolicy(check: { _ in .refused("x") }, cleanup: { _ in .trusted(.cli) }), book: book)
        XCTAssertEqual(code(cli.handle(reserveRequest(surface: "app"), context: &ctx).payload), "untrusted_approval_surface")
        XCTAssertEqual(book.count, 0)
        XCTAssertNil(code(cli.handle(reserveRequest(surface: "cli"), context: &ctx).payload))
        XCTAssertEqual(book.count, 1)
        let production = router(trusted: TrustedSurfacePolicy(check: { _ in .refused("x") }, cleanup: { _ in .trusted(.cli) }),
                                book: book, namespace: .default)
        XCTAssertEqual(code(production.handle(reserveRequest(surface: "cli"), context: &ctx).payload), "cleanup_namespace_refused")
        XCTAssertEqual(TrustedSurfacePolicy.cliCleanupCommands, ["cleanup", "maintenance", "artifacts"], "never `mcp`")
    }

    /// M7-B.2 (D-158): the default (production) namespace refuses cleanup holds in every build, so a
    /// development app can never hold production work; the test namespace keeps them.
    func testDefaultNamespaceRefusesCleanupHolds() throws {
        let book = CleanupReservationBook(clock: ManualClock(), generation: "ins_t", persistence: MemoryCleanupPersistence())
        var ctx = ConnectionContext(id: 1, peer: peer)
        let production = router(trusted: TrustedSurfacePolicy { _ in .trusted(.app) }, book: book, namespace: .default)
        XCTAssertEqual(code(production.handle(reserveRequest(), context: &ctx).payload), "cleanup_namespace_refused")
        XCTAssertEqual(book.count, 0)
        XCTAssertNil(book.workloadBlockReason())
        let isolated = router(trusted: TrustedSurfacePolicy { _ in .trusted(.app) }, book: book)
        XCTAssertNil(code(isolated.handle(reserveRequest(), context: &ctx).payload))
        XCTAssertEqual(book.count, 1)
    }

    /// D-290, D-304: the open gate grants the removal of build output and nothing else, and never to a client of
    /// another installation (a development build next to the installed service).
    func testTheReleaseGateGrantsOnlyBuildOutputToTheOwnInstallation() throws {
        XCTAssertTrue(CleanupReleaseGate.defaultNamespaceExecution, "D-304, a recorded Product Owner decision")
        XCTAssertTrue(DaemonConfiguration(stateDirectory: "/x", runtimeDirectory: "/x", namespaceKind: .default).cleanupInDefaultNamespace)
        let book = CleanupReservationBook(clock: ManualClock(), generation: "ins_t", persistence: MemoryCleanupPersistence())
        var ctx = ConnectionContext(id: 1, peer: peer)
        let trusted = TrustedSurfacePolicy { _ in .trusted(.app) }
        let list = Data(#"{"v":5,"id":"l","method":"cleanup.list","params":{}}"#.utf8)
        func available(_ r: RequestRouter) throws -> Bool? {
            let o = try XCTUnwrap(JSONSerialization.jsonObject(with: r.handle(list, context: &ctx).payload) as? [String: Any])
            return (o["result"] as? [String: Any])?["executionAvailable"] as? Bool
        }
        let build = reserveRequest(operation: "delete_build_products")
        let closed = router(trusted: trusted, book: book, namespace: .default, released: false)
        XCTAssertEqual(code(closed.handle(build, context: &ctx).payload), "cleanup_namespace_refused")
        XCTAssertEqual(try available(closed), false)
        // This test process is not an executable next to the service.
        let foreign = router(trusted: .installed(daemonExecutable: "/Applications/Loadvian.app/Contents/Helpers/loadviand"), book: book,
                             namespace: .default, released: true)
        XCTAssertEqual(code(foreign.handle(build, context: &ctx).payload), "untrusted_approval_surface")
        let open = router(trusted: trusted, book: book, namespace: .default, released: true)
        XCTAssertEqual(try available(open), true)
        XCTAssertEqual(code(open.handle(reserveRequest(), context: &ctx).payload), "cleanup_namespace_refused")
        for o in [CleanupReservationOperation.trashDerivedData, .deleteUnavailableSimulator, .optimizeSimulator, .restoreSimulator] {
            XCTAssertFalse(CleanupReleaseGate.grants(o, target: Self.dd, in: .default, released: true), o.rawValue)
        }
        XCTAssertEqual(book.count, 0)
        XCTAssertNil(code(open.handle(build, context: &ctx).payload))
        XCTAssertEqual(book.count, 1)
    }

    /// D-410: the service itself decides tool by tool. One released tool opens nothing else, and without the general gate it
    /// opens nothing at all.
    func testEachPackageToolIsReleasedOnItsOwn() throws {
        XCTAssertEqual(DaemonConfiguration(stateDirectory: "/x", runtimeDirectory: "/x", namespaceKind: .default).packageCachesInDefaultNamespace,
                       ["composer", "swiftpm"], "D-417, a recorded Product Owner decision")
        let trusted = TrustedSurfacePolicy { _ in .trusted(.app) }
        var ctx = ConnectionContext(id: 1, peer: peer)
        func ask(_ target: String, tools: Set<String>, released: Bool = true) -> String? {
            let book = CleanupReservationBook(clock: ManualClock(), generation: "ins_t", persistence: MemoryCleanupPersistence())
            let r = router(trusted: trusted, book: book, namespace: .default, released: released, tools: tools)
            let answer = code(r.handle(reserveRequest(operation: "clean_package_cache", target: target), context: &ctx).payload)
            XCTAssertEqual(book.count, answer == nil ? 1 : 0)
            return answer
        }
        let native = PackageTool.allCases.filter { $0.support == .native }.map(\.rawValue)
        XCTAssertEqual(native.count, 6)
        for t in native {
            XCTAssertEqual(ask(t, tools: CleanupReleaseGate.packageCaches), ["composer", "swiftpm"].contains(t) ? nil : "cleanup_namespace_refused", "\(t) as shipped")
            XCTAssertNil(ask(t, tools: [t]), t)
            XCTAssertEqual(ask(t, tools: [t], released: false), "cleanup_namespace_refused", t)
            for other in native where other != t { XCTAssertEqual(ask(other, tools: [t]), "cleanup_namespace_refused", "\(t) must not open \(other)") }
        }
        // A name in the list is not enough for a tool that Loadvian does not run, a path or a project folder.
        for t in ["homebrew", "pnpm", "yarn-berry", "NPM", "npm/..", "", Self.dd] { XCTAssertNotNil(ask(t, tools: [t]), t) }
    }

    func testCompatibilityMappingCoversEveryV5OnlyCode() {
        for c in IPCErrorBody.protocol5Codes {
            let b = IPCErrorBody(code: c).compatible(withProtocol: 4)
            XCTAssertEqual(b.code, .serverBusy)
            XCTAssertTrue(b.retryable)
            XCTAssertEqual(IPCErrorBody(code: c).compatible(withProtocol: 5).code, c)
        }
        XCTAssertEqual(IPCErrorBody(code: .leaseExpired).compatible(withProtocol: 2).code, .leaseExpired)
    }
}

/// H2/H3: reservations and conflicting transitions share the authoritative lock. Deterministic interleavings:
/// each test performs the "earlier router check" step, then the reservation, then the transition.
final class CleanupCoordinationTests: XCTestCase {
    var dirs: DaemonDirs!
    var clock: ManualClock!
    var observation: ObservationBox!
    var authority: LeaseAuthority!
    var coordinator: WorkloadCoordinator!
    var book: CleanupReservationBook!
    var sequence: Int64 = 0
    let peer = PeerCredentials(uid: getuid(), gid: getgid(), pid: getpid(), pidStartMicroseconds: nil)
    let owner = CleanupReservationBook.Owner(appInstanceId: "app-1", pid: 1, startMicroseconds: 1)
    static let udid = "5F1C0000-0000-4000-8000-00000000000B"

    override func setUp() {
        dirs = DaemonDirs()
        clock = ManualClock()
        observation = ObservationBox(ObservationBox.signals())
    }

    override func tearDown() {
        authority?.close(recordStop: true)
        dirs = nil
    }

    func make(kind: AuthorityNamespaceKind = .test, fixtures: [FixtureDeviceSpec] = []) throws {
        try FileManager.default.createDirectory(atPath: dirs.state, withIntermediateDirectories: true)
        guard case .ready(let store) = StateStore.open(path: dirs.database, namespaceKind: kind, now: clock.now().wallClock) else {
            throw LeaseFailure(.internalError)
        }
        let restart = try store.registerInstance(id: "ins_test", pid: getpid(), bootSession: nil, now: clock.now().wallClock)
        if kind == .test { _ = try store.enrollFixture(fixtures, now: clock.now().wallClock) }
        book = CleanupReservationBook(clock: clock, generation: "ins_test", persistence: store, ownerState: { _ in .alive })
        var timing = LeaseTiming.standard
        timing.reconcileIntervalMilliseconds = 0
        authority = LeaseAuthority(store: store, recovery: nil, clock: clock, timing: timing, namespaceKind: kind,
                                   probe: FixtureWorkloadProbe(), instanceId: "ins_test", restart: restart, cleanup: book)
        let box = observation!
        coordinator = WorkloadCoordinator(authority: authority, clock: clock,
                                          configuration: PolicyConfiguration(heavyAdmissionCooldownMilliseconds: 0,
                                                                             constrainedExitHoldMilliseconds: 1_000,
                                                                             startupWarmupMilliseconds: 0),
                                          observe: { box.get() }, cleanup: book)
    }

    func session() throws -> String {
        try authority.openSession(SessionOpenParams(label: "t", clientKind: "test", bindToConnection: false,
                                                    expectedNamespaceKind: authority.namespaceKind), peer: peer).session.id
    }

    func code(_ body: () throws -> Void) -> LeaseReasonCode? {
        do { try body(); return nil } catch { return (error as? LeaseFailure)?.code ?? .internalError }
    }

    func submit(_ s: String, wait: Int64? = nil) throws -> WorkloadSubmitResult {
        try coordinator.submit(sessionId: s, WorkloadSubmitParams(requestId: UUID().uuidString, category: .build, project: "proj",
                                                                  waitMilliseconds: wait))
    }

    func mutation(_ w: WorkloadRecord?, outcome: WorkloadOutcome? = nil) -> WorkloadMutationParams {
        WorkloadMutationParams(requestId: UUID().uuidString, workloadId: w?.id ?? "", outcome: outcome)
    }

    let ddParams = CleanupReserveParams(kind: .derivedData, target: CleanupReservationTests.dd, planId: "plan-1",
                                        operation: .trashDerivedData, appInstanceId: "app-1")

    func testWorkloadAdmissionStartAndFIFOAreAtomicWithDerivedDataReservations() throws {
        try make()
        let s = try session()
        // Admitted work refuses the reservation (checked under the coordinator lock).
        let admitted = try submit(s)
        XCTAssertEqual(admitted.status, .admitted)
        XCTAssertEqual(code { _ = try self.coordinator.reserveCleanup(self.ddParams, owner: self.owner, book: self.book) },
                       .cleanupActiveWork)
        _ = try coordinator.complete(sessionId: s, mutation(admitted.workload, outcome: .succeeded))

        // Queued (not admitted) work does not hold a reservation; FIFO evaluation must not admit it meanwhile.
        observation.set(.unavailable)
        let queued = try submit(s, wait: 600_000)
        XCTAssertEqual(queued.status, .queued)
        let r = try coordinator.reserveCleanup(ddParams, owner: owner, book: book)
        observation.set(ObservationBox.signals())
        coordinator.tick()
        XCTAssertEqual(try coordinator.inspect(queued.workload!.id).state, .queued, "tick-driven FIFO holds")

        // A request that passed an earlier (router) check before the reservation existed is refused here.
        XCTAssertEqual(code { _ = try self.submit(s) }, .cleanupReserved)

        // Long-running operation: begin, let any TTL pass, the hold remains.
        _ = try book.begin(CleanupBeginParams(reservationId: r.id, appInstanceId: "app-1", generation: r.generation,
                                              kind: r.kind, target: r.target, operation: r.operation,
                                              identity: CleanupReservationTests.ident), owner: owner)
        clock.advance(seconds: 300) // beyond the 120 s reservation TTL, within the workload's own 600 s wait
        coordinator.tick()
        XCTAssertEqual(try coordinator.inspect(queued.workload!.id).state, .queued)
        _ = try book.finish(CleanupFinishParams(reservationId: r.id, appInstanceId: "app-1", outcome: .completed), owner: owner)
        coordinator.tick()
        XCTAssertEqual(try coordinator.inspect(queued.workload!.id).state, .admitted, "FIFO resumes after release")
    }

    /// The start transition itself checks the hold: an admitted workload whose start request passed an earlier
    /// check cannot run once a reservation exists (here inserted directly, as the pre-fix race allowed).
    func testStartAndCompletionDrivenEvaluationAreGated() throws {
        try make()
        let s = try session()
        let admitted = try submit(s)
        XCTAssertEqual(admitted.status, .admitted)
        observation.set(.unavailable)
        let q1 = try submit(s, wait: 600_000)
        let q2 = try submit(s, wait: 600_000)
        XCTAssertEqual([q1.status, q2.status], [.queued, .queued])
        observation.set(ObservationBox.signals())
        _ = try book.reserve(ddParams, owner: owner, facts: CleanupReservationBook.WorkFacts(
            managedDevices: [], leasedDevice: false, deviceBusy: false, activeWorkloads: 0))
        XCTAssertEqual(code { _ = try self.coordinator.start(sessionId: s, self.mutation(admitted.workload)) }, .cleanupReserved)
        XCTAssertEqual(try coordinator.inspect(admitted.workload!.id).state, .admitted)

        // Completion and cancellation still work and their queue evaluation admits nothing meanwhile.
        _ = try coordinator.cancel(sessionId: s, mutation(admitted.workload))
        _ = try coordinator.cancel(sessionId: s, mutation(q1.workload))
        XCTAssertEqual(try coordinator.inspect(q2.workload!.id).state, .queued)
    }

    func testSimulatorTransitionsAreRefusedForAReservedDevice() throws {
        // A UUID-named synthetic fixture device, reserved directly (simulating the race the atomic reserve prevents).
        try make(fixtures: [FixtureDeviceSpec(id: Self.udid, name: "Synthetic UUID", pool: "p")])
        let s = try session()
        XCTAssertEqual(code { _ = try self.authority.reserveCleanup(
            CleanupReserveParams(kind: .simulator, target: Self.udid, planId: "p1", operation: .deleteUnavailableSimulator,
                                 appInstanceId: "app-1"), owner: self.owner, deviceBusy: false, book: self.book) },
                       .cleanupTargetManaged, "atomic reserve refuses a managed device")
        _ = try book.reserve(CleanupReserveParams(kind: .simulator, target: Self.udid, planId: "p1",
                                                  operation: .deleteUnavailableSimulator, appInstanceId: "app-1"),
                             owner: owner, facts: CleanupReservationBook.WorkFacts(managedDevices: [], leasedDevice: false,
                                                                                    deviceBusy: false, activeWorkloads: 0))
        sequence += 1
        XCTAssertEqual(code { _ = try self.authority.acquire(sessionId: s, AcquireParams(
            requestId: "a1", sequence: self.sequence, deviceId: Self.udid, project: "proj", ttlMilliseconds: 60_000)) },
                       .cleanupReserved, "explicit lease.acquire")
        sequence += 1
        let pooled = code { _ = try self.authority.acquire(sessionId: s, AcquireParams(
            requestId: "a2", sequence: self.sequence, pool: "p", project: "proj", ttlMilliseconds: 60_000)) }
        XCTAssertNotNil(pooled, "automatic pool selection excludes the reserved device")
        XCTAssertEqual(code { _ = try self.authority.resolveQuarantine(deviceId: Self.udid) }, .cleanupReserved)
        XCTAssertEqual(code { _ = try self.authority.power(sessionId: s, DevicePowerParams(
            requestId: "p1", deviceId: Self.udid, action: .boot, phase: .authorize, approvalId: "apr_x"),
            trusted: true, observation: .init(bootState: nil, hostReferences: nil, trackedExecution: false), consume: { _ in }) },
                       .cleanupReserved, "power authorization")
    }

    // MARK: - Reset and runtime removal through the router (M21, review finding F-8)

    /// What the service reads about this Mac; a test changes it between two requests.
    private final class Mac: ProcessObserving, @unchecked Sendable {
        let lock = NSLock()
        var programs: [ObservedProcess]? = []
        func liveness(pid: Int32, startMicroseconds: Int64) -> ProcessLiveness { .alive }
        func scan() -> [ObservedProcess]? { lock.withLock { programs } }
        func owner(pid: Int32) -> UInt32? { nil }
        func inspect(pid: Int32) -> ObservedProcess? { nil }
        func run(_ p: [ObservedProcess]?) { lock.withLock { programs = p } }
    }

    static let image = "5F1C0000-0000-4000-8000-0000000000EE"
    private static func xcrun(_ udid: String) -> ObservedProcess {
        ObservedProcess(pid: 50, startMicroseconds: 1, arguments: ["/usr/bin/xcrun", "simctl", "boot", udid], executablePath: "/usr/bin/xcrun")
    }

    private func maintenanceRouter(_ mac: Mac, states: [String: String] = [udid: "Shutdown"]) throws -> RequestRouter {
        let snapshots = SnapshotCache(sources: SnapshotSources(observedDevices: {
            .success(states.map { ObservedDevice(udid: $0.key, name: "Synthetic", bootState: $0.value, runtime: nil) })
        }), clock: clock)
        let end = Date().addingTimeInterval(5)
        while snapshots.deviceInventory()?.fresh != true, Date() < end { usleep(5_000) }
        XCTAssertEqual(snapshots.deviceInventory()?.states, states)
        return RequestRouter(authority: authority, snapshots: snapshots, limits: .standard, coordinator: coordinator,
                             trustedSurface: TrustedSurfacePolicy(check: { _ in .refused("x") }, cleanup: { _ in .trusted(.cli) }), processes: mac, cleanup: book,
                             status: { DaemonServer.placeholderStatus() })
    }

    private func send(_ r: RequestRouter, _ method: String, _ params: String) throws -> (code: String?, result: [String: Any]?) {
        let me = PeerCredentials(uid: getuid(), gid: getgid(), pid: getpid(), pidStartMicroseconds: DarwinProcessObserver.startMicroseconds(pid: getpid()))
        var ctx = ConnectionContext(id: 1, peer: me)
        let data = r.handle(Data(#"{"v":8,"id":"r","method":"\#(method)","params":{\#(params),"appInstanceId":"app-1","surface":"cli"}}"#.utf8), context: &ctx).payload
        let o = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return ((o["error"] as? [String: Any])?["code"] as? String, (o["result"] as? [String: Any])?["reservation"] as? [String: Any])
    }

    private func reserve(_ r: RequestRouter, _ operation: String, _ target: String) throws -> (code: String?, result: [String: Any]?) {
        try send(r, "cleanup.reserve", #""kind":"simulator","target":"\#(target)","planId":"p","operation":"\#(operation)""#)
    }

    func testMaintenanceIsRefusedByTheServiceItselfWhenSomethingUsesASimulator() throws {
        try make()
        for (operation, target) in [("reset_simulator", Self.udid), ("delete_simulator_runtime", Self.image)] {
            let mac = Mac()
            let r = try maintenanceRouter(mac)
            mac.run([Self.xcrun(Self.udid)])
            XCTAssertEqual(try reserve(r, operation, target).code, "device_busy", operation)
            mac.run(nil)
            XCTAssertEqual(try reserve(r, operation, target).code, "device_busy", "\(operation): programs could not be read")
            let running = try maintenanceRouter(Mac(), states: [Self.udid: "Booted"])
            XCTAssertEqual(try reserve(running, operation, target).code, "device_state_conflict", operation)
            XCTAssertEqual(book.count, 0)

            // Quiet when it was reserved, no longer when the command is about to start.
            mac.run([])
            let hold = try XCTUnwrap(try reserve(r, operation, target).result, operation)
            let id = try XCTUnwrap(hold["id"] as? String)
            let begin = #""reservationId":"\#(id)","generation":"\#(hold["generation"] as? String ?? "")","kind":"simulator","target":"\#(target)","operation":"\#(operation)""#
            mac.run([Self.xcrun(Self.udid)])
            XCTAssertEqual(try send(r, "cleanup.begin", begin).code, "device_busy", operation)
            mac.run([])
            let begun = try send(r, "cleanup.begin", begin)
            XCTAssertNil(begun.code)
            XCTAssertEqual(begun.result?["state"] as? String, "executing")
            XCTAssertNil(try send(r, "cleanup.finish", #""reservationId":"\#(id)","generation":"\#(hold["generation"] as? String ?? "")","outcome":"not_started""#).code)
            XCTAssertEqual(book.count, 0)
        }
    }

    func testARuntimeRemovalWaitsForALeaseOnAnyDevice() throws {
        try make(fixtures: [FixtureDeviceSpec(id: Self.udid, name: "Synthetic UUID", pool: "p")])
        let s = try session()
        sequence += 1
        _ = try authority.acquire(sessionId: s, AcquireParams(requestId: "a1", sequence: sequence, deviceId: Self.udid, project: "proj", ttlMilliseconds: 60_000))
        let r = try maintenanceRouter(Mac())
        XCTAssertEqual(try reserve(r, "delete_simulator_runtime", Self.image).code, "cleanup_active_work")
        XCTAssertEqual(book.count, 0)
    }

    /// A build that was admitted between the count and the hold.
    func testARuntimeRemovalCountsWorkAgainAfterTheHold() throws {
        try make()
        let r = try maintenanceRouter(Mac())
        let calls = Mutex(0)
        r.activeWork = { calls.withLock { $0 += 1; return $0 > 1 ? 1 : 0 } }
        XCTAssertEqual(try reserve(r, "delete_simulator_runtime", Self.image).code, "cleanup_active_work")
        XCTAssertEqual(calls.withLock { $0 }, 2)
        XCTAssertEqual(book.count, 0, "the hold is given back")
        r.activeWork = { 0 }
        XCTAssertNil(try reserve(r, "delete_simulator_runtime", Self.image).code)
    }

    func testEnrollmentIsRefusedForAReservedUnmanagedDevice() throws {
        try make(kind: .default)
        let r = try authority.reserveCleanup(CleanupReserveParams(kind: .simulator, target: Self.udid, planId: "p1",
                                                                  operation: .deleteUnavailableSimulator, appInstanceId: "app-1"),
                                             owner: owner, deviceBusy: false, book: book)
        XCTAssertEqual(r.state, .reserved)
        XCTAssertEqual(code { _ = try self.authority.enrollDevice(udid: Self.udid, name: "Old", pool: "p", deviceType: nil,
                                                                  runtime: nil, approvalId: "apr_1") }, .cleanupReserved)
        XCTAssertEqual(code { _ = try self.authority.unenrollDevice(udid: Self.udid, approvalId: "apr_2") }, .cleanupReserved)
        XCTAssertEqual(code { _ = try self.authority.resolveQuarantineUser(udid: Self.udid, approvalId: "apr_3") }, .cleanupReserved)
    }
}
