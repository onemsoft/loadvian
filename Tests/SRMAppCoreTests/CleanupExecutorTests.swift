import Foundation
import IPCKit
import LeaseKit
import SRMCore
@testable import SRMAppCore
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
        func reconcileDerivedData(_ directory: String, approved: CleanupIdentity?, token: String) -> DerivedDataReconcileResult {
            lock.withLock { reconcileResult }
        }
        func lookupSimulator(_ udid: String) async -> DeviceLookup { lock.withLock { device } }
        func availableBytes() -> UInt64? { lock.withLock { free } }
        func activity(at: MeasurementTimestamp) -> ActivityObservation { lock.withLock { activityValue } }
        func pressure() -> MemoryPressureState { lock.withLock { pressureValue } }
        func now() -> MeasurementTimestamp { clock.now() }
    }

    final class MockCoordination: CleanupCoordination, @unchecked Sendable {
        let lock = NSLock()
        var refusal: CleanupReservationRefusal?
        var beginRefusal: CleanupReservationRefusal?
        var finishAcknowledged = true
        var factsValue = CoordinationFacts(leased: false, managed: false, runningWorkloads: 0)
        var stored: [CleanupReservation] = []
        private(set) var reserved: [String] = []
        private(set) var begun: [String] = []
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
        func begin(_ r: CleanupReservation) async -> Result<CleanupReservation, CleanupReservationRefusal> {
            lock.withLock {
                if let beginRefusal { return .failure(beginRefusal) }
                begun.append(r.id)
                var e = r
                e.state = .executing
                return .success(e)
            }
        }
        func finish(_ id: String, outcome: CleanupFinishOutcome, reason: String?) async -> Bool {
            lock.withLock {
                finished.append((id, outcome))
                return finishAcknowledged
            }
        }
        func release(_ id: String) async -> Bool { lock.withLock { released.append(id); return true } }
        func facts(udid: String?) async -> CoordinationFacts { lock.withLock { factsValue } }
        func operations() async -> [CleanupReservation]? { lock.withLock { stored } }
        func reconcile(_ id: String, resolution: CleanupResolution) async -> Bool {
            lock.withLock {
                reconciled.append((id, resolution))
                stored.removeAll { $0.id == id }
                return true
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
    let on = CleanupRunConditions(gateEnabled: true, demo: false, pinned: [])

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
        return CleanupWorkItem(candidate: c, approval: try book.grant(c, planID: "plan-1", reviewed: Self.approved,
                                                                      identity: Self.approved, surface: .appConfirmation))
    }

    func run(_ items: [CleanupWorkItem], _ c: CleanupRunConditions? = nil) async -> CleanupRunReport {
        let fixed = c ?? on
        return await executor.run(items, planID: "plan-1") { fixed }
    }

    func testGateOffOrDemoTouchesNothing() async throws {
        for c in [CleanupRunConditions(gateEnabled: false, demo: false, pinned: []),
                  CleanupRunConditions(gateEnabled: true, demo: true, pinned: [])] {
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
            calls.increment() > 1 ? CleanupRunConditions(gateEnabled: true, demo: true, pinned: [])
                : CleanupRunConditions(gateEnabled: true, demo: false, pinned: [])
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
        coordination.finishAcknowledged = false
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

    /// H5: irreversible simulator deletion is deferred: refused without any reservation or command.
    func testSimulatorDeletionIsDeferred() async throws {
        let c = candidate(.simulator(udid: Self.udid), op: .deleteUnavailableSimulator)
        let id = CleanupIdentity.simulator(udid: Self.udid, name: "Old", runtimeIdentifier: "rt")
        let item = CleanupWorkItem(candidate: c, approval: try book.grant(c, planID: "plan-1", reviewed: id, identity: id,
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
            CleanupReservation(id: id, kind: kind, target: target, planId: "p", operation: kind == .simulator
                                   ? .deleteUnavailableSimulator : .trashDerivedData, state: .uncertain, generation: "old",
                               appInstanceId: "app-0", createdAt: Date(), expiresAt: nil, uncertainReason: "daemon_restart")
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
}
