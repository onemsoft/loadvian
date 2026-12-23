import Foundation
import HostIntelKit
import IPCKit
import ProviderKit
import SRMCore
import SRMDaemon
@testable import SRMCLI
import XCTest

private let udid = "FA4E0000-0000-4000-8000-000000000001"

/// One simulated simulator with its tool, service and memory. No process, socket or real simulator is involved.
private final class World: SimulatorOptimizationTool, OptimizationCoordinating, @unchecked Sendable {
    let instanceId: String
    let catalogValue: OptimizationCatalog
    var boot = "Booted"
    var runtime = "iOS 26.5"
    var disabled: Set<String> = []
    var always: Set<String> = []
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
    var reconcileRefusal: OptimizationRefusal?
    var pressure = MemoryPressureState.normal
    var log: [String] = []

    init(instanceId: String = "opt-me", version: String = "0.16.0") {
        self.instanceId = instanceId
        catalogValue = OptimizationCatalog(providerVersion: version, categories: [
            OptimizationCategory(id: "widgets", name: "Widgets", downside: "no widgets", approxMemoryMB: 10, labels: ["com.apple.w1", "com.apple.w2"]),
            OptimizationCategory(id: "store", name: "Store", downside: "no push", approxMemoryMB: 5, labels: ["com.apple.s1"]),
        ], alwaysEnabled: ["com.apple.always"])
    }

    func catalog() async -> Result<OptimizationCatalog, OptimizationToolProblem> { .success(catalogValue) }
    func observe(udid: String, booted: Bool, catalog: OptimizationCatalog) async -> Result<OptimizationObservation, OptimizationToolProblem> {
        observeProblem.map { .failure($0) } ?? .success(OptimizationObservation(disabled: disabled, disabledAlwaysEnabled: always, booted: booted))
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
    func reconcile(_ hold: OptimizationHold) async -> Result<Void, OptimizationRefusal> {
        if let e = reconcileRefusal { return .failure(e) }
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
            devices: [SimulatorDevice(udid: udid, name: "iPhone", state: DeviceState(rawValue: boot), availability: .available,
                                      runtimeIdentifier: "rt", deviceTypeIdentifier: nil, lastUsedAt: nil, reportedDataSizeBytes: nil)],
            issues: [], isPartial: false, source: "fixture", collectedAt: SystemClock().now())
    }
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
            measure: { _, _ in SimulatorMemoryReading(systemBytes: UInt64(2000 - 400 * w.disabled.count) << 20, appBytes: 0, processCount: 9,
                                                      secondsSinceBoot: 60, complete: true) },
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
        XCTAssertEqual(record()?.baseline, ["com.apple.s1"])
        let st = try await s.status(udid: udid).get()
        XCTAssertEqual(st.state, .optimized)
        XCTAssertTrue(st.restorable)

        // Another profile keeps the first baseline.
        _ = try await optimize(s, .balanced)
        XCTAssertEqual(record()?.baseline, ["com.apple.s1"])
        XCTAssertEqual(world.disabled, ["com.apple.w1", "com.apple.w2"])

        let back = try await s.restorePreview(udid: udid).get()
        XCTAssertTrue(back.previousStateRecorded)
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
        assertRefused(await service(World(version: "0.18.1")).preview(udid: udid, profile: .maximum), .providerRestoreOnly)
        assertRefused(await s.preview(udid: udid, profile: .maximum, keeping: ["nope"]), .unknownCategory)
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
        later.reconcileRefusal = OptimizationRefusal(.deviceInUse)
        assertRefused(await l.recover(udid: udid), .deviceInUse)
        XCTAssertEqual(record()?.state, .applying)
        later.reconcileRefusal = nil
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
        assertRefused(await s.preview(udid: udid, profile: .maximum), .journalUnreadable)
        let standard = try await s.restorePreview(udid: udid).get()
        XCTAssertFalse(standard.previousStateRecorded)
        XCTAssertEqual(standard.target, [])
        _ = try await s.execute(standard).get()
        XCTAssertEqual(journal.load(udid), .none)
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
