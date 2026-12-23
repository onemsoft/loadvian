#if LOADVIAN_CLEANUP_EXECUTION
import Darwin
import Foundation
import HostIntelKit
import IPCKit
import PolicyKit
import SRMCore
@testable import SRMCLI
import SRMDaemon
@testable import StorageKit
import XCTest

/// M10: `loadvian cleanup` end to end — scan, plan, approval, isolated service, real deletion in a disposable marked home,
/// record, recovery. Only the process list and the typed code are simulated.
final class CleanupCommandTests: XCTestCase {
    static let source = "/Users/someone/App/App.xcodeproj"
    static let dd = "App-" + DerivedDataAttributor.xcodeHash(ofPath: source)

    /// The live adapter without the host's process list, which a developer's own Xcode would influence.
    final class System: CleanupSystem, @unchecked Sendable {
        let live: LiveCleanupSystem
        let root: String
        var busy: String?
        /// Free space readings to give instead of the real ones, in order.
        var space: [VolumeSpace?] = []
        init(_ live: LiveCleanupSystem, root: String) { self.live = live; self.root = root }

        var remover: BuildProductsRemover {
            BuildProductsRemover(rootPath: root, busy: { [self] in busy }, openUse: { _ in .none })
        }
        func observeDerivedData(_ d: String) -> Result<CleanupIdentity, CleanupPathProblem> { live.observeDerivedData(d) }
        func stageToTrash(_ d: String, approved: CleanupIdentity, token: String) -> DerivedDataStagingResult { live.stageToTrash(d, approved: approved, token: token) }
        func reconcileDerivedData(_ d: String, recorded: CleanupIdentityRecord, token: String) -> DerivedDataReconcileResult { .unknown("x") }
        func lookupSimulator(_ udid: String) async -> DeviceLookup { .unknown }
        func observeBuildProducts(_ d: String) async -> Result<CleanupIdentity, CleanupPathProblem> { await live.observeBuildProducts(d) }
        func observeLeftover(_ id: String, original: OriginalBuild) -> Result<CleanupIdentity, CleanupPathProblem> {
            live.observeLeftover(id, original: original)
        }
        func removeBuildProducts(_ d: String, approved: CleanupIdentity, token: String, original: OriginalBuild?, commit: () -> Bool,
                                 isCancelled: () -> Bool) -> BuildRemovalResult {
            if case .buildLeftover = approved {
                guard let original else { return .refused("identity_changed") }
                return remover.finishRemoving(token: token, approved: approved, original: original, commit: commit, isCancelled: isCancelled)
            }
            return remover.remove(directory: d, approved: approved, token: token, commit: commit, isCancelled: isCancelled)
        }
        func reconcileBuildProducts(_ d: String, recorded: CleanupIdentityRecord, project: FileIdentity?, token: String, committed: Bool) -> BuildReconcileResult {
            live.reconcileBuildProducts(d, recorded: recorded, project: project, token: token, committed: committed)
        }
        func freeSpace() -> VolumeSpace? { space.isEmpty ? live.freeSpace() : space.removeFirst() }
        func activity(at t: MeasurementTimestamp) -> ActivityObservation {
            ActivityObservation(observedAt: t, xcodeRunning: busy != nil, xcodebuildRunning: false, xctestRunning: false, simulatorAppRunning: false,
                                bootedDeviceCount: 0, source: "fixture")
        }
        func pressure() -> MemoryPressureState { .normal }
        func now() -> MeasurementTimestamp { live.now() }
    }

    struct NoJournal: CleanupJournal {
        let inner: FileCleanupJournal
        let fail: @Sendable (CleanupJournalRecord) -> Bool
        func save(_ r: CleanupJournalRecord) throws { if fail(r) { throw CocoaError(.fileWriteNoPermission) }; try inner.save(r) }
        func load(_ id: String) -> CleanupJournalRecord? { inner.load(id) }
        func all() -> (records: [CleanupJournalRecord], unreadable: Int) { inner.all() }
    }

    let fm = FileManager.default
    var home = ""
    var server: DaemonServer?
    var system: System!
    var build: String { home + "/Library/Developer/Xcode/DerivedData/" + Self.dd + "/Build" }
    var journal: FileCleanupJournal { FileCleanupJournal(homeDirectory: home) }

    override func setUpWithError() throws {
        ScanAdmission.isolateForUnitTests()
        let r = realpath(NSTemporaryDirectory(), nil)!
        home = String(cString: r) + "/m10-\(UUID().uuidString.prefix(8))"
        free(r)
        try makeBuild()
        fm.createFile(atPath: home + "/" + CleanupTestHome.markerName, contents: Data())
        let live = LiveCleanupSystem(testHome: try CleanupTestHome(home), toolchain: { BuildToolchain(version: "27.3", build: "27C47") })
        system = System(live, root: home + "/Library/Developer/Xcode/DerivedData")
        try startDaemon()
    }

    override func tearDown() {
        server?.stop()
        guard home.contains("/m10-") else { return }
        if let e = fm.enumerator(atPath: home) { for case let f as String in e { lchflags(home + "/" + f, 0) } }
        try? fm.removeItem(atPath: home)
    }

    /// Older than the protection for recently changed items.
    func makeBuild() throws {
        for (f, n) in [("Products/Debug/App.app/App", 3_000_000), ("Intermediates.noindex/App.build/a.o", 500_000)] {
            let p = build + "/" + f
            try fm.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try Data(repeating: 0x41, count: n).write(to: URL(fileURLWithPath: p))
        }
        try fm.createDirectory(atPath: build + "/Intermediates.noindex/XCBuildData", withIntermediateDirectories: true)
        let p = try Process.run(URL(fileURLWithPath: "/usr/bin/sqlite3"), arguments: [build + "/Intermediates.noindex/XCBuildData/build.db", "CREATE TABLE t(x);"])
        p.waitUntilExit()
        let info = try PropertyListSerialization.data(fromPropertyList: ["WorkspacePath": Self.source], format: .xml, options: 0)
        try info.write(to: URL(fileURLWithPath: (build as NSString).deletingLastPathComponent + "/info.plist"))
        try age()
    }

    func age() throws {
        let old = Date(timeIntervalSinceNow: -5 * 86_400)
        let project = (build as NSString).deletingLastPathComponent
        for f in try fm.subpathsOfDirectory(atPath: project) + [""] {
            try fm.setAttributes([.modificationDate: old], ofItemAtPath: project + "/" + f)
        }
    }

    func startDaemon() throws {
        // One test process stands for many CLI runs, each with its own connection.
        let limits = IPCLimits(peerConnectRatePerSecond: 200, peerConnectBurst: 400)
        let s = DaemonServer(configuration: DaemonConfiguration(stateDirectory: home + "/state", runtimeDirectory: home + "/run", namespaceKind: .test,
                                                                fixture: nil, ipcLimits: limits, tickIntervalMilliseconds: 20),
                             trustedSurface: TrustedSurfacePolicy(check: { _ in .refused("x") }, cleanup: { _ in .trusted(.cli) }))
        try s.start()
        server = s
    }

    func context(_ journal: (any CleanupJournal)? = nil, instance: String = "cli-1") throws -> CleanupCLI.Context {
        let test = try CleanupTestHome(home)
        let probe = home
        let storage = StorageEnvironment(
            resolver: StorageRootResolver(homeDirectory: home), volume: { DarwinVolumeCapacityProbe().volume(path: probe, label: "~", at: $0) },
            runtimeImages: { .success([]) }, pressure: { .normal },
            activity: { [system] in system!.activity(at: $0) })
        let (s, d) = test.scope(storage, CLIDependencies.live())
        let c = DaemonCleanupCoordination(socketPath: test.socketPath, surface: .cli, appInstanceID: instance)
        return CleanupCLI.Context(system: system, coordination: c, isolated: { await c.isIsolated() }, journal: journal ?? self.journal,
                                  storage: s, deps: d, testHome: test)
    }

    func cli(_ words: [String], _ c: CleanupCLI.Context? = nil, confirm: (String) -> Bool = { _ in true }) async throws -> (ExitCode, [String: Any], String?) {
        let c = try c ?? context()
        let out = await CleanupCLI.run(["cleanup"] + words + ["--json"], c.deps, context: c, confirm: confirm)
        let j = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(out.stdout.utf8)) as? [String: Any], out.stderr)
        return (out.exitCode, j["data"] as? [String: Any] ?? ((j["errors"] as? [[String: Any]])?.first?["context"] as? [String: Any]) ?? [:], ((j["errors"] as? [[String: Any]])?.first)?["code"] as? String)
    }

    func holds() async throws -> [CleanupReservation] {
        let ledger = try await context().coordination.ledger()
        return try XCTUnwrap(ledger).operations
    }

    // MARK: The whole path

    func testPlanApproveCleanVerify() async throws {
        let (_, plan, _) = try await cli(["plan"])
        let items = try XCTUnwrap(plan["items"] as? [[String: Any]])
        let output = try XCTUnwrap(items.first { $0["scope"] as? String == "build_output" })
        XCTAssertEqual(output["assessment"] as? String, "potentially_eligible", "\(output)")
        XCTAssertEqual(output["loadvianCanRun"] as? Bool, true)
        XCTAssertEqual(items.first { $0["scope"] as? String == "project" }?["loadvianCanRun"] as? Bool, false, "only a recommendation")

        let (_, preview, _) = try await cli(["preview", Self.dd])
        XCTAssertNil(preview["problem"])
        XCTAssertTrue(fm.fileExists(atPath: build), "planning changes nothing")

        // Not confirmed: nothing happens.
        let refused = try await cli(["run", Self.dd], confirm: { _ in false })
        XCTAssertNotEqual(refused.0, .success)
        XCTAssertTrue(fm.fileExists(atPath: build))

        var shown = ""
        let (code, data, _) = try await cli(["run", Self.dd], confirm: { shown = $0; return true })
        XCTAssertEqual(code, .success)
        XCTAssertTrue(shown.contains("cannot be undone") && shown.contains(Self.dd), shown)
        let result = try XCTUnwrap(data["result"] as? [String: Any])
        XCTAssertEqual(result["outcome"] as? String, "deleted")
        XCTAssertGreaterThanOrEqual((result["removal"] as? [String: Any])?["logicalBytes"] as? Int ?? 0, 3_500_000)
        XCTAssertNotNil(result["freeBytesBefore"])
        XCTAssertNotNil(result["freeBytesAfter"], "measured, not derived from the estimate")
        XCTAssertFalse(fm.fileExists(atPath: build))
        let open = try await holds()
        XCTAssertEqual(open.count, 0)

        let id = try XCTUnwrap(result["operationID"] as? String)
        let verified = try await cli(["verify", id])
        XCTAssertEqual(verified.0, .success)
        XCTAssertEqual((verified.1["disk"] as? [String: Any])?["folder"] as? String, "absent")
        try makeBuild()
        let rebuilt = try await cli(["verify", id])
        XCTAssertEqual((rebuilt.1["disk"] as? [String: Any])?["folder"] as? String, "rebuilt")
        XCTAssertEqual(rebuilt.0, .success)
        let history = try await cli(["history"])
        XCTAssertEqual((history.1["operations"] as? [[String: Any]])?.count, 1)
    }

    func testAChangeWhileTheUserReadsTheConfirmationRefuses() async throws {
        let r = try await cli(["run", Self.dd], confirm: { _ in
            FileManager.default.createFile(atPath: self.build + "/Products/new", contents: Data("x".utf8))
            return true
        })
        XCTAssertEqual(r.2, "changed_since_review")
        XCTAssertTrue(fm.fileExists(atPath: build + "/Products/new"))
        XCTAssertTrue(journal.all().records.isEmpty)
    }

    func testActiveBuildBlocks() async throws {
        system.busy = "active_build_or_test"
        let r = try await cli(["run", Self.dd])
        XCTAssertEqual(r.2, "not_eligible")
        // It starts after the confirmation.
        system.busy = nil
        let late = try await cli(["run", Self.dd], confirm: { _ in self.system.busy = "active_build_or_test"; return true })
        XCTAssertEqual((late.1["result"] as? [String: Any])?["outcome"] as? String, "refused")
        XCTAssertTrue(fm.fileExists(atPath: build))
    }

    /// D-247: `launchd` can never be read, so counting every unreadable process made the answer always unknown.
    func testOnlyProcessesOfThisUserMakeTheActivityUnknown() {
        struct Probe: ProcessProbe {
            let unreadable: ProcessOwner
            var currentUID: UInt32 { 501 }
            func listPIDs() -> Result<[Int32], ProbeFailure> { .success([1]) }
            func read(pid: Int32) -> ProcessReadResult { .denied }
            func owner(pid: Int32) -> ProcessOwner { unreadable }
            func launchdSimUDIDs(pid: Int32) -> Result<[String], ProbeFailure> { .success([]) }
            func bundleIdentifier(appPath: String) -> String? { nil }
        }
        let t = system.now()
        XCTAssertEqual(ActivitySampler.observe(probe: Probe(unreadable: .user(0)), at: t).xcodebuildRunning, false)
        XCTAssertEqual(ActivitySampler.observe(probe: Probe(unreadable: .gone), at: t).xcodebuildRunning, false)
        XCTAssertNil(ActivitySampler.observe(probe: Probe(unreadable: .user(501)), at: t).xcodebuildRunning)
        XCTAssertNil(ActivitySampler.observe(probe: Probe(unreadable: .unknown), at: t).xcodebuildRunning)
    }

    // MARK: Gate and authority

    func testWithoutATestHomeNothingRuns() async throws {
        var c = try context()
        c.testHome = nil
        for w in [["run", Self.dd], ["recover"], ["finish", "x"], ["acknowledge", "x"]] {
            let r = try await cli(w, c, confirm: { _ in XCTFail("asked"); return true })
            XCTAssertEqual(r.2, "production_execution_locked")
        }
        // The live adapter refuses on its own as well.
        let id = try await system.observeBuildProducts(Self.dd).get()
        XCTAssertEqual(LiveCleanupSystem().removeBuildProducts(Self.dd, approved: id, token: "t", original: nil, commit: { true }, isCancelled: { false }),
                       .refused("production_execution_locked"))
        XCTAssertNil(CleanupFeatureGate.testHome(environment: ["LOADVIAN_DEV_CLEANUP_EXECUTION": "1"], demo: false))
        let both = ["LOADVIAN_DEV_CLEANUP_EXECUTION": "1", "LOADVIAN_DEV_CLEANUP_HOME": home]
        XCTAssertNotNil(CleanupFeatureGate.testHome(environment: both, demo: false))
        XCTAssertNil(CleanupFeatureGate.testHome(environment: both, demo: true))
        XCTAssertTrue(fm.fileExists(atPath: build))
    }

    func testAServiceThatDoesNotTrustTheCallerRefuses() async throws {
        server?.stop()
        let s = DaemonServer(configuration: DaemonConfiguration(stateDirectory: home + "/state", runtimeDirectory: home + "/run", namespaceKind: .test,
                                                                fixture: nil, tickIntervalMilliseconds: 20), trustedSurface: .refuseAll)
        try s.start()
        server = s
        let r = try await cli(["run", Self.dd])
        XCTAssertNotEqual(r.0, .success)
        XCTAssertTrue(fm.fileExists(atPath: build))
        server?.stop()
        server = nil
        let none = try await cli(["run", Self.dd])
        XCTAssertNotEqual(none.0, .success, "no service, no cleanup")
        XCTAssertTrue(fm.fileExists(atPath: build))
    }

    // MARK: Failures and recovery

    func testWithoutADurableRecordNothingIsDeleted() async throws {
        for phase in [CleanupJournalRecord.Phase.prepared, .removing] {
            let r = try await cli(["run", Self.dd], context(NoJournal(inner: journal) { $0.phase == phase }))
            let result = r.1["result"] as? [String: Any]
            XCTAssertEqual(result?["outcome"] as? String, "refused", phase.rawValue)
            XCTAssertEqual(result?["errorCode"] as? String, "journal_failed")
            XCTAssertTrue(fm.fileExists(atPath: build + "/Products/Debug/App.app/App"))
            let open = try await holds()
            XCTAssertEqual(open.count, 0)
            try age()   // putting it back counts as a recent change of the project folder
        }
        let r = try await cli(["run", Self.dd], context(NoJournal(inner: journal) { $0.phase == .finished }))
        XCTAssertEqual(r.0, .partial, "deleted, but the result could not be recorded: \(r)")
        XCTAssertEqual((r.1["result"] as? [String: Any])?["recordSaved"] as? Bool, false)
        // Recovery completes the record from the disk.
        let rec = try await cli(["recover"])
        XCTAssertEqual(rec.0, .success)
        let settled = try XCTUnwrap(journal.all().records.first { $0.result?.outcome == .deleted })
        XCTAssertEqual(settled.result?.errorCode, "interrupted")
        XCTAssertNil(settled.result?.removal, "counts stay unknown")
    }

    /// TD-M7B-02: a report the service could not store is kept and sent again; only a definitive answer ends it.
    func testAReportTheServiceCouldNotStoreIsKept() {
        XCTAssertEqual(DaemonCleanupCoordination.ack(IPCErrorBody(code: .persistenceFailure)), .unreachable)
        XCTAssertEqual(DaemonCleanupCoordination.ack(IPCErrorBody(code: .storeUnavailable)), .unreachable)
        XCTAssertEqual(DaemonCleanupCoordination.ack(IPCErrorBody(code: .cleanupReservationNotFound)), .alreadyResolved)
        XCTAssertEqual(DaemonCleanupCoordination.ack(IPCErrorBody(code: .cleanupOwnerMismatch)), .refused(.cleanupOwnerMismatch))
    }

    func testPartialRemovalIsReportedAndFinishedWithANewApproval() async throws {
        XCTAssertEqual(chflags(build + "/Products/Debug/App.app/App", UInt32(UF_IMMUTABLE)), 0)
        let r = try await cli(["run", Self.dd])
        XCTAssertEqual(r.0, .partial)
        let result = try XCTUnwrap(r.1["result"] as? [String: Any])
        XCTAssertEqual(result["outcome"] as? String, "partially_deleted")
        let id = try XCTUnwrap(result["operationID"] as? String)
        let v = try await cli(["verify", id])
        XCTAssertEqual((v.1["disk"] as? [String: Any])?["leftover"] as? Bool, true)
        XCTAssertEqual(v.0, .success, "the record says so")
        let open = try await holds()
        XCTAssertEqual(open.count, 0, "the rest is in nobody's way")

        let rest = home + "/Library/Developer/Xcode/DerivedData/.loadvian-cleanup/\(id).removing/Build"
        XCTAssertEqual(chflags(rest + "/Products/Debug/App.app/App", 0), 0)
        _ = try await cli(["finish", id], confirm: { _ in false })
        XCTAssertTrue(fm.fileExists(atPath: rest))
        let done = try await cli(["finish", id])
        XCTAssertEqual((done.1["result"] as? [String: Any])?["outcome"] as? String, "deleted")
        XCTAssertFalse(fm.fileExists(atPath: rest))
        let after = try await cli(["verify", id])
        XCTAssertEqual(after.0, .success)
        let again = try await cli(["finish", id])
        XCTAssertEqual(again.2, "nothing_left")
    }

    /// The process dies after the point of no return, and the service restarts as well.
    func testACrashDuringTheDeletionIsSettledFromTheRecordAndTheDisk() async throws {
        let c = try context(instance: "cli-dead")
        let identity = try await system.observeBuildProducts(Self.dd).get()
        let hold = try await c.coordination.reserve(.deleteBuildProducts, target: Self.dd, planID: "p").get()
        let ids = try XCTUnwrap(identity.fileIdentities)
        _ = try await c.coordination.begin(hold, identity: CleanupIdentityRecord(ids)).get()
        var record = CleanupJournalRecord(id: hold.id, operation: .deleteBuildProducts, target: .buildProducts(directory: Self.dd), directory: Self.dd,
                                          label: "App", location: "~/x", planID: "p", approvalID: "a", surface: .terminalConfirmation,
                                          identity: identity, startedAt: Date())
        record.phase = .removing
        try journal.save(record)
        let staging = home + "/Library/Developer/Xcode/DerivedData/.loadvian-cleanup"
        try fm.createDirectory(atPath: staging, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.createDirectory(atPath: staging + "/\(hold.id).removing", withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.moveItem(atPath: build, toPath: staging + "/\(hold.id).removing/Build")
        try fm.removeItem(atPath: staging + "/\(hold.id).removing/Build/Products")
        server?.stop()
        try startDaemon()
        let blocked = try await holds()
        XCTAssertEqual(blocked.map(\.state), [.uncertain], "held across the restart")

        // Another instance of a living process may not settle it; the owner (same process here) may.
        let other = try await cli(["recover"], context(instance: "cli-2"))
        XCTAssertEqual(other.0, .partial)
        XCTAssertEqual((other.1["open"] as? [[String: Any]])?.first?["reason"] as? String, "owner_active")
        let mine = try await cli(["recover"], context(instance: "cli-dead"))
        XCTAssertEqual(mine.0, .success)
        let open = try await holds()
        XCTAssertEqual(open.count, 0)
        let settled = try XCTUnwrap(journal.load(hold.id))
        XCTAssertEqual(settled.result?.outcome, .partiallyDeleted)
        XCTAssertNil(settled.result?.removal)
        XCTAssertTrue(settled.hasLeftover)
        XCTAssertTrue(fm.fileExists(atPath: staging + "/\(hold.id).removing"), "recovery never deletes")
    }

    // MARK: M10-R1

    /// A removal that left one file; its operation id.
    func interruptedRemoval() async throws -> String {
        XCTAssertEqual(chflags(build + "/Products/Debug/App.app/App", UInt32(UF_IMMUTABLE)), 0)
        let r = try await cli(["run", Self.dd])
        let id = try XCTUnwrap((r.1["result"] as? [String: Any])?["operationID"] as? String, "\(r)")
        XCTAssertEqual(chflags(rest(id) + "/Build/Products/Debug/App.app/App", 0), 0)
        XCTAssertEqual(journal.load(id)?.hasLeftover, true)
        return id
    }

    func rest(_ id: String) -> String { home + "/Library/Developer/Xcode/DerivedData/.loadvian-cleanup/\(id).removing" }

    /// Every record after the first `count` ones is lost, as when the process ends there.
    final class DyingJournal: CleanupJournal, @unchecked Sendable {
        let inner: FileCleanupJournal
        var count: Int
        init(_ inner: FileCleanupJournal, after count: Int) { self.inner = inner; self.count = count }
        func save(_ r: CleanupJournalRecord) throws {
            guard count > 0 else { throw CocoaError(.fileWriteUnknown) }
            count -= 1
            try inner.save(r)
        }
        func load(_ id: String) -> CleanupJournalRecord? { inner.load(id) }
        func all() -> (records: [CleanupJournalRecord], unreadable: Int) { inner.all() }
    }

    /// The four records of a finish: prepared, removing, the first operation without a leftover, finished.
    func testFinishEndsInTheRightStateWhereverItsRecordsStop() async throws {
        for saved in 0...4 {
            let first = try await interruptedRemoval()
            _ = try await cli(["finish", first], context(DyingJournal(journal, after: saved)))
            let deleted = saved >= 2
            XCTAssertEqual(fm.fileExists(atPath: rest(first)), !deleted, "\(saved)")
            for round in 1...2 {
                let before = try fm.subpathsOfDirectory(atPath: system.root).sorted()
                let r = try await cli(["recover"])
                XCTAssertEqual(r.0, .success, "\(saved) \(round) \(r)")
                XCTAssertEqual(try fm.subpathsOfDirectory(atPath: system.root).sorted(), before, "recovery deletes nothing")
                XCTAssertEqual(journal.load(first)?.hasLeftover, !deleted, "\(saved) \(round)")
                XCTAssertFalse(journal.all().records.contains { $0.phase != .finished }, "\(saved) \(round)")
                let v = try await cli(["verify", first])
                XCTAssertEqual(v.0, .success, "\(saved) \(round) \(v)")
            }
            let again = try await cli(["finish", first])
            if deleted { XCTAssertEqual(again.2, "nothing_left") } else { XCTAssertEqual(again.0, .success, "\(saved) \(again)") }
            let open = try await holds()
            XCTAssertEqual(open.count, 0)
            try makeBuild()
        }
    }

    func testFinishRefusesAnotherFolderWithTheName() async throws {
        let id = try await interruptedRemoval()
        try fm.moveItem(atPath: rest(id) + "/Build", toPath: home + "/kept")
        try fm.createDirectory(atPath: rest(id) + "/Build/precious", withIntermediateDirectories: true)
        let r = try await cli(["finish", id], confirm: { _ in XCTFail("asked"); return true })
        XCTAssertEqual(r.2, "identity_changed")
        let v = try await cli(["verify", id])
        XCTAssertEqual((v.1["disk"] as? [String: Any])?["consistent"] as? Bool, false)

        // Exchanged while the user reads the confirmation.
        try fm.moveItem(atPath: rest(id) + "/Build", toPath: home + "/other")
        try fm.moveItem(atPath: home + "/kept", toPath: rest(id) + "/Build")
        let (home, rest) = (home, rest(id))
        let late = try await cli(["finish", id], confirm: { _ in
            try? FileManager.default.moveItem(atPath: rest + "/Build", toPath: home + "/kept")
            try? FileManager.default.moveItem(atPath: home + "/other", toPath: rest + "/Build")
            return true
        })
        XCTAssertNotEqual(late.0, .success)
        XCTAssertTrue(fm.fileExists(atPath: rest + "/Build/precious"))
        XCTAssertTrue(fm.fileExists(atPath: home + "/kept/Products/Debug/App.app/App"))
        XCTAssertEqual(journal.load(id)?.hasLeftover, true, "still recorded")
    }

    /// Interrupted after the move; meanwhile another project folder got the name.
    func testRecoveryKeepsTheHoldWhenTheProjectFolderIsAnotherOne() async throws {
        let c = try context()
        let identity = try await system.observeBuildProducts(Self.dd).get()
        let hold = try await c.coordination.reserve(.deleteBuildProducts, target: Self.dd, planID: "p").get()
        _ = try await c.coordination.begin(hold, identity: CleanupIdentityRecord(try XCTUnwrap(identity.fileIdentities))).get()
        try journal.save(CleanupJournalRecord(id: hold.id, operation: .deleteBuildProducts, target: .buildProducts(directory: Self.dd), directory: Self.dd,
                                              label: "App", location: "~/x", planID: "p", approvalID: "a", surface: .terminalConfirmation,
                                              identity: identity, startedAt: Date()))
        let staged = system.root + "/.loadvian-cleanup/\(hold.id)"
        try fm.createDirectory(atPath: staged, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        XCTAssertEqual(chmod(system.root + "/.loadvian-cleanup", 0o700), 0)
        try fm.moveItem(atPath: build, toPath: staged + "/Build")
        let project = system.root + "/" + Self.dd
        try fm.moveItem(atPath: project, toPath: home + "/original")
        try fm.createDirectory(atPath: project, withIntermediateDirectories: true)
        server?.stop()
        try startDaemon()
        for _ in 1...2 {
            let r = try await cli(["recover"])
            XCTAssertEqual(r.0, .partial)
            XCTAssertEqual((r.1["open"] as? [[String: Any]])?.first?["reason"] as? String, "project_changed")
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: project), [])
            XCTAssertTrue(fm.fileExists(atPath: staged + "/Build/Products/Debug/App.app/App"))
            let open = try await holds()
            XCTAssertEqual(open.count, 1, "still protected")
        }
        try fm.removeItem(atPath: project)
        try fm.moveItem(atPath: home + "/original", toPath: project)
        let r = try await cli(["recover"])
        XCTAssertEqual(r.0, .success)
        XCTAssertTrue(fm.fileExists(atPath: build + "/Products/Debug/App.app/App"))
        let open = try await holds()
        XCTAssertEqual(open.count, 0)
    }

    func testNoGainIsReportedWhenTheVolumeIsNotTheSame() async throws {
        let real = try XCTUnwrap(system.freeSpace())
        let identity = try await system.observeBuildProducts(Self.dd).get()
        XCTAssertEqual(real.folder, identity.fileIdentities?.root, "measured where the folder is")
        var other = real
        other.volume = UUID()
        other.availableBytes += 1_000_000_000
        for after in [other, nil, try XCTUnwrap(VolumeSpace.read("/"))] {
            system.space = [real, after]
            let r = try await cli(["run", Self.dd])
            let result = try XCTUnwrap(r.1["result"] as? [String: Any])
            XCTAssertEqual(result["outcome"] as? String, "deleted")
            XCTAssertNil(result["freeBytesBefore"])
            XCTAssertNil(result["freeBytesAfter"])
            let history = try await cli(["history"])
            XCTAssertNil((history.1["operations"] as? [[String: Any]])?.first?["observedFreeDelta"])
            try makeBuild()
        }
    }

    func testAProjectAndItsBuildOutputAreNeverBothRun() async throws {
        let c = try context()
        let scan = await SRMCommandLine.collectStorage(c.storage, c.deps, detailed: true, categories: DerivedDataLayout.categories, budget: .standard, interactive: false)
        let review = CleanupReviewBuilder.review(scan.inventory, context: CleanupReviewContext(leasedDevices: nil, managedDevices: nil, runningWorkloads: 0))
        let both = review.candidates.filter { $0.target.projectDirectory == Self.dd }.sorted { ($0.operation == .deleteBuildProducts ? 0 : 1) < ($1.operation == .deleteBuildProducts ? 0 : 1) }
        XCTAssertEqual(both.count, 2)
        let book = CleanupApprovalBook(clock: c.deps.clock)
        var work: [CleanupWorkItem] = []
        for b in both {
            let id = try await system.observe(b.target, journal: journal).get()
            work.append(CleanupWorkItem(candidate: b, approval: try book.grant(b, planID: review.planID, reviewed: id, identity: id, surface: .terminalConfirmation)))
        }
        let r = await CleanupExecutor(system: system, coordination: c.coordination, approvals: book, journal: journal)
            .run(work, planID: review.planID) { CleanupRunConditions(gateEnabled: true, demo: false, pinned: [], isolatedNamespace: true) }
        XCTAssertEqual(r.results.map(\.outcome), [.deleted, .refused])
        XCTAssertEqual(r.results.last?.errorCode, "overlapping_target")
        XCTAssertTrue(fm.fileExists(atPath: (build as NSString).deletingLastPathComponent))
    }
}
#endif
