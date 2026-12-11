import Foundation
import IPCKit
import LeaseKit
import SRMCore
@testable import SRMAppCore
@testable import StorageKit
import XCTest

/// M7-B executor with mocked host and coordination adapters: nothing is moved, deleted or run.
final class CleanupExecutorTests: XCTestCase {
    static let dd = "App-abcdefghijklmnopqrstuvwxyzab"
    static let udid = "5F1C0000-0000-4000-8000-00000000000A"
    static let t0 = MeasurementTimestamp(wallClock: Date(timeIntervalSince1970: 1_800_000_000), monotonicNanoseconds: 9_000_000_000)

    final class MockSystem: CleanupSystem, @unchecked Sendable {
        let lock = NSLock()
        var dirIdentity: Result<CleanupIdentity, CleanupPathProblem> =
            .success(.directory(canonicalPath: "/h/DerivedData/" + CleanupExecutorTests.dd, identity: FileIdentity(device: 1, inode: 2)))
        var device: DeviceLookup = .found(state: "Shutdown", availability: "unavailable", name: "Old", runtimeIdentifier: "rt")
        var trashResult: CleanupCommandStatus = .succeeded
        var deleteResult: CleanupCommandStatus = .succeeded
        var activityValue = ActivityObservation(observedAt: CleanupExecutorTests.t0, xcodeRunning: false, xcodebuildRunning: false,
                                                xctestRunning: false, simulatorAppRunning: false, bootedDeviceCount: 0, source: "t")
        var pressureValue = MemoryPressureState.normal
        var free: UInt64 = 1_000
        private(set) var trashed: [String] = []
        private(set) var deleted: [String] = []

        func observeDerivedData(_ directory: String) -> Result<CleanupIdentity, CleanupPathProblem> { lock.withLock { dirIdentity } }
        func moveToTrash(_ canonicalPath: String) -> CleanupCommandStatus {
            lock.withLock {
                trashed.append(canonicalPath)
                if case .succeeded = trashResult { dirIdentity = .failure(.missing) }
                return trashResult
            }
        }
        func lookupSimulator(_ udid: String) async -> DeviceLookup { lock.withLock { device } }
        func deleteSimulator(_ udid: String) async -> CleanupCommandStatus {
            lock.withLock {
                deleted.append(udid)
                if case .succeeded = deleteResult { device = .absent; free += 500 }
                return deleteResult
            }
        }
        func availableBytes() -> UInt64? { lock.withLock { free } }
        func activity(at: MeasurementTimestamp) -> ActivityObservation { lock.withLock { activityValue } }
        func pressure() -> MemoryPressureState { lock.withLock { pressureValue } }
        func now() -> MeasurementTimestamp { CleanupExecutorTests.t0 }
    }

    final class MockCoordination: CleanupCoordination, @unchecked Sendable {
        let lock = NSLock()
        var refusal: CleanupReservationRefusal?
        var factsValue = CoordinationFacts(leased: false, managed: false, runningWorkloads: 0)
        private(set) var reserved: [String] = []
        private(set) var released: [String] = []

        func reserve(_ kind: CleanupReservationKind, target: String, planID: String) async -> Result<String, CleanupReservationRefusal> {
            lock.withLock {
                if let refusal { return .failure(refusal) }
                let id = "clr_\(reserved.count)"
                reserved.append(target)
                return .success(id)
            }
        }
        func release(_ reservationID: String) async { lock.withLock { released.append(reservationID) } }
        func facts(udid: String?) async -> CoordinationFacts { lock.withLock { factsValue } }
    }

    func candidate(_ target: CleanupTarget, op: CleanupOperation) -> CleanupCandidate {
        CleanupCandidate(target: target, category: .derivedDataOther, label: "x", location: "~/x", cleanupClass: .potentiallyEligible,
                         operation: op, blockers: [], reasons: [], risk: .medium, allocatedBytes: 100, reclaimableUpperBytes: 100,
                         recreationCosts: [.coldBuild], dataLoss: op == .deleteUnavailableSimulator,
                         reversibility: op.reversibility, measuredAt: Self.t0.wallClock)
    }

    var system: MockSystem!
    var coordination: MockCoordination!
    var book: CleanupApprovalBook!

    override func setUp() {
        system = MockSystem()
        coordination = MockCoordination()
        book = CleanupApprovalBook()
    }

    func ddItem() throws -> CleanupWorkItem {
        let c = candidate(.derivedData(directory: Self.dd), op: .trashDerivedData)
        guard case .success(let id) = system.observeDerivedData(Self.dd) else { throw XCTSkip("fixture") }
        return CleanupWorkItem(candidate: c, approval: try book.grant(c, planID: "plan-1", identity: id, surface: .appConfirmation,
                                                                      now: Self.t0.wallClock))
    }

    func simItem() throws -> CleanupWorkItem {
        let c = candidate(.simulator(udid: Self.udid), op: .deleteUnavailableSimulator)
        let id = CleanupIdentity.simulator(udid: Self.udid, name: "Old", runtimeIdentifier: "rt")
        return CleanupWorkItem(candidate: c, approval: try book.grant(c, planID: "plan-1", identity: id, surface: .appConfirmation,
                                                                      now: Self.t0.wallClock))
    }

    var executor: CleanupExecutor { CleanupExecutor(system: system, coordination: coordination, approvals: book) }

    func testGateOffTouchesNothing() async throws {
        let r = await executor.run([try ddItem()], planID: "plan-1", pinned: [], gateEnabled: false)
        XCTAssertEqual(r.map(\.outcome), [.refused])
        XCTAssertEqual(r.first?.errorCode, "feature_disabled")
        XCTAssertTrue(system.trashed.isEmpty)
        XCTAssertTrue(coordination.reserved.isEmpty)
        XCTAssertFalse(CleanupFeatureGate.isEnabled(environment: [:], demo: false), "off without the development variable")
        XCTAssertFalse(CleanupFeatureGate.isEnabled(environment: [CleanupFeatureGate.environmentKey: "1"], demo: true),
                       "never in demo mode, whatever the development flag says")
        XCTAssertFalse(CleanupFeatureGate.isEnabled(environment: [CleanupFeatureGate.environmentKey: "true"], demo: false))
    }

    func testSyntheticDemoTargetsAreRefusedEvenWithTheGateOn() async throws {
        for (target, op) in [(CleanupTarget.simulator(udid: DemoStorageFixture.unavailableDevice), CleanupOperation.deleteUnavailableSimulator),
                             (.derivedData(directory: "DemoShop-aaaaaaaaaaaaaaaaaaaaaaaaaaaa"), .trashDerivedData)] {
            let c = candidate(target, op: op)
            let identity: CleanupIdentity = op == .trashDerivedData
                ? .directory(canonicalPath: "/h/DerivedData/DemoShop-aaaaaaaaaaaaaaaaaaaaaaaaaaaa", identity: FileIdentity(device: 1, inode: 2))
                : .simulator(udid: DemoStorageFixture.unavailableDevice, name: "Demo", runtimeIdentifier: "rt")
            let a = try book.grant(c, planID: "plan-1", identity: identity, surface: .appConfirmation, now: Self.t0.wallClock)
            let r = await executor.run([CleanupWorkItem(candidate: c, approval: a)], planID: "plan-1", pinned: [], gateEnabled: true)
            XCTAssertEqual(r.first?.errorCode, "demo_target")
        }
        XCTAssertTrue(system.trashed.isEmpty && system.deleted.isEmpty && coordination.reserved.isEmpty)
    }

    func testTrashRunsOnceUnderReservationAndCannotBeReplayed() async throws {
        let item = try ddItem()
        let r = await executor.run([item], planID: "plan-1", pinned: [], gateEnabled: true)
        XCTAssertEqual(r.map(\.outcome), [.movedToTrash])
        XCTAssertEqual(system.trashed, ["/h/DerivedData/" + Self.dd])
        XCTAssertEqual(coordination.reserved, [Self.dd])
        XCTAssertEqual(coordination.released.count, 1, "reservation released")
        XCTAssertEqual(r.first?.estimatedBytes, 100)

        // Same approval again (folder recreated with the same identity): single use.
        system.dirIdentity = .success(item.approval.identity)
        let again = await executor.run([item], planID: "plan-1", pinned: [], gateEnabled: true)
        XCTAssertEqual(again.map(\.outcome), [.refused])
        XCTAssertEqual(again.first?.errorCode, CleanupApprovalError.replayed.rawValue)
        XCTAssertEqual(system.trashed.count, 1)
        XCTAssertEqual(coordination.released.count, 2, "released on refusal too")
    }

    func testReservationRefusalOrUnreachableServiceBlocks() async throws {
        coordination.refusal = CleanupReservationRefusal(code: .cleanupActiveWork)
        var r = await executor.run([try ddItem()], planID: "plan-1", pinned: [], gateEnabled: true)
        XCTAssertEqual(r.first?.outcome, .refused)
        XCTAssertEqual(r.first?.failures, [.noReservation])
        XCTAssertEqual(r.first?.errorCode, "cleanup_active_work")
        coordination.refusal = CleanupReservationRefusal(code: nil)
        r = await executor.run([try ddItem()], planID: "plan-1", pinned: [], gateEnabled: true)
        XCTAssertEqual(r.first?.errorCode, "coordination_unreachable")
        XCTAssertTrue(system.trashed.isEmpty)
    }

    func testChangesBetweenPlanningAndExecutionAreRefused() async throws {
        let item = try ddItem()
        system.dirIdentity = .success(.directory(canonicalPath: "/h/DerivedData/" + Self.dd, identity: FileIdentity(device: 1, inode: 99)))
        var r = await executor.run([item], planID: "plan-1", pinned: [], gateEnabled: true)
        XCTAssertEqual(r.first?.failures, [.identityChanged])

        system.dirIdentity = .success(item.approval.identity)
        system.activityValue.xcodebuildRunning = true
        r = await executor.run([item], planID: "plan-1", pinned: [], gateEnabled: true)
        XCTAssertTrue(r.first?.failures.contains(.activeBuildOrTest) ?? false)

        system.activityValue.xcodebuildRunning = false
        coordination.factsValue = CoordinationFacts(leased: false, managed: false, runningWorkloads: nil)
        r = await executor.run([item], planID: "plan-1", pinned: [], gateEnabled: true)
        XCTAssertTrue(r.first?.failures.contains(.coordinationUnknown) ?? false)

        coordination.factsValue = CoordinationFacts(leased: false, managed: false, runningWorkloads: 0)
        system.pressureValue = .warning
        r = await executor.run([item], planID: "plan-1", pinned: [], gateEnabled: true)
        XCTAssertTrue(r.first?.failures.contains(.resourcePressure) ?? false)
        XCTAssertTrue(system.trashed.isEmpty)
        XCTAssertNoThrow(try book.validate(item.approval.id, planID: "plan-1", operation: .trashDerivedData,
                                           target: item.approval.target, identity: item.approval.identity, now: Self.t0.wallClock),
                         "a refused preflight does not consume the approval")
    }

    func testSimulatorStateLeaseAndPinAreRecheckedBeforeDelete() async throws {
        let item = try simItem()
        system.device = .found(state: "Booted", availability: "unavailable", name: "Old", runtimeIdentifier: "rt")
        var r = await executor.run([item], planID: "plan-1", pinned: [], gateEnabled: true)
        XCTAssertEqual(r.first?.failures, [.deviceNotShutdown])
        system.device = .found(state: "Shutdown", availability: "unavailable", name: "Old", runtimeIdentifier: "rt")
        coordination.factsValue = CoordinationFacts(leased: true, managed: false, runningWorkloads: 0)
        r = await executor.run([item], planID: "plan-1", pinned: [], gateEnabled: true)
        XCTAssertEqual(r.first?.failures, [.leased])
        coordination.factsValue = CoordinationFacts(leased: false, managed: false, runningWorkloads: 0)
        r = await executor.run([item], planID: "plan-1", pinned: [Self.udid], gateEnabled: true)
        XCTAssertEqual(r.first?.failures, [.pinned])
        system.device = .found(state: "Shutdown", availability: "unavailable", name: "Renamed", runtimeIdentifier: "rt")
        r = await executor.run([item], planID: "plan-1", pinned: [], gateEnabled: true)
        XCTAssertEqual(r.first?.failures, [.identityChanged])
        XCTAssertTrue(system.deleted.isEmpty)

        system.device = .found(state: "Shutdown", availability: "unavailable", name: "Old", runtimeIdentifier: "rt")
        r = await executor.run([item], planID: "plan-1", pinned: [], gateEnabled: true)
        XCTAssertEqual(r.first?.outcome, .deleted)
        XCTAssertEqual(system.deleted, [Self.udid])
        XCTAssertEqual(r.first?.observedFreeDelta, 500, "observed change, reported separately from the estimate")
    }

    func testPartialFailureIsReportedPerItem() async throws {
        let a = try ddItem()
        let b = try simItem()
        system.trashResult = .failed("trash_error_513")
        let r = await executor.run([a, b], planID: "plan-1", pinned: [], gateEnabled: true)
        XCTAssertEqual(r.map(\.outcome), [.failed, .deleted])
        XCTAssertEqual(r.first?.errorCode, "trash_error_513")
        XCTAssertEqual(coordination.released.count, 2)
    }

    func testCancellationStopsBeforeTheNextItem() async throws {
        let items = [try ddItem(), try simItem()]
        let exec = executor
        let task = Task { () -> [CleanupItemResult] in
            withUnsafeCurrentTask { $0?.cancel() }
            return await exec.run(items, planID: "plan-1", pinned: [], gateEnabled: true)
        }
        let r = await task.value
        XCTAssertEqual(r.map(\.outcome), [.cancelled, .cancelled])
        XCTAssertTrue(system.trashed.isEmpty && system.deleted.isEmpty)
    }

    func testDeleteCommandIsExactArgv() {
        XCTAssertEqual(SimctlDeleteCommand.spec(udid: Self.udid)?.arguments, ["simctl", "delete", Self.udid])
        XCTAssertEqual(SimctlDeleteCommand.spec(udid: Self.udid)?.executablePath, "/usr/bin/xcrun")
        for bad in ["unavailable", "all", Self.udid.lowercased(), "\(Self.udid) all", "", "--set"] {
            XCTAssertNil(SimctlDeleteCommand.spec(udid: bad), bad)
        }
    }
}
