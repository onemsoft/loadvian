import Foundation
import IPCKit
import LeaseKit
import SRMCore
@testable import SRMCLI
@testable import StorageKit
import XCTest

/// M7-B / M7-B.1 executor with mocked host and coordination adapters: nothing is moved, deleted or run.
final class CleanupExecutorTests: XCTestCase {
    static let dd = "App-abcdefghijklmnopqrstuvwxyzab"
    static let udid = "5F1C0000-0000-4000-8000-00000000000A"
    static let t0 = MeasurementTimestamp(wallClock: Date(timeIntervalSince1970: 1_800_000_000), monotonicNanoseconds: 9_000_000_000)
    static let approved = CleanupIdentity.directory(canonicalPath: "/h/DerivedData/" + dd, identity: FileIdentity(device: 1, inode: 2),
                                                    root: FileIdentity(device: 1, inode: 1))

    final class MockSystem: CleanupSystem, @unchecked Sendable {
        let lock = NSLock()
        let clock: ManualClock
        var dirIdentity: Result<CleanupIdentity, CleanupPathProblem> = .success(CleanupExecutorTests.approved)
        var device: DeviceLookup = .found(state: "Shutdown", availability: "unavailable", name: "Old", runtimeIdentifier: "rt")
        var stageResult: DerivedDataStagingResult = .trashed(resultPath: "/h/.Trash/x")
        var reconcileResult: DerivedDataReconcileResult = .completed
        var activityValue: ActivityObservation
        var pressureValue = MemoryPressureState.normal
        var free: UInt64 = 1_000
        private(set) var staged: [(String, String)] = []

        init(clock: ManualClock) {
            self.clock = clock
            activityValue = ActivityObservation(observedAt: clock.now(), xcodeRunning: false, xcodebuildRunning: false,
                                                xctestRunning: false, simulatorAppRunning: false, bootedDeviceCount: 0, source: "t")
        }

        func observeDerivedData(_ directory: String) -> Result<CleanupIdentity, CleanupPathProblem> { lock.withLock { dirIdentity } }
        func stageToTrash(_ directory: String, approved: CleanupIdentity, token: String) -> DerivedDataStagingResult {
            lock.withLock {
                staged.append((directory, token))
                if case .trashed = stageResult { dirIdentity = .failure(.missing); free += 100 }
                return stageResult
            }
        }
        private(set) var reconcileCalls = 0
        func reconcileDerivedData(_ directory: String, recorded: CleanupIdentityRecord, token: String) -> DerivedDataReconcileResult {
            lock.withLock {
                reconcileCalls += 1
                return reconcileResult
            }
        }
        func lookupSimulator(_ udid: String) async -> DeviceLookup { lock.withLock { device } }
        func freeSpace() -> VolumeSpace? {
            lock.withLock { VolumeSpace(folder: FileIdentity(device: 1, inode: 1), volume: volume, availableBytes: free) }
        }
        let volume = UUID()
        func activity(at: MeasurementTimestamp) -> ActivityObservation { lock.withLock { activityValue } }
        func pressure() -> MemoryPressureState { lock.withLock { pressureValue } }
        func now() -> MeasurementTimestamp { clock.now() }
    }

    final class MockCoordination: CleanupCoordination, @unchecked Sendable {
        let lock = NSLock()
        let appInstanceID = "app-1"
        var refusal: CleanupReservationRefusal?
        var beginRefusal: CleanupReservationRefusal?
        /// Scripted `begin` answers, consumed in order (then `beginRefusal` / success).
        var beginScript: [CleanupReservationRefusal?] = []
        var onBegin: (@Sendable () -> Void)?
        var finishAck = CleanupReportAck.acknowledged
        var finishAcks: [String: CleanupReportAck] = [:]
        var reconcileRefusal: CleanupReservationRefusal?
        var ledgerStatus = CleanupLedgerStatus.ok
        var factsValue = CoordinationFacts(leased: false, managed: false, runningWorkloads: 0)
        var stored: [CleanupReservation] = []
        private(set) var reserved: [String] = []
        private(set) var begun: [String] = []
        private(set) var identities: [CleanupIdentityRecord?] = []
        private(set) var released: [String] = []
        private(set) var finished: [(String, CleanupFinishOutcome)] = []
        private(set) var reconciled: [(String, CleanupResolution)] = []

        func reserve(_ operation: CleanupOperation, target: String, planID: String) async
            -> Result<CleanupReservation, CleanupReservationRefusal> {
            lock.withLock {
                if let refusal { return .failure(refusal) }
                reserved.append(target)
                return .success(CleanupReservation(id: "clr_\(reserved.count)", kind: .derivedData, target: target, planId: planID,
                                                   operation: .trashDerivedData, state: .reserved, generation: "ins_1",
                                                   appInstanceId: "app-1", createdAt: Date(), expiresAt: Date()))
            }
        }
        func begin(_ r: CleanupReservation, identity: CleanupIdentityRecord?) async
            -> Result<CleanupReservation, CleanupReservationRefusal> {
            let hook = lock.withLock { onBegin }
            hook?()
            return lock.withLock {
                begun.append(r.id)
                identities.append(identity)
                if !beginScript.isEmpty, let scripted = beginScript.removeFirst() { return .failure(scripted) }
                if let beginRefusal { return .failure(beginRefusal) }
                var e = r
                e.state = .executing
                e.identity = identity
                return .success(e)
            }
        }
        func finish(_ id: String, outcome: CleanupFinishOutcome, reason: String?) async -> CleanupReportAck {
            lock.withLock {
                finished.append((id, outcome))
                return finishAcks[id] ?? finishAck
            }
        }
        func release(_ id: String) async -> Bool { lock.withLock { released.append(id); return true } }
        func facts(udid: String?) async -> CoordinationFacts { lock.withLock { factsValue } }
        func ledger() async -> CleanupListResult? {
            lock.withLock { CleanupListResult(generation: "ins_1", operations: stored, ledger: ledgerStatus) }
        }
        func reconcile(_ id: String, resolution: CleanupResolution) async -> Result<Void, CleanupReservationRefusal> {
            lock.withLock {
                if let reconcileRefusal { return .failure(reconcileRefusal) }
                reconciled.append((id, resolution))
                stored.removeAll { $0.id == id }
                return .success(())
            }
        }
    }

    func candidate(_ target: CleanupTarget, op: CleanupOperation) -> CleanupCandidate {
        CleanupCandidate(target: target, category: .derivedDataOther, label: "x", location: "~/x", cleanupClass: .potentiallyEligible,
                         operation: op, blockers: [], reasons: [], risk: .medium, allocatedBytes: 100, reclaimableUpperBytes: 100,
                         recreationCosts: [.coldBuild], dataLoss: op == .deleteUnavailableSimulator,
                         reversibility: op.reversibility, measuredAt: Self.t0.wallClock)
    }

    var clock: ManualClock!
    var system: MockSystem!
    var coordination: MockCoordination!
    var book: CleanupApprovalBook!
    let on = CleanupRunConditions(gateEnabled: true, demo: false, pinned: [], serviceMatches: true)

    override func setUp() { reset() }

    func reset() {
        clock = ManualClock()
        system = MockSystem(clock: clock)
        coordination = MockCoordination()
        book = CleanupApprovalBook(clock: clock)
    }

    var executor: CleanupExecutor { CleanupExecutor(system: system, coordination: coordination, approvals: book) }

    func ddItem() throws -> CleanupWorkItem {
        let c = candidate(.derivedData(directory: Self.dd), op: .trashDerivedData)
        return CleanupWorkItem(candidate: c, approval: try book.grant(c, planID: "plan-1", reviewed: CleanupEvidence(identity: Self.approved),
                                                                      current: CleanupEvidence(identity: Self.approved), surface: .appConfirmation))
    }

    func run(_ items: [CleanupWorkItem], _ c: CleanupRunConditions? = nil) async -> CleanupRunReport {
        let fixed = c ?? on
        return await executor.run(items, planID: "plan-1") { fixed }
    }

    func testGateOffOrDemoTouchesNothing() async throws {
        for c in [CleanupRunConditions(gateEnabled: false, demo: false, pinned: [], serviceMatches: true),
                  CleanupRunConditions(gateEnabled: true, demo: true, pinned: [], serviceMatches: true)] {
            let r = await run([try ddItem()], c)
            XCTAssertEqual(r.results.map(\.outcome), [.refused])
            XCTAssertEqual(r.results.first?.errorCode, "feature_disabled")
        }
        XCTAssertTrue(coordination.reserved.isEmpty)
        XCTAssertTrue(system.staged.isEmpty)
    }

    func testTrashRunsOnceUnderAValidatedReservationAndCannotBeReplayed() async throws {
        let item = try ddItem()
        let r = await run([item])
        XCTAssertEqual(r.results.map(\.outcome), [.movedToTrash])
        XCTAssertEqual(coordination.begun, ["clr_1"], "the service validated the reservation before the operation")
        XCTAssertEqual(system.staged.map(\.1), ["clr_1"], "the staging entry is named by the reservation")
        XCTAssertEqual(coordination.finished.map(\.1), [.completed])
        XCTAssertTrue(r.pendingFinishes.isEmpty)

        system.dirIdentity = .success(Self.approved)
        let again = await run([item])
        XCTAssertEqual(again.results.first?.errorCode, CleanupApprovalError.replayed.rawValue)
        XCTAssertEqual(system.staged.count, 1)
        XCTAssertEqual(coordination.released, ["clr_2"], "a refused item gives its reservation back")
    }

    /// H1: the service refuses `begin` (expired reservation, new daemon generation, other owner) → nothing runs.
    func testBeginRefusalStopsBeforeTheOperation() async throws {
        for code in [LeaseReasonCode.cleanupReservationNotFound, .cleanupGenerationMismatch, .cleanupOwnerMismatch, nil] {
            reset()
            coordination.beginRefusal = CleanupReservationRefusal(code: code)
            let r = await run([try ddItem()])
            XCTAssertEqual(r.results.first?.outcome, .refused)
            XCTAssertEqual(r.results.first?.failures, [.noReservation])
            XCTAssertEqual(r.results.first?.errorCode, code?.rawValue ?? "coordination_unreachable")
            XCTAssertTrue(system.staged.isEmpty)
        }
    }

    func testReservationRefusalOrUnreachableServiceBlocks() async throws {
        coordination.refusal = CleanupReservationRefusal(code: nil)
        let r = await run([try ddItem()])
        XCTAssertEqual(r.results.first?.failures, [.noReservation])
        XCTAssertTrue(system.staged.isEmpty)
    }

    /// Medium: an approval whose monotonic deadline passed while earlier work ran is refused at consumption.
    func testApprovalExpiringBeforeConsumptionIsRefused() async throws {
        let item = try ddItem()
        clock.advance(seconds: CleanupApprovalBook.defaultValidity + 1)
        system.activityValue.observedAt = clock.now()
        let r = await run([item])
        XCTAssertEqual(r.results.first?.outcome, .refused)
        XCTAssertTrue(r.results.first?.failures.contains(.approvalInvalid) ?? false)
        XCTAssertTrue(system.staged.isEmpty)
        XCTAssertEqual(coordination.released, ["clr_1"])
    }

    /// Medium: entering demo mode (or the gate turning off) between items or right before an operation stops it.
    func testModeChangeIsReadAtEveryOperationBoundary() async throws {
        let calls = Counter()
        let report = await executor.run([try ddItem()], planID: "plan-1") { @Sendable in
            calls.increment() > 1 ? CleanupRunConditions(gateEnabled: true, demo: true, pinned: [], serviceMatches: true)
                : CleanupRunConditions(gateEnabled: true, demo: false, pinned: [], serviceMatches: true)
        }
        XCTAssertEqual(report.results.first?.outcome, .refused)
        XCTAssertEqual(report.results.first?.failures, [.modeChanged])
        XCTAssertTrue(system.staged.isEmpty, "nothing started after the switch")
        XCTAssertEqual(coordination.released, ["clr_1"])
        XCTAssertTrue(coordination.begun.isEmpty)
    }

    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        func increment() -> Int { lock.withLock { n += 1; return n } }
    }

    func testChangesBetweenApprovalAndExecutionAreRefused() async throws {
        let item = try ddItem()
        system.dirIdentity = .success(.directory(canonicalPath: "/h/DerivedData/" + Self.dd, identity: FileIdentity(device: 1, inode: 9),
                                                 root: FileIdentity(device: 1, inode: 1)))
        var r = await run([item])
        XCTAssertEqual(r.results.first?.failures, [.identityChanged])
        system.dirIdentity = .success(Self.approved)
        system.activityValue.xcodebuildRunning = true
        r = await run([try ddItem()])
        XCTAssertEqual(r.results.first?.failures, [.activeBuildOrTest])
        XCTAssertTrue(system.staged.isEmpty)
    }

    /// Medium: an uncertain staging outcome keeps the hold (finish `uncertain`); an unacknowledged report stays pending.
    func testUncertainOutcomeKeepsTheHoldAndPendingReportsAreKept() async throws {
        system.stageResult = .uncertain("trash_identity_unverified")
        coordination.finishAck = .unreachable
        let r = await run([try ddItem()])
        XCTAssertEqual(r.results.first?.outcome, .uncertain)
        XCTAssertEqual(coordination.finished.map(\.1), [.uncertain])
        XCTAssertEqual(r.pendingFinishes, [CleanupPendingFinish(reservationID: "clr_1", outcome: .uncertain,
                                                                reason: "trash_identity_unverified")])
        for (result, finish) in [(DerivedDataStagingResult.restored("identity_changed"), CleanupFinishOutcome.notStarted),
                                 (.refused("staging_conflict"), .notStarted), (.preserved("identity_changed", location: "/s"), .uncertain)] {
            reset()
            system.stageResult = result
            _ = await run([try ddItem()])
            XCTAssertEqual(coordination.finished.map(\.1), [finish], "\(result)")
        }
    }

    /// M8-D (D-186): an AI provider scope has no executable representation. The only way to name it is the
    /// review-only `.item` target, which the executor refuses before any reservation, even with the
    /// development gate on, an approval and a Trash operation.
    func testAIScopeIsNeverExecutable() async throws {
        let ai = candidate(.item(id: "ai:claude-home:claude.debug-logs"), op: .trashDerivedData)
        // No approval can be granted for it: no cleanup identity matches a review-only target.
        XCTAssertThrowsError(try book.grant(ai, planID: "aiplan_x", reviewed: CleanupEvidence(identity: Self.approved), current: CleanupEvidence(identity: Self.approved),
                                            surface: .appConfirmation)) { XCTAssertEqual($0 as? CleanupApprovalError, .identityMismatch) }
        // A forged approval re-targeted at the AI scope is refused before any reservation or filesystem effect.
        var forged = try ddItem().approval
        forged.target = ai.target
        let r = await run([CleanupWorkItem(candidate: ai, approval: forged)])
        XCTAssertEqual(r.results.first?.outcome, .refused)
        XCTAssertEqual(r.results.first?.errorCode, "not_executable")
        XCTAssertTrue(coordination.reserved.isEmpty)
        XCTAssertTrue(system.staged.isEmpty)
    }

    /// H5: irreversible simulator deletion is deferred: refused without any reservation or command.
    func testSimulatorDeletionIsDeferred() async throws {
        let c = candidate(.simulator(udid: Self.udid), op: .deleteUnavailableSimulator)
        let id = CleanupIdentity.simulator(udid: Self.udid, name: "Old", runtimeIdentifier: "rt")
        let item = CleanupWorkItem(candidate: c, approval: try book.grant(c, planID: "plan-1", reviewed: CleanupEvidence(identity: id), current: CleanupEvidence(identity: id),
                                                                          surface: .appConfirmation))
        let r = await run([item])
        XCTAssertEqual(r.results.first?.errorCode, "simulator_deletion_deferred")
        XCTAssertTrue(coordination.reserved.isEmpty)
    }

    func testCancellationStopsBeforeTheNextItem() async throws {
        let item = try ddItem()
        let executor = self.executor
        let on = self.on
        let task = Task { await executor.run([item], planID: "plan-1", conditions: { on }) }
        task.cancel()
        let r = await task.value
        XCTAssertEqual(r.results.first?.outcome, .cancelled)
        XCTAssertTrue(system.staged.isEmpty)
    }

    /// H1: stored uncertain operations are reconciled from the observed state; unknown stays blocking.
    func testReconcilerResolvesFromObservedStateAndRetriesPendingReports() async {
        func op(_ id: String, _ kind: CleanupReservationKind, _ target: String) -> CleanupReservation {
            Self.op(id, kind, target)
        }
        coordination.stored = [op("clr_a", .derivedData, Self.dd), op("clr_b", .simulator, Self.udid)]
        system.reconcileResult = .preserved(location: "/h/DerivedData/.loadvian-cleanup/clr_a")
        system.device = .absent
        let pending = [CleanupPendingFinish(reservationID: "clr_p", outcome: .completed, reason: nil)]
        let (summary, still) = await CleanupReconciler.run(system: system, coordination: coordination, pending: pending)
        XCTAssertTrue(still.isEmpty)
        XCTAssertEqual(coordination.finished.map(\.0), ["clr_p"])
        XCTAssertEqual(summary?.resolved, 2)
        XCTAssertEqual(coordination.reconciled.map(\.1), [.preserved, .completed])
        XCTAssertEqual(summary?.preservedLocations, ["/h/DerivedData/.loadvian-cleanup/clr_a"])

        coordination.stored = [op("clr_c", .derivedData, Self.dd)]
        system.reconcileResult = .unknown("root_unavailable")
        let (s2, _) = await CleanupReconciler.run(system: system, coordination: coordination, pending: [])
        XCTAssertEqual(s2?.remaining.map(\.id), ["clr_c"], "unknown state keeps the hold")
    }

    static func op(_ id: String, _ kind: CleanupReservationKind, _ target: String, owner: CleanupOwnerState = .exited,
                   app: String = "app-0", identity: CleanupIdentityRecord? = rec) -> CleanupReservation {
        CleanupReservation(id: id, kind: kind, target: target, planId: "p", operation: kind == .simulator
                               ? .deleteUnavailableSimulator : .trashDerivedData, state: .uncertain, generation: "old",
                           appInstanceId: app, createdAt: Date(), expiresAt: nil, uncertainReason: "daemon_restart",
                           identity: kind == .derivedData ? identity : nil, ownerState: owner)
    }

    static let rec = CleanupIdentityRecord(rootDevice: 1, rootInode: 1, targetDevice: 1, targetInode: 2)

    // MARK: - M7-B.2

    /// The identity bound to the started operation is the approved one (persisted by the service).
    func testBeginCarriesTheApprovedIdentity() async throws {
        _ = await run([try ddItem()])
        XCTAssertEqual(coordination.identities, [Self.rec])
    }

    /// H1: `begin` was recorded but its answer was lost: asked once more (idempotent), then the operation runs once.
    func testLostBeginResponseIsRetriedOnceAndRunsOnce() async throws {
        coordination.beginScript = [CleanupReservationRefusal(code: nil)]
        let r = await run([try ddItem()])
        XCTAssertEqual(r.results.first?.outcome, .movedToTrash)
        XCTAssertEqual(coordination.begun, ["clr_1", "clr_1"])
        XCTAssertEqual(system.staged.count, 1, "no duplicate filesystem mutation")
        XCTAssertEqual(coordination.finished.map(\.1), [.completed])
    }

    /// H1: `begin` stays ambiguous: nothing moves; the possibly started operation is ended with `not_started`,
    /// never with `release`; an unanswered report stays pending.
    func testAmbiguousBeginEndsWithNotStartedAndNeverMoves() async throws {
        coordination.beginScript = [CleanupReservationRefusal(code: nil), CleanupReservationRefusal(code: nil)]
        coordination.finishAck = .unreachable
        let r = await run([try ddItem()])
        XCTAssertEqual(r.results.first?.outcome, .refused)
        XCTAssertTrue(system.staged.isEmpty)
        XCTAssertTrue(coordination.released.isEmpty)
        XCTAssertEqual(coordination.finished.map(\.1), [.notStarted])
        XCTAssertEqual(r.pendingFinishes, [CleanupPendingFinish(reservationID: "clr_1", outcome: .notStarted, reason: nil)])
    }

    /// Medium: demo mode entered while `begin` was in flight: checked again before the first mutation.
    func testDemoTransitionWhileAwaitingBeginStopsBeforeTheMove() async throws {
        let demo = Flag()
        coordination.onBegin = { demo.set() }
        let report = await executor.run([try ddItem()], planID: "plan-1") { @Sendable in
            CleanupRunConditions(gateEnabled: true, demo: demo.value, pinned: [], serviceMatches: true)
        }
        XCTAssertEqual(report.results.first?.outcome, .refused)
        XCTAssertEqual(report.results.first?.failures, [.modeChanged])
        XCTAssertTrue(system.staged.isEmpty)
        XCTAssertEqual(coordination.begun, ["clr_1"])
        XCTAssertEqual(coordination.finished.map(\.1), [.notStarted], "the hold is resolved safely")
    }

    final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var v = false
        func set() { lock.withLock { v = true } }
        var value: Bool { lock.withLock { v } }
    }

    /// D-158: execution never runs against a non-isolated (default namespace) coordination service.
    func testDefaultNamespaceServiceIsRefusedBeforeAnything() async throws {
        let r = await run([try ddItem()], CleanupRunConditions(gateEnabled: true, demo: false, pinned: [], serviceMatches: false))
        XCTAssertEqual(r.results.first?.errorCode, "cleanup_namespace_refused")
        XCTAssertTrue(coordination.reserved.isEmpty)
        XCTAssertTrue(system.staged.isEmpty)
    }

    /// H1: a refused or already-resolved report is dropped and cannot keep the operation from being reconciled;
    /// another live (or unknown) owner's operation is left untouched; missing identity is never acted on.
    func testReconcilerDropsAnsweredReportsAndRespectsOwnersAndIdentity() async {
        coordination.finishAcks = ["clr_a": .refused(.cleanupStateConflict), "clr_gone": .alreadyResolved]
        coordination.stored = [Self.op("clr_a", .derivedData, Self.dd),
                               Self.op("clr_live", .derivedData, "B-abcdefghijklmnopqrstuvwxyzab", owner: .alive),
                               Self.op("clr_unknown", .derivedData, "C-abcdefghijklmnopqrstuvwxyzab", owner: .unknown),
                               Self.op("clr_noid", .derivedData, "D-abcdefghijklmnopqrstuvwxyzab", identity: nil)]
        system.reconcileResult = .notApplied
        let pending = [CleanupPendingFinish(reservationID: "clr_a", outcome: .uncertain, reason: "x"),
                       CleanupPendingFinish(reservationID: "clr_gone", outcome: .completed, reason: nil)]
        let (summary, still) = await CleanupReconciler.run(system: system, coordination: coordination, pending: pending)
        XCTAssertTrue(still.isEmpty)
        XCTAssertEqual(coordination.reconciled.map(\.0), ["clr_a"])
        XCTAssertEqual(system.reconcileCalls, 1, "the filesystem is examined only for the operation it may act on")
        XCTAssertEqual(summary?.attention, ["clr_live": "owner_active", "clr_unknown": "owner_active",
                                            "clr_noid": "identity_missing"])
        XCTAssertEqual(Set(summary?.remaining.map(\.id) ?? []), ["clr_live", "clr_unknown", "clr_noid"])

        // This instance's own operation (a lost report after a daemon restart) is reconciled by it.
        reset()
        coordination.stored = [Self.op("clr_own", .derivedData, Self.dd, owner: .alive, app: "app-1")]
        system.reconcileResult = .notApplied
        _ = await CleanupReconciler.run(system: system, coordination: coordination, pending: [])
        XCTAssertEqual(coordination.reconciled.map(\.0), ["clr_own"])

        // The service refuses (owner still active): attention, hold kept.
        reset()
        coordination.stored = [Self.op("clr_x", .derivedData, Self.dd)]
        coordination.reconcileRefusal = CleanupReservationRefusal(code: .cleanupOwnerActive)
        system.reconcileResult = .notApplied
        let (s3, _) = await CleanupReconciler.run(system: system, coordination: coordination, pending: [])
        XCTAssertEqual(s3?.attention, ["clr_x": "owner_active"])
        XCTAssertEqual(s3?.remaining.map(\.id), ["clr_x"])

        reset()
        coordination.ledgerStatus = .unavailable
        let (s4, _) = await CleanupReconciler.run(system: system, coordination: coordination, pending: [])
        XCTAssertEqual(s4?.ledgerUnavailable, true)
    }
}
