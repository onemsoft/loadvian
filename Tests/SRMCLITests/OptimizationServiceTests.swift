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
    /// What the service says about its release gate (D-278).
    var optimizeAvailable = true
    var boot = "Booted"
    var runtime = "iOS 26.5"
    var build = "23F73"
    var family = "iPhone"
    /// Each start of the simulator has its own number.
    var start: Int32 = 100
    /// Loaded before anything is stopped, and again after each restart.
    var atBoot: Set<String> = ["com.apple.w1", "com.apple.w2", "com.apple.s1"]
    var stopped: Set<String> = []
    var overrides = ServiceOverrides(on: ["com.apple.watch"])
    var exists = true
    var partialInventory = false
    var observeProblem: OptimizationToolProblem?
    /// What the commands do, given everything that should be stopped afterwards (nothing: a restart): result and the
    /// services that are stopped then. When none is, a restart took place.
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

    init(instanceId: String = "opt-me") {
        self.instanceId = instanceId
        catalogValue = OptimizationCatalog(tool: Self.tool, categories: [
            OptimizationCategory(id: "widgets", name: "Widgets", downside: "no widgets", approxMemoryMB: 10, labels: ["com.apple.w1", "com.apple.w2"]),
            OptimizationCategory(id: "store", name: "Store", downside: "no push", approxMemoryMB: 5, labels: ["com.apple.s1", "com.apple.never-loaded"]),
        ])
    }

    /// The later client of the same simulator.
    func follow(_ w: World) { (start, atBoot, stopped, overrides, holdsNow) = (w.start, w.atBoot, w.stopped, w.overrides, w.holdsNow) }

    var catalogProblem: OptimizationToolProblem?
    func catalog() async -> Result<OptimizationCatalog, OptimizationToolProblem> { catalogProblem.map { .failure($0) } ?? .success(catalogValue) }
    func session(udid: String) -> Result<SimulatorBootSession?, OptimizationToolProblem> {
        .success(boot == "Booted" ? SimulatorBootSession(processID: start, startMicroseconds: Int64(start)) : nil)
    }
    func observe(udid: String, booted: Bool, services: Set<String>) async -> Result<OptimizationObservation, OptimizationToolProblem> {
        if let observeProblem { return .failure(observeProblem) }
        var late: Set<String> = []
        if slow.readings > 0, !stopped.isDisjoint(with: slow.0) { (late, slow.readings) = (slow.0, slow.readings - 1) }
        return .success(OptimizationObservation(
            session: try? session(udid: udid).get(), loaded: booted ? atBoot.subtracting(stopped).union(late).intersection(services) : [], overrides: overrides))
    }
    func stop(udid: String, services: Set<String>, in session: SimulatorBootSession) async -> OptimizationToolRun {
        guard try! self.session(udid: udid).get() == session else { return .wrongSession }
        XCTAssertTrue(services.isDisjoint(with: stopped), "nothing is stopped twice")
        return change(stopped.union(services))
    }
    /// The user restarts the simulator, unless that happened already; `onApply` says how it goes.
    func awaitRestart(udid: String, from session: SimulatorBootSession) async {
        if try! self.session(udid: udid).get() == session { _ = change([]) }
    }
    private func change(_ target: Set<String>) -> OptimizationToolRun {
        log.append("apply")
        applied.append(target)
        let (run, state) = onApply(target)
        stopped = state
        if target.isEmpty, state.isEmpty { start += 1 }
        return run
    }

    /// Services that are still listed for so many readings after the command that stops them.
    var slow: (Set<String>, readings: Int) = ([], 0)
    var onBegin: () -> Void = {}
    /// A service from before the hold knew the start of the simulator.
    var forgetsSession = false
    func reserve(udid: String, operation: SimulatorOptimizationOperation, planId: String, session: SimulatorBootSession?) async
        -> Result<OptimizationHold, OptimizationRefusal> {
        if let e = reserveRefusal { return .failure(e) }
        onReserve()
        holdCount += 1
        let h = OptimizationHold(id: "\(instanceId)-\(holdCount)", udid: udid, operation: operation, state: .reserved, planId: planId, generation: "g",
                                 clientInstanceId: instanceId, createdAt: Date(), expiresAt: nil, uncertainReason: nil, ownerState: .alive,
                                 session: forgetsSession ? nil : session)
        holdsNow = [h]
        return .success(h)
    }
    func begin(_ hold: OptimizationHold) async -> Result<Void, OptimizationRefusal> {
        log.append("begin")
        if let e = beginRefusal { return .failure(e) }
        holdsNow[0].state = .executing
        onBegin()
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
            runtimes: [SimulatorRuntime(identifier: "rt", name: runtime, platform: parts[0], version: parts[1], buildVersion: build,
                                        availability: .available, isInternal: false)],
            deviceTypes: [SimulatorDeviceType(identifier: "dt", name: "Device", productFamily: family, minRuntimeVersion: nil, maxRuntimeVersion: nil)],
            devices: !exists ? [] : [SimulatorDevice(udid: udid, name: "iPhone", state: DeviceState(rawValue: boot), availability: .available,
                                      runtimeIdentifier: "rt", deviceTypeIdentifier: "dt", lastUsedAt: nil, reportedDataSizeBytes: nil)],
            issues: [], isPartial: partialInventory, source: "fixture", collectedAt: SystemClock().now())
    }
}

/// What the service sees of the simulated simulator: its `launchd_sim`.
private final class WorldProcesses: ProcessObserving, @unchecked Sendable {
    let w: World
    init(_ w: World) { self.w = w }
    func liveness(pid: Int32, startMicroseconds: Int64) -> ProcessLiveness { .gone }
    func scan() -> [ObservedProcess]? {
        guard let s = try? w.session(udid: udid).get() else { return [] }
        return [ObservedProcess(pid: s.processID, startMicroseconds: s.startMicroseconds,
                                arguments: ["launchd_sim", "/Users/x/Library/Developer/CoreSimulator/Devices/\(udid)/data/var/run/launchd_bootstrap.plist"],
                                executablePath: "/x/RuntimeRoot/sbin/launchd_sim")]
    }
    func owner(pid: Int32) -> UInt32? { nil }
    func inspect(pid: Int32) -> ObservedProcess? { nil }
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
            measure: { _, _ in SimulatorMemoryReading(systemBytes: UInt64(2000 - 400 * w.stopped.count) << 20, appBytes: 0, appProcessCount: 0,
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

    /// D-278: a service whose release gate is closed is no reason to offer a preview the user could approve.
    /// What an earlier version stopped can still be restored.
    func testClosedReleaseGateRefusesThePreviewButNotTheRestore() async throws {
        let s = service()
        _ = try await optimize(s, .balanced)
        world.optimizeAvailable = false
        assertRefused(await s.preview(udid: udid, profile: .maximum), .notReleased)
        let restore = try await s.restorePreview(udid: udid).get()
        XCTAssertEqual(restore.operation, .restore)
        XCTAssertFalse(OptimizationRefusal.Code.notReleased.preventsRestore)
    }

    func testOptimizeThenRestoreByRestart() async throws {
        let s = service(), settings = world.overrides
        let r = try await optimize(s, .balanced)
        XCTAssertEqual(r.outcome, .verified)
        XCTAssertEqual(r.comparison?.quality, .comparable)
        XCTAssertEqual(r.comparison?.differenceBytes, 800 << 20)
        XCTAssertEqual(world.finished, [.completed])
        XCTAssertEqual(world.stopped, ["com.apple.w1", "com.apple.w2"])
        XCTAssertEqual(record()?.original.loaded, world.atBoot)
        var st = try await s.status(udid: udid).get()
        XCTAssertEqual(st.state, .optimized)
        XCTAssertTrue(st.restorable)
        XCTAssertEqual(st.disabledServices, 2)

        // Another profile stops the rest only and keeps the first state; one that needs a stopped service is refused.
        _ = try await optimize(s, .maximum)
        XCTAssertEqual(record()?.original.loaded, world.atBoot)
        XCTAssertEqual(record()?.target, ["com.apple.s1", "com.apple.w1", "com.apple.w2"], "a service that was never loaded is no target")
        assertRefused(await s.preview(udid: udid, profile: .balanced), .restoreFirst)
        assertRefused(await s.preview(udid: udid, profile: .maximum), .alreadyInState)

        // Going back needs neither SimSlim nor its catalog.
        world.catalogProblem = .failed
        st = try await s.status(udid: udid).get()
        XCTAssertTrue(st.restorable)
        XCTAssertEqual(st.refusal.flatMap(OptimizationRefusal.Code.init(rawValue:))?.preventsRestore, false)
        let before = world.start
        let restored = try await s.execute(try await s.restorePreview(udid: udid).get()).get()
        XCTAssertEqual(restored.outcome, .verified)
        XCTAssertEqual(world.start, before + 1)
        XCTAssertEqual(world.stopped, [])
        XCTAssertEqual(world.overrides, settings, "no stored setting was written")
        assertClosed()
        assertRefused(await s.restorePreview(udid: udid), .noRecordedState)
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
        await refused(.runtimeUnsupported) { $0.runtime = "iOS 26.4" }
        await refused(.runtimeUnsupported) { $0.runtime = "iOS 27.2" }
        await refused(.runtimeUnsupported) { $0.build = "23F74" }
        await refused(.runtimeUnsupported) { $0.family = "iPad" }
        await refused(.runtimeUnsupported) { $0.runtime = "tvOS 26.5" }
        await refused(.deviceChanging) { $0.boot = "Booting" }
        await refused(.memoryPressure) { $0.pressure = .critical }
        await refused(.memoryPressure) { $0.pressure = .unknown(rawLevel: nil) }
        await refused(.notRunning) { $0.boot = "Shutdown" }
        await refused(.stateUnreadable) { $0.observeProblem = .unreadableState }
        await refused(.alreadyInState) { $0.atBoot = [] }
        await refused(.providerFailed) { $0.catalogProblem = .failed }
        assertRefused(await s.preview(udid: udid, profile: .maximum, keeping: ["nope"]), .unknownCategory)
        assertRefused(await s.restorePreview(udid: udid), .noRecordedState)
        assertRefused(await s.preview(udid: "FA4E0000-0000-4000-8000-000000000002", profile: .maximum), .deviceNotFound)

        let p = try await s.preview(udid: udid, profile: .maximum).get()
        world.reserveRefusal = OptimizationRefusal(.activeLease)
        assertRefused(await s.execute(p), .activeLease)
        world.reserveRefusal = nil
        // The simulator changed between the approval and the hold.
        world.onReserve = { self.world.stopped = ["com.apple.w1"] }
        assertRefused(await s.execute(p), .planChanged)
        XCTAssertEqual(world.finished, [.notStarted])
        // It was restarted in between: the approval was for the earlier start.
        world.onReserve = { (self.world.stopped, self.world.start) = ([], 200) }
        assertRefused(await s.execute(p), .planChanged)
        world.onReserve = {}
        world.start = 100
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
        XCTAssertEqual(world.stopped, [])
    }

    func testInterruptionKeepsTheHoldUntilRecovery() async throws {
        let s = service()
        world.onApply = { _ in (.interrupted, ["com.apple.w1"]) }
        let r = try await optimize(s)
        XCTAssertEqual(r.outcome, .uncertain)
        XCTAssertTrue(r.recoveryRequired)
        XCTAssertEqual(world.finished, [.uncertain])
        XCTAssertEqual(record()?.state, .applying)
        let st = try await s.status(udid: udid).get()
        XCTAssertEqual(st.state, .needsRecovery)
        XCTAssertEqual(s.unfinished(), [udid], "known from the record alone (S-3007)")
        assertRefused(await s.preview(udid: udid, profile: .maximum), .recoveryNeeded)
        assertRefused(await s.restorePreview(udid: udid), .recoveryNeeded)

        // A later process of the user: refused while the old owner or its tool may still run.
        let later = World(instanceId: "opt-later")
        later.follow(world)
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
        XCTAssertEqual(later.stopped, [])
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

    /// Every start of the simulator ends the optimization by itself.
    func testRestartsForeignChangesAndUnreadableRecord() async throws {
        let s = service()
        _ = try await optimize(s)
        (world.stopped, world.start) = ([], 300)
        var st = try await s.status(udid: udid).get()
        XCTAssertEqual(st.state, .reverted)
        XCTAssertFalse(st.restorable)
        assertRefused(await s.restorePreview(udid: udid), .noRecordedState)
        // The outdated record is simply replaced, with the state of this start.
        world.atBoot = ["com.apple.w1", "com.apple.s1"]
        _ = try await optimize(s)
        XCTAssertEqual(record()?.original.loaded, world.atBoot)
        XCTAssertEqual(record()?.original.session.processID, 300)
        world.boot = "Shutdown"
        st = try await s.status(udid: udid).get()
        XCTAssertEqual(st.state, .reverted)
        XCTAssertEqual(st.refusal, "not_running")
        world.boot = "Booted"

        world.stopped = ["com.apple.s1"]
        st = try await s.status(udid: udid).get()
        XCTAssertEqual(st.state, .changed)
        XCTAssertTrue(st.restorable)
        world.stopped = ["com.apple.w1", "com.apple.s1"]
        world.overrides.off = ["com.apple.other"]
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
        // Another build may group the services differently: it does not optimize over the record. A restart is the same.
        world.catalogValue.tool.executableSHA256 = "other"
        assertRefused(await s.preview(udid: udid, profile: .balanced), .journalIncompatible)
        let st = try await s.status(udid: udid).get()
        XCTAssertEqual(st.refusal, "journal_incompatible")
        XCTAssertTrue(st.restorable)
        _ = try await s.restorePreview(udid: udid).get()
    }

    /// Q-057: a simulator without any stored setting, as a new one is, can be optimized, and none is stored.
    func testASimulatorWithoutStoredSettingsIsOptimized() async throws {
        world.overrides = ServiceOverrides()
        let s = service()
        let r = try await optimize(s)
        XCTAssertEqual(r.outcome, .verified)
        XCTAssertEqual(r.foreignChanges, 0)
        let back = try await s.execute(try await s.restorePreview(udid: udid).get()).get()
        XCTAssertEqual(back.outcome, .verified)
        XCTAssertEqual(world.overrides, ServiceOverrides())
        // Turned off by its owner: shown, never touched.
        world.overrides.off = ["com.apple.s1"]
        let st = try await s.status(udid: udid).get()
        XCTAssertEqual(st.state, .external)
        XCTAssertNil(st.refusal)
    }

    /// Verified means a new start with every service from before.
    func testARestoreIsVerifiedOnlyWithEveryServiceBack() async throws {
        let s = service()
        _ = try await optimize(s)
        // One does not come back.
        world.onApply = { [world] t in world.atBoot.remove("com.apple.w2"); return (.finished, t) }
        let r = try await s.execute(try await s.restorePreview(udid: udid).get()).get()
        XCTAssertEqual(r.outcome, .partial)
        XCTAssertEqual(r.unrestoredServices, 1)
        XCTAssertEqual(record()?.state, .partial)
        XCTAssertEqual(record()?.original.session.processID, world.start, "another restore is for the new start")
        world.atBoot.insert("com.apple.w2")
        world.onApply = { (.finished, $0) }
        let again = try await s.execute(try await s.restorePreview(udid: udid).get()).get()
        XCTAssertEqual(again.outcome, .verified)
        assertClosed()

        // Its owner turned it off in the meantime: their setting counts, and it is reported.
        world.onApply = { (.finished, $0) }
        _ = try await optimize(s)
        world.onApply = { [world] t in
            world.atBoot.remove("com.apple.s1")
            world.overrides.off = ["com.apple.s1"]
            return (.finished, t)
        }
        let own = try await s.execute(try await s.restorePreview(udid: udid).get()).get()
        XCTAssertEqual(own.outcome, .verified)
        XCTAssertEqual(own.foreignChanges, 1)
        XCTAssertEqual(world.overrides.off, ["com.apple.s1"])

        // Shut down, but not started again.
        world.onApply = { (.finished, $0) }
        _ = try await optimize(s)
        world.onApply = { [world] t in world.boot = "Shutdown"; return (.finished, t) }
        let down = try await s.execute(try await s.restorePreview(udid: udid).get()).get()
        XCTAssertEqual(down.outcome, .uncertain)
        XCTAssertEqual(down.problem, .restartNotFinished)
        // Nothing is verified yet, so nothing is unprotected: not by a check either.
        assertRefused(await s.recover(udid: udid), .notRunning)
        XCTAssertEqual(world.holdsNow.map(\.state), [.uncertain])
        XCTAssertEqual(record()?.state, .restoring)
        let open = try await s.downgradeCheck().get()
        XCTAssertEqual(open.unresolved, [udid])
        world.boot = "Booted"
        let started = try await s.recover(udid: udid).get()
        XCTAssertEqual(started.state, .external, "its owner turned one off above")
        XCTAssertEqual(world.holdsNow, [])
        assertClosed()

        // The restart did not happen at all: still optimized, and it can be tried again.
        world.onApply = { (.finished, $0) }
        _ = try await optimize(s)
        let stopped = world.stopped
        world.onApply = { _ in (.finished, stopped) }
        let none = try await s.execute(try await s.restorePreview(udid: udid).get()).get()
        XCTAssertEqual(none.outcome, .notApplied)
        XCTAssertEqual(record()?.state, .optimized)
    }

    /// What happens besides the stopping is never called a success.
    func testUnexpectedChangesDuringAnOptimization() async throws {
        let s = service()
        // A stored setting changed.
        world.onApply = { [world] t in world.overrides.off = ["com.apple.w1"]; return (.finished, t) }
        let r = try await optimize(s)
        XCTAssertEqual(r.outcome, .partial)
        XCTAssertEqual(r.foreignChanges, 1)
        XCTAssertEqual(record()?.state, .partial)

        // A service came back by itself after the first reading; the measurement does not count then.
        for (back, expected) in [(Set(["com.apple.w1"]), OptimizationReport.Outcome.partial), (World().atBoot, .notApplied)] {
            let w = World()
            try? FileManager.default.removeItem(at: dir)
            let t = SimulatorOptimizationService(
                tool: w, coordination: w, journal: journal, inventory: { w.inventory() }, pressure: { .normal },
                measure: { _, _ in SimulatorMemoryReading(systemBytes: 1 << 30, appBytes: 0, appProcessCount: 0, processCount: 9,
                                                          secondsSinceBoot: 60, complete: true) },
                sleep: { if $0 == .seconds(45) { w.stopped.subtract(back) } })
            let r = try await optimize(t)
            XCTAssertEqual(r.outcome, expected)
            XCTAssertNil(r.comparison)
            XCTAssertEqual(record()?.state, expected == .partial ? .partial : .resolved)
        }
    }

    // MARK: - D-235: one start of the simulator

    /// Restarted by something else at every point of an optimization or a restore.
    func testAnotherStartNeverCountsAsTheApprovedOne() async throws {
        for operation in [SimulatorOptimizationOperation.optimize, .restore] {
            func prepared() async throws -> (World, SimulatorOptimizationService, OptimizationPreview) {
                try? FileManager.default.removeItem(at: dir)
                let w = World(), s = service(w)
                if operation == .restore { _ = try await optimize(s) }
                w.applied = []
                return (w, s, operation == .optimize ? try await s.preview(udid: udid, profile: .maximum).get() : try await s.restorePreview(udid: udid).get())
            }
            // After the approval, and after `begin`: nothing runs, and the new start is left alone.
            for point in [\World.onReserve, \.onBegin] {
                let (w, s, p) = try await prepared()
                w[keyPath: point] = { (w.start, w.stopped) = (500, []) }
                if operation == .restore, point == \.onBegin {
                    // The user was quick: this is the restart the restore waits for.
                    let r = try await s.execute(p).get()
                    XCTAssertEqual(r.outcome, .verified)
                } else {
                    assertRefused(await s.execute(p), operation == .restore ? .noRecordedState : .planChanged)
                }
                XCTAssertEqual(w.applied, [])
                XCTAssertEqual(w.start, 500)
                XCTAssertEqual(w.holdsNow, [])
                XCTAssertNotEqual(record()?.isUnresolved, true)
            }
            // While commands run: a late one may have hit the new start, whatever the tool noticed.
            // A restore runs none.
            let runs: [OptimizationToolRun] = operation == .optimize ? [.sessionChanged, .finished, .failed] : []
            for run in runs {
                let (w, s, p) = try await prepared()
                w.onApply = { _ in w.start = 500; return (run, ["com.apple.w1"]) }
                let r = try await s.execute(p).get()
                XCTAssertEqual(r.outcome, .uncertain, "\(operation) \(run)")
                XCTAssertEqual(r.problem, .sessionChanged)
                XCTAssertTrue(r.recoveryRequired)
                XCTAssertEqual(w.holdsNow.map(\.state), [.uncertain])
                XCTAssertEqual(record()?.isUnresolved, true, "neither resolved nor not applied")
                let open = try await s.downgradeCheck().get()
                XCTAssertEqual(open.unresolved, [udid])
                // Recovery finds the service that was stopped in the new start and offers a restore of that one.
                let st = try await s.recover(udid: udid).get()
                XCTAssertEqual(st.state, .partial)
                XCTAssertTrue(st.restorable)
                XCTAssertEqual(record()?.original.session.processID, 500)
                let changed = try await s.downgradeCheck().get()
                XCTAssertEqual(changed.changed, [udid])
                assertRefused(await s.execute(p), .planChanged)
                XCTAssertEqual(w.start, 500, "the old approval restarts nothing")
                w.onApply = { (.finished, $0) }
                let back = try await s.execute(try await s.restorePreview(udid: udid).get()).get()
                XCTAssertEqual(back.outcome, .verified)
                assertClosed()
            }
        }
        // Shut down or restarted while the memory settles: the hold stays as well, and recovery closes it.
        for boot in ["Shutdown", "Booted"] {
            try? FileManager.default.removeItem(at: dir)
            let w = World()
            let s = SimulatorOptimizationService(tool: w, coordination: w, journal: journal, inventory: { w.inventory() }, pressure: { .normal },
                                                 measure: { _, _ in nil },
                                                 sleep: { if $0 == .seconds(45) { (w.start, w.stopped, w.boot) = (500, [], boot) } })
            let r = try await optimize(s)
            XCTAssertEqual(r.problem, .sessionChanged)
            XCTAssertEqual(r.bootStateChanged, boot == "Shutdown")
            XCTAssertEqual(w.holdsNow.map(\.state), [.uncertain])
            _ = try await s.recover(udid: udid).get()
            XCTAssertEqual(w.holdsNow, [])
            assertClosed()
        }
        // A service that does not check the start is not used.
        let w = World()
        w.forgetsSession = true
        assertRefused(await service(w).execute(try await service(w).preview(udid: udid, profile: .maximum).get()), .serviceOutdated)
        XCTAssertEqual(w.applied, [])
    }

    /// D-236: a combination that was not measured is read, recovered and restored, never optimized.
    func testAnUnverifiedRuntimeStaysReadableAndRecoverable() async throws {
        let s = service()
        world.onApply = { _ in (.interrupted, ["com.apple.w1"]) }
        _ = try await optimize(s)
        world.build = "23F99"
        var st = try await s.recover(udid: udid).get()
        XCTAssertEqual(st.state, .partial)
        XCTAssertEqual(st.runtime, "iOS 26.5 (23F99)")
        XCTAssertFalse(st.runtimeVerified)
        XCTAssertEqual(st.refusal, "runtime_unsupported")
        XCTAssertTrue(st.restorable)
        world.onApply = { (.finished, $0) }
        let runs = world.applied.count
        assertRefused(await s.preview(udid: udid, profile: .maximum), .runtimeUnsupported)
        XCTAssertEqual(world.applied.count, runs)
        let back = try await s.execute(try await s.restorePreview(udid: udid).get()).get()
        XCTAssertEqual(back.outcome, .verified)
        st = try await s.status(udid: udid).get()
        XCTAssertEqual(st.state, .standard)
        XCTAssertNotNil(st.memory)
        // Approved before the runtime was exchanged.
        world.build = "23F73"
        let p = try await s.preview(udid: udid, profile: .maximum).get()
        XCTAssertEqual(p.deviceFamily, "iPhone")
        world.onReserve = { [world] in world.build = "23F99" }
        assertRefused(await s.execute(p), .runtimeUnsupported)
        XCTAssertEqual(world.applied.count, runs + 1)
    }

    /// iOS 27.2 (V-2505): the command returns while a service is still ending. It counts as stopped only once it is gone.
    func testAServiceThatEndsSlowlyIsWaitedForAndOneThatStaysIsPartial() async throws {
        world.slow = (["com.apple.s1"], 6)
        let r = try await service().execute(try await service().preview(udid: udid, profile: .maximum).get()).get()
        XCTAssertEqual(r.outcome, .verified)
        XCTAssertEqual(world.slow.readings, 0)

        let other = World()
        other.slow = (["com.apple.s1"], .max)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lv-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let s = service(other, journal: FileOptimizationJournal(directory: folder))
        let part = try await s.execute(try await s.preview(udid: udid, profile: .maximum).get()).get()
        XCTAssertEqual(part.outcome, .partial)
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
        XCTAssertEqual(r.outcome, .uncertain, "no success without a confirmed end")
        XCTAssertEqual(r.problem, .endNotConfirmed)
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
            func reserve(udid: String, operation: SimulatorOptimizationOperation, planId: String, session: SimulatorBootSession?) async
                -> Result<OptimizationHold, OptimizationRefusal> {
                live() ? await w.reserve(udid: udid, operation: operation, planId: planId, session: session) : .failure(gone)
            }
            func begin(_ h: OptimizationHold) async -> Result<Void, OptimizationRefusal> { live() ? await w.begin(h) : .failure(gone) }
            func finish(_ h: String, outcome: CleanupFinishOutcome, reason: String?) async -> Bool {
                live() ? await w.finish(h, outcome: outcome, reason: reason) : false
            }
            func takeOver(_ h: OptimizationHold) async -> Result<OptimizationHold, OptimizationRefusal> { live() ? await w.takeOver(h) : .failure(gone) }
            func release(_ h: OptimizationHold) async -> Result<Void, OptimizationRefusal> { live() ? await w.release(h) : .failure(gone) }
            func holds() async -> Result<[OptimizationHold], OptimizationRefusal> { await w.holds() }
            func catalog() async -> Result<OptimizationCatalog, OptimizationToolProblem> { await w.catalog() }
            func session(udid: String) -> Result<SimulatorBootSession?, OptimizationToolProblem> { w.session(udid: udid) }
            func observe(udid: String, booted: Bool, services: Set<String>) async -> Result<OptimizationObservation, OptimizationToolProblem> {
                await w.observe(udid: udid, booted: booted, services: services)
            }
            func stop(udid: String, services: Set<String>, in session: SimulatorBootSession) async -> OptimizationToolRun {
                live() ? await w.stop(udid: udid, services: services, in: session) : .interrupted
            }
            func awaitRestart(udid: String, from session: SimulatorBootSession) async {
                if live() { await w.awaitRestart(udid: udid, from: session) }
            }
        }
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
                later.follow(w)
                later.holdsNow = w.holdsNow.filter { $0.state != .reserved }
                for i in later.holdsNow.indices { (later.holdsNow[i].state, later.holdsNow[i].ownerState) = (.uncertain, .exited) }
                let n = service(later)
                if !later.holdsNow.isEmpty {
                    XCTAssertEqual(record()?.operationId, later.holdsNow[0].id, at)
                    assertRefused(await n.preview(udid: udid, profile: .maximum), .recoveryNeeded)
                } else if w.stopped != [], operation == .optimize {
                    XCTAssertTrue(completed, "changed, but neither held nor finished: \(at)")
                }
                let st = try await n.recover(udid: udid).get()
                XCTAssertEqual(later.holdsNow, [], at)
                XCTAssertNotEqual(st.state, .needsRecovery, at)
                if journal.load(udid).active != nil {
                    let back = try await n.execute(try await n.restorePreview(udid: udid).get()).get()
                    XCTAssertEqual(back.outcome, .verified, at)
                }
                XCTAssertEqual(later.stopped, [], at)
                XCTAssertEqual(later.overrides, World().overrides, at)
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
        XCTAssertEqual(r.outcome, .uncertain, "the target was read back, but it is not recorded")
        XCTAssertEqual(r.problem, .journalFailed)
        XCTAssertTrue(r.recoveryRequired)
        XCTAssertTrue(OptimizationCLI.Text.report(r).contains("optimize recover " + udid))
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
        XCTAssertTrue(r.recoveryRequired)
        XCTAssertEqual(world.finished, [.uncertain])
        XCTAssertEqual(record()?.state, .applying)

        // The same when the service refused, or its answer was lost.
        try FileManager.default.removeItem(at: dir)
        let w = World(), k = FaultyJournal(journal)
        k.failingSaves = [2]
        w.beginRefusal = OptimizationRefusal(.serviceUnavailable)
        let lost = try await optimize(service(w, journal: k))
        XCTAssertEqual(lost.outcome, .uncertain)
        XCTAssertEqual(lost.problem, .journalFailed)
        XCTAssertTrue(lost.recoveryRequired)
        XCTAssertEqual(w.applied, [])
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
                calls.next() == 2 ? nil : SimulatorMemoryReading(systemBytes: UInt64(2000 - 400 * w.stopped.count) << 20, appBytes: 0,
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
        // After a restart nothing of it is left.
        (world.start, world.stopped) = (700, [])
        c = try await s.downgradeCheck().get()
        XCTAssertTrue(c.isSafe)
        _ = try await optimize(s)
        world.onApply = { [world] _ in world.boot = "Shutdown"; return (.finished, []) }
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

    func testUnconfirmedFinishIsReportedAndRecoverable() async throws {
        world.finishWorks = false
        let s = service()
        let r = try await optimize(s)
        XCTAssertEqual(r.outcome, .uncertain)
        XCTAssertEqual(r.problem, .endNotConfirmed)
        XCTAssertTrue(r.recoveryRequired)
        XCTAssertNil(r.comparison)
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
            processes: WorldProcesses(world),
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
            func reserve(udid: String, operation: SimulatorOptimizationOperation, planId: String, session: SimulatorBootSession?) async
                -> Result<OptimizationHold, OptimizationRefusal> {
                await inner.reserve(udid: udid, operation: operation, planId: planId, session: session)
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
                // Shut down, and started again only after the wait: the recovery finds the original state.
                w.onApply = { w.boot = "Shutdown"; return (.finished, $0) }
                _ = try await a.execute(restore).get()
                w.boot = "Booted"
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
        let r = try await optimize(client(), .balanced)
        XCTAssertEqual(r.outcome, .verified)
        XCTAssertFalse(r.recoveryRequired)

        // Interrupted, then the service restarts: still protected, and recoverable.
        w.onApply = { _ in (.interrupted, ["com.apple.w1", "com.apple.w2"]) }
        let s = client()
        let cut = try await optimize(s)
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
        XCTAssertFalse(restored.recoveryRequired)
        XCTAssertEqual(w.stopped, [])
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

    /// Both sides read the same identity of a process; otherwise the service could never confirm an approved start.
    func testClientAndServiceReadTheSameProcessStart() throws {
        let pid = getpid()
        guard case .record(let r) = DarwinProcessProbe().read(pid: pid) else { return XCTFail("unreadable") }
        XCTAssertEqual(DarwinProcessObserver.startMicroseconds(pid: pid), r.identity.startMicroseconds)
    }
}
