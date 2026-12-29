#if LOADVIAN_CLEANUP_DEVELOPMENT
import Darwin
import Foundation
import HostIntelKit
import IPCKit
import LeaseKit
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
        var stuck = false
        var approvedUse: ProjectActivity?
        var directory = CleanupCommandTests.dd
        /// After every check of the executor, before the remover starts.
        var beforeRemoval: (() -> Void)?
        /// Free space readings to give instead of the real ones, in order.
        var space: [VolumeSpace?] = []
        init(_ live: LiveCleanupSystem, root: String) {
            var live = live
            live.pressureOverride = .normal
            self.live = live
            self.root = root
        }

        var remover: BuildProductsRemover {
            var r = BuildProductsRemover(rootPath: root, busy: { [self] in live.busyCode(activity(at: now()), directory, approved: approvedUse) },
                                         openUse: { _ in .none })
            // The folder of the app's executable becomes read-only, so that the deletion of this one file fails.
            if stuck { r.beforeEntry = { if $0 == "Products/Debug/App.app/App" { fchmod($1, 0o555) } } }
            return r
        }
        func observeDerivedData(_ d: String) -> Result<CleanupIdentity, CleanupPathProblem> { live.observeDerivedData(d) }
        func stageToTrash(_ d: String, approved: CleanupIdentity, token: String) -> DerivedDataStagingResult { live.stageToTrash(d, approved: approved, token: token) }
        func reconcileDerivedData(_ d: String, recorded: CleanupIdentityRecord, token: String) -> DerivedDataReconcileResult { .unknown("x") }
        func lookupSimulator(_ udid: String) async -> DeviceLookup { .unknown }
        func observeBuildProducts(_ d: String) async -> Result<CleanupIdentity, CleanupPathProblem> { await live.observeBuildProducts(d) }
        func projectActivity(_ d: String) async -> ProjectActivity? { await live.projectActivity(d) }
        func observeLeftover(_ id: String, original: OriginalBuild) -> Result<CleanupIdentity, CleanupPathProblem> {
            live.observeLeftover(id, original: original)
        }
        func removeBuildProducts(_ d: String, approved: CleanupIdentity, project: ProjectActivity?, token: String, original: OriginalBuild?,
                                 saveManifest: (Data) -> Bool, commit: () -> Bool, isCancelled: () -> Bool) -> BuildRemovalResult {
            if case .buildLeftover = approved {
                guard let original else { return .refused("identity_changed") }
                return remover.finishRemoving(token: token, approved: approved, original: original, commit: commit, isCancelled: isCancelled)
            }
            (approvedUse, directory) = (project, d)
            beforeRemoval?()
            return remover.remove(directory: d, approved: approved, token: token, saveManifest: saveManifest, commit: commit, isCancelled: isCancelled)
        }
        func reconcileBuildProducts(_ d: String, recorded: CleanupIdentityRecord, project: FileIdentity?, token: String, committed: Bool) -> BuildReconcileResult {
            live.reconcileBuildProducts(d, recorded: recorded, project: project, token: token, committed: committed)
        }
        func observePackageCache(_ t: PackageTool) async -> Result<CleanupIdentity, CleanupPathProblem> { await live.observePackageCache(t) }
        func cleanPackageCache(_ t: PackageTool, approved: CleanupIdentity, commit: (String) -> Bool) async -> PackageCacheCleanResult {
            beforeRemoval?()
            return await live.cleanPackageCache(t, approved: approved, commit: commit)
        }
        func reconcilePackageCache(_ t: PackageTool, recorded: CleanupIdentity, folder: String?) -> PackageCacheReconcileResult { live.reconcilePackageCache(t, recorded: recorded, folder: folder) }
        func freeSpace() -> VolumeSpace? { space.isEmpty ? live.freeSpace() : space.removeFirst() }
        func activity(at t: MeasurementTimestamp) -> ActivityObservation {
            ActivityObservation(observedAt: t, xcodeRunning: busy != nil, xcodebuildRunning: false, xctestRunning: false, simulatorAppRunning: false,
                                bootedDeviceCount: 0, source: "fixture")
        }
        var memory = MemoryPressureState.normal
        func pressure() -> MemoryPressureState { memory }
        func now() -> MeasurementTimestamp { live.now() }
    }

    struct NoJournal: CleanupJournal {
        let inner: FileCleanupJournal
        let fail: @Sendable (CleanupJournalRecord) -> Bool
        func save(_ r: CleanupJournalRecord) throws { if fail(r) { throw CocoaError(.fileWriteNoPermission) }; try inner.save(r) }
        func load(_ id: String) -> CleanupJournalRecord? { inner.load(id) }
        func all() -> (records: [CleanupJournalRecord], unreadable: Int) { inner.all() }
        func saveManifest(_ d: Data, for id: String) throws { try inner.saveManifest(d, for: id) }
        func manifest(_ id: String) -> Data? { inner.manifest(id) }
        func hasRoom(for bytes: Int) -> Bool { inner.hasRoom(for: bytes) }
        func beginUse(create: Bool) -> CleanupJournalLock.Attempt { inner.beginUse(create: create) }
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

    func startDaemon(_ namespace: AuthorityNamespaceKind = .test, released: Bool = false) throws {
        // One test process stands for many CLI runs, each with its own connection.
        let limits = IPCLimits(peerConnectRatePerSecond: 200, peerConnectBurst: 400)
        var cfg = DaemonConfiguration(stateDirectory: home + "/state", runtimeDirectory: home + "/run", namespaceKind: namespace,
                                      fixture: nil, ipcLimits: limits, tickIntervalMilliseconds: 20)
        cfg.cleanupInDefaultNamespace = released
        let s = DaemonServer(configuration: cfg,
                             trustedSurface: TrustedSurfacePolicy(check: { _ in .refused("x") }, cleanup: { _ in .trusted(.cli) }))
        try s.start()
        server = s
    }

    func context(_ journal: (any CleanupJournal)? = nil, instance: String = "cli-1") throws -> CleanupCLI.Context {
        let test = try CleanupTestHome(home)
        let probe = home
        var storage = StorageEnvironment(
            resolver: StorageRootResolver(homeDirectory: home), volume: { DarwinVolumeCapacityProbe().volume(path: probe, label: "~", at: $0) },
            runtimeImages: { .success([]) }, pressure: { .normal },
            activity: { [system] in system!.activity(at: $0) })
        storage.packageTools = system.live.toolOverrides
        let (s, d) = test.scope(storage, CLIDependencies.live())
        let c = DaemonCleanupCoordination(socketPath: test.socketPath, surface: .cli, appInstanceID: instance)
        return CleanupCLI.Context(system: system, coordination: c, service: { await c.service() }, journal: journal ?? self.journal,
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

    /// D-441: the command and the app read the same list, in which every kind of operation is.
    func testTheHistoryHoldsEveryKindOfOperation() async throws {
        let (_, data, _) = try await cli(["run", Self.dd])
        let own = try XCTUnwrap((data["result"] as? [String: Any])?["operationID"] as? String)
        let records = MaintenanceJournal(home: home), simulators = SimulatorMaintenanceTests.System(.init(devices: [], images: []), ManualClock())
        let plan = MaintenancePlan(operation: .reset(udid: SimulatorMaintenanceTests.udid), device: .init(udid: SimulatorMaintenanceTests.udid, name: "Demo", runtime: "r", deviceType: nil), runtime: nil,
                                   otherDevices: [], otherImages: [], blockers: [], runtimeBlockers: [], reportedBytes: 9, losesAppData: true)
        var reset = MaintenanceRecord(plan, hold: "cln_r", at: Date())
        reset.run.outcome = .deleted
        XCTAssertTrue(records.save(reset))
        var c = try context()
        c.settlers = CleanupSettlers(maintenance: SimulatorMaintenance(system: simulators, coordination: SimulatorMaintenanceTests.Service(), gate: .init(reset: false, runtimeRemoval: false, shutdown: false), journal: records),
                                     artifacts: ArtifactCleanup(guardian: ArtifactGuard(busy: { _ in nil }), coordination: ArtifactCleanupTests.Fake(), journal: ArtifactJournal(home: home), calm: { false }))
        let shown = try await cli(["history"], c)
        let entries = try XCTUnwrap(shown.1["entries"] as? [[String: Any]])
        XCTAssertEqual(entries.compactMap { $0["id"] as? String }, ["cln_r", own])
        XCTAssertEqual(entries.compactMap { $0["result"] as? String }, ["reset", "deleted"])
        XCTAssertEqual((shown.1["operations"] as? [[String: Any]])?.count, 1, "the older field keeps its meaning")
        let app = OperationHistory.read(cleanup: journal, artifacts: ArtifactJournal(home: home), maintenance: records)
        XCTAssertEqual(app.entries.map(\.id), ["cln_r", own])
        XCTAssertEqual(app.entries.map(\.result), ["reset", "deleted"])
        let verified = try await cli(["verify", "cln_r"], c)
        XCTAssertEqual(verified.0, .partial, "a reset cannot be confirmed from outside")
        XCTAssertEqual((verified.1["operation"] as? [String: Any])?["result"] as? String, "reset")
        let known = try await cli(["verify", own], c)
        XCTAssertEqual(known.0, .success)
    }

    func testAChangeWhileTheUserReadsTheConfirmationRefuses() async throws {
        // A new file is a use of the project right now; one with an old date is still a change.
        for (date, code) in [(Date(), "project_active"), (Date(timeIntervalSinceNow: -5 * 86_400), "changed_since_review")] {
            let r = try await cli(["run", Self.dd], confirm: { _ in
                let new = self.build + "/Products/new"
                FileManager.default.createFile(atPath: new, contents: Data("x".utf8))
                for p in [new, self.build + "/Products"] { try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: p) }
                return true
            })
            XCTAssertEqual(r.2, code)
            XCTAssertTrue(fm.fileExists(atPath: build + "/Products/new"))
            XCTAssertTrue(journal.all().records.isEmpty)
            try fm.removeItem(atPath: build + "/Products/new")
            try age()
        }
    }

    // MARK: TD-3103: use of the project after the scan

    var project: String { (build as NSString).deletingLastPathComponent }

    /// Xcode's own date for the project folder; the plist itself keeps an old change time.
    func setLastAccessed(_ d: Date) throws {
        let p = project + "/info.plist"
        try PropertyListSerialization.data(fromPropertyList: ["WorkspacePath": Self.source, "LastAccessedDate": d], format: .xml, options: 0)
            .write(to: URL(fileURLWithPath: p))
        let old = Date(timeIntervalSinceNow: -30 * 86_400)
        for f in [p, project] { try fm.setAttributes([.modificationDate: old], ofItemAtPath: f) }
    }

    /// The build output of a project last used 30 days ago, as a scan of that moment offers it.
    func oldScan() async throws -> (candidate: CleanupCandidate, planID: String) {
        let old = Date(timeIntervalSinceNow: -30 * 86_400)
        for f in try fm.subpathsOfDirectory(atPath: project) { try fm.setAttributes([.modificationDate: old], ofItemAtPath: project + "/" + f) }
        try setLastAccessed(old)
        let c = try context()
        let scan = await SRMCommandLine.collectStorage(c.storage, c.deps, detailed: true, categories: DerivedDataLayout.categories, budget: .standard, interactive: false)
        let review = CleanupReviewBuilder.review(scan.inventory, context: CleanupReviewContext(leasedDevices: nil, managedDevices: nil, runningWorkloads: 0))
        let b = try XCTUnwrap(review.candidates.first { $0.target == .buildProducts(directory: Self.dd) })
        XCTAssertEqual(b.use, .unused)
        XCTAssertTrue(b.isSuggested, "the scan offers it")
        return (b, review.planID)
    }

    /// What a new build leaves behind.
    func newBuildOutput() throws { try Data("new build".utf8).write(to: URL(fileURLWithPath: build + "/Products/Debug/App.app/App")) }

    func assertNewBuildKept(_ step: String) async throws {
        XCTAssertEqual(fm.contents(atPath: build + "/Products/Debug/App.app/App"), Data("new build".utf8), step)
        let open = try await holds()
        XCTAssertEqual(open.count, 0, step)
    }

    /// The defect: a scan of an unused project, a new build after it, then a cleanup with the old scan.
    func testABuildAfterTheScanIsNeverDeletedWithTheOldScan() async throws {
        let (b, planID) = try await oldScan()
        let book = CleanupApprovalBook(clock: try context().deps.clock)
        try newBuildOutput()
        let shown = try await system.evidence(b.target, journal: journal).get()
        XCTAssertEqual(shown.project?.use(at: Date()), .recent, "the sheet shows today's use, not the scan's")
        let r = await system.approve(b, planID: planID, reviewed: shown, book: book, journal: journal, surface: .appConfirmation)
        XCTAssertEqual(r.failure, .projectActive)
        XCTAssertEqual(book.outstandingCount, 0)
        try await assertNewBuildKept("approval")
    }

    /// The same build at every later moment: before the approval, before the run, and after the last check of the executor.
    func testABuildAfterTheReviewStopsEveryLaterStep() async throws {
        for step in ["approval", "run", "removal"] {
            let (b, planID) = try await oldScan()
            let c = try context()
            let book = CleanupApprovalBook(clock: c.deps.clock)
            let shown = try await system.evidence(b.target, journal: journal).get()
            XCTAssertEqual(shown.project?.use(at: Date()), .unused)
            if step == "approval" { try newBuildOutput() }
            let approved = await system.approve(b, planID: planID, reviewed: shown, book: book, journal: journal, surface: .appConfirmation)
            if step == "approval" {
                XCTAssertEqual(approved.failure, .projectActive)
            } else {
                if step == "run" { try newBuildOutput() } else { system.beforeRemoval = { try? self.newBuildOutput() } }
                let report = await CleanupExecutor(system: system, coordination: c.coordination, approvals: book, journal: journal)
                    .run([try approved.get()], planID: planID) { CleanupRunConditions(gateEnabled: true, demo: false, pinned: [], serviceMatches: true) }
                XCTAssertEqual(report.results.map(\.outcome), [.refused], step)
                XCTAssertTrue(report.results.first?.failures.contains(.projectActive) == true, "\(step) \(report.results)")
                system.beforeRemoval = nil
            }
            try await assertNewBuildKept(step)
            try fm.removeItem(atPath: project)
            try makeBuild()
        }
    }

    /// Opening the project changes only Xcode's date. Within the hour it blocks; later it needs a new review.
    func testOpeningTheProjectAfterTheReviewCounts() async throws {
        for (ago, atApproval, atRun) in [(60.0, CleanupApprovalError.projectActive, CleanupPreflightFailure.projectActive),
                                         (7_200.0, .changedSinceReview, .projectUsed)] {
            let (b, planID) = try await oldScan()
            let c = try context()
            let book = CleanupApprovalBook(clock: c.deps.clock)
            let shown = try await system.evidence(b.target, journal: journal).get()
            let work = try await system.approve(b, planID: planID, reviewed: shown, book: book, journal: journal, surface: .appConfirmation).get()
            try setLastAccessed(Date(timeIntervalSinceNow: -ago))
            let late = await system.approve(b, planID: planID, reviewed: shown, book: book, journal: journal, surface: .appConfirmation)
            XCTAssertEqual(late.failure, atApproval)
            let report = await CleanupExecutor(system: system, coordination: c.coordination, approvals: book, journal: journal)
                .run([work], planID: planID) { CleanupRunConditions(gateEnabled: true, demo: false, pinned: [], serviceMatches: true) }
            XCTAssertEqual(report.results.map(\.outcome), [.refused])
            XCTAssertTrue(report.results.first?.failures.contains(atRun) == true, "\(report.results)")
            XCTAssertTrue(fm.fileExists(atPath: build + "/Products/Debug/App.app/App"))
        }
    }

    // MARK: Smart Optimize

    func testGoalPlansPickOnlyWhatIsSuitableAndDeleteNothing() async throws {
        let recent = try await cli(["goal", "1MB"])
        XCTAssertEqual(recent.0, .success)
        XCTAssertEqual(recent.1["status"] as? String, "nothing_suitable")
        XCTAssertEqual((recent.1["others"] as? [[String: Any]])?.first?["reason"] as? String, "recently_used", "changed five days ago")
        _ = try await oldScan()
        let r = try await cli(["goal", "1MB"])
        XCTAssertEqual(r.1["status"] as? String, "ready")
        XCTAssertEqual((r.1["picks"] as? [[String: Any]])?.map { $0["folder"] as? String }, [Self.dd])
        XCTAssertEqual((r.1["others"] as? [[String: Any]])?.count, 0, "the project folder is not listed next to its build output")
        let far = try await cli(["goal", "20GB"])
        XCTAssertEqual(far.1["status"] as? String, "below_goal")
        let small = try await cli(["goal", "recommended"])
        XCTAssertEqual((small.1["others"] as? [[String: Any]])?.first?["reason"] as? String, "small_benefit")
        XCTAssertTrue(fm.fileExists(atPath: build + "/Products/Debug/App.app/App"))
        XCTAssertTrue(journal.all().records.isEmpty)
        let c = try context()
        let text = await CleanupCLI.run(["cleanup", "goal", "20GB"], c.deps, context: c).stdout
        XCTAssertTrue(text.contains("The goal cannot be reached"), text)
        for bad in ["10", "GB", "-1GB", "1e3GB", "0GB", "10KB", "9999999TB"] { XCTAssertNil(CleanupCLI.goal(bad), bad) }
        XCTAssertEqual(CleanupCLI.goal("1.5gb"), .bytes(1_500_000_000))
    }

    /// Two approved items, one goal: once the disk shows it, the rest is not touched. Without a goal both are deleted.
    func testARunStopsWhenTheDiskShowsTheGoal() async throws {
        for goal: UInt64? in [500_000_000, nil] {
            let source = "/Users/someone/Other/Other.xcodeproj"
            let other = "Other-" + DerivedDataAttributor.xcodeHash(ofPath: source)
            let folder = system.root + "/" + other
            if !fm.fileExists(atPath: folder) {
                try fm.copyItem(atPath: project, toPath: folder)
                try PropertyListSerialization.data(fromPropertyList: ["WorkspacePath": source, "LastAccessedDate": Date(timeIntervalSinceNow: -40 * 86_400)], format: .xml, options: 0)
                    .write(to: URL(fileURLWithPath: folder + "/info.plist"))
                let old = Date(timeIntervalSinceNow: -40 * 86_400)
                for f in try fm.subpathsOfDirectory(atPath: folder) + [""] { try fm.setAttributes([.modificationDate: old], ofItemAtPath: folder + "/" + f) }
            }
            let first = try await oldScan()
            let c = try context()
            let book = CleanupApprovalBook(clock: c.deps.clock)
            var second = first.candidate
            second.target = .buildProducts(directory: other)
            var work: [CleanupWorkItem] = []
            for b in [first.candidate, second] {
                let shown = try await system.evidence(b.target, journal: journal).get()
                work.append(try await system.approve(b, planID: first.planID, reviewed: shown, book: book, journal: journal, surface: .appConfirmation).get())
            }
            let before = try XCTUnwrap(system.freeSpace())
            var after = before
            after.availableBytes += 600_000_000
            system.space = goal == nil ? [] : [before, before, after, after]
            let report = await CleanupExecutor(system: system, coordination: c.coordination, approvals: book, journal: journal)
                .run(work, planID: first.planID, goalBytes: goal) { CleanupRunConditions(gateEnabled: true, demo: false, pinned: [], serviceMatches: true) }
            XCTAssertEqual(report.results.map(\.outcome), goal == nil ? [.deleted, .deleted] : [.deleted, .cancelled], "\(report.results)")
            XCTAssertEqual(fm.fileExists(atPath: folder + "/Build"), goal != nil)
            let summary = CleanupRunSummary(report.results, goalBytes: goal)
            if goal != nil {
                XCTAssertEqual(report.results.last?.errorCode, "goal_reached")
                XCTAssertEqual(summary.goalReached, true)
                XCTAssertEqual(summary.gain, .more, "600 MB cannot come from a few megabytes")
            }
            XCTAssertGreaterThan(summary.removedBytes, 0)
            let open = try await holds()
            XCTAssertEqual(open.count, 0)
            try makeBuild()
        }
    }

    /// The CLI applies the same rule; and a project used within the hour is not offered at all.
    func testTheCLIRefusesAnActiveProject() async throws {
        _ = try await oldScan()
        let during = try await cli(["run", Self.dd], confirm: { _ in try? self.newBuildOutput(); return true })
        XCTAssertEqual(during.2, "project_active")
        let after = try await cli(["run", Self.dd])
        XCTAssertEqual(after.2, "not_eligible")
        try await assertNewBuildKept("cli")
    }

    /// Xcode never recorded a use: not proven old, never suggested, but an informed manual choice (D-291).
    func testUnknownUseIsNeverSuggestedAndAPartlyReadProjectIsRefused() async throws {
        let e = try await system.evidence(.buildProducts(directory: Self.dd), journal: journal).get()
        XCTAssertEqual(e.project?.use(at: Date()), .recent, "changed five days ago")
        let old = Date(timeIntervalSinceNow: -30 * 86_400)
        for f in try fm.subpathsOfDirectory(atPath: project) + [""] { try fm.setAttributes([.modificationDate: old], ofItemAtPath: project + "/" + f) }
        let unknown = try await system.evidence(.buildProducts(directory: Self.dd), journal: journal).get()
        XCTAssertEqual(unknown.project?.use(at: Date()), .unknown)
        XCTAssertNil(ProjectActivity.problem(unknown.project, approved: unknown.project, at: Date()))
        // Something that cannot be read may be newer than everything else.
        try fm.createDirectory(atPath: project + "/Closed", withIntermediateDirectories: true, attributes: [.posixPermissions: 0])
        defer { chmod(project + "/Closed", 0o700) }
        try fm.setAttributes([.modificationDate: old], ofItemAtPath: project)
        let partial = await system.projectActivity(Self.dd)
        XCTAssertEqual(partial?.complete, false)
        XCTAssertEqual(ProjectActivity.problem(partial, approved: partial, at: Date()), .unknown)
        let r = try await cli(["run", Self.dd])
        XCTAssertTrue(["project_use_unknown", "not_eligible"].contains(r.2), "\(r)")
        XCTAssertTrue(fm.fileExists(atPath: build + "/Products/Debug/App.app/App"))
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

    /// D-296: the way to try one real folder while the gate is closed. "The user's home" is a disposable folder here; the
    /// service and the records stay in the marked test home.
    func testATrialFolderIsTheOnlyOneThatCanBeCleaned() async throws {
        let user = home + "/user", derived = user + "/Library/Developer/Xcode/DerivedData"
        let otherSource = "/Users/someone/Other/Other.xcodeproj", other = "Other-" + DerivedDataAttributor.xcodeHash(ofPath: otherSource)
        try fm.createDirectory(atPath: derived, withIntermediateDirectories: true)
        for (name, source) in [(Self.dd, Self.source), (other, otherSource)] {
            try fm.copyItem(atPath: project, toPath: derived + "/" + name)
            try PropertyListSerialization.data(fromPropertyList: ["WorkspacePath": source], format: .xml, options: 0)
                .write(to: URL(fileURLWithPath: derived + "/" + name + "/info.plist"))
            let old = Date(timeIntervalSinceNow: -5 * 86_400)
            for f in try fm.subpathsOfDirectory(atPath: derived + "/" + name) + [""] {
                try fm.setAttributes([.modificationDate: old], ofItemAtPath: derived + "/" + name + "/" + f)
            }
        }
        let resolver = StorageRootResolver(homeDirectory: user)
        let pilot = try XCTUnwrap(CleanupPilot(folder: Self.dd, resolver: resolver))
        let toolchain: @Sendable () async -> BuildToolchain? = { BuildToolchain(version: "27.3", build: "27C47") }
        // The user's own service: its lock file exists, nobody holds it.
        let service = home + "/service", noSocket = home + "/none.sock"
        try fm.createDirectory(atPath: service, withIntermediateDirectories: true)
        XCTAssertTrue(fm.createFile(atPath: service + "/loadviand.lock", contents: nil, attributes: [.posixPermissions: 0o600]))
        func standstill() -> Result<ProductionStandstill, ProductionStandstill.Problem> {
            ProductionStandstill.acquire(stateDirectory: service, socketPath: noSocket, legacyRunning: { false })
        }
        let still = standstill()
        let live = LiveCleanupSystem(testHome: try CleanupTestHome(home), pilot: pilot, standstill: try still.get(), toolchain: toolchain)
        system = System(live, root: derived)
        var c = try context()
        c.storage.resolver = resolver
        c.pilot = pilot

        // D-297: a trial changes nothing while the user's own service runs, or when that cannot be told.
        for problem in [nil, .running, .unknown] as [ProductionStandstill.Problem?] {
            c.standstill = problem.map { .failure($0) }
            for w in [["run", Self.dd], ["recover"], ["finish", "x"]] {
                let r = try await cli(w, c, confirm: { _ in XCTFail("asked"); return true })
                XCTAssertEqual(r.2, (problem ?? .unknown).rawValue, "\(w)")
            }
        }
        XCTAssertNil(LiveCleanupSystem(testHome: try CleanupTestHome(home), pilot: pilot, toolchain: toolchain).remover(Self.dd))
        c.standstill = still
        // While the trial holds it no service can start.
        XCTAssertThrowsError(try InstanceLock.acquire(path: service + "/loadviand.lock"))

        // The command and, on its own, the adapter refuse every other folder; only the trial folder has a remover.
        for w in [["run", other], ["preview", other]] {
            let r = try await cli(w, c, confirm: { _ in XCTFail("asked"); return true })
            XCTAssertEqual(r.2, "pilot_folder_only")
        }
        for w in [["plan"], ["prune"], ["acknowledge", "x"], ["goal", "recommended"]] {
            let r = try await cli(w, c, confirm: { _ in XCTFail("asked"); return true })
            XCTAssertEqual(r.2, "pilot_folder_only")
        }
        let otherID = try await live.observeBuildProducts(other).get()
        XCTAssertEqual(live.removeBuildProducts(other, approved: otherID, project: nil, token: "t", original: nil, saveManifest: { _ in true }, commit: { true }, isCancelled: { false }),
                       .refused("production_execution_locked"))
        XCTAssertNil(live.remover(other))
        XCTAssertNil(live.remover(nil))
        XCTAssertNotNil(live.remover(Self.dd))
        // Without the marked test home the same trial folder opens nothing.
        XCTAssertNil(LiveCleanupSystem(pilot: pilot, toolchain: toolchain).remover(Self.dd))
        // The service of the user's own files is not accepted.
        var production = c
        production.service = { CleanupServiceState(namespace: .default, executionAvailable: true) }
        let wrong = try await cli(["run", Self.dd], production)
        XCTAssertNotEqual(wrong.0, .success)
        XCTAssertTrue(fm.fileExists(atPath: derived + "/" + Self.dd + "/Build"))

        let (code, data, _) = try await cli(["run", Self.dd], c)
        XCTAssertEqual(code, .success, "\(data)")
        XCTAssertFalse(fm.fileExists(atPath: derived + "/" + Self.dd + "/Build"))
        XCTAssertTrue(fm.fileExists(atPath: derived + "/" + Self.dd + "/info.plist"))
        XCTAssertTrue(fm.fileExists(atPath: derived + "/" + other + "/Build/Products/Debug/App.app/App"))
        XCTAssertTrue(fm.fileExists(atPath: build), "the test home's own folder is not the target")
        let id = try XCTUnwrap((data["result"] as? [String: Any])?["operationID"] as? String)
        XCTAssertNotNil(journal.load(id), "the record is in the test home")
        XCTAssertTrue(FileCleanupJournal(homeDirectory: user).all().records.isEmpty)
        let verified = try await cli(["verify", id], c)
        XCTAssertEqual((verified.1["disk"] as? [String: Any])?["folder"] as? String, "absent")
    }

    /// D-300: other tools' caches are only explained; no command forces or removes more than it says.
    func testTheGuideRunsNothing() async throws {
        let r = try await cli(["guide"], try context(), confirm: { _ in XCTFail("asked"); return true })
        XCTAssertEqual(r.0, .success)
        XCTAssertEqual(Set(GuidedCleanup.all.map(\.id)).count, GuidedCleanup.all.count)
        for g in GuidedCleanup.all {
            XCTAssertTrue(g.command != nil || g.previewCommand != nil)
            for c in [g.command, g.previewCommand].compactMap({ $0 }) {
                XCTAssertFalse(["--force", "sudo", "rm ", "|", ";", "&", "--prune=all"].contains(where: c.contains), c)
            }
        }
    }

    func testTheUsersServiceIsNeverGuessedToBeStopped() throws {
        let dir = home + "/service", lock = dir + "/loadviand.lock"
        func acquire(legacy: Bool = false) -> ProductionStandstill.Problem? {
            if case .failure(let p) = ProductionStandstill.acquire(stateDirectory: dir, socketPath: home + "/none.sock", legacyRunning: { legacy }) { p } else { nil }
        }
        XCTAssertEqual(acquire(), .unknown)
        XCTAssertFalse(fm.fileExists(atPath: dir), "nothing is created")
        try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        XCTAssertEqual(acquire(), .unknown)
        XCTAssertFalse(fm.fileExists(atPath: lock))
        // A running service holds this lock for its whole life.
        let running = try InstanceLock.acquire(path: lock)
        let before = try Data(contentsOf: URL(fileURLWithPath: lock))
        XCTAssertEqual(acquire(), .running)
        running.release()
        XCTAssertNil(acquire())
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: lock)), before, "never written")
        XCTAssertEqual(acquire(legacy: true), .running)
        XCTAssertNoThrow(try InstanceLock.acquire(path: lock).release(), "given back after a refusal")
        // A replaced lock file no longer proves anything.
        let held = try ProductionStandstill.acquire(stateDirectory: dir, socketPath: home + "/none.sock", legacyRunning: { false }).get()
        XCTAssertTrue(held.isCurrent)
        try fm.moveItem(atPath: lock, toPath: lock + ".old")
        XCTAssertFalse(held.isCurrent)
        try fm.createSymbolicLink(atPath: lock, withDestinationPath: lock + ".old")
        XCTAssertEqual(acquire(), .unknown)
    }

    func testATrialFolderIsOnePlainNameAndNeedsATestHome() {
        for bad in ["", "App", "../" + Self.dd, Self.dd + "/Build", "." + Self.dd, "App-short", "ModuleCache.noindex", "-" + Self.dd.suffix(28)] {
            XCTAssertNil(CleanupPilot(folder: bad), bad)
        }
        XCTAssertNotNil(CleanupPilot(folder: Self.dd))
        var p = CleanupCLI.Parsed()
        p.pilot = Self.dd
        guard case .failure(let e) = CleanupCLI.live(p, CLIDependencies.live()) else { return XCTFail("needs a test home") }
        XCTAssertEqual(e.code, .usage)
    }


    func testWithoutATestHomeNothingRuns() async throws {
        var c = try context()
        c.testHome = nil
        c.released = false
        for w in [["run", Self.dd], ["recover"], ["finish", "x"], ["acknowledge", "x"]] {
            let r = try await cli(w, c, confirm: { _ in XCTFail("asked"); return true })
            XCTAssertEqual(r.2, "production_execution_locked")
        }
        XCTAssertFalse(CleanupFeatureGate.mayExecute(testHome: nil, released: false))
        XCTAssertTrue(CleanupFeatureGate.mayExecute(testHome: nil), "the live adapter follows the open release gate (D-304)")
        XCTAssertNil(CleanupFeatureGate.testHome(environment: ["LOADVIAN_DEV_CLEANUP_EXECUTION": "1"], demo: false))
        let both = ["LOADVIAN_DEV_CLEANUP_EXECUTION": "1", "LOADVIAN_DEV_CLEANUP_HOME": home]
        XCTAssertNotNil(CleanupFeatureGate.testHome(environment: both, demo: false))
        XCTAssertNil(CleanupFeatureGate.testHome(environment: both, demo: true))
        XCTAssertTrue(fm.fileExists(atPath: build))
    }

    /// D-290: the opened release path, end to end, in a disposable home with a production-namespace service of its own. The
    /// live adapter of the product is not used here: only this test's adapter deletes.
    func testWithTheGateOpenOnlyTheServiceOfTheSameFilesIsUsed() async throws {
        XCTAssertTrue(CleanupReleaseGate.defaultNamespaceExecution, "D-304, a recorded Product Owner decision")
        func production(released: Bool = true) throws -> CleanupCLI.Context {
            var c = try context()
            c.testHome = nil
            c.released = released
            return c
        }
        // The isolated service never serves the user's own files.
        var r = try await cli(["run", Self.dd], production())
        XCTAssertEqual((r.1["result"] as? [String: Any])?["errorCode"] as? String, "cleanup_namespace_refused", "\(r)")
        for (released, home) in [(false, false), (true, true)] {
            server?.stop()
            try? fm.removeItem(atPath: self.home + "/state")
            try startDaemon(.default, released: released)
            // A production service with a closed gate; then an open one for a test home.
            r = try await cli(["run", Self.dd], home ? context() : production())
            XCTAssertEqual((r.1["result"] as? [String: Any])?["errorCode"] as? String, "cleanup_namespace_refused", "\(r)")
            let recover = try await cli(["recover"], home ? context() : production())
            XCTAssertEqual(recover.2, "cleanup_namespace_refused")
            let prune = try await cli(["prune"], home ? context() : production())
            XCTAssertEqual(prune.2, "cleanup_namespace_refused")
        }
        // An open service, but this client's gate is closed.
        r = try await cli(["run", Self.dd], production(released: false), confirm: { _ in XCTFail("asked"); return true })
        XCTAssertEqual(r.2, "production_execution_locked")
        XCTAssertTrue(fm.fileExists(atPath: build + "/Products/Debug/App.app/App"))
        let plan = try await cli(["plan"], production(released: false))
        XCTAssertEqual(plan.1["executionAvailable"] as? Bool, false)
        XCTAssertFalse((plan.1["items"] as? [[String: Any]] ?? []).contains { $0["loadvianCanRun"] as? Bool != false }, "TD-3104: nothing is offered")
        for words in [["plan"], ["preview", Self.dd]] {
            for released in [false, true] {
                let c = try production(released: released)
                let text = await CleanupCLI.run(["cleanup"] + words, c.deps, context: c).stdout
                XCTAssertEqual(text.contains("only plans. It cannot remove anything"), !released, text)
                if !released { XCTAssertFalse(text.contains("after your approval") || text.contains("Permanently delete"), text) }
            }
        }
        // Everything matches.
        r = try await cli(["run", Self.dd], production())
        XCTAssertEqual((r.1["result"] as? [String: Any])?["outcome"] as? String, "deleted", "\(r)")
        XCTAssertFalse(fm.fileExists(atPath: build))
        let open = try await holds()
        XCTAssertEqual(open.count, 0)
    }

    // MARK: Retention (D-292)

    func testPruneRemovesOnlyWhatNothingNeedsAndOnlyAfterTheConfirmation() async throws {
        let r = try await cli(["run", Self.dd])
        let id = try XCTUnwrap((r.1["result"] as? [String: Any])?["operationID"] as? String)
        XCTAssertNotNil(journal.manifest(id))
        _ = try await cli(["prune"], confirm: { _ in false })
        XCTAssertNotNil(journal.manifest(id))

        // The service does not answer: nothing is known, nothing goes.
        server?.stop()
        server = nil
        let c = try context()
        let plan = try journal.retentionPlan(.lists, heldFolders: [], resolver: c.storage.resolver).get()
        XCTAssertEqual(plan.lists, 1)
        let none = await CleanupPruner.run(plan, journal: journal, coordination: c.coordination, resolver: c.storage.resolver)
        XCTAssertEqual(none, .failure(.holdsUnknown))
        XCTAssertNotNil(journal.manifest(id))
        try startDaemon()

        // A cleanup of the same project begins while the user reads the question.
        var hold: CleanupReservation?
        let during = try context()
        let approved = try await CleanupPruner.plan(.lists, journal: journal, coordination: during.coordination, resolver: during.storage.resolver).get()
        XCTAssertEqual(approved.lists, 1)
        hold = try await during.coordination.reserve(.deleteBuildProducts, target: Self.dd, planID: "p").get()
        let held = try await CleanupPruner.run(approved, journal: journal, coordination: during.coordination, resolver: during.storage.resolver).get()
        XCTAssertEqual(held.lists, 0)
        XCTAssertNotNil(journal.manifest(id))
        _ = await during.coordination.release(try XCTUnwrap(hold).id)

        var shown = ""
        let done = try await cli(["prune"], confirm: { shown = $0; return true })
        XCTAssertEqual(done.0, .success)
        XCTAssertTrue(shown.contains("1 lists") && shown.contains("The history stays"), shown)
        XCTAssertNil(journal.manifest(id))
        let verified = try await cli(["verify", id])
        XCTAssertEqual(verified.0, .success, "the record still explains what happened")
        let all = try await cli(["prune", "--all"])
        XCTAssertEqual(all.1["records"] as? Int, 1)
        XCTAssertNil(journal.load(id))
        let usage = try await CleanupCLI.run(["cleanup", "plan", "--all"], context().deps, context: context())
        XCTAssertNotEqual(usage.exitCode, .success)
    }

    func testAnUnfinishedDeletionKeepsItsListAndCanStillBeFinished() async throws {
        let id = try await interruptedRemoval()
        let nothing = try await cli(["prune", "--all"], confirm: { _ in XCTFail("nothing to ask"); return true })
        XCTAssertEqual(nothing.0, .success)
        XCTAssertNotNil(journal.manifest(id))
        let done = try await cli(["finish", id])
        XCTAssertEqual((done.1["result"] as? [String: Any])?["outcome"] as? String, "deleted")
        let all = try await cli(["prune", "--all"])
        XCTAssertEqual(all.1["records"] as? Int, 2)
        XCTAssertTrue(journal.all().records.isEmpty)
    }

    func testACleanupAndARetentionNeverRunTogether() async throws {
        _ = try await cli(["run", Self.dd])
        try makeBuild()
        guard case .held(let lock) = journal.beginRetention() else { return XCTFail("free") }
        let r = try await cli(["run", Self.dd])
        XCTAssertEqual((r.1["result"] as? [String: Any])?["errorCode"] as? String, "journal_busy", "\(r)")
        XCTAssertTrue(fm.fileExists(atPath: build))
        let rec = try await cli(["recover"])
        XCTAssertNotEqual(rec.0, .success)
        withExtendedLifetime(lock) {}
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
        system.stuck = true
        let r = try await cli(["run", Self.dd])
        system.stuck = false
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
        XCTAssertEqual(chmod(rest + "/Products/Debug/App.app", 0o755), 0)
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
        system.stuck = true
        let r = try await cli(["run", Self.dd])
        system.stuck = false
        let id = try XCTUnwrap((r.1["result"] as? [String: Any])?["operationID"] as? String, "\(r)")
        XCTAssertEqual(chmod(rest(id) + "/Build/Products/Debug/App.app", 0o755), 0)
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
        func saveManifest(_ d: Data, for id: String) throws { try inner.saveManifest(d, for: id) }
        func manifest(_ id: String) -> Data? { inner.manifest(id) }
        func hasRoom(for bytes: Int) -> Bool { inner.hasRoom(for: bytes) }
        func beginUse(create: Bool) -> CleanupJournalLock.Attempt { inner.beginUse(create: create) }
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

    // MARK: M10-R2

    func testFinishNeedsTheListOfTheFirstApproval() async throws {
        let id = try await interruptedRemoval()
        let file = URL(fileURLWithPath: journal.directory.path + "/\(id).manifest")
        let list = try Data(contentsOf: file)
        var st = stat()
        XCTAssertEqual(lstat(file.path, &st), 0)
        XCTAssertEqual(st.st_mode & 0o777, 0o600)
        let rest = rest(id) + "/Build/Products/Debug/App.app/App"
        var damaged = list
        damaged[damaged.count / 2] ^= 1
        // Missing is also what a record from before M10-R2 looks like.
        for (data, code) in [(Data?.none, "manifest_missing"), (damaged, "manifest_invalid"), (list.dropLast(20), "manifest_invalid"), (Data(), "manifest_invalid")] {
            try? fm.removeItem(at: file)
            if let data { try data.write(to: file) }
            let r = try await cli(["finish", id], confirm: { _ in XCTFail("asked"); return true })
            XCTAssertEqual(r.2, code)
            let rec = try await cli(["recover"])
            XCTAssertEqual(rec.0, .success)
            XCTAssertTrue(fm.fileExists(atPath: rest))
            XCTAssertEqual(journal.load(id)?.hasLeftover, true)
        }
        // Lost while the user reads the confirmation.
        try list.write(to: file)
        let late = try await cli(["finish", id], confirm: { _ in try? FileManager.default.removeItem(at: file); return true })
        XCTAssertNotEqual(late.0, .success)
        XCTAssertTrue(fm.fileExists(atPath: rest))
        try list.write(to: file)
        let done = try await cli(["finish", id])
        XCTAssertEqual(done.0, .success)
        XCTAssertEqual(try Data(contentsOf: file), list, "never removed automatically")
    }

    func testFinishKeepsWhatWasMovedInAndTheRecord() async throws {
        let id = try await interruptedRemoval()
        let old = home + "/old"
        try Data("precious".utf8).write(to: URL(fileURLWithPath: old))
        try fm.setAttributes([.creationDate: Date(timeIntervalSince1970: 1_000_000_000)], ofItemAtPath: old)
        try fm.moveItem(atPath: old, toPath: rest(id) + "/Build/Products/old")
        var shown = ""
        let r = try await cli(["finish", id], confirm: { shown = $0; return true })
        XCTAssertTrue(shown.contains("1 entries were not in the first approval"), shown)
        XCTAssertEqual(r.0, .partial)
        XCTAssertEqual((r.1["result"] as? [String: Any])?["errorCode"] as? String, "unexpected_content")
        XCTAssertEqual(try String(contentsOfFile: rest(id) + "/Build/Products/old", encoding: .utf8), "precious")
        XCTAssertFalse(fm.fileExists(atPath: rest(id) + "/Build/Products/Debug"))
        XCTAssertEqual(journal.load(id)?.hasLeftover, true)
        let again = try await cli(["finish", id], confirm: { _ in XCTFail("asked"); return true })
        XCTAssertEqual(again.2, "unexpected_content")
    }

    /// More finished, newer records than the history kept before D-257, one of them with a list.
    func fillHistory() throws -> [String] {
        let model = try XCTUnwrap(journal.all().records.first)
        return try (0..<220).map { n in
            let id = "clr_" + String(format: "%032x", n + 1)
            var r = CleanupJournalRecord(id: id, operation: model.operation, target: .buildProducts(directory: Self.dd), directory: Self.dd, label: "x", location: "~/x",
                                         planID: "p", approvalID: "a", surface: model.surface, identity: model.identity,
                                         startedAt: Date(timeIntervalSinceNow: 3_600 + Double(n)))
            r.phase = .finished
            r.result = CleanupItemResult(approvalID: "a", operation: model.operation, target: r.target, label: "x", location: "~/x", outcome: .refused, failures: [],
                                         errorCode: nil, estimatedBytes: nil, freeBytesBefore: nil, freeBytesAfter: nil, startedAt: r.startedAt,
                                         finishedAt: r.startedAt, operationID: id, recordSaved: true)
            try journal.save(r)
            if n == 0 { try journal.saveManifest(Data("list".utf8), for: id) }
            return id
        }
    }

    /// Every file of the journal with its contents.
    func stored() throws -> [String: Data] {
        try Dictionary(uniqueKeysWithValues: fm.contentsOfDirectory(atPath: journal.directory.path).map {
            ($0, try Data(contentsOf: journal.directory.appendingPathComponent($0)))
        })
    }

    /// With a long history, a finish ends after each of its records, the service restarts and recovery runs twice. No record
    /// and no list disappears at any point.
    func testNothingOfALongHistoryIsDroppedByAnInterruptedFinish() async throws {
        var seen: Set<String> = []
        func check(_ note: String) throws {
            let now = Set(try stored().keys)
            XCTAssertTrue(seen.isSubset(of: now), "\(note): \(seen.subtracting(now))")
            seen = now
        }
        for saved in 0...4 {
            let first = try await interruptedRemoval()
            if saved == 0 { _ = try fillHistory() }
            try check("\(saved) removal")
            _ = try await cli(["finish", first], context(DyingJournal(journal, after: saved)))
            try check("\(saved) finish")
            let deleted = saved >= 2
            let continuation = journal.all().records.first { $0.token == first && $0.id != first }
            XCTAssertEqual(continuation != nil, saved >= 1, "\(saved)")
            if (2...3).contains(saved) { XCTAssertEqual(continuation?.phase, .removing) }
            server?.stop()
            try startDaemon()
            for round in 1...2 {
                let before = try fm.subpathsOfDirectory(atPath: system.root).sorted()
                let r = try await cli(["recover"])
                XCTAssertEqual(r.0, .success, "\(saved) \(round) \(r)")
                XCTAssertEqual(try fm.subpathsOfDirectory(atPath: system.root).sorted(), before)
                XCTAssertFalse(journal.all().records.contains { $0.phase != .finished }, "\(saved) \(round)")
                XCTAssertEqual(journal.load(first)?.hasLeftover, !deleted, "\(saved) \(round)")
                try check("\(saved) recover \(round)")
            }
            let held = try await holds()
            XCTAssertEqual(held.count, 0, "\(saved)")
            if !deleted {
                let done = try await cli(["finish", first])
                XCTAssertEqual(done.0, .success, "\(saved) \(done)")
            }
            XCTAssertNotNil(journal.manifest(first), "\(saved): also kept when nothing is left")
            try check("\(saved) end")
            try makeBuild()
        }
        XCTAssertGreaterThan(journal.all().records.count, 220)
    }

    /// Two clients finish the same operation at once while a third one recovers, with a long history.
    func testConcurrentFinishesKeepEveryRecord() async throws {
        let first = try await interruptedRemoval()
        _ = try fillHistory()
        let before = Set(try stored().keys)
        let contexts = try [context(instance: "cli-a"), context(instance: "cli-b"), context(instance: "cli-c")]
        let words = [["finish", first], ["finish", first], ["recover"]]
        let codes = await withTaskGroup(of: (Int, ExitCode).self) { group in
            for (n, c) in contexts.enumerated() {
                let w = words[n]
                group.addTask { (n, await CleanupCLI.run(["cleanup"] + w + ["--json"], c.deps, context: c, confirm: { _ in true }).exitCode) }
            }
            var out: [Int: ExitCode] = [:]
            for await (n, code) in group { out[n] = code }
            return out
        }
        XCTAssertLessThanOrEqual([codes[0], codes[1]].filter { $0 == .success }.count, 1, "\(codes)")
        server?.stop()
        try startDaemon()
        for _ in 1...2 {
            let r = try await cli(["recover"])
            XCTAssertEqual(r.0, .success, "\(r)")
        }
        if journal.load(first)?.hasLeftover == true {
            let done = try await cli(["finish", first])
            XCTAssertEqual(done.0, .success, "\(done)")
        }
        XCTAssertEqual(journal.load(first)?.hasLeftover, false)
        XCTAssertFalse(fm.fileExists(atPath: rest(first)))
        XCTAssertFalse(journal.all().records.contains { $0.phase != .finished })
        let deleted = journal.all().records.filter { $0.token == first && $0.id != first && $0.result?.outcome == .deleted }
        XCTAssertEqual(deleted.count, 1, "deleted once")
        XCTAssertTrue(before.isSubset(of: Set(try stored().keys)))
        let held = try await holds()
        XCTAssertEqual(held.count, 0)
    }

    func testAFullBudgetRefusesANewCleanupAndKeepsEverything() async throws {
        let first = try await interruptedRemoval()
        try makeBuild()
        let kept = try stored()
        let used = kept.values.reduce(0) { $0 + max($1.count, 4_096) }
        XCTAssertFalse(FileCleanupJournal(directory: journal.directory, budgetBytes: 0).hasRoom(for: 0))
        XCTAssertTrue(FileCleanupJournal(directory: URL(fileURLWithPath: home + "/none")).hasRoom(for: 0))

        // Full before the start: not even a record is written.
        let full = FileCleanupJournal(directory: journal.directory, budgetBytes: used)
        let r = try await cli(["run", Self.dd], context(full))
        XCTAssertEqual((r.1["result"] as? [String: Any])?["errorCode"] as? String, "journal_budget_exceeded", "\(r)")
        XCTAssertTrue(fm.fileExists(atPath: build))
        XCTAssertEqual(try stored(), kept)

        // Room for the record, but not for the list: refused before anything is moved.
        final class NoRoomForList: CleanupJournal, @unchecked Sendable {
            let inner: FileCleanupJournal
            init(_ inner: FileCleanupJournal) { self.inner = inner }
            func save(_ r: CleanupJournalRecord) throws { try inner.save(r) }
            func load(_ id: String) -> CleanupJournalRecord? { inner.load(id) }
            func all() -> (records: [CleanupJournalRecord], unreadable: Int) { inner.all() }
            func saveManifest(_ d: Data, for id: String) throws { XCTFail("saved") }
            func manifest(_ id: String) -> Data? { inner.manifest(id) }
            func hasRoom(for bytes: Int) -> Bool { bytes == FileCleanupJournal.maxFileBytes }
            func beginUse(create: Bool) -> CleanupJournalLock.Attempt { inner.beginUse(create: create) }
        }
        let late = try await cli(["run", Self.dd], context(NoRoomForList(journal)))
        XCTAssertEqual((late.1["result"] as? [String: Any])?["errorCode"] as? String, "journal_budget_exceeded", "\(late)")
        XCTAssertEqual((late.1["result"] as? [String: Any])?["outcome"] as? String, "refused")
        XCTAssertTrue(fm.fileExists(atPath: build + "/Products/Debug/App.app/App"))
        let held = try await holds()
        XCTAssertEqual(held.count, 0)
        for (name, data) in kept { XCTAssertEqual(try stored()[name], data, name) }

        // What was started before can still be recovered and finished.
        let rec = try await cli(["recover"], context(full))
        XCTAssertEqual(rec.0, .success)
        let done = try await cli(["finish", first], context(full))
        XCTAssertEqual(done.0, .success, "\(done)")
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
            let e = try await system.evidence(b.target, journal: journal).get()
            work.append(try await system.approve(b, planID: review.planID, reviewed: e, book: book, journal: journal, surface: .terminalConfirmation).get())
        }
        let r = await CleanupExecutor(system: system, coordination: c.coordination, approvals: book, journal: journal)
            .run(work, planID: review.planID) { CleanupRunConditions(gateEnabled: true, demo: false, pinned: [], serviceMatches: true) }
        XCTAssertEqual(r.results.map(\.outcome), [.deleted, .refused])
        XCTAssertEqual(r.results.last?.errorCode, "overlapping_target")
        XCTAssertTrue(fm.fileExists(atPath: (build as NSString).deletingLastPathComponent))
    }
}

private extension Result {
    var failure: Failure? { if case .failure(let e) = self { e } else { nil } }
}
#endif
