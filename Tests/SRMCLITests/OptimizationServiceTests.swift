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
    /// Like launchd's store: turning a service on again leaves an explicit "enabled" behind.
    var disabled: Set<String> = [] {
        didSet { enabled = enabled.union(oldValue).subtracting(disabled) }
    }
    var always: Set<String> = []
    var other: Set<String> = []
    /// Every managed service has an override, so that the way back is exact.
    var enabled: Set<String> = ["com.apple.w1", "com.apple.w2", "com.apple.s1"]
    var otherEnabled: Set<String> = []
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
    private var holdCount = 0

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
            disabled: disabled, disabledAlwaysEnabled: always, disabledOther: other, explicitlyEnabled: enabled,
            enabledOther: otherEnabled, booted: booted))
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
        holdCount += 1
        let h = OptimizationHold(id: "\(instanceId)-\(holdCount)", udid: udid, operation: operation, state: .reserved, planId: planId, generation: "g",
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
    /// The write reaches the disk, but its success is not confirmed.
    var unconfirmed = false
    var removals = 0
    func replace(_ expected: JournalEntry, with r: OptimizationRecord) -> OptimizationRecord? {
        saves += 1
        guard failingSaves.contains(saves) else { return inner.replace(expected, with: r) }
        if unconfirmed { _ = inner.replace(expected, with: r) }
        return nil
    }
    func remove(_ udid: String, expected: JournalEntry) -> Bool {
        removals += 1
        return inner.remove(udid, expected: expected)
    }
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

    /// The operation ended with the original state: the final entry stays and is no open record.
    private func assertClosed(line: UInt = #line) {
        XCTAssertEqual(record()?.state, .resolved, line: line)
        XCTAssertNil(journal.load(udid).active, line: line)
    }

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
        assertClosed()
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
            func replace(_: JournalEntry, with _: OptimizationRecord) -> OptimizationRecord? { nil }
            func remove(_: String, expected _: JournalEntry) -> Bool { true }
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
        assertClosed()
        XCTAssertEqual(world.applied, [])
    }

    func testFailedAndPartialRunsAreReadBackNotAssumed() async throws {
        let s = service()
        world.onApply = { _ in (.failed, []) }
        let none = try await optimize(s)
        XCTAssertEqual(none.outcome, .notApplied)
        assertClosed()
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
        assertClosed()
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
        assertClosed()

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

    /// H-02: turning a service on again writes "enabled". Where there was no override before, that is another state, so
    /// the way there is refused as well.
    func testNoOptimizationWithoutAnExactWayBack() async throws {
        let s = service()
        world.enabled = []
        assertRefused(await s.preview(udid: udid, profile: .maximum), .baselineNotRestorable)
        assertRefused(await s.preview(udid: udid, profile: .balanced), .baselineNotRestorable)
        var st = try await s.status(udid: udid).get()
        XCTAssertEqual(st.refusal, "baseline_not_restorable")
        XCTAssertNil(record())
        // Only what can come back may go: here the widgets, not the store service.
        world.enabled = ["com.apple.w1", "com.apple.w2"]
        assertRefused(await s.preview(udid: udid, profile: .maximum), .baselineNotRestorable)
        st = try await s.status(udid: udid).get()
        XCTAssertNil(st.refusal)
        let r = try await s.execute(try await s.preview(udid: udid, profile: .maximum, keeping: ["store"]).get()).get()
        XCTAssertEqual(r.outcome, .verified)
        // A second profile is measured against the original state, not against the present one.
        assertRefused(await s.preview(udid: udid, profile: .maximum), .baselineNotRestorable)
        let back = try await s.execute(try await s.restorePreview(udid: udid).get()).get()
        XCTAssertEqual(back.outcome, .verified)
        XCTAssertEqual(world.enabled, ["com.apple.w1", "com.apple.w2"])
        XCTAssertEqual(world.applied.count, 2)
    }

    /// H-02: one differing override of any kind is enough: nothing is verified, nothing is resolved, the record stays.
    func testARestoreIsVerifiedOnlyAgainstEveryOverride() async throws {
        let differences: [(String, (World) -> Void, foreign: Int, managed: Int)] = [
            ("always-enabled service off", { $0.always = ["com.apple.always"] }, 0, 1),
            ("always-enabled service explicitly on", { $0.enabled.insert("com.apple.always") }, 0, 1),
            ("managed override gone", { $0.enabled.remove("com.apple.w2") }, 0, 1),
            ("foreign service on", { $0.other = [] }, 1, 0),
            ("foreign service explicitly on", { $0.other = []; $0.otherEnabled.insert("com.foreign.off") }, 1, 0),
            ("another foreign service off", { $0.other.insert("com.foreign.new") }, 1, 0),
            ("foreign enabled override gone", { $0.otherEnabled = [] }, 1, 0),
            ("foreign enabled override new", { $0.otherEnabled.insert("com.foreign.new") }, 1, 0),
        ]
        for (name, change, foreign, managed) in differences {
            let w = World()
            w.other = ["com.foreign.off"]
            w.otherEnabled = ["com.foreign.on"]
            let s = service(w)
            try? FileManager.default.removeItem(at: dir)
            _ = try await optimize(s)
            XCTAssertEqual(record()?.original.enabledOther, ["com.foreign.on"], name)
            let (enabled, always, other, otherEnabled) = (Set(["com.apple.w1", "com.apple.w2", "com.apple.s1"]), w.always, w.other, w.otherEnabled)
            w.onApply = { t in (.finished, t) }
            let p = try await s.restorePreview(udid: udid).get()
            // Applied by the tool, disturbed by something else before the state is read back.
            w.onApply = { t in w.disabled = t; change(w); return (.finished, t) }
            let r = try await s.execute(p).get()
            XCTAssertEqual(r.outcome, .partial, name)
            XCTAssertEqual(r.foreignChanges, foreign, name)
            XCTAssertEqual(r.unrestoredServices, managed, name)
            XCTAssertEqual(record()?.state, .partial, name)
            var st = try await s.status(udid: udid).get()
            XCTAssertEqual(st.refusal, "foreign_change", name)
            XCTAssertNotEqual(st.state, .standard, name)
            assertRefused(await s.preview(udid: udid, profile: .maximum), .foreignChange)
            // The tool can only bring back an always-enabled service that is off, and not even that exactly.
            if w.always.isEmpty { assertRefused(await s.restorePreview(udid: udid), .originalNotReachable) }
            XCTAssertNotNil(journal.load(udid).active, name)
            // Once the other change is undone, closing the record is all that is left.
            (w.enabled, w.always, w.other, w.otherEnabled) = (enabled, always, other, otherEnabled)
            let count = w.applied.count
            let closed = try await s.execute(try await s.restorePreview(udid: udid).get()).get()
            XCTAssertEqual(closed.outcome, .verified, name)
            XCTAssertEqual(w.applied.count, count, name)
            st = try await s.status(udid: udid).get()
            XCTAssertEqual(st.state, .standard, name)
            assertClosed()
        }
    }

    /// H-02: the same for an optimization, and for recovery, which has no "before" to compare with.
    func testForeignChangesAreNeverAccepted() async throws {
        let s = service()
        world.onApply = { [world] t in world.other = ["com.foreign"]; return (.finished, t) }
        let r = try await optimize(s)
        XCTAssertEqual(r.outcome, .partial)
        XCTAssertEqual(r.foreignChanges, 1)
        XCTAssertEqual(record()?.state, .partial)
        let st = try await s.status(udid: udid).get()
        XCTAssertEqual(st.refusal, "foreign_change")
        XCTAssertTrue(st.restorable)
        // Restoring still turns the services on again, but does not claim the original state.
        world.onApply = { (.finished, $0) }
        let back = try await s.execute(try await s.restorePreview(udid: udid).get()).get()
        XCTAssertEqual(back.outcome, .partial)
        XCTAssertEqual(world.disabled, [])

        for state in [OptimizationDeviceState.optimized, .partial] {
            let w = World()
            let s = service(w)
            try? FileManager.default.removeItem(at: dir)
            w.onApply = { t in (.interrupted, t) }
            _ = try await optimize(s)
            if state == .partial { w.otherEnabled = ["com.foreign"] }
            _ = try await s.recover(udid: udid).get()
            XCTAssertEqual(record()?.state, state == .partial ? .partial : .optimized)
        }
    }

    // MARK: - H-03: journal and hold

    /// The final entry is written under the hold; ending the hold is the last thing an operation does.
    func testTheFinalEntryIsDurableBeforeTheHoldEndsAndNothingIsDeleted() async throws {
        let j = FaultyJournal(journal)
        let s = service(journal: j)
        _ = try await optimize(s)
        XCTAssertEqual(record()?.operationId, "opt-me-1")
        let generation = try XCTUnwrap(record()?.generation)
        world.finishWorks = false
        let r = try await s.execute(try await s.restorePreview(udid: udid).get()).get()
        XCTAssertEqual(r.outcome, .verified)
        XCTAssertTrue(r.holdPending)
        assertClosed()
        XCTAssertEqual(record()?.operationId, "opt-me-2")
        XCTAssertGreaterThan(try XCTUnwrap(record()?.generation), generation)
        world.finishWorks = true
        let st = try await s.recover(udid: udid).get()
        XCTAssertEqual(st.state, .standard)
        XCTAssertEqual(world.holdsNow, [])
        assertClosed()
        XCTAssertEqual(j.removals, 0)
        // The next operation goes on counting: an old writer can never mistake its record for its own.
        let last = try XCTUnwrap(record()?.generation)
        _ = try await optimize(s)
        XCTAssertGreaterThan(try XCTUnwrap(record()?.generation), last)
    }

    /// A client that sleeps through the end of its hold and wakes up during another client's operation.
    func testALateClientCannotTouchTheRecordOfTheNextOperation() async throws {
        let s = service()
        let p = try await s.preview(udid: udid, profile: .maximum).get()
        // A reserved and planned; its reservation expired while it was suspended, and B ran in the meantime.
        let other = World(instanceId: "opt-b")
        other.onApply = { t in (.interrupted, t) }
        let b = service(other)
        let calls = LockedCounter()
        let late = SimulatorOptimizationService(
            tool: world, coordination: world, journal: journal, inventory: { [world] in world.inventory() }, pressure: { .normal },
            measure: { _, _ in nil },
            sleep: { _ in
                guard calls.next() == 1 else { return }
                _ = try? await b.execute(try await b.preview(udid: udid, profile: .balanced).get()).get()
            })
        world.beginRefusal = OptimizationRefusal(.serviceRefused)
        assertRefused(await late.execute(p), .journalFailed)
        XCTAssertEqual(world.applied, [])
        XCTAssertEqual(record()?.operationId, "opt-b-1")
        XCTAssertEqual(record()?.state, .applying)

        // The journal itself refuses every outdated writer, whatever the service does.
        let mine = try XCTUnwrap(record())
        var next = mine
        next.operationId = "opt-c"
        let written = try XCTUnwrap(journal.replace(.record(mine), with: next))
        XCTAssertEqual(written.generation, mine.generation + 1)
        XCTAssertNil(journal.replace(.record(mine), with: mine))
        XCTAssertNil(journal.replace(.none, with: mine))
        XCTAssertFalse(journal.remove(udid, expected: .record(mine)))
        XCTAssertFalse(journal.remove(udid, expected: .none))
        XCTAssertEqual(record()?.operationId, "opt-c")
        // A hold whose record belongs to another operation has no evidence.
        other.holdsNow[0].ownerState = .exited
        assertRefused(await b.recover(udid: udid), .journalMissing)
        XCTAssertEqual(other.holdsNow.count, 1)
    }

    /// Many writers that all know the same state: exactly one of them wins, in every round.
    func testCompareAndReplaceIsOneStep() async throws {
        _ = try await optimize(service())
        let j = journal
        for round in 0..<20 {
            let base = j.load(udid)
            guard case .record(let r) = base else { return XCTFail("no record") }
            let wins = await withTaskGroup(of: Bool.self) { group in
                for i in 0..<8 {
                    var mine = r
                    mine.operationId = "w\(round)-\(i)"
                    let next = mine
                    group.addTask { j.replace(base, with: next) != nil }
                }
                return await group.reduce(0) { $0 + ($1 ? 1 : 0) }
            }
            XCTAssertEqual(wins, 1)
        }
    }

    /// The client dies at every single step of an optimization and of a restore. Whatever the step, the next client
    /// finds a hold with its own evidence or an unchanged simulator, and can go back to the exact original state.
    func testAnInterruptionAtEveryStepIsRecoverable() async throws {
        /// Lets the first `steps` effects through; then the process is dead: nothing it does arrives any more.
        final class Mortal: OptimizationJournaling, OptimizationCoordinating, SimulatorOptimizationTool, @unchecked Sendable {
            let w: World, j: FileOptimizationJournal
            var steps: Int
            init(_ w: World, _ j: FileOptimizationJournal, _ steps: Int) { (self.w, self.j, self.steps) = (w, j, steps) }
            var instanceId: String { w.instanceId }
            func live() -> Bool { steps -= 1; return steps >= 0 }
            let gone = OptimizationRefusal(.serviceUnavailable)
            func load(_ u: String) -> JournalEntry { j.load(u) }
            func replace(_ e: JournalEntry, with r: OptimizationRecord) -> OptimizationRecord? { live() ? j.replace(e, with: r) : nil }
            func remove(_ u: String, expected e: JournalEntry) -> Bool { live() && j.remove(u, expected: e) }
            func recorded() -> [String]? { j.recorded() }
            func reserve(udid: String, operation: SimulatorOptimizationOperation, planId: String) async -> Result<OptimizationHold, OptimizationRefusal> {
                live() ? await w.reserve(udid: udid, operation: operation, planId: planId) : .failure(gone)
            }
            func begin(_ h: OptimizationHold) async -> Result<Void, OptimizationRefusal> { live() ? await w.begin(h) : .failure(gone) }
            func finish(_ h: String, outcome: CleanupFinishOutcome, reason: String?) async -> Bool {
                live() ? await w.finish(h, outcome: outcome, reason: reason) : false
            }
            func takeOver(_ h: OptimizationHold) async -> Result<OptimizationHold, OptimizationRefusal> { live() ? await w.takeOver(h) : .failure(gone) }
            func release(_ h: OptimizationHold) async -> Result<Void, OptimizationRefusal> { live() ? await w.release(h) : .failure(gone) }
            func holds() async -> Result<[OptimizationHold], OptimizationRefusal> { await w.holds() }
            func catalog() async -> Result<OptimizationCatalog, OptimizationToolProblem> { await w.catalog() }
            func observe(udid: String, booted: Bool, catalog: OptimizationCatalog) async -> Result<OptimizationObservation, OptimizationToolProblem> {
                await w.observe(udid: udid, booted: booted, catalog: catalog)
            }
            func apply(udid: String, target: Set<String>, catalog: OptimizationCatalog) async -> OptimizationToolRun {
                live() ? await w.apply(udid: udid, target: target, catalog: catalog) : .interrupted
            }
        }
        let original = Set(["com.apple.w1", "com.apple.w2", "com.apple.s1"])
        for operation in [SimulatorOptimizationOperation.optimize, .restore] {
            var completed = false
            for steps in 0..<12 where !completed {
                let at = "\(operation) after \(steps) steps"
                try? FileManager.default.removeItem(at: dir)
                let w = World(instanceId: "opt-a")
                let first = service(w)
                if operation == .restore { _ = try await optimize(first) }
                let m = Mortal(w, journal, steps)
                let dying = SimulatorOptimizationService(tool: m, coordination: m, journal: m, inventory: { w.inventory() },
                                                         pressure: { .normal }, measure: { _, _ in nil }, sleep: { _ in })
                let p = operation == .optimize ? try await dying.preview(udid: udid, profile: .maximum).get()
                    : try await dying.restorePreview(udid: udid).get()
                _ = await dying.execute(p)
                completed = m.steps >= 0

                // The next process. A reservation that never began expires; everything else is still held.
                let later = World(instanceId: "opt-later")
                later.disabled = w.disabled
                later.holdsNow = w.holdsNow.filter { $0.state != .reserved }
                for i in later.holdsNow.indices { (later.holdsNow[i].state, later.holdsNow[i].ownerState) = (.uncertain, .exited) }
                let n = service(later)
                if !later.holdsNow.isEmpty {
                    XCTAssertEqual(record()?.operationId, later.holdsNow[0].id, at)
                    assertRefused(await n.preview(udid: udid, profile: .maximum), .recoveryNeeded)
                } else if w.disabled != [], operation == .optimize {
                    XCTAssertTrue(completed, "changed, but neither held nor finished: \(at)")
                }
                let st = try await n.recover(udid: udid).get()
                XCTAssertEqual(later.holdsNow, [], at)
                XCTAssertNotEqual(st.state, .needsRecovery, at)
                if journal.load(udid).active != nil {
                    let back = try await n.execute(try await n.restorePreview(udid: udid).get()).get()
                    XCTAssertEqual(back.outcome, .verified, at)
                }
                XCTAssertEqual(later.disabled, [], at)
                XCTAssertEqual(later.enabled, original, at)
            }
            XCTAssertTrue(completed, "the last round ran to its end")
        }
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

    /// H-03: a write that reached the disk but was reported as failed is still this operation's own.
    func testAnUnconfirmedSaveIsTakenBack() async throws {
        let j = FaultyJournal(journal)
        j.failingSaves = [1]
        j.unconfirmed = true
        let s = service(journal: j)
        assertRefused(await s.execute(try await s.preview(udid: udid, profile: .maximum).get()), .journalFailed)
        XCTAssertEqual(world.applied, [])
        assertClosed()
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

    private func daemonFolder() throws -> String {
        let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path + "/opd-" + UUID().uuidString.prefix(8)
        try FileManager.default.createDirectory(atPath: base, withIntermediateDirectories: true)
        return base
    }

    private func daemon(_ base: String) throws -> DaemonServer {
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

    /// H-03, the reported race, with two clients of a real service: A's hold has just ended, A is held up before it does
    /// anything else, and B runs in exactly this gap. Once after a restore and once after a recovery.
    func testTwoClientsRaceAtTheEndOfAHold() async throws {
        final class HeldUp: OptimizationCoordinating, @unchecked Sendable {
            let inner: DaemonOptimizationCoordination
            var gap: (@Sendable () async -> Void)?
            init(_ inner: DaemonOptimizationCoordination) { self.inner = inner }
            var instanceId: String { inner.instanceId }
            private func pause() async { let g = gap; gap = nil; await g?() }
            func reserve(udid: String, operation: SimulatorOptimizationOperation, planId: String) async -> Result<OptimizationHold, OptimizationRefusal> {
                await inner.reserve(udid: udid, operation: operation, planId: planId)
            }
            func begin(_ h: OptimizationHold) async -> Result<Void, OptimizationRefusal> { await inner.begin(h) }
            func finish(_ h: String, outcome: CleanupFinishOutcome, reason: String?) async -> Bool {
                let r = await inner.finish(h, outcome: outcome, reason: reason)
                if outcome != .uncertain { await pause() }
                return r
            }
            func takeOver(_ h: OptimizationHold) async -> Result<OptimizationHold, OptimizationRefusal> { await inner.takeOver(h) }
            func release(_ h: OptimizationHold) async -> Result<Void, OptimizationRefusal> {
                let r = await inner.release(h)
                await pause()
                return r
            }
            func holds() async -> Result<[OptimizationHold], OptimizationRefusal> { await inner.holds() }
        }
        let base = try daemonFolder()
        defer { try? FileManager.default.removeItem(atPath: base) }
        let server = try daemon(base)
        defer { server.stop() }
        let w = world
        func coordination() -> DaemonOptimizationCoordination {
            DaemonOptimizationCoordination(socketPath: base + "/run/" + SRMPaths.socketFileName, surface: .cli)
        }
        func client(_ c: any OptimizationCoordinating) -> SimulatorOptimizationService {
            SimulatorOptimizationService(tool: w, coordination: c, journal: journal, inventory: { w.inventory() }, pressure: { .normal },
                                         measure: { _, _ in nil }, sleep: { _ in try? await Task.sleep(for: .milliseconds(200)) })
        }
        let held = HeldUp(coordination())
        let a = client(held), b = client(coordination())
        for viaRecovery in [false, true] {
            w.onApply = { (.finished, $0) }
            if journal.load(udid).active == nil { _ = try await optimize(a) }
            let restore = try await a.restorePreview(udid: udid).get()
            if viaRecovery {
                // The tool did restore, but its end is unknown: the recovery finds the original state.
                w.onApply = { (.interrupted, $0) }
                _ = try await a.execute(restore).get()
                w.onApply = { (.finished, $0) }
            }
            let ran = LockedCounter()
            held.gap = {
                // B is interrupted, so its record is the only evidence of what it changed.
                w.onApply = { (.interrupted, $0) }
                let p = try? await b.preview(udid: udid, profile: .balanced).get()
                if let p, case .success(let r) = await b.execute(p), r.outcome == .uncertain { _ = ran.next() }
            }
            if viaRecovery { _ = try await a.recover(udid: udid).get() } else { _ = try await a.execute(restore).get() }
            XCTAssertEqual(ran.next(), 2, "B ran in the gap")
            let mine = try XCTUnwrap(record(), "B's record survived A")
            XCTAssertEqual(mine.state, .applying)
            XCTAssertEqual(mine.profile, .balanced)
            let holds = try await b.coordination.holds().get()
            XCTAssertEqual(holds.map(\.id), [mine.operationId])
            assertRefused(await a.preview(udid: udid, profile: .maximum), .recoveryNeeded)
            let st = try await b.recover(udid: udid).get()
            XCTAssertEqual(st.state, .optimized)
        }
    }

    /// The real client coordination against an isolated daemon over its socket (fixture simulator, fake tool).
    func testWholeOperationThroughARunningDaemon() async throws {
        let base = try daemonFolder()
        defer { try? FileManager.default.removeItem(atPath: base) }
        func daemon() throws -> DaemonServer { try self.daemon(base) }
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
