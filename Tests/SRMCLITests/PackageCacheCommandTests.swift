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
        XCTAssertTrue(shown.contains("npm 11.21.3") && shown.contains("cannot be undone") && shown.contains("~/.npm/_cacache"), shown)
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

    /// The gate of the user's own files.
    func testTheReleaseGateIsClosedForPackageCaches() {
        XCTAssertFalse(CleanupReleaseGate.grants(.cleanPackageCache, in: .default, released: true))
        XCTAssertTrue(CleanupReleaseGate.grants(.deleteBuildProducts, in: .default, released: true))
        XCTAssertFalse(CleanupFeatureGate.mayExecute(.cleanPackageCache, testHome: nil, released: true))
    }

    func testRealToolsEmptyOnlyTheirOwnSyntheticCache() async throws {
        var live = LiveCleanupSystem(testHome: try CleanupTestHome(home))
        if let p = Self.packages {
            let node = PackageToolLocator(home: StorageRootResolver().homeDirectory).locate(.npm)?.files.first
            live.toolOverrides[.uv] = PackageToolProgram(files: [p + "/x/uv/uv-aarch64-apple-darwin/uv"])
            if let node { live.toolOverrides[.yarn] = PackageToolProgram(files: [node, p + "/x/yarn/package/bin/yarn.js"], version: "1.22.22") }
        }
        base.system = CleanupCommandTests.System(live, root: base.system.root)
        var tested: [String] = []
        for tool in PackageTool.allCases where tool.support == .native {
            try fillRealistic(tool)
            guard case .success(let approved) = await base.system.observePackageCache(tool) else { continue }
            if tool == .swiftpm || live.toolOverrides[tool] != nil {
                // This test run is a Swift build itself, and the scan knows installed tools only: the cleaner alone.
                let cleaner = PackageCacheCleaner(home: home, runner: ProcessCommandRunner(),
                                                  locator: PackageToolLocator(home: StorageRootResolver().homeDirectory, overrides: live.toolOverrides),
                                                  toolchain: live.toolchain)
                let r = await cleaner.clean(tool, approved: approved, busy: { nil }, commit: { true })
                if case .cleaned(let s) = r { XCTAssertGreaterThanOrEqual(s.logicalBytes, 1_000_000, tool.rawValue) } else { XCTFail("\(tool.rawValue) \(r)") }
                XCTAssertTrue(fm.fileExists(atPath: base.build), "other data stays")
                tested.append(tool.rawValue)
                continue
            }
            let (code, data, error) = try await run(tool.rawValue)
            let result = data["result"] as? [String: Any]
            XCTAssertEqual(code, .success, "\(tool.rawValue) \(data) \(error ?? "")")
            XCTAssertEqual(result?["outcome"] as? String, "deleted", tool.rawValue)
            XCTAssertTrue(fm.fileExists(atPath: base.build), "other data stays")
            tested.append(tool.rawValue)
        }
        print("real package tools tested:", tested.joined(separator: ", "))
        if tested.isEmpty { throw XCTSkip("no checked package tool on this Mac") }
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
