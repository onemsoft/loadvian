#if LOADVIAN_CLEANUP_DEVELOPMENT
import Foundation
import IPCKit
@testable import SRMCLI
import SRMCore
@testable import StorageKit
import XCTest

/// M19: emptying a package cache end to end — scan, plan, approval, isolated service, the tool's command, record, recovery.
/// The tool is a small script here; `testRealTools…` uses the real ones. Everything lies in a disposable marked home.
final class PackageCacheCommandTests: XCTestCase {
    /// Set to the folder of the unpacked official packages to include uv and Yarn 1 (`docs/m19-all-in-one-plan.md` §4.1).
    static let packages = ProcessInfo.processInfo.environment["LOADVIAN_PACKAGE_TOOLS"]
    let fm = FileManager.default
    var base: CleanupCommandTests!
    var home: String { base.home }
    var cache: String { home + "/.npm/_cacache" }

    override func setUpWithError() throws {
        base = CleanupCommandTests()
        try base.setUpWithError()
    }

    override func tearDown() { base.tearDown() }

    func fill(_ relative: String, days: Double = 30) throws {
        for i in 0..<5 {
            let p = home + "/" + relative + "/content/\(i)/data"
            try fm.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try Data(repeating: 0x42, count: 200_000).write(to: URL(fileURLWithPath: p))
        }
        let root = home + "/" + relative
        for f in try fm.subpathsOfDirectory(atPath: root) + [""] {
            try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -days * 86_400)], ofItemAtPath: root + "/" + f)
        }
    }

    /// `$c` is the folder of npm's cache.
    func useFakeNpm(_ body: String, version: String = "11.21.3") throws {
        let script = home + "/fake-npm.sh"
        try ("for c; do :; done\n" + body + "\n").write(toFile: script, atomically: true, encoding: .utf8)
        let tools = [PackageTool.npm: PackageToolProgram(files: ["/bin/sh", script], version: version)]
        var live = LiveCleanupSystem(testHome: try CleanupTestHome(home), toolchain: { BuildToolchain(version: "27.3", build: "27C47") })
        live.toolOverrides = tools
        base.system = CleanupCommandTests.System(live, root: base.system.root)
    }

    func run(_ tool: String = "npm") async throws -> (ExitCode, [String: Any], String?) { try await base.cli(["run", tool]) }

    func testPlanApproveEmptyVerify() async throws {
        try fill(".npm/_cacache")
        try fill(".npm/_npx")
        try useFakeNpm("rm -rf \"$c/_cacache\"")
        let (_, plan, _) = try await base.cli(["plan"])
        let item = try XCTUnwrap((plan["items"] as? [[String: Any]])?.first { $0["scope"] as? String == "package_cache" })
        XCTAssertEqual(item["loadvianCanRun"] as? Bool, true, "\(item)")
        let refused = try await base.cli(["run", "npm"], confirm: { _ in false })
        XCTAssertNotEqual(refused.0, .success)
        XCTAssertTrue(fm.fileExists(atPath: cache))

        var shown = ""
        let (code, data, _) = try await base.cli(["run", "npm"], confirm: { shown = $0; return true })
        XCTAssertEqual(code, .success, "\(data)")
        XCTAssertTrue(shown.contains("npm 11.21.3") && shown.contains("cannot be undone") && shown.contains("Do not start an install with npm") && shown.contains("~/.npm/_cacache"), shown)
        let result = try XCTUnwrap(data["result"] as? [String: Any])
        XCTAssertEqual(result["outcome"] as? String, "deleted")
        XCTAssertEqual((result["removal"] as? [String: Any])?["logicalBytes"] as? Int, 1_000_000)
        XCTAssertFalse(fm.fileExists(atPath: cache))
        XCTAssertTrue(fm.fileExists(atPath: home + "/.npm/_npx/content/0/data"))
        let open = try await base.holds()
        XCTAssertEqual(open.count, 0)
        let id = try XCTUnwrap(result["operationID"] as? String)
        let verified = try await base.cli(["verify", id])
        XCTAssertEqual(verified.0, .success)
        try fill(".npm/_cacache", days: 0)
        let again = try await base.cli(["verify", id])
        XCTAssertEqual(again.0, .success, "a refilled cache is normal")
    }

    func testWhatTheToolReallyDidIsReported() async throws {
        try fill(".npm/_cacache")
        try useFakeNpm("exit 1")
        var r = try await run()
        XCTAssertEqual((r.1["result"] as? [String: Any])?["outcome"] as? String, "failed")
        XCTAssertEqual((r.1["result"] as? [String: Any])?["errorCode"] as? String, "tool_failed")
        try useFakeNpm("exit 0")
        r = try await run()
        XCTAssertEqual((r.1["result"] as? [String: Any])?["errorCode"] as? String, "nothing_removed", "exit 0 is no proof")
        try useFakeNpm("rm -rf \"$c/_cacache/content/0\"; exit 3")
        r = try await run()
        let result = try XCTUnwrap(r.1["result"] as? [String: Any])
        XCTAssertEqual(result["outcome"] as? String, "partially_deleted")
        XCTAssertEqual((result["removal"] as? [String: Any])?["logicalBytes"] as? Int, 200_000)
        // The same with a success of the tool: exit code, data, record, history and text all say "partly" (F-2).
        try fill(".npm/_cacache")
        try useFakeNpm("rm -rf \"$c/_cacache/content/0\"")
        r = try await run()
        XCTAssertEqual(r.0, .partial)
        let rest = try XCTUnwrap(r.1["result"] as? [String: Any]), id = try XCTUnwrap(rest["operationID"] as? String)
        XCTAssertEqual([rest["outcome"] as? String, rest["errorCode"] as? String], ["partially_deleted", "rest_left"])
        let stored = try XCTUnwrap(base.journal.load(id)?.result)
        XCTAssertEqual(stored.outcome, .partiallyDeleted)
        XCTAssertEqual([stored.removal?.rest?.left, stored.removal?.rest?.kept, stored.removal?.rest?.added], [4, 0, 0])
        let shown = CleanupCLI.Text.run(.init(result: stored, endConfirmed: true))
        XCTAssertTrue(shown.contains("Only a part was deleted (rest_left)") && shown.contains("left over: 4 files"), shown)
        let past = try await base.cli(["history"])
        XCTAssertEqual((past.1["operations"] as? [[String: Any]])?.first { $0["id"] as? String == id }?["outcome"] as? String, "partially_deleted")
        XCTAssertTrue(base.journal.all().records.allSatisfy { !$0.hasLeftover }, "the rest is a working cache, not a leftover")
        let open = try await base.holds()
        XCTAssertEqual(open.count, 0)
    }

    func testNothingRunsWhenSomethingIsNotAsApproved() async throws {
        try fill(".npm/_cacache")
        let ran = home + "/ran"
        try useFakeNpm("touch '\(ran)'; rm -rf \"$c/_cacache\"")
        // Another file in the cache, right before the start.
        base.system.beforeRemoval = { [cache] in FileManager.default.createFile(atPath: cache + "/new", contents: Data()) }
        var r = try await run()
        XCTAssertEqual((r.1["result"] as? [String: Any])?["errorCode"] as? String, "content_changed", "\(r)")
        // Now an install seems to be running.
        base.system.beforeRemoval = nil
        r = try await run()
        XCTAssertNotEqual(r.0, .success)
        // Another program than the approved one.
        try fm.removeItem(atPath: cache + "/new")
        try fill(".npm/_cacache")
        base.system.beforeRemoval = { [home] in
            try? "rm -rf /nonexistent\n".write(toFile: home + "/fake-npm.sh", atomically: true, encoding: .utf8)
        }
        r = try await run()
        XCTAssertEqual((r.1["result"] as? [String: Any])?["errorCode"] as? String, "tool_changed", "\(r)")
        // A version nobody checked.
        try useFakeNpm("touch '\(ran)'", version: "12.0.0")
        r = try await run()
        XCTAssertNotEqual(r.0, .success)
        // An open file.
        try useFakeNpm("touch '\(ran)'; rm -rf \"$c/_cacache\"")
        let reader = Process()
        reader.executableURL = URL(fileURLWithPath: "/bin/sleep")
        reader.arguments = ["60"]
        reader.standardInput = try XCTUnwrap(FileHandle(forReadingAtPath: cache + "/content/0/data"))
        try reader.run()
        r = try await run()
        XCTAssertEqual((r.1["result"] as? [String: Any])?["errorCode"] as? String, "open_files", "\(r)")
        reader.terminate()
        reader.waitUntilExit()
        XCTAssertFalse(fm.fileExists(atPath: ran))
        XCTAssertTrue(fm.fileExists(atPath: cache + "/content/0/data"))
        let open = try await base.holds()
        XCTAssertEqual(open.count, 0)
    }

    func testACrashIsSettledFromTheFolder() async throws {
        try useFakeNpm("true")
        for (gone, expected) in [(true, CleanupOutcome.partiallyDeleted), (false, .refused)] {
            try? fm.removeItem(atPath: cache)
            try fill(".npm/_cacache")
            let c = try base.context(instance: "cli-dead")
            let identity = try await base.system.observePackageCache(.npm).get()
            let hold = try await c.coordination.reserve(.cleanPackageCache, target: "npm", planID: "p").get()
            _ = try await c.coordination.begin(hold, identity: CleanupIdentityRecord(XCTUnwrap(identity.fileIdentities))).get()
            var record = CleanupJournalRecord(id: hold.id, operation: .cleanPackageCache, target: .packageCache(tool: .npm), directory: "npm",
                                              label: "npm", location: "~/.npm/_cacache", planID: "p", approvalID: "a", surface: .terminalConfirmation,
                                              identity: identity, startedAt: Date())
            record.phase = .removing
            record.toolFolder = String(cString: realpath(NSTemporaryDirectory(), nil)!) + "/loadvian-tool.aaaaaa"
            try base.journal.save(record)
            if gone { try fm.removeItem(atPath: cache) }
            base.server?.stop()
            try base.startDaemon()
            let r = try await base.cli(["recover"], base.context(instance: "cli-dead"))
            XCTAssertEqual(r.0, .success, "\(r)")
            XCTAssertEqual(base.journal.load(hold.id)?.result?.outcome, expected)
            let open = try await base.holds()
            XCTAssertEqual(open.count, 0)
        }
    }

    /// M20: memory pressure stops it before the start, a second run at the same time is refused, and a cancelled client does not
    /// leave a half-recorded operation.
    func testPressureASecondRunAndCancellation() async throws {
        try fill(".npm/_cacache")
        let count = home + "/count"
        try useFakeNpm("echo x >> '\(count)'; while [ ! -e '\(home)/go' ]; do sleep 0.1; done; rm -rf \"$c/_cacache\"")
        base.system.memory = .warning
        let refused = try await run()
        XCTAssertNotEqual(refused.0, .success)
        XCTAssertFalse(fm.fileExists(atPath: count), "\(refused)")
        base.system.memory = .normal

        let c = try base.context(instance: "cli-first")
        let first = Task { await CleanupCLI.run(["cleanup", "run", "npm", "--json"], c.deps, context: c, confirm: { _ in true }) }
        for _ in 0..<150 where !fm.fileExists(atPath: count) { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertTrue(fm.fileExists(atPath: count))
        let second = try await base.cli(["run", "npm"], base.context(instance: "cli-second"))
        XCTAssertNotEqual(second.0, .success, "\(second)")
        first.cancel()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(fm.createFile(atPath: home + "/go", contents: nil))
        _ = await first.value
        XCTAssertEqual(try String(contentsOfFile: count, encoding: .utf8), "x\n", "the command ran once")
        XCTAssertFalse(fm.fileExists(atPath: cache))
        _ = try await base.cli(["recover"])
        let open = try await base.holds()
        XCTAssertEqual(open.count, 0)
        XCTAssertEqual(base.journal.all().records.filter { $0.result?.outcome == .deleted }.count, 1)
    }

    /// The gate of the user's own files, as shipped.
    func testTheReleaseGateOpensComposerAndSwiftPMOnly() {
        XCTAssertEqual(CleanupReleaseGate.packageCaches, ["composer", "swiftpm"], "a tool is released only by a recorded decision of the Product Owner (D-410, D-417)")
        XCTAssertTrue(CleanupReleaseGate.grants(.deleteBuildProducts, target: nil, in: .default, released: true))
        XCTAssertEqual(CleanupFeatureGate.cleanableTools(testHome: nil), [.composer, .swiftpm])
        XCTAssertEqual(CleanupFeatureGate.cleanableTools(testHome: nil, released: false), [], "not without the general gate")
        XCTAssertFalse(CleanupReleaseGate.grants(.cleanPackageCache, target: nil, in: .default, released: true, packageCaches: ["npm"]))
        for t in PackageTool.allCases {
            XCTAssertEqual(CleanupReleaseGate.grants(.cleanPackageCache, target: t.rawValue, in: .default, released: true), [.composer, .swiftpm].contains(t), t.rawValue)
            // One tool in the list: only this one, only with the general gate, and only if Loadvian runs its command at all.
            let open = PackageTool.allCases.filter { CleanupFeatureGate.mayClean($0, testHome: nil, released: true, packageCaches: [t.rawValue]) }
            XCTAssertEqual(open, t.support == .native ? [t] : [], t.rawValue)
            XCTAssertFalse(CleanupFeatureGate.mayClean(t, testHome: nil, released: false, packageCaches: [t.rawValue]), t.rawValue)
        }
    }

    /// D-417, end to end with the list as shipped: the user's own way (no test home, a production service of its own in a
    /// disposable home) empties Composer's and SwiftPM's cache after the approval. No other tool gets through the plan, the command,
    /// the service or recovery. Only this test's adapter deletes; every program is a script here.
    func testAsShippedOnlyComposerAndSwiftPMAreEmptied() async throws {
        let native = PackageTool.allCases.filter { $0.support == .native }, open: Set<PackageTool> = [.composer, .swiftpm]
        let versions: [PackageTool: String] = [.npm: "11.21.3", .yarn: "1.22.22", .composer: "2.11.3", .pip: "21.2.4", .uv: "0.14.0", .swiftpm: "x"]
        var live = LiveCleanupSystem(testHome: try CleanupTestHome(home), toolchain: { BuildToolchain(version: "27.3", build: "27C47") })
        for t in native {
            try fillRealistic(t)
            let script = home + "/fake-\(t.rawValue).sh", path = home + "/" + t.relativePath
            try "echo ran >> '\(home)/ran-\(t.rawValue)'; rm -rf '\(path)'\n".write(toFile: script, atomically: true, encoding: .utf8)
            live.toolOverrides[t] = PackageToolProgram(files: ["/bin/sh", script], version: versions[t])
        }
        // A test run is a running build itself.
        live.activityOverride = ActivityObservation(observedAt: live.now(), xcodeRunning: false, xcodebuildRunning: false, xctestRunning: false,
                                                    simulatorAppRunning: false, bootedDeviceCount: 0, source: "fixture")
        base.system = CleanupCommandTests.System(live, root: base.system.root)
        base.server?.stop()
        try? fm.removeItem(atPath: home + "/state")
        try base.startDaemon(.default, released: true)
        var c = try base.context()
        c.testHome = nil
        XCTAssertTrue(c.released)

        let (_, plan, _) = try await base.cli(["plan"], c)
        let offered = (plan["items"] as? [[String: Any]] ?? []).filter { $0["scope"] as? String == "package_cache" && $0["loadvianCanRun"] as? Bool == true }
        XCTAssertEqual(Set(offered.compactMap { $0["folder"] as? String }), Set(open.map(\.rawValue)))

        for t in native where !open.contains(t) {
            let r = try await base.cli(["run", t.rawValue], c, confirm: { _ in XCTFail("asked for \(t.rawValue)"); return true })
            XCTAssertEqual(r.2, "not_eligible", t.rawValue)
            guard case .failure(let refusal) = await c.coordination.reserve(.cleanPackageCache, target: t.rawValue, planID: "p") else { XCTFail(t.rawValue); continue }
            XCTAssertEqual(refusal.code, .cleanupNamespaceRefused, t.rawValue)
            // A record that claims an approved, started cleanup opens nothing either.
            let identity = try await base.system.observePackageCache(t).get(), id = "clr_" + String(repeating: "a", count: 32)
            var record = CleanupJournalRecord(id: id, operation: .cleanPackageCache, target: .packageCache(tool: t), directory: t.rawValue, label: t.name,
                                              location: t.displayLocation, planID: "p", approvalID: "a", surface: .terminalConfirmation, identity: identity, startedAt: Date())
            record.phase = .removing
            try base.journal.save(record)
            _ = try await base.cli(["recover"], c)
            let finish = try await base.cli(["finish", id], c, confirm: { _ in XCTFail("asked"); return true })
            XCTAssertEqual(finish.2, "nothing_left", t.rawValue)
            XCTAssertFalse(fm.fileExists(atPath: home + "/ran-" + t.rawValue), t.rawValue)
        }
        for t in open {
            let no = try await base.cli(["run", t.rawValue], c, confirm: { _ in false })
            XCTAssertNotEqual(no.0, .success)
            XCTAssertFalse(fm.fileExists(atPath: home + "/ran-" + t.rawValue), "not without the user's approval")
            let (code, data, _) = try await base.cli(["run", t.rawValue], c)
            XCTAssertEqual(code, .success, "\(t.rawValue) \(data)")
            XCTAssertEqual((data["result"] as? [String: Any])?["outcome"] as? String, "deleted", t.rawValue)
            XCTAssertEqual(try String(contentsOfFile: home + "/ran-" + t.rawValue, encoding: .utf8), "ran\n")
        }
        for t in native { XCTAssertEqual(fm.fileExists(atPath: home + "/" + t.relativePath), !open.contains(t), t.rawValue) }
        XCTAssertTrue(fm.fileExists(atPath: base.build), "build output stays")
    }

    /// The adapter follows the constant on its own, without the service and without a plan: approval and identity do not open it.
    func testAnApprovalDoesNotOpenAClosedTool() async throws {
        try fill(".npm/_cacache")
        try useFakeNpm("rm -rf \"$c/_cacache\"")
        let approved = try await base.system.live.observePackageCache(.npm).get()
        var live = LiveCleanupSystem(toolchain: { nil })
        live.toolOverrides = base.system.live.toolOverrides
        let r = await live.cleanPackageCache(.npm, approved: approved, commit: { _ in XCTFail("started"); return false })
        XCTAssertEqual(r, .refused("production_execution_locked"))
        XCTAssertTrue(fm.fileExists(atPath: cache + "/content/0/data"))
    }

    /// D-407: one named cache of another home, here a synthetic one; everything else of it is refused.
    func testATrialCacheIsTheOnlyOneThatCanBeCleaned() async throws { try await trialCache(realNpm: false) }

    func testATrialCacheIsCleanedByTheRealNpm() async throws {
        guard PackageToolLocator(home: StorageRootResolver().homeDirectory).locate(.npm) != nil else { throw XCTSkip("npm 11 is not installed") }
        try await trialCache(realNpm: true)
    }

    private func trialCache(realNpm: Bool) async throws {
        let user = home + "/user", mine = user + "/.npm/_cacache", other = user + "/Library/Caches/pip"
        try fill("user/.npm/_cacache")
        try fill("user/.npm/_npx")
        try fill("user/Library/Caches/pip/http")
        // npm keeps the ten newest logs of its log folder and deletes the older ones, whatever command runs.
        let logs = user + "/.npm/_logs", names = (10..<25).map { "2026-01-01T00_00_\($0)_000Z-debug-0.log" }
        try fm.createDirectory(atPath: logs, withIntermediateDirectories: true)
        for n in names { XCTAssertTrue(fm.createFile(atPath: logs + "/" + n, contents: Data("log".utf8))) }
        try fill(".npm/_cacache")
        if !realNpm { try useFakeNpm("rm -rf \"$c/_cacache\"") }
        let resolver = StorageRootResolver(homeDirectory: user), service = home + "/service"
        let pilot = try XCTUnwrap(CleanupPilot(cache: "npm", resolver: resolver))
        for n in ["pnpm", "yarn-berry", "homebrew", "x", CleanupCommandTests.dd] { XCTAssertNil(CleanupPilot(cache: n), n) }
        try fm.createDirectory(atPath: service, withIntermediateDirectories: true)
        XCTAssertTrue(fm.createFile(atPath: service + "/loadviand.lock", contents: nil, attributes: [.posixPermissions: 0o600]))
        let still = ProductionStandstill.acquire(stateDirectory: service, socketPath: home + "/none.sock", legacyRunning: { false })
        let tools = realNpm ? [:] : base.system.live.toolOverrides
        let runner: any CommandRunner = realNpm ? GuardedRunner() : ProcessCommandRunner()
        func live(_ test: CleanupTestHome?, _ s: ProductionStandstill?) -> LiveCleanupSystem {
            var l = LiveCleanupSystem(runner: runner, testHome: test, pilot: pilot, standstill: s, toolchain: { BuildToolchain(version: "27.3", build: "27C47") })
            l.toolOverrides = tools
            return l
        }
        let test = try CleanupTestHome(home), trial = live(test, try still.get())
        base.system = CleanupCommandTests.System(trial, root: base.system.root)
        var c = try base.context()
        c.storage.resolver = resolver
        c.pilot = pilot
        // Not while the user's own service runs or may run.
        for problem in [nil, .running, .unknown] as [ProductionStandstill.Problem?] {
            c.standstill = problem.map { .failure($0) }
            let r = try await base.cli(["run", "npm"], c, confirm: { _ in XCTFail("asked"); return true })
            XCTAssertEqual(r.2, (problem ?? .unknown).rawValue)
        }
        c.standstill = still
        for w in [["run", "pip"], ["preview", "pip"], ["run", CleanupCommandTests.dd], ["plan"], ["prune"], ["goal", "recommended"]] {
            let r = try await base.cli(w, c, confirm: { _ in XCTFail("asked"); return true })
            XCTAssertEqual(r.2, "pilot_folder_only", "\(w)")
        }
        // The adapter refuses on its own: another tool, no test home, no standstill, and every DerivedData folder.
        let approved = try await trial.observePackageCache(.npm).get()
        let locked = PackageCacheCleanResult.refused("production_execution_locked")
        var r = await trial.cleanPackageCache(.pip, approved: approved, commit: { _ in XCTFail("started"); return false })
        XCTAssertEqual(r, locked)
        r = await live(nil, try still.get()).cleanPackageCache(.npm, approved: approved, commit: { _ in XCTFail("started"); return false })
        XCTAssertEqual(r, locked)
        r = await live(test, nil).cleanPackageCache(.npm, approved: approved, commit: { _ in XCTFail("started"); return false })
        XCTAssertEqual(r, locked)
        XCTAssertNil(trial.remover("npm"))
        XCTAssertNil(trial.remover(CleanupCommandTests.dd))
        XCTAssertTrue(fm.fileExists(atPath: mine + "/content/0/data"))

        let preview = try await base.cli(["preview", "npm"], c)
        XCTAssertEqual(preview.0, .success, "\(preview)")
        let (code, data, _) = try await base.cli(["run", "npm"], c)
        XCTAssertEqual(code, .success, "\(data)")
        XCTAssertFalse(fm.fileExists(atPath: mine))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: logs).sorted(), names, "the logs stay as they were")
        for kept in [user + "/.npm/_npx/content/0/data", other + "/http/content/0/data", cache + "/content/0/data"] { XCTAssertTrue(fm.fileExists(atPath: kept), kept) }
        let id = try XCTUnwrap((data["result"] as? [String: Any])?["operationID"] as? String)
        XCTAssertNotNil(base.journal.load(id), "the record is in the test home")
        XCTAssertTrue(FileCleanupJournal(homeDirectory: user).all().records.isEmpty)
        let verified = try await base.cli(["verify", id], c)
        XCTAssertEqual(verified.0, .success)
    }

    /// Runs every command in a sandbox that ends it as soon as it touches the real home folder outside its own installation.
    struct GuardedRunner: CommandRunner {
        let inner = ProcessCommandRunner()
        let home = StorageRootResolver().homeDirectory

        func run(_ s: CommandSpec) async throws -> CommandResult {
            var rules = "(version 1)(allow default)(deny file-read* file-write* (subpath \"\(home)\") (with send-signal SIGKILL))"
            for f in [s.executablePath] + s.arguments where f.hasPrefix(home + "/") && f.contains("/bin/") {
                // `…/node/v24/bin/node` and `…/lib/node_modules/npm/bin/npm-cli.js` belong to one installation, as do `…/Herd/bin/*`.
                let parts = f.dropFirst(home.count + 1).split(separator: "/").map(String.init)
                let end = parts.firstIndex(of: "bin") ?? parts.count - 1
                let stop = parts.firstIndex(of: "lib").map { min($0, end) } ?? end
                rules += "(allow file-read* (subpath \"\(home)/\(parts[..<stop].joined(separator: "/"))\"))"
                for i in 0..<stop { rules += "(allow file-read-metadata (literal \"\(([home] + parts[..<i]).joined(separator: "/"))\"))" }
            }
            return try await inner.run(CommandSpec(executablePath: "/usr/bin/sandbox-exec", arguments: ["-p", rules, s.executablePath] + s.arguments, label: s.label,
                                                   timeout: s.timeout, maxStdoutBytes: s.maxStdoutBytes, workingDirectory: s.workingDirectory, extraEnvironment: s.extraEnvironment))
        }
    }

    func testTheGuardEndsAToolThatReadsTheRealHome() async throws {
        let g = GuardedRunner()
        let r = try await g.run(CommandSpec(executablePath: "/bin/ls", arguments: ["-d", g.home + "/Library"], label: "ls", workingDirectory: "/"))
        XCTAssertEqual(r.termination, .signaled(SIGKILL))
        let ok = try await g.run(CommandSpec(executablePath: "/bin/ls", arguments: ["/usr"], label: "ls", workingDirectory: "/"))
        XCTAssertTrue(ok.succeeded)
    }

    /// Approval, service, record and the real command, each on a synthetic cache, without a look at the real home folder.
    func testRealToolsEmptyOnlyTheirOwnSyntheticCache() async throws {
        // Asking Xcode for its version is not part of the cleaning and reads its settings.
        let toolchain = LiveCleanupSystem().toolchain
        var live = LiveCleanupSystem(runner: GuardedRunner(), testHome: try CleanupTestHome(home), toolchain: toolchain)
        live.activityOverride = ActivityObservation(observedAt: live.now(), xcodeRunning: false, xcodebuildRunning: false, xctestRunning: false,
                                                    simulatorAppRunning: false, bootedDeviceCount: 0, source: "fixture")
        if let p = Self.packages {
            let node = try XCTUnwrap(PackageToolLocator(home: StorageRootResolver().homeDirectory).locate(.npm)?.files.first)
            live.toolOverrides[.uv] = PackageToolProgram(files: [p + "/x/uv/uv-aarch64-apple-darwin/uv"])
            live.toolOverrides[.yarn] = PackageToolProgram(files: [node, p + "/x/yarn/package/bin/yarn.js"], version: "1.22.22")
        }
        base.system = CleanupCommandTests.System(live, root: base.system.root)
        var tested: [String] = []
        // pip a second time with a file that it does not know: it ends well and leaves it (TD-4011).
        let runs = PackageTool.allCases.filter { $0.support == .native }.map { ($0, false) } + [(.pip, true)]
        for (tool, foreign) in runs {
            try fillRealistic(tool)
            try plantDecoys(besides: tool)
            let unknown = home + "/" + tool.relativePath + "/decoy"
            if tool == .pip {
                try? fm.removeItem(atPath: unknown)
                if foreign { try "decoy".write(toFile: unknown, atomically: true, encoding: .utf8) }
                for p in [unknown, home + "/" + tool.relativePath] where fm.fileExists(atPath: p) {
                    try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -86_400)], ofItemAtPath: p)
                }
            }
            switch await base.system.observePackageCache(tool) {
            case .success: break
            // Not installed, or a version that was not checked. Everything else is a failure, not a skip.
            case .failure(.toolMissing), .failure(.toolchainUnverified): continue
            case .failure(let p): XCTFail("\(tool.rawValue): \(p)"); continue
            }
            let before = try outside(tool)
            let (code, data, error) = try await run(tool.rawValue)
            let after = try outside(tool)
            XCTAssertGreaterThan(before.count, 20)
            XCTAssertEqual(Set(before.keys).symmetricDifference(after.keys).sorted(), [], "\(tool.rawValue) added or removed something else")
            XCTAssertEqual(before.filter { after[$0.key] != $0.value }.keys.sorted(), [], "\(tool.rawValue) changed something else")
            let result = data["result"] as? [String: Any]
            XCTAssertEqual(code, foreign ? .partial : .success, "\(tool.rawValue) \(data) \(error ?? "")")
            XCTAssertEqual(result?["outcome"] as? String, foreign ? "partially_deleted" : "deleted", tool.rawValue)
            let rest = (result?["removal"] as? [String: Any])?["rest"] as? [String: Any]
            XCTAssertEqual(rest?["left"] as? Int, foreign ? 1 : 0, tool.rawValue)
            XCTAssertEqual(fm.fileExists(atPath: unknown), foreign, tool.rawValue)
            let record = base.journal.load(result?["operationID"] as? String ?? "")
            XCTAssertEqual(record?.phase, .finished, tool.rawValue)
            let folder = try XCTUnwrap(record?.toolFolder)
            XCTAssertFalse(fm.fileExists(atPath: folder))
            XCTAssertTrue(fm.fileExists(atPath: base.build), "other data stays")
            tested.append(tool.rawValue)
        }
        let open = try await base.holds()
        XCTAssertEqual(open.count, 0)
        print("real package tools tested:", tested.joined(separator: ", "))
        if Self.packages != nil { XCTAssertEqual(Set(tested), ["swiftpm", "npm", "yarn", "composer", "pip", "uv"]) }
        if tested.isEmpty { throw XCTSkip("no checked package tool on this Mac") }
    }

    /// What the tool started outlives it: the hold stays until that has ended.
    func testAToolThatStillRunsIsNotSettled() async throws {
        try fill(".npm/_cacache")
        try useFakeNpm("(while [ ! -e '\(home)/go' ]; do sleep 0.2; done; rm -rf \"$c/_cacache\") </dev/null >/dev/null 2>&1 &")
        let r = try await run()
        let result = try XCTUnwrap(r.1["result"] as? [String: Any], "\(r)")
        XCTAssertEqual(result["errorCode"] as? String, "tool_running", "\(result)")
        XCTAssertNotEqual(r.0, .success)
        let id = try XCTUnwrap(result["operationID"] as? String)
        let folder = try XCTUnwrap(base.journal.load(id)?.toolFolder)
        XCTAssertTrue(fm.fileExists(atPath: folder))
        _ = try await base.cli(["recover"])
        var open = try await base.holds()
        XCTAssertEqual(open.count, 1, "still running")
        XCTAssertTrue(fm.createFile(atPath: home + "/go", contents: nil))
        for _ in 0..<50 {
            if OpenHandleScanner.scan(under: folder) != .inUse { break }
            try await Task.sleep(for: .milliseconds(200))
        }
        _ = try await base.cli(["recover"])
        open = try await base.holds()
        XCTAssertEqual(open.count, 0)
        XCTAssertEqual(base.journal.load(id)?.result?.outcome, .partiallyDeleted)
        XCTAssertFalse(fm.fileExists(atPath: folder))
        XCTAssertFalse(fm.fileExists(atPath: cache))
    }

    /// Files a tool could touch: what lies beside its cache, its settings, the other caches and a project (O-5).
    private func plantDecoys(besides tool: PackageTool) throws {
        let parent = (tool.relativePath as NSString).deletingLastPathComponent
        var files = PackageTool.allCases.filter { $0 != tool }.map { $0.relativePath + "/decoy" }
        files += (10..<25).map { ".npm/_logs/2026-01-01T00_00_\($0)_000Z-debug-0.log" }
        files += [parent + "/decoy", parent + "/_npx/a/package.json", parent + "/logs/old.log", ".npmrc", ".yarnrc", ".composer/config.json", ".composer/auth.json",
                  ".config/uv/uv.toml", ".config/pip/pip.conf", ".local/share/uv/tools/decoy", ".swiftpm/configuration/decoy",
                  "Library/Logs/pip/old.log", "project/package.json", "project/package-lock.json", "project/node_modules/a/index.js"]
        try fm.createDirectory(atPath: home + "/Library/Application Support", withIntermediateDirectories: true)
        for f in files where !fm.fileExists(atPath: home + "/" + f) {
            let path = home + "/" + f
            try fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try "decoy".write(toFile: path, atomically: true, encoding: .utf8)
            // Older than the quiet period, so that the other caches can still be cleaned.
            for p in [path, (path as NSString).deletingLastPathComponent] {
                try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -30 * 86_400)], ofItemAtPath: p)
            }
        }
    }

    /// Everything in the synthetic home but the approved folder and Loadvian's own records: type, size, times and identity.
    private func outside(_ tool: PackageTool) throws -> [String: String] {
        let own = [tool.relativePath, "Library/Application Support/Loadvian", "state", "run"]
        var found: [String: String] = [:]
        for f in try fm.subpathsOfDirectory(atPath: home) where !own.contains(where: { f == $0 || f.hasPrefix($0 + "/") }) {
            let a = try fm.attributesOfItem(atPath: home + "/" + f)
            // The folder that holds the cache changes its time when the cache goes; its entries are compared by name.
            let holds = own.contains { $0.hasPrefix(f + "/") }
            let time = holds ? 0 : (a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            found[f] = "\(a[.type] ?? "") \(holds ? 0 : a[.size] ?? 0) \(time) \(a[.systemFileNumber] ?? 0)"
        }
        return found
    }

    private func fillRealistic(_ tool: PackageTool) throws {
        switch tool {
        case .pip: try fill(tool.relativePath + "/http")
        case .composer: try fill(tool.relativePath + "/files")
        case .swiftpm: try fill(tool.relativePath + "/repositories")
        case .uv: try fill(tool.relativePath + "/wheels-v5")
        case .yarn: try fill(tool.relativePath + "/v6")
        default: try fill(tool.relativePath)
        }
        let root = home + "/" + tool.relativePath
        if tool == .uv {
            // uv refuses to empty a folder without the mark of a cache.
            try "Signature: 8a477f597d28d172789f06886806bc55\n".write(toFile: root + "/CACHEDIR.TAG", atomically: true, encoding: .utf8)
            try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -86_400)], ofItemAtPath: root + "/CACHEDIR.TAG")
        }
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -86_400)], ofItemAtPath: root)
    }
}
#endif
