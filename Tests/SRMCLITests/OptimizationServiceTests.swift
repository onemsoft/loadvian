import Foundation
import HostIntelKit
import IPCKit
import ProviderKit
import SRMCore
import SRMDaemon
@testable import SRMCLI
import XCTest

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func next() -> Int { lock.withLock { n += 1; return n } }
}

private let udid = "FA4E0000-0000-4000-8000-000000000001"

/// One simulated simulator with its tool, service and memory. No process, socket or real simulator is involved.
private final class World: SimulatorOptimizationTool, OptimizationCoordinating, @unchecked Sendable {
    let instanceId: String
    var catalogValue: OptimizationCatalog
    var boot = "Booted"
    var runtime = "iOS 26.5"
    var disabled: Set<String> = []
    var always: Set<String> = []
    var other: Set<String> = []
    var enabled: Set<String> = []
    var exists = true
    var partialInventory = false
    var observeProblem: OptimizationToolProblem?
    /// What the tool does: result and the state it leaves.
    var onApply: (Set<String>) -> (OptimizationToolRun, Set<String>) = { (.finished, $0) }
    var applied: [Set<String>] = []
    var holdsNow: [OptimizationHold] = []
    var reserveRefusal: OptimizationRefusal?
    var beginRefusal: OptimizationRefusal?
    var onReserve: () -> Void = {}
    var finished: [CleanupFinishOutcome] = []
    var finishWorks = true
    var takeOverRefusal: OptimizationRefusal?
    var releaseRefusal: OptimizationRefusal?
    var onRelease: () -> Void = {}
    var pressure = MemoryPressureState.normal
    var log: [String] = []

    static let tool = OptimizationToolIdentity(version: "0.16.0", executableSHA256: "e", catalogSHA256: "c")

    init(instanceId: String = "opt-me", restoreOnly: Bool = false) {
        self.instanceId = instanceId
        catalogValue = OptimizationCatalog(tool: Self.tool, restoreOnly: restoreOnly, categories: [
            OptimizationCategory(id: "widgets", name: "Widgets", downside: "no widgets", approxMemoryMB: 10, labels: ["com.apple.w1", "com.apple.w2"]),
            OptimizationCategory(id: "store", name: "Store", downside: "no push", approxMemoryMB: 5, labels: ["com.apple.s1"]),
        ], alwaysEnabled: ["com.apple.always"])
    }

    func catalog() async -> Result<OptimizationCatalog, OptimizationToolProblem> { .success(catalogValue) }
    func observe(udid: String, booted: Bool, catalog: OptimizationCatalog) async -> Result<OptimizationObservation, OptimizationToolProblem> {
        observeProblem.map { .failure($0) } ?? .success(OptimizationObservation(
            disabled: disabled, disabledAlwaysEnabled: always, disabledOther: other, explicitlyEnabled: enabled, booted: booted))
    }
    func apply(udid: String, target: Set<String>, catalog: OptimizationCatalog) async -> OptimizationToolRun {
        log.append("apply")
        applied.append(target)
        let (run, state) = onApply(target)
        disabled = state
        return run
    }

    func reserve(udid: String, operation: SimulatorOptimizationOperation, planId: String) async -> Result<OptimizationHold, OptimizationRefusal> {
        if let e = reserveRefusal { return .failure(e) }
        onReserve()
        let h = OptimizationHold(id: "op1", udid: udid, operation: operation, state: .reserved, planId: planId, generation: "g",
                                 clientInstanceId: instanceId, createdAt: Date(), expiresAt: nil, uncertainReason: nil, ownerState: .alive)
        holdsNow = [h]
        return .success(h)
    }
    func begin(_ hold: OptimizationHold) async -> Result<Void, OptimizationRefusal> {
        log.append("begin")
        if let e = beginRefusal { return .failure(e) }
        holdsNow[0].state = .executing
        return .success(())
    }
    func finish(_ holdId: String, outcome: CleanupFinishOutcome, reason: String?) async -> Bool {
        finished.append(outcome)
        guard finishWorks else { return false }
        if outcome == .uncertain { holdsNow[0].state = .uncertain } else { holdsNow = [] }
        return true
    }
    func takeOver(_ hold: OptimizationHold) async -> Result<OptimizationHold, OptimizationRefusal> {
        log.append("take_over")
        if let e = takeOverRefusal { return .failure(e) }
        holdsNow[0].clientInstanceId = instanceId
        holdsNow[0].state = .uncertain
        holdsNow[0].ownerState = .alive
        return .success(holdsNow[0])
    }
    func release(_ hold: OptimizationHold) async -> Result<Void, OptimizationRefusal> {
        log.append("release")
        onRelease()
        if let e = releaseRefusal { return .failure(e) }
        holdsNow = []
        return .success(())
    }
    func holds() async -> Result<[OptimizationHold], OptimizationRefusal> { .success(holdsNow) }

    func inventory() -> SimulatorInventory {
        let parts = runtime.split(separator: " ").map(String.init)
        return SimulatorInventory(
            runtimes: [SimulatorRuntime(identifier: "rt", name: runtime, platform: parts[0], version: parts[1], buildVersion: nil,
                                        availability: .available, isInternal: false)],
            deviceTypes: [],
            devices: !exists ? [] : [SimulatorDevice(udid: udid, name: "iPhone", state: DeviceState(rawValue: boot), availability: .available,
                                      runtimeIdentifier: "rt", deviceTypeIdentifier: nil, lastUsedAt: nil, reportedDataSizeBytes: nil)],
            issues: [], isPartial: partialInventory, source: "fixture", collectedAt: SystemClock().now())
    }
}

/// A journal on the real files whose n-th save (from now) fails.
private final class FaultyJournal: OptimizationJournaling, @unchecked Sendable {
    let inner: FileOptimizationJournal
    var failingSaves: Set<Int> = []
    var saves = 0
    init(_ inner: FileOptimizationJournal) { self.inner = inner }
    func load(_ udid: String) -> JournalEntry { inner.load(udid) }
    func save(_ r: OptimizationRecord) -> Bool {
        saves += 1
        return failingSaves.contains(saves) ? false : inner.save(r)
    }
    func remove(_ udid: String) -> Bool { inner.remove(udid) }
    func recorded() -> [String]? { inner.recorded() }
}

final class OptimizationServiceTests: XCTestCase {
    private let world = World()
    private var dir: URL!
    private var journal: FileOptimizationJournal { FileOptimizationJournal(directory: dir) }

    override func setUp() { dir = FileManager.default.temporaryDirectory.appendingPathComponent("optj-" + UUID().uuidString) }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func service(_ w: World? = nil, journal j: (any OptimizationJournaling)? = nil) -> SimulatorOptimizationService {
        let w = w ?? world
        return SimulatorOptimizationService(
            tool: w, coordination: w, journal: j ?? journal, inventory: { w.inventory() }, pressure: { w.pressure },
            measure: { _, _ in SimulatorMemoryReading(systemBytes: UInt64(2000 - 400 * w.disabled.count) << 20, appBytes: 0, appProcessCount: 0,
                                                      processCount: 9, secondsSinceBoot: 60, complete: true) },
            sleep: { _ in })
    }

    private func optimize(_ s: SimulatorOptimizationService, _ p: OptimizationProfile = .maximum) async throws -> OptimizationReport {
        try await s.execute(try await s.preview(udid: udid, profile: p).get()).get()
    }

    private func record() -> OptimizationRecord? { if case .record(let r) = journal.load(udid) { r } else { nil } }

    private func assertRefused<T>(_ r: Result<T, OptimizationRefusal>, _ code: OptimizationRefusal.Code, line: UInt = #line) {
        guard case .failure(let e) = r else { return XCTFail("expected \(code)", line: line) }
        XCTAssertEqual(e.code, code, line: line)
    }

    func testOptimizeThenRestoreReturnsToThePreviousStateNotToTheStandard() async throws {
        world.disabled = ["com.apple.s1"] // changed by the user with another tool before
        let s = service()
        let r = try await optimize(s)
        XCTAssertEqual(r.outcome, .verified)
        XCTAssertEqual(r.comparison?.quality, .comparable)
        XCTAssertEqual(r.comparison?.differenceBytes, 800 << 20)
        XCTAssertEqual(world.finished, [.completed])
        XCTAssertEqual(record()?.original.disabled, ["com.apple.s1"])
        let st = try await s.status(udid: udid).get()
        XCTAssertEqual(st.state, .optimized)
        XCTAssertTrue(st.restorable)

        // Another profile keeps the first baseline.
        _ = try await optimize(s, .balanced)
        XCTAssertEqual(record()?.original.disabled, ["com.apple.s1"])
        XCTAssertEqual(world.disabled, ["com.apple.w1", "com.apple.w2"])

        let back = try await s.restorePreview(udid: udid).get()
        XCTAssertEqual(back.target, ["com.apple.s1"])
        let restored = try await s.execute(back).get()
        XCTAssertEqual(restored.outcome, .verified)
        XCTAssertEqual(world.disabled, ["com.apple.s1"])
        XCTAssertNil(record())
    }

    func testPreviousStateIsOnDiskBeforeTheToolStarts() async throws {
        let s = service()
        var seen: OptimizationRecord?
        world.onApply = { t in seen = self.record(); return (.finished, t) }
        _ = try await optimize(s)
        XCTAssertEqual(seen?.state, .applying)
        XCTAssertEqual(world.log, ["begin", "apply"])
        let mode = try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent(udid + ".json").path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)

        struct Broken: OptimizationJournaling {
            func load(_: String) -> JournalEntry { .none }
            func save(_: OptimizationRecord) -> Bool { false }
            func remove(_: String) -> Bool { true }
            func recorded() -> [String]? { [] }
        }
        let w = World()
        let b = service(w, journal: Broken())
        assertRefused(await b.execute(try await b.preview(udid: udid, profile: .maximum).get()), .journalFailed)
        XCTAssertEqual(w.applied, [])
        XCTAssertEqual(w.finished, [.notStarted])
    }

    func testRefusalsBeforeAnythingStarts() async throws {
        let s = service()
        func refused(_ code: OptimizationRefusal.Code, _ change: (World) -> Void, line: UInt = #line) async {
            let w = World()
            change(w)
            assertRefused(await service(w).preview(udid: udid, profile: .maximum), code, line: line)
            XCTAssertEqual(w.applied, [], line: line)
        }
        await refused(.runtimeUnsupported) { $0.runtime = "iOS 18.4" }
        await refused(.runtimeUnsupported) { $0.runtime = "iOS 28.0" }
        await refused(.runtimeUnsupported) { $0.runtime = "tvOS 26.5" }
        await refused(.deviceChanging) { $0.boot = "Booting" }
        await refused(.memoryPressure) { $0.pressure = .critical }
        await refused(.memoryPressure) { $0.pressure = .unknown(rawLevel: nil) }
        await refused(.memoryPressure) { $0.boot = "Shutdown"; $0.pressure = .warning }
        await refused(.stateUnreadable) { $0.observeProblem = .contradictoryState }
        await refused(.providerAuto) { $0.observeProblem = .managedByAuto }
        await refused(.baselineNotRestorable) { $0.always = ["com.apple.always"] }
        await refused(.alreadyInState) { $0.disabled = $0.catalogValue.labels }
        assertRefused(await service(World(restoreOnly: true)).preview(udid: udid, profile: .maximum), .providerRestoreOnly)
        assertRefused(await s.preview(udid: udid, profile: .maximum, keeping: ["nope"]), .unknownCategory)
        assertRefused(await s.restorePreview(udid: udid), .noRecordedState)
        assertRefused(await s.preview(udid: "FA4E0000-0000-4000-8000-000000000002", profile: .maximum), .deviceNotFound)

        let p = try await s.preview(udid: udid, profile: .maximum).get()
        world.reserveRefusal = OptimizationRefusal(.activeLease)
        assertRefused(await s.execute(p), .activeLease)
        world.reserveRefusal = nil
        // The simulator changed between the approval and the hold.
        world.onReserve = { self.world.disabled = ["com.apple.w1"] }
        assertRefused(await s.execute(p), .planChanged)
        XCTAssertEqual(world.finished, [.notStarted])
        world.onReserve = {}
        world.disabled = []
        world.beginRefusal = OptimizationRefusal(.deviceInUse)
        assertRefused(await s.execute(p), .deviceInUse)
        XCTAssertNil(record(), "a refused start leaves no record")
        XCTAssertEqual(world.applied, [])
    }

    func testFailedAndPartialRunsAreReadBackNotAssumed() async throws {
        let s = service()
        world.onApply = { _ in (.failed, []) }
        let none = try await optimize(s)
        XCTAssertEqual(none.outcome, .notApplied)
        XCTAssertNil(record())
        // The tool claims success, but the simulator says otherwise.
        world.onApply = { _ in (.finished, ["com.apple.w1"]) }
        let part = try await optimize(s)
        XCTAssertEqual(part.outcome, .partial)
        let st = try await s.status(udid: udid).get()
        XCTAssertEqual(st.state, .partial)
        world.onApply = { (.finished, $0) }
        let back = try await s.execute(try await s.restorePreview(udid: udid).get()).get()
        XCTAssertEqual(back.outcome, .verified)
        XCTAssertEqual(world.disabled, [])
    }

    func testInterruptionKeepsTheHoldUntilRecovery() async throws {
        let s = service()
        world.onApply = { _ in (.interrupted, ["com.apple.w1"]) }
        let r = try await optimize(s)
        XCTAssertEqual(r.outcome, .uncertain)
        XCTAssertTrue(r.holdPending)
        XCTAssertEqual(world.finished, [.uncertain])
        XCTAssertEqual(record()?.state, .applying)
        let st = try await s.status(udid: udid).get()
        XCTAssertEqual(st.state, .needsRecovery)
        assertRefused(await s.preview(udid: udid, profile: .maximum), .recoveryNeeded)
        assertRefused(await s.restorePreview(udid: udid), .recoveryNeeded)

        // A later process of the user: refused while the old owner or its tool may still run.
        let later = World(instanceId: "opt-later")
        later.disabled = world.disabled
        later.holdsNow = world.holdsNow
        let l = service(later)
        assertRefused(await l.recover(udid: udid), .operationStillRunning)
        later.holdsNow[0].ownerState = .exited
        later.takeOverRefusal = OptimizationRefusal(.deviceInUse)
        assertRefused(await l.recover(udid: udid), .deviceInUse)
        XCTAssertEqual(record()?.state, .applying)
        later.takeOverRefusal = nil
        let after = try await l.recover(udid: udid).get()
        XCTAssertEqual(after.state, .partial)
        XCTAssertEqual(later.applied, [], "recovery changes no simulator")
        _ = try await l.execute(try await l.restorePreview(udid: udid).get()).get()
        XCTAssertEqual(later.disabled, [])
        XCTAssertNil(record())
    }

    func testHoldLostWithADaemonRestartStillNeedsRecoveryFromTheRecord() async throws {
        world.onApply = { t in (.interrupted, t) }
        let s = service()
        _ = try await optimize(s)
        world.holdsNow = []
        assertRefused(await s.preview(udid: udid, profile: .balanced), .recoveryNeeded)
        let st = try await s.recover(udid: udid).get()
        XCTAssertEqual(st.state, .optimized, "the wanted state was read from the simulator")
    }

    func testRestartOfTheMacForeignChangesAndUnreadableRecord() async throws {
        let s = service()
        _ = try await optimize(s)
        world.disabled = []
        var st = try await s.status(udid: udid).get()
        XCTAssertEqual(st.state, .reverted)
        // Restoring now only closes the record.
        let count = world.applied.count
        let r = try await s.execute(try await s.restorePreview(udid: udid).get()).get()
        XCTAssertEqual(r.outcome, .verified)
        XCTAssertEqual(world.applied.count, count)
        XCTAssertNil(record())

        _ = try await optimize(s)
        world.disabled = ["com.apple.w2"]
        st = try await s.status(udid: udid).get()
        XCTAssertEqual(st.state, .changed)

        try Data(#"{"version":99}"#.utf8).write(to: dir.appendingPathComponent(udid + ".json"))
        let runs = world.applied.count
        assertRefused(await s.preview(udid: udid, profile: .maximum), .journalUnreadable)
        assertRefused(await s.restorePreview(udid: udid), .journalUnreadable)
        st = try await s.status(udid: udid).get()
        XCTAssertFalse(st.restorable)
        XCTAssertEqual(journal.load(udid), .unreadable, "the evidence is kept")
        XCTAssertEqual(world.applied.count, runs)
    }

    /// H-01: the approval covers one tool build and one content; the service holds that very plan.
    func testTheApprovalIsBoundToTheToolAndTheContent() async throws {
        let s = service()
        let p = try await s.preview(udid: udid, profile: .maximum).get()
        XCTAssertEqual(p.tool, World.tool)
        var edited = p
        edited.target = ["com.apple.w1"]
        assertRefused(await s.execute(edited), .planChanged)
        for change in [\OptimizationToolIdentity.version, \.executableSHA256, \.catalogSHA256] {
            world.catalogValue.tool = World.tool
            world.catalogValue.tool[keyPath: change] = "other"
            assertRefused(await s.execute(p), .planChanged)
        }
        XCTAssertEqual(world.applied, [])
        XCTAssertNil(record())
        world.catalogValue.tool = World.tool
        _ = try await s.execute(p).get()
        // Another build may define its services differently: it neither restores nor optimizes over the record.
        world.catalogValue.tool.executableSHA256 = "other"
        assertRefused(await s.restorePreview(udid: udid), .journalIncompatible)
        assertRefused(await s.preview(udid: udid, profile: .balanced), .journalIncompatible)
        let st = try await s.status(udid: udid).get()
        XCTAssertFalse(st.restorable)
        XCTAssertNotNil(record())
    }

    /// H-02: every override is recorded, and a restore is verified only against all of them.
    func testRestoreIsVerifiedAgainstTheWholeOriginalState() async throws {
        world.other = ["com.apple.foreign"]
        world.enabled = ["com.apple.w1"]
        let s = service()
        _ = try await optimize(s)
        XCTAssertEqual(record()?.original.disabledOther, ["com.apple.foreign"])
        XCTAssertEqual(record()?.original.explicitlyEnabled, ["com.apple.w1"])

        // The managed services are back, but an always-enabled one is off now: not the original state.
        world.onApply = { [world] t in world.always = ["com.apple.always"]; return (.finished, t) }
        let bad = try await s.execute(try await s.restorePreview(udid: udid).get()).get()
        XCTAssertEqual(bad.outcome, .partial)
        XCTAssertEqual(record()?.state, .partial, "the evidence stays")
        // Something else changes a service the tool never touches during the run.
        world.onApply = { [world] t in world.always = []; world.other = []; return (.finished, t) }
        let disturbed = try await s.execute(try await s.restorePreview(udid: udid).get()).get()
        XCTAssertEqual(disturbed.outcome, .partial)
        XCTAssertEqual(disturbed.foreignChanges, 1)
        XCTAssertNotNil(record())
        world.other = ["com.apple.foreign"]
        world.enabled = ["com.apple.w1", "com.apple.w2", "com.apple.s1"]
        world.disabled = ["com.apple.w1"]
        world.onApply = { (.finished, $0) }
        let good = try await s.execute(try await s.restorePreview(udid: udid).get()).get()
        XCTAssertEqual(good.outcome, .verified)
        XCTAssertEqual(good.foreignChanges, 0)
        XCTAssertEqual(good.remainingEnabledOverrides, 2, "a documented residue, reported and not hidden")
        XCTAssertNil(record())
    }

    /// H-02: the record outlives the restore until the service confirmed the end of the hold.
    func testRecordIsRemovedOnlyAfterTheHoldEnded() async throws {
        let s = service()
        _ = try await optimize(s)
        world.finishWorks = false
        let r = try await s.execute(try await s.restorePreview(udid: udid).get()).get()
        XCTAssertEqual(r.outcome, .verified)
        XCTAssertTrue(r.holdPending)
        XCTAssertEqual(record()?.state, .resolved)
        world.finishWorks = true
        let st = try await s.recover(udid: udid).get()
        XCTAssertEqual(st.state, .standard)
        XCTAssertNil(record())
        XCTAssertEqual(world.holdsNow, [])
    }

    /// H-03: every save of an operation fails once; the simulator is never released with a wrong record.
    func testAFailedSaveNeverReleasesAnUnresolvedSimulator() async throws {
        // 1: before the start. Nothing ran.
        var j = FaultyJournal(journal)
        j.failingSaves = [1]
        var s = service(journal: j)
        assertRefused(await s.execute(try await s.preview(udid: udid, profile: .maximum).get()), .journalFailed)
        XCTAssertEqual(world.applied, [])
        XCTAssertEqual(world.holdsNow, [])

        // 2: the result. The simulator changed, so the hold stays until recovery wrote it down.
        j = FaultyJournal(journal)
        j.failingSaves = [2]
        s = service(journal: j)
        let r = try await optimize(s)
        XCTAssertTrue(r.holdPending)
        XCTAssertEqual(world.holdsNow.map(\.state), [.uncertain])
        XCTAssertEqual(record()?.state, .applying)
        assertRefused(await s.preview(udid: udid, profile: .balanced), .recoveryNeeded)
        // The save of the recovery fails as well: still held.
        j.failingSaves = [j.saves + 1]
        world.log = []
        assertRefused(await s.recover(udid: udid), .journalFailed)
        XCTAssertEqual(world.log, ["take_over"], "not released")
        XCTAssertEqual(world.holdsNow.map(\.state), [.uncertain])
        // The release fails after the save: held, and simply repeated.
        world.releaseRefusal = OptimizationRefusal(.serviceUnavailable)
        assertRefused(await s.recover(udid: udid), .serviceUnavailable)
        XCTAssertEqual(record()?.state, .optimized)
        world.releaseRefusal = nil
        var recordedFirst = false
        world.onRelease = { recordedFirst = self.record()?.state == .optimized }
        let st = try await s.recover(udid: udid).get()
        XCTAssertEqual(st.state, .optimized)
        XCTAssertTrue(recordedFirst, "recorded before released")
    }

    /// H-03: `begin` was refused and the record cannot be taken back.
    func testAFailedRollbackOfTheRecordKeepsTheHold() async throws {
        let j = FaultyJournal(journal)
        j.failingSaves = [2]
        world.onApply = { _ in (.notStarted, []) }
        let r = try await optimize(service(journal: j))
        XCTAssertEqual(r.outcome, .uncertain)
        XCTAssertTrue(r.holdPending)
        XCTAssertEqual(world.finished, [.uncertain])
        XCTAssertEqual(record()?.state, .applying)
    }

    /// H-03: without the record, only a proven deletion of the simulator ends the hold.
    func testAHoldWithoutItsRecordIsNotReleased() async throws {
        world.onApply = { _ in (.interrupted, ["com.apple.w1"]) }
        let s = service()
        _ = try await optimize(s)
        let file = dir.appendingPathComponent(udid + ".json")
        let saved = try Data(contentsOf: file)
        try Data("{".utf8).write(to: file)
        assertRefused(await s.recover(udid: udid), .journalUnreadable)
        try FileManager.default.removeItem(at: file)
        assertRefused(await s.recover(udid: udid), .journalMissing)
        XCTAssertEqual(world.holdsNow.map(\.state), [.uncertain])
        try saved.write(to: file)
        world.observeProblem = .unreadableState
        assertRefused(await s.recover(udid: udid), .stateUnreadable)
        XCTAssertEqual(world.holdsNow.count, 1)
        world.exists = false
        world.partialInventory = true
        guard case .failure = await s.recover(udid: udid) else { return XCTFail("a partial inventory proves nothing") }
        XCTAssertEqual(world.holdsNow.count, 1)
        world.partialInventory = false
        _ = try await s.recover(udid: udid).get()
        XCTAssertEqual(world.holdsNow, [])
        XCTAssertNil(record())
    }

    /// M-01: a gap in the readings is not a smaller complete measurement.
    func testAMissedReadingLeavesNoComparison() async throws {
        let w = world
        let calls = LockedCounter()
        let s = SimulatorOptimizationService(
            tool: w, coordination: w, journal: journal, inventory: { w.inventory() }, pressure: { .normal },
            measure: { _, _ in
                calls.next() == 2 ? nil : SimulatorMemoryReading(systemBytes: UInt64(2000 - 400 * w.disabled.count) << 20, appBytes: 0,
                                                                 appProcessCount: 0, processCount: 9, secondsSinceBoot: 60, complete: true)
            }, sleep: { _ in })
        let r = try await optimize(s)
        XCTAssertEqual(r.outcome, .verified)
        XCTAssertEqual(r.before?.complete, false)
        XCTAssertNil(r.comparison)
        XCTAssertEqual(r.comparisonObstacles, [.incomplete])
        let st = try await s.status(udid: udid).get()
        XCTAssertEqual(st.comparisonObstacles, [.incomplete])
    }

    /// H-05: what must be done before an older version may be used.
    func testDowngradeCheckNamesEveryOpenSimulator() async throws {
        let s = service()
        var c = try await s.downgradeCheck().get()
        XCTAssertTrue(c.isSafe)
        _ = try await optimize(s)
        c = try await s.downgradeCheck().get()
        XCTAssertEqual(c.changed, [udid])
        world.onApply = { _ in (.interrupted, []) }
        _ = try await s.execute(try await s.restorePreview(udid: udid).get()).get()
        c = try await s.downgradeCheck().get()
        XCTAssertEqual(c.unresolved, [udid])
        XCTAssertFalse(c.isSafe)
        let o = await OptimizationCLI.run(["optimize", "downgrade-check"], CLIDependencies.live(), service: s, confirm: { _ in false })
        XCTAssertNotEqual(o.exitCode, .success)
        XCTAssertTrue(o.stdout.contains("optimize recover " + udid))
        try Data("{".utf8).write(to: dir.appendingPathComponent(udid + ".json"))
        world.holdsNow = []
        c = try await s.downgradeCheck().get()
        XCTAssertEqual(c.unreadable, [udid])
    }

    func testShutDownSimulatorHasNoInventedMemoryNumbers() async throws {
        world.boot = "Shutdown"
        let r = try await optimize(service())
        XCTAssertEqual(r.outcome, .verified)
        XCTAssertNil(r.before)
        XCTAssertNil(r.comparison)
    }

    func testUnconfirmedFinishIsReportedAndRecoverable() async throws {
        world.finishWorks = false
        let s = service()
        let r = try await optimize(s)
        XCTAssertEqual(r.outcome, .verified)
        XCTAssertTrue(r.holdPending)
        let st = try await s.recover(udid: udid).get()
        XCTAssertEqual(st.state, .optimized)
        XCTAssertEqual(world.holdsNow, [])
    }

    /// The real client coordination against an isolated daemon over its socket (fixture simulator, fake tool).
    func testWholeOperationThroughARunningDaemon() async throws {
        let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path + "/opd-" + UUID().uuidString.prefix(8)
        try FileManager.default.createDirectory(atPath: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: base) }
        func daemon() throws -> DaemonServer {
            let s = DaemonServer(
                configuration: DaemonConfiguration(stateDirectory: base + "/state", runtimeDirectory: base + "/run", namespaceKind: .test,
                                                   fixture: nil, tickIntervalMilliseconds: 20),
                snapshots: SnapshotSources(observedDevices: { .success([ObservedDevice(udid: udid, name: "iPhone", bootState: "Booted",
                                                                                      runtime: "iOS 26.5")]) }),
                processes: FixtureProcessObserver(),
                trustedSurface: TrustedSurfacePolicy(check: { _ in .refused("x") }, optimization: { _ in .trusted(.cli) }))
            try s.start()
            return s
        }
        let w = world
        func client(_ surface: ApprovalSurface = .cli) -> SimulatorOptimizationService {
            SimulatorOptimizationService(
                tool: w, coordination: DaemonOptimizationCoordination(socketPath: base + "/run/" + SRMPaths.socketFileName, surface: surface),
                journal: journal, inventory: { w.inventory() }, pressure: { .normal }, measure: { _, _ in nil },
                sleep: { _ in try? await Task.sleep(for: .milliseconds(200)) })
        }
        assertRefused(await client().preview(udid: udid, profile: .maximum), .serviceUnavailable)
        var server = try daemon()
        assertRefused(await client(.app).preview(udid: udid, profile: .maximum), .untrustedSurface)
        let r = try await optimize(client())
        XCTAssertEqual(r.outcome, .verified)
        XCTAssertFalse(r.holdPending)

        // Interrupted, then the service restarts: still protected, and recoverable.
        w.onApply = { _ in (.interrupted, ["com.apple.w1"]) }
        let s = client()
        let cut = try await optimize(s, .balanced)
        XCTAssertEqual(cut.outcome, .uncertain)
        server.stop()
        server = try daemon()
        defer { server.stop() }
        assertRefused(await s.preview(udid: udid, profile: .maximum), .recoveryNeeded)
        let after = try await s.recover(udid: udid).get()
        XCTAssertEqual(after.state, .partial)
        w.onApply = { (.finished, $0) }
        let restored = try await s.execute(try await s.restorePreview(udid: udid).get()).get()
        XCTAssertEqual(restored.outcome, .verified)
        XCTAssertFalse(restored.holdPending)
        XCTAssertEqual(w.disabled, [])
    }

    // MARK: - CLI

    func testCLINeedsATypedConfirmationAndExactArguments() async throws {
        let deps = CLIDependencies.live()
        func run(_ a: [String], confirm: Bool = false) async -> CLIOutput {
            await OptimizationCLI.run(["optimize"] + a, deps, service: service(), confirm: { text in
                XCTAssertTrue(text.contains("no widgets"), "the confirmation shows the effects")
                return confirm
            })
        }
        for bad in [[], ["apply"], ["apply", udid], ["apply", "booted", "--profile", "maximum"], ["apply", udid, "--profile", "x"],
                    ["restore", udid, "--profile", "maximum"], ["apply", udid, "--profile", "maximum", "--yes"],
                    ["apply", udid, "--profile", "maximum", "--keep", "-x"], ["status", udid, udid]] {
            let o = await run(bad)
            XCTAssertEqual(o.exitCode, .usage, "\(bad)")
        }
        let refused = await run(["apply", udid, "--profile", "maximum"])
        XCTAssertNotEqual(refused.exitCode, .success)
        XCTAssertEqual(world.applied, [])
        let preview = await run(["preview", udid, "--profile", "maximum", "--json"])
        XCTAssertEqual(preview.exitCode, .success)
        XCTAssertTrue(preview.stdout.contains("\"effects\""))
        XCTAssertEqual(world.applied, [])
        let applied = await run(["apply", udid, "--profile", "maximum"], confirm: true)
        XCTAssertEqual(applied.exitCode, .success)
        XCTAssertEqual(world.applied.count, 1)
    }
}
