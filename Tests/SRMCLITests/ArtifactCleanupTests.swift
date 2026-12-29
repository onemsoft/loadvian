import Foundation
import IPCKit
import SRMCore
import SRMDaemon
@testable import SRMCLI
@testable import StorageKit
import Synchronization
import XCTest

/// M21-F: the service around the removal, with a synthetic Next.js project and a coordination that only records.
final class ArtifactCleanupTests: XCTestCase {
    final class Fake: ArtifactCoordination {
        let calls = Mutex<[String]>([])
        let refuse: String?
        /// Runs when the service would answer `begin`: something changes between the hold and the removal.
        let atBegin: (@Sendable () -> Void)?
        init(refuse: String? = nil, atBegin: (@Sendable () -> Void)? = nil) { (self.refuse, self.atBegin) = (refuse, atBegin) }
        func log(_ s: String) { calls.withLock { $0.append(s) } }

        static func op(_ target: String, _ state: CleanupReservationState = .reserved) -> CleanupReservation {
            CleanupReservation(id: "cln_1", kind: .derivedData, target: target, planId: "p", operation: .deleteDeveloperArtifact, state: state, generation: "g", appInstanceId: "a", createdAt: Date(), expiresAt: nil)
        }

        func reserve(_ target: ArtifactTarget, planID: String) async -> Result<CleanupReservation, CleanupReservationRefusal> {
            log("reserve")
            return refuse == "reserve" ? .failure(.init(code: nil)) : .success(Self.op(target.holdTarget))
        }
        func begin(_ r: CleanupReservation, identity: CleanupIdentityRecord?) async -> Result<CleanupReservation, CleanupReservationRefusal> {
            log("begin")
            atBegin?()
            return refuse == "begin" ? .failure(.init(code: nil)) : .success(r)
        }
        func finish(_ id: String, outcome: CleanupFinishOutcome, reason: String?) async -> CleanupReportAck {
            log("finish \(outcome.rawValue)")
            return .acknowledged
        }
    }

    var root = ""
    var target: ArtifactTarget { .init(provider: .nextJS, project: root + "/web", container: root + "/web", name: ".next") }
    var journal: ArtifactJournal { ArtifactJournal(home: root) }

    override func setUpWithError() throws {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("artc-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        let r = try XCTUnwrap(realpath(d.path, nil))
        root = String(cString: r)
        free(r)
        for (p, t) in [("package.json", #"{"dependencies": {"next": "16"}}"#), (".next/build-manifest.json", #"{"pages": {}}"#), (".next/server/a.js", "a"), (".next/static/b.js", "b"),
                       ("node_modules/next/package.json", "{}"), ("node_modules/next/dist/build/lockfile.js", "lockfileTryAcquireSync"), ("node_modules/next/dist/server/config-shared.js", "lockDistDir: true"),
                       ("node_modules/next/dist/build/index.js", "acquireWithRetriesOrExit"), ("node_modules/next/dist/server/lib/router-utils/setup-dev-bundler.js", "acquireWithRetriesOrExit"),
                       ("node_modules/@next/swc-darwin-arm64/next-swc.darwin-arm64.node", "x")] {
            let u = URL(fileURLWithPath: root + "/web/" + p)
            try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(t.utf8).write(to: u)
        }
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: root) }

    /// Build output of Xcode in a second project; its path.
    func xcode() throws -> String {
        var db = Data("SQLite format 3\0".utf8) + Data(count: 84)
        (db[18], db[19]) = (1, 1)
        let plist = try PropertyListSerialization.data(fromPropertyList: ["WorkspacePath": root + "/ios/App.xcodeproj"], format: .xml, options: 0)
        for (p, d) in [("App.xcodeproj/project.pbxproj", Data("x".utf8)), ("dd/info.plist", plist), ("dd/Build/Products/Debug/App.app/App", Data("x".utf8)),
                       ("dd/Build/Intermediates.noindex/XCBuildData/build.db", db)] {
            let u = URL(fileURLWithPath: root + "/ios/" + p)
            try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try d.write(to: u)
        }
        return root + "/ios/dd/Build"
    }

    func guardian(_ use: OpenUse = .none) -> ArtifactGuard {
        let later = Date().addingTimeInterval(7_200)
        return ArtifactGuard(openUse: { _ in use }, busy: { _ in nil }, now: { later }, lockFolder: nil, next: NextProject { _ in nil })
    }

    func service(_ f: Fake, released: Set<String> = ["next_build"], _ g: ArtifactGuard? = nil, calm: @escaping @Sendable () -> Bool = { true }) -> ArtifactCleanup {
        ArtifactCleanup(guardian: g ?? guardian(), coordination: f, journal: journal, gate: ArtifactGate(released: released), calm: calm, freeBytes: { _ in 1_000 })
    }

    var exists: Bool { FileManager.default.fileExists(atPath: target.path + "/server/a.js") }

    func testEachKindHasItsOwnGate() async throws {
        XCTAssertEqual(CleanupReleaseGate.developerArtifacts, ["swiftpm_build", "xcode_build"], "D-438, D-439")
        XCTAssertFalse(CleanupReleaseGate.deepCleanup || CleanupReleaseGate.staleSwiftOutput, "D-455: closed until the review and the PO")
        XCTAssertFalse(ArtifactGate().allowsDeep || ArtifactGate().allowsStaleSwift)
        for p in ArtifactProvider.allCases {
            XCTAssertEqual(p == .swiftPM || p == .xcodeBuild, CleanupReleaseGate.grants(.deleteDeveloperArtifact, target: p.rawValue + ":" + String(repeating: "a", count: 64), in: .default))
        }
        let f = Fake(), a = SingleUseApprovals(), r = guardian().review(target)
        let s = ArtifactCleanup(guardian: guardian(), coordination: f, journal: journal, gate: ArtifactGate(released: ["xcode_build"]), calm: { true })
        let o = await s.run(try XCTUnwrap(r.identity), approval: try XCTUnwrap(a.grant(r)), in: a)
        XCTAssertEqual(o, .refused("not_released"))
        XCTAssertEqual(f.calls.withLock { $0 }, [], "the service is not even asked")
        XCTAssertTrue(exists)
    }

    func testOneApprovalRemovesOnce() async throws {
        let f = Fake(), a = SingleUseApprovals(), r = guardian().review(target), id = try XCTUnwrap(r.identity), ok = try XCTUnwrap(a.grant(r))
        guard case .removed(let stats, 1_000, 1_000) = await service(f).run(id, approval: ok, in: a) else { return XCTFail("not removed") }
        XCTAssertGreaterThan(stats.deleted, 0)
        XCTAssertFalse(exists)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root + "/web/package.json"))
        XCTAssertEqual(f.calls.withLock { $0 }, ["reserve", "begin", "finish completed"])
        XCTAssertEqual(journal.load("cln_1")?.phase, .finished)
        let again = await service(f).run(id, approval: ok, in: a)
        XCTAssertEqual(again, .refused("approval_invalid"))
    }

    func testAnApprovalOfSomethingElseOrWithAnObstacleIsNone() async throws {
        XCTAssertNil(SingleUseApprovals().grant(guardian(.inUse).review(target)))
        let f = Fake(), a = SingleUseApprovals(), r = guardian().review(target)
        var other = try XCTUnwrap(r.identity)
        other.manifest += "x"
        let o = await service(f).run(other, approval: try XCTUnwrap(a.grant(r)), in: a)
        XCTAssertEqual(o, .refused("approval_invalid"))
        XCTAssertTrue(exists)
    }

    func testMemoryPressureStartsNothing() async throws {
        let f = Fake(), a = SingleUseApprovals(), r = guardian().review(target)
        let o = await service(f, calm: { false }).run(try XCTUnwrap(r.identity), approval: try XCTUnwrap(a.grant(r)), in: a)
        XCTAssertEqual(o, .refused("memory_pressure"))
        XCTAssertEqual(f.calls.withLock { $0 }, [])
        XCTAssertTrue(exists)
    }

    func testARefusalOfTheServiceChangesNothing() async throws {
        for step in ["reserve", "begin"] {
            let f = Fake(refuse: step), a = SingleUseApprovals(), r = guardian().review(target)
            let o = await service(f).run(try XCTUnwrap(r.identity), approval: try XCTUnwrap(a.grant(r)), in: a)
            XCTAssertEqual(o, .refused("service_unavailable"))
            XCTAssertTrue(exists, step)
            XCTAssertEqual(f.calls.withLock { $0 }, step == "reserve" ? ["reserve"] : ["reserve", "begin", "finish not_started"])
        }
    }

    func testAChangeWhileTheServiceAnswersStops() async throws {
        let path = target.path
        let f = Fake(atBegin: { try? Data("new".utf8).write(to: URL(fileURLWithPath: path + "/server/new.js")) }), a = SingleUseApprovals(), r = guardian().review(target)
        let o = await service(f).run(try XCTUnwrap(r.identity), approval: try XCTUnwrap(a.grant(r)), in: a)
        XCTAssertEqual(o, .refused("content_changed"))
        XCTAssertTrue(exists)
        XCTAssertEqual(f.calls.withLock { $0 }.last, "finish not_started")
    }

    // MARK: - Interruptions, settled by the reconciler of every other operation

    var staging: String { root + "/web/" + StagingArea.name }

    /// The disk and the record as a removal leaves them that ended at this point.
    @discardableResult
    func interrupt(_ phase: ArtifactRecord.Phase, staged: String? = nil, without: [String] = []) throws -> ArtifactIdentity {
        let id = try XCTUnwrap(guardian().review(target).identity), j = journal
        // The real list of the approval; the refused commit puts everything back.
        XCTAssertEqual(ArtifactRemover(guardian()).remove(id, token: "cln_1", saveManifest: { j.saveManifest("cln_1", $0) }, commit: { false }), .restored("journal_failed"))
        XCTAssertTrue(j.save(ArtifactRecord(id: "cln_1", identity: id, phase: phase)))
        guard let staged else { return id }
        for d in [staging, staging + "/" + staged] { try FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]) }
        try FileManager.default.moveItem(atPath: target.path, toPath: staging + "/" + staged + "/.next")
        for f in without { try FileManager.default.removeItem(atPath: staging + "/" + staged + "/.next/" + f) }
        return id
    }

    func newBuild() throws {
        try FileManager.default.createDirectory(atPath: target.path, withIntermediateDirectories: false)
        try Data("new".utf8).write(to: URL(fileURLWithPath: target.path + "/new.js"))
    }

    func reconcile(held: Bool = true, _ target: String? = nil) async throws -> (CleanupReconciler.Summary, [CleanupResolution]) {
        let c = CleanupExecutorTests.MockCoordination()
        var op = Fake.op(target ?? self.target.holdTarget, .uncertain)
        op.appInstanceId = c.appInstanceID
        c.stored = held ? [op] : []
        let (s, _) = await CleanupReconciler.run(system: CleanupExecutorTests.MockSystem(clock: ManualClock()), coordination: c, pending: [],
                                                 settlers: CleanupSettlers(artifacts: service(Fake(), released: [])))
        return (try XCTUnwrap(s), c.reconciled.map(\.1))
    }

    func testAnInterruptionIsSettledAtEveryStage() async throws {
        // Before the move: nothing happened.
        try interrupt(.prepared)
        var (s, told) = try await reconcile()
        XCTAssertEqual(told, [.notApplied])
        XCTAssertTrue(exists)
        XCTAssertEqual(journal.load("cln_1")?.phase, .finished)

        // After the move and before the point of no return: the folder goes back.
        for phase in [ArtifactRecord.Phase.prepared, .committed] {
            try interrupt(phase, staged: "cln_1")
            XCTAssertFalse(exists)
            (s, told) = try await reconcile()
            XCTAssertEqual(told, [.notApplied])
            XCTAssertTrue(exists)
            XCTAssertFalse(FileManager.default.fileExists(atPath: staging))
        }

        // During the deletion: the rest is reported, the hold ends, nothing more is deleted.
        try interrupt(.committed, staged: "cln_1.removing", without: ["server/a.js"])
        (s, told) = try await reconcile()
        XCTAssertEqual(told, [.completed])
        XCTAssertEqual(s.preservedLocations.count, 1)
        XCTAssertEqual(journal.load("cln_1")?.phase, .left)
        XCTAssertTrue(FileManager.default.fileExists(atPath: staging + "/cln_1.removing/.next/static/b.js"))
        // Once more changes nothing.
        (s, told) = try await reconcile(held: false)
        XCTAssertEqual(s.resolved, 0)

        // After the last file and before the report.
        try FileManager.default.removeItem(atPath: staging)
        XCTAssertTrue(journal.save(ArtifactRecord(id: "cln_1", identity: try XCTUnwrap(journal.load("cln_1")).identity, phase: .committed)))
        (s, told) = try await reconcile()
        XCTAssertEqual(told, [.completed])
        XCTAssertEqual(journal.load("cln_1")?.phase, .finished)
    }

    func testARecordWithoutAHoldIsSettledToo() async throws {
        try interrupt(.prepared, staged: "cln_1")
        let (s, told) = try await reconcile(held: false)
        XCTAssertEqual(s.resolved, 1)
        XCTAssertEqual(told, [])
        XCTAssertTrue(exists)
    }

    func testWithoutItsRecordAnOperationStaysOpen() async throws {
        let (s, told) = try await reconcile()
        XCTAssertEqual(s.attention, ["cln_1": "identity_missing"])
        XCTAssertEqual(told, [])
        try interrupt(.prepared)
        let (foreign, none) = try await reconcile("next_build:" + String(repeating: "0", count: 64))
        XCTAssertEqual(foreign.attention, ["cln_1": "identity_missing"], "the record is of another folder")
        XCTAssertEqual(none, [])
        XCTAssertTrue(exists)
    }

    func testWhatIsLeftNeedsItsOwnApproval() async throws {
        try interrupt(.left, staged: "cln_1.removing", without: ["server/a.js"])
        try newBuild()
        let f = Fake(), a = SingleUseApprovals(), left = try XCTUnwrap(service(f).leftovers().first)
        XCTAssertEqual(left.now?.content?.kept, 0)
        let closed = await service(f, released: []).finish(left, approval: try XCTUnwrap(a.grant(left)), in: a)
        XCTAssertEqual(closed, .refused("not_released"))
        // Something else came into the folder: the approval does not cover it.
        let ok = try XCTUnwrap(a.grant(left)), foreign = staging + "/cln_1.removing/.next/mine.txt"
        try Data("x".utf8).write(to: URL(fileURLWithPath: foreign))
        let changed = await service(f).finish(left, approval: ok, in: a)
        XCTAssertEqual(changed, .refused("content_changed"))
        try FileManager.default.removeItem(atPath: foreign)
        let used = await service(f).finish(left, approval: ok, in: a)
        XCTAssertEqual(used, .refused("approval_invalid"))
        XCTAssertEqual(service(f).leftovers(), [left])
        guard case .removed = await service(f).finish(left, approval: try XCTUnwrap(a.grant(left)), in: a) else { return XCTFail("not finished") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: staging))
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.path + "/new.js"), "the new build is not touched")
        XCTAssertEqual(service(f).leftovers(), [])
        XCTAssertEqual(f.calls.withLock { $0 }, ["reserve", "begin", "finish not_started", "reserve", "begin", "finish completed"])
    }

    /// A build made a new folder before the old one could go back: the old one is complete, and can still be approved.
    func testACompleteFolderThatCouldNotGoBackCanBeRemoved() async throws {
        try interrupt(.prepared, staged: "cln_1")
        try newBuild()
        let (_, told) = try await reconcile()
        XCTAssertEqual(told, [.preserved])
        let f = Fake(), a = SingleUseApprovals(), left = try XCTUnwrap(service(f).leftovers().first)
        guard case .removed = await service(f).finish(left, approval: try XCTUnwrap(a.grant(left)), in: a) else { return XCTFail("not finished") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: staging))
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.path + "/new.js"))
    }

    func testAnInterruptedContinuationIsSettledToo() async throws {
        try interrupt(.left, staged: "cln_1.removing", without: ["server/a.js"])
        var r = try XCTUnwrap(journal.load("cln_1"))
        (r.id, r.finishing) = ("cln_0", "cln_1")
        XCTAssertTrue(journal.save(r))
        try FileManager.default.removeItem(atPath: root + "/Library/Application Support/Loadvian/artifact-operations/cln_1.json")
        try FileManager.default.moveItem(atPath: staging + "/cln_1.removing", toPath: staging + "/cln_0.removing")
        let (_, told) = try await reconcile()
        XCTAssertEqual(told, [.completed])
        XCTAssertEqual(journal.load("cln_0")?.phase, .left)
        XCTAssertNil(journal.load("cln_0")?.finishing)
    }

    /// The real service, isolated: the hold of an interrupted removal survives, blocks, and ends with the recovery.
    func testTheHoldOfTheRealServiceEndsWithTheRecovery() async throws {
        let server = DaemonServer(configuration: DaemonConfiguration(stateDirectory: root + "/state", runtimeDirectory: root + "/run", namespaceKind: .test, fixture: nil, tickIntervalMilliseconds: 20),
                                  trustedSurface: TrustedSurfacePolicy(check: { _ in .refused("x") }, cleanup: { _ in .trusted(.cli) }))
        try server.start()
        defer { server.stop() }
        let c = DaemonCleanupCoordination(socketPath: root + "/run/" + SRMPaths.socketFileName, surface: .cli, appInstanceID: "cli-test")
        func settle(_ s: ArtifactCleanup) async throws -> CleanupReconciler.Summary {
            let (r, _) = await CleanupReconciler.run(system: CleanupExecutorTests.MockSystem(clock: ManualClock()), coordination: c, pending: [], settlers: CleanupSettlers(artifacts: s))
            return try XCTUnwrap(r)
        }
        let s = ArtifactCleanup(guardian: guardian(), coordination: c, journal: journal, gate: ArtifactGate(released: ["next_build"]), calm: { true }, freeBytes: { _ in 1_000 })

        // The program ended between the move and the point of no return.
        let id = try interrupt(.prepared, staged: "cln_1")
        let hold = try await c.reserve(target, planID: "art-test").get()
        _ = try await c.begin(hold, identity: CleanupIdentityRecord(rootDevice: id.container.device, rootInode: id.container.inode, targetDevice: id.folder.device, targetInode: id.folder.inode)).get()
        XCTAssertTrue(journal.save(ArtifactRecord(id: hold.id, identity: id, phase: .prepared)))
        try FileManager.default.moveItem(atPath: staging + "/cln_1", toPath: staging + "/" + hold.id)
        try FileManager.default.removeItem(atPath: root + "/Library/Application Support/Loadvian/artifact-operations/cln_1.json")
        _ = await c.finish(hold.id, outcome: .uncertain, reason: "test")
        let open = await c.ledger()
        XCTAssertEqual(open?.operations.map(\.state), [.uncertain])
        if case .success = await c.reserve(target, planID: "art-second") { XCTFail("a second operation on the same folder") }
        let r = try await settle(s)
        XCTAssertEqual(r.remaining, [])
        XCTAssertEqual(r.resolved, 1)
        XCTAssertTrue(exists)
        let none = await c.ledger()
        XCTAssertEqual(none?.operations, [])

        // The same folder can be approved again and is removed under a new hold.
        let a = SingleUseApprovals(), review = guardian().review(target)
        guard case .removed = await s.run(try XCTUnwrap(review.identity), approval: try XCTUnwrap(a.grant(review)), in: a) else { return XCTFail("not removed") }
        let after = await c.ledger()
        XCTAssertEqual(after?.operations, [])
    }

    // MARK: - The command

    /// The pressure of the Mac that runs the tests decides nothing here, and no record goes to the home of its user.
    var calmDependencies: CLIDependencies {
        var d = CLIDependencies.live()
        d.storage?.pressure = { .normal }
        d.storage?.resolver = StorageRootResolver(homeDirectory: root + "/home")
        return d
    }

    func command(_ words: [String], _ f: Fake = Fake(), standstill: Result<ProductionStandstill, ProductionStandstill.Problem> = .failure(.running), _ answer: @escaping (String) -> Bool = { _ in true }) async -> CLIOutput {
        await ArtifactCLI.run(["artifacts", "--json"] + words, calmDependencies, guardian: guardian(), temporary: root, coordination: f, standstill: { standstill }, confirm: answer)
    }

    /// D-438: a released kind outside a test home, as a user runs it.
    func testTheCommandRemovesAReleasedKindAfterTheQuestion() async throws {
        let closed = Fake()
        let refused = await command(["--remove", target.path], closed) { _ in XCTFail("asked although closed"); return true }
        XCTAssertTrue((refused.stdout + refused.stderr).contains("not_released"), "Next.js is only shown (D-439)")
        XCTAssertEqual(closed.calls.withLock { $0 }, [])
        XCTAssertTrue(exists)

        let build = try xcode()
        let no = Fake()
        let declined = await command(["--remove", build], no) { _ in false }
        XCTAssertNotEqual(declined.exitCode, .success)
        XCTAssertEqual(no.calls.withLock { $0 }, [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: build))
        let yes = Fake()
        let done = await command(["--remove", build], yes) { $0.contains(build) }
        XCTAssertEqual(done.exitCode, .success, done.stdout + done.stderr)
        XCTAssertFalse(FileManager.default.fileExists(atPath: build))
        XCTAssertTrue(FileManager.default.fileExists(atPath: root + "/home/Library/Application Support/Loadvian/artifact-operations"), "the record belongs to this home")
    }

    /// The release gate never opens anything for a test home: what lies outside it stays closed there.
    func testTheCommandRemovesOnlyInItsTestHome() async throws {
        let home = root + "/marked"
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: home + "/" + CleanupTestHome.markerName, contents: nil)
        let closed = Fake()
        let refused = await command(["--remove", target.path, "--test-home", home], closed) { _ in XCTFail("asked although closed"); return true }
        XCTAssertTrue((refused.stdout + refused.stderr).contains("not_released"), refused.stdout + refused.stderr)
        XCTAssertEqual(closed.calls.withLock { $0 }, [])
        XCTAssertTrue(exists)

        FileManager.default.createFile(atPath: root + "/" + CleanupTestHome.markerName, contents: nil)
        let no = Fake()
        let declined = await command(["--remove", target.path, "--test-home", root], no) { _ in false }
        XCTAssertNotEqual(declined.exitCode, .success)
        XCTAssertEqual(no.calls.withLock { $0 }, [])
        XCTAssertTrue(exists)

        let yes = Fake()
        let done = await command(["--remove", target.path, "--test-home", root], yes) { $0.contains(self.target.path) }
        XCTAssertEqual(done.exitCode, .success, done.stdout + done.stderr)
        XCTAssertEqual(yes.calls.withLock { $0 }, ["reserve", "begin", "finish completed"])
        XCTAssertFalse(exists)
    }

    func testTheCommandFinishesWhatIsLeft() async throws {
        FileManager.default.createFile(atPath: root + "/" + CleanupTestHome.markerName, contents: nil)
        try interrupt(.left, staged: "cln_1.removing", without: ["server/a.js"])
        let list = await command(["--leftovers", "--test-home", root])
        XCTAssertTrue(list.stdout.contains("cln_1"), list.stdout)
        let done = await command(["--finish", "cln_1", "--test-home", root])
        XCTAssertEqual(done.exitCode, .success, done.stdout + done.stderr)
        XCTAssertFalse(FileManager.default.fileExists(atPath: staging))
    }

    /// V-4010: one named project, and never beside the installed service.
    func testATrialProjectIsExactlyOne() async throws {
        let gate = ArtifactGate(released: [], trialProject: root + "/web")
        XCTAssertTrue(gate.permits(target))
        XCTAssertFalse(gate.permits(.init(provider: .nextJS, project: root + "/web2", container: root + "/web2", name: ".next")))
        XCTAssertFalse(ArtifactGate(released: [], testHome: root + "/we").permits(target))
        FileManager.default.createFile(atPath: root + "/" + CleanupTestHome.markerName, contents: nil)
        let f = Fake()
        let out = await command(["--remove", target.path, "--test-home", root, "--trial-project", root + "/web"], f)
        XCTAssertTrue((out.stdout + out.stderr).contains("production_service_running"), out.stdout + out.stderr)
        let alone = await command(["--remove", target.path, "--trial-project", root + "/web"], f)
        XCTAssertEqual(alone.exitCode, .usage)
        XCTAssertEqual(f.calls.withLock { $0 }, [])
        XCTAssertTrue(exists)
    }

    // MARK: - History (D-441)

    func history() -> OperationHistory { OperationHistory.read(cleanup: FileCleanupJournal(homeDirectory: root), artifacts: journal, maintenance: MaintenanceJournal(home: root)) }
    var records: String { journal.folder.path }

    func testARemovalIsInTheHistoryWithWhatWasCounted() async throws {
        let f = Fake(), a = SingleUseApprovals(), r = guardian().review(target)
        guard case .removed(let stats, _, _) = await service(f).run(try XCTUnwrap(r.identity), approval: try XCTUnwrap(a.grant(r)), in: a) else { return XCTFail("not removed") }
        let e = try XCTUnwrap(history().entries.first)
        XCTAssertEqual([e.id, e.kind, e.target, e.result], ["cln_1", "delete_developer_artifact", target.path, "deleted"])
        XCTAssertEqual(e.removal, stats)
        XCTAssertEqual(e.observedFreeDelta, 0, "deleted bytes and free space are two numbers")
        XCTAssertGreaterThan(stats.logicalBytes, 0)
        XCTAssertNotNil(e.startedAt)
        XCTAssertNotNil(e.finishedAt)
        XCTAssertNil(e.settledAt)
        XCTAssertNil(e.recordWrittenAt)
        let record = try XCTUnwrap(journal.load("cln_1"))
        XCTAssertEqual(OperationVerification.check(record, e), .init(state: "absent", leftover: false, consistent: true))
        try newBuild()
        XCTAssertEqual(OperationVerification.check(record, e), .init(state: "rebuilt", leftover: false, consistent: true))
    }

    func testRefusalsAreRecordedAsRefusals() async throws {
        let a = SingleUseApprovals(), r = guardian().review(target), path = target.path
        _ = await service(Fake(refuse: "begin")).run(try XCTUnwrap(r.identity), approval: try XCTUnwrap(a.grant(r)), in: a)
        XCTAssertEqual(history().entries.map(\.result), ["refused"])
        _ = await service(Fake(atBegin: { try? Data("new".utf8).write(to: URL(fileURLWithPath: path + "/server/new.js")) })).run(try XCTUnwrap(r.identity), approval: try XCTUnwrap(a.grant(r)), in: a)
        let e = try XCTUnwrap(history().entries.first)
        XCTAssertEqual([e.result, e.code], ["refused", "content_changed"])
        XCTAssertNil(e.removal)
        XCTAssertNil(e.observedFreeDelta)
    }

    func testAnUnsavedResultKeepsTheHold() async throws {
        let folder = records, path = target.path, f = Fake(), a = SingleUseApprovals(), r = guardian().review(target)
        defer { chmod(folder, 0o700) }
        let s = ArtifactCleanup(guardian: guardian(), coordination: f, journal: journal, gate: ArtifactGate(released: ["next_build"]), calm: { true }, freeBytes: { _ in
            // Read again only after the deletion.
            if !FileManager.default.fileExists(atPath: path) { chmod(folder, 0o500) }
            return 1_000
        })
        let o = await s.run(try XCTUnwrap(r.identity), approval: try XCTUnwrap(a.grant(r)), in: a)
        XCTAssertEqual(o, .uncertain("journal_failed"))
        XCTAssertEqual(f.calls.withLock { $0 }.last, "finish uncertain")
        XCTAssertEqual(history().entries.map(\.result), ["no_result"])
        chmod(folder, 0o700)
        let (_, told) = try await reconcile()
        XCTAssertEqual(told, [.completed])
        let e = try XCTUnwrap(history().entries.first)
        XCTAssertEqual([e.result, e.code], ["deleted", "interrupted"])
        XCTAssertNotNil(e.settledAt)
        XCTAssertNil(e.finishedAt)
        XCTAssertNil(e.removal, "not counted, so not claimed")
    }

    func testAnInterruptionAndItsContinuationAreTwoEntries() async throws {
        try interrupt(.committed, staged: "cln_1.removing", without: ["server/a.js"])
        var r = try XCTUnwrap(journal.load("cln_1"))
        r.runs = [OperationRun(id: "cln_1", startedAt: Date())]
        XCTAssertTrue(journal.save(r))
        XCTAssertEqual(history().entries.map(\.result), ["no_result"])
        _ = try await reconcile()
        var e = try XCTUnwrap(history().entries.first)
        XCTAssertEqual([e.result, e.code], ["partially_deleted", "interrupted"])
        XCTAssertTrue(e.hasLeftover)
        XCTAssertEqual(OperationVerification.check(try XCTUnwrap(journal.load("cln_1")), e), .init(state: "absent", leftover: true, consistent: true))

        // The rest is removed under a hold of its own; one more attempt is interrupted before it deletes anything.
        r = try XCTUnwrap(journal.load("cln_1"))
        let before = r
        r.finishing = "cln_2"
        r.runs?.append(OperationRun(id: "cln_2", startedAt: Date()))
        XCTAssertTrue(journal.save(r))
        _ = try await reconcile(held: false)
        XCTAssertEqual(history().entries.first { $0.id == "cln_2" }?.result, "refused")
        XCTAssertEqual(journal.record(of: "cln_2")?.id, "cln_1")
        XCTAssertTrue(journal.save(before))
        let a = SingleUseApprovals(), left = try XCTUnwrap(service(Fake()).leftovers().first)
        guard case .removed(let stats, _, _) = await service(Fake()).finish(left, approval: try XCTUnwrap(a.grant(left)), in: a) else { return XCTFail("not finished") }
        let runs = try XCTUnwrap(journal.load("cln_1")?.runs)
        XCTAssertEqual(runs.map(\.outcome), [.partiallyDeleted, .deleted])
        XCTAssertEqual(runs.last?.removal, stats)
        e = try XCTUnwrap(history().entries.first { $0.result == "partially_deleted" })
        XCTAssertFalse(e.hasLeftover)
    }

    /// The exact shape 1.6.0 rc.1 wrote: no dates, no result, no size.
    func testARecordOfRC1IsShownWithoutInventedValues() throws {
        try interrupt(.finished)
        let file = URL(fileURLWithPath: records + "/cln_1.json")
        let keys = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]).keys
        XCTAssertEqual(Set(keys), ["version", "id", "identity", "phase"])
        let e = try XCTUnwrap(history().entries.first)
        XCTAssertEqual(e.result, "result_not_recorded")
        XCTAssertEqual([e.startedAt, e.finishedAt, e.settledAt], [nil, nil, nil])
        XCTAssertNotNil(e.recordWrittenAt)
        XCTAssertNil(e.removal)
        XCTAssertNil(e.observedFreeDelta)
        XCTAssertNil(OperationVerification.check(try XCTUnwrap(journal.load("cln_1")), e).consistent)

        // rc.1 reads a new record: it knows `version` 1 and passes over what it does not know.
        struct RC1: Decodable { var version: Int; var id: String; var identity: ArtifactIdentity; var phase: ArtifactRecord.Phase; var finishing: String? }
        var r = try XCTUnwrap(journal.load("cln_1"))
        r.runs = [OperationRun(id: "cln_1", startedAt: Date())]
        XCTAssertTrue(journal.save(r))
        XCTAssertEqual(try JSONDecoder().decode(RC1.self, from: Data(contentsOf: file)).phase, .finished)
    }

    func testAnIncompleteHistoryNeverSaysThatNothingWasRun() throws {
        func text(_ h: OperationHistory) -> String {
            CleanupCLI.Text.history(.init(operations: [], unreadableRecords: h.unreadable, entries: h.entries, unreadableFolders: h.unreadableFolders))
        }
        XCTAssertTrue(history().isComplete)
        XCTAssertEqual(text(history()), "No cleanup is recorded.\n")
        try interrupt(.finished)
        // A list without its record, a damaged record of each kind, and a folder that cannot be read.
        try FileManager.default.removeItem(atPath: records + "/cln_1.json")
        XCTAssertEqual(history().unreadable, 1)
        let other = MaintenanceJournal(home: root).folder
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        for f in [records + "/cln_7.json", other.path + "/cln_8.json"] { try Data("{".utf8).write(to: URL(fileURLWithPath: f)) }
        XCTAssertEqual(history().unreadable, 3)
        chmod(records, 0)
        defer { chmod(records, 0o700) }
        XCTAssertEqual(history().unreadableFolders, 1)
        XCTAssertFalse(text(history()).contains("No cleanup"))
        XCTAssertTrue(text(history()).contains("not complete"))
    }

    // MARK: - The question of the app

    func desk(_ f: Fake, _ released: Set<String> = ["next_build"], _ g: ArtifactGuard? = nil, clock: any SRMClock = SystemClock()) -> ApprovalDesk {
        let sim = SimulatorMaintenance(system: SimulatorMaintenanceTests.System(.init(devices: [], images: []), ManualClock()), coordination: SimulatorMaintenanceTests.Service(), gate: .init(reset: false, runtimeRemoval: false, shutdown: false), journal: MaintenanceJournal(home: root))
        return ApprovalDesk(maintenance: sim, artifacts: service(f, released: released, g), approvals: SingleUseApprovals(clock: clock))
    }

    func testTheQuestionCarriesTheApproval() async throws {
        let f = Fake()
        for (d, code) in [(desk(f, []), "not_released"), (desk(f, ["next_build"], guardian(.inUse)), "in_use")] {
            let r = await d.read(.artifact(target))
            XCTAssertEqual(r.blockers, [code])
            XCTAssertFalse(r.canApprove)
            let o = await d.run(r)
            XCTAssertEqual(o, .refused("not_ready"))
        }
        let clock = ManualClock(), slow = desk(f, clock: clock), late = await slow.read(.artifact(target))
        clock.advance(seconds: SingleUseApprovals.seconds + 1)
        let expired = await slow.run(late)
        XCTAssertEqual(expired, .refused("approval_invalid"))
        XCTAssertEqual(f.calls.withLock { $0 }, [])
        XCTAssertTrue(exists)

        let d = desk(f), r = await d.read(.artifact(target))
        XCTAssertTrue(r.canApprove)
        let done = await d.run(r), again = await d.run(r)
        XCTAssertEqual(done, .done(freeBefore: 1_000, freeAfter: 1_000))
        XCTAssertEqual(again, .refused("approval_invalid"))
        XCTAssertFalse(exists)
    }

    func testTheQuestionForWhatIsLeft() async throws {
        try interrupt(.left, staged: "cln_1.removing", without: ["server/a.js"])
        let d = desk(Fake()), gone = await d.read(.leftover(id: "cln_9")), r = await d.read(.leftover(id: "cln_1"))
        XCTAssertEqual(gone.blockers, ["not_found"])
        let done = await d.run(r)
        XCTAssertEqual(done, .done(freeBefore: 1_000, freeAfter: 1_000))
        XCTAssertFalse(FileManager.default.fileExists(atPath: staging))
    }

    func testTheCommandOnlyReads() async throws {
        let help = await ArtifactCLI.run(["artifacts", root + "/web", "--execute"], .live(), guardian: guardian(), temporary: root)
        XCTAssertEqual(help.exitCode, .usage)
        XCTAssertTrue(exists)
    }
}
