import Foundation
import SRMCore
@testable import StorageKit
import XCTest

/// M19: package caches — measuring, the tool that is found and the exact command.
final class PackageCacheTests: XCTestCase {
    let fm = FileManager.default
    var home = ""

    override func setUpWithError() throws {
        let r = realpath(NSTemporaryDirectory(), nil)!
        home = String(cString: r) + "/m19-\(UUID().uuidString.prefix(8))"
        free(r)
        try fm.createDirectory(atPath: home, withIntermediateDirectories: true)
    }

    override func tearDown() {
        guard home.contains("/m19-") else { return }
        try? fm.removeItem(atPath: home)
    }

    func write(_ path: String, _ bytes: Int = 1_000) throws {
        let p = home + "/" + path
        try fm.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data(repeating: 1, count: bytes).write(to: URL(fileURLWithPath: p))
    }

    func testMeasuresOneFolderAndFollowsNoLink() throws {
        try write(".npm/_cacache/content/a", 5_000)
        try write(".npm/_npx/tool/b", 9_000)
        try write("outside/big", 50_000)
        try fm.createSymbolicLink(atPath: home + "/.npm/_cacache/link", withDestinationPath: home + "/outside")
        try fm.linkItem(atPath: home + "/outside/big", toPath: home + "/.npm/_cacache/hard")
        let o = try PackageCacheInspector.observe(.npm, home: home).get()
        XCTAssertEqual(o.content.logicalBytes, 5_000, "a hard link frees nothing and the link's target is not counted")
        XCTAssertEqual([o.content.files, o.content.hardLinkedFiles, o.content.symbolicLinks], [2, 1, 1])
        try write(".npm/_cacache/content/a", 5_001)
        XCTAssertNotEqual(try PackageCacheInspector.observe(.npm, home: home).get().content.digest, o.content.digest)
    }

    func testAReplacedFolderAndACancelledScanGiveNoSize() throws {
        try write("elsewhere/a")
        try fm.createDirectory(atPath: home + "/Library/Caches", withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: home + "/Library/Caches/pip", withDestinationPath: home + "/elsewhere")
        XCTAssertEqual(PackageCacheInspector.observe(.pip, home: home), .failure(.symbolicLink))
        XCTAssertEqual(PackageCacheInspector.observe(.uv, home: home), .failure(.missing))
        try write(".cache/uv/a")
        XCTAssertEqual(PackageCacheInspector.observe(.uv, home: home, isCancelled: { true }), .failure(.cancelled))
        let found = PackageCacheInspector.measureAll(home: home, locator: PackageToolLocator(home: home, prefixes: []), at: Date())
        XCTAssertEqual(found.map(\.tool), [.pip, .uv])
        XCTAssertNil(found[0].content)
        XCTAssertFalse(found[1].programFound)
    }

    func testOnlyCheckedVersionsAreAccepted() {
        for (t, good, bad) in [(PackageTool.npm, "11.21.3", "10.9.0"), (.yarn, "1.22.22", "1.21.1"), (.composer, "2.11.3", "2.2.0"),
                               (.pip, "21.2.4", "25.0"), (.uv, "0.14.0", "0.15.1")] {
            XCTAssertTrue(t.isVerified(good), t.rawValue)
            XCTAssertFalse(t.isVerified(bad), t.rawValue)
            XCTAssertFalse(t.isVerified("x"), t.rawValue)
        }
        XCTAssertEqual(PackageCacheCleaner.version("Composer version 2.11.3 2026-11-02 10:00:00"), "2.11.3")
        XCTAssertEqual(PackageCacheCleaner.version("pip 21.2.4 from /x/pip (python 3.9)"), "21.2.4")
        XCTAssertNil(PackageCacheCleaner.version("command not found"))
    }

    func testEveryCommandNamesTheFolderAndNothingIsForcedOnUv() {
        for t in PackageTool.allCases where t.support == .native {
            let cache = "/h/" + t.relativePath
            let args = PackageCacheCleaner.arguments(t, script: [], cache: cache, work: "/w")
            let env = PackageCacheCleaner.environment(t, "/w", cache: cache)
            let named = args + env.values
            XCTAssertTrue(named.contains(t == .npm ? "/h/.npm" : cache), t.rawValue)
            XCTAssertEqual([env["HOME"], env["CFFIXED_USER_HOME"]], ["/w", "/w"], "Foundation ignores HOME")
        }
        XCTAssertFalse(PackageCacheCleaner.arguments(.uv, script: [], cache: "/c", work: "/w").contains("--force"))
        for t in PackageTool.allCases where t.support != .native {
            XCTAssertEqual(PackageCacheCleaner.arguments(t, script: [], cache: "/c", work: "/w"), [])
        }
    }

    func testAProgramThatOthersCanChangeIsNotUsed() throws {
        try write(".local/bin/uv")
        let uv = home + "/.local/bin/uv"
        let locator = PackageToolLocator(home: home, prefixes: [])
        XCTAssertNotNil(locator.locate(.uv))
        for mode in [0o777, 0o775] as [mode_t] {
            chmod(uv, mode)
            XCTAssertNil(locator.locate(.uv))
        }
        chmod(uv, 0o755)
        chmod(home + "/.local/bin", 0o777)
        XCTAssertNil(locator.locate(.uv))
        chmod(home + "/.local/bin", 0o755)
        let before = PackageToolLocator.stamp([uv])
        try write(".local/bin/uv", 2_000)
        XCTAssertNotEqual(PackageToolLocator.stamp([uv]), before, "an update needs a new approval")
    }

    /// The private folder is the only sign of a running tool: it stays unless nothing is known to use it.
    func testThePrivateFolderStaysUnlessItIsKnownToBeUnused() async throws {
        let tool = home + "/npm.sh"
        try write("npm.sh")
        for (use, stays) in [(OpenUse.none, false), (.unknown, true), (.inUse, true)] {
            try "for c; do :; done\nrm -rf \"$c/_cacache\"\n".write(toFile: tool, atomically: true, encoding: .utf8)
            try write(".npm/_cacache/a")
            let cache = home + "/.npm/_cacache"
            for p in [cache + "/a", cache] { try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -86_400)], ofItemAtPath: p) }
            let cleaner = PackageCacheCleaner(home: home, runner: ProcessCommandRunner(),
                                              locator: PackageToolLocator(home: home, overrides: [.npm: .init(files: ["/bin/sh", tool], version: "11.21.3")]),
                                              toolchain: { nil }, openUse: { $0 == cache ? .none : use })
            let approved = try await cleaner.observe(.npm).get()
            var folder = ""
            let r = await cleaner.clean(.npm, approved: approved, busy: { nil }, commit: { folder = $0; return true })
            XCTAssertTrue(PackageCacheCleaner.isPrivateFolder(folder))
            XCTAssertEqual(fm.fileExists(atPath: folder), stays, "\(use)")
            // The tool ended well, and still: not knowing is not "it has ended" (TD-4018).
            if use == .inUse { XCTAssertEqual(r, .uncertain("tool_running")) }
            if use == .unknown { XCTAssertEqual(r, .uncertain("open_files_unknown")) }
            if stays {
                XCTAssertEqual(cleaner.reconcile(.npm, recorded: approved, folder: folder), .unknown(use == .inUse ? "tool_running" : "open_files_unknown"))
                try fm.removeItem(atPath: folder)
            }
        }
    }

    /// Runs a closure in place of the tool.
    struct Runner: CommandRunner {
        let body: @Sendable (CommandSpec) throws -> Void
        func run(_ spec: CommandSpec) async throws -> CommandResult {
            try body(spec)
            return CommandResult(label: spec.label, termination: .exited(0), stdout: Data(), stderr: Data())
        }
    }

    static let versions: [PackageTool: String] = [.npm: "11.21.3", .composer: "2.11.3", .pip: "21.2.4", .uv: "0.14.0", .yarn: "1.22.22"]

    /// Empties the synthetic cache of `tool` after `files` were put there; `body` gets the folder of the cache.
    func clean(_ tool: PackageTool, _ files: [String], _ body: @escaping @Sendable (String) throws -> Void) async throws -> PackageCacheCleanResult {
        let cache = home + "/" + tool.relativePath
        try? fm.removeItem(atPath: cache)
        for f in files { try write(tool.relativePath + "/" + f, 5_000) }
        for f in try fm.subpathsOfDirectory(atPath: cache) + [""] {
            try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -86_400)], ofItemAtPath: cache + "/" + f)
        }
        try write("tool.sh")
        let program = PackageToolProgram(files: ["/bin/sh", home + "/tool.sh"], version: Self.versions[tool])
        let c = PackageCacheCleaner(home: home, runner: Runner { _ in try body(cache) }, locator: PackageToolLocator(home: home, overrides: [tool: program]),
                                    toolchain: { BuildToolchain(version: "27.3", build: "27C47") }, openUse: { _ in .none })
        return await c.clean(tool, approved: try await c.observe(tool).get(), busy: { nil }, commit: { _ in true })
    }

    /// M20-R1, F-2 (D-414): a tool that reports success has cleaned its cache only when nothing approved is left.
    func testSuccessIsJudgedByWhatIsLeft() async throws {
        let rests: [PackageTool: [String]] = [
            .swiftpm: ["manifests/ManifestLoading/a.dia", "manifests/manifest.db-shm", "manifests/manifest.db-wal", "package-collection.db"],
            .pip: ["selfcheck/x"], .uv: [".lock"], .npm: [], .composer: [], .yarn: [],
        ]
        for tool in PackageTool.allCases where tool.support == .native {
            let kept = try XCTUnwrap(rests[tool]), files = ["packages/a", "packages/b", "packages/c"]
            var r = try await clean(tool, files + kept) { try FileManager.default.removeItem(atPath: $0 + "/packages") }
            guard case .cleaned(let s, nil) = r else { return XCTFail("\(tool) \(r)") }
            XCTAssertEqual([s.deleted, Int(s.logicalBytes), s.rest!.left, s.rest!.kept, s.rest!.added], [4, 15_000, 0, kept.count, 0], tool.rawValue)

            // The command ends well and leaves one package.
            r = try await clean(tool, files + kept) { for f in ["a", "b"] { unlink($0 + "/packages/" + f) } }
            guard case .partial(let p, "rest_left") = r else { return XCTFail("\(tool) \(r)") }
            XCTAssertEqual([p.deleted, Int(p.logicalBytes), p.rest!.left, p.rest!.kept], [2, 10_000, 1, kept.count], tool.rawValue)
            XCTAssertEqual(p.allocatedBytes, 2 * p.rest!.leftBytes)

            r = try await clean(tool, files + kept) { _ in }
            XCTAssertEqual(r, .unchanged("nothing_removed"), tool.rawValue)
        }
    }

    func testOtherChangesDoNotHideWhatIsLeft() async throws {
        let files = ["x/a", "x/b"]
        // New files, more than were removed: counting alone would say that nothing happened.
        var r = try await clean(.npm, files) { c in
            unlink(c + "/x/a")
            for i in 0..<5 { FileManager.default.createFile(atPath: c + "/new\(i)", contents: Data(count: 90_000)) }
        }
        guard case .partial(let s, "rest_left") = r else { return XCTFail("\(r)") }
        XCTAssertEqual([s.deleted, Int(s.logicalBytes), s.rest!.left, s.rest!.added], [1, 5_000, 1, 5])
        // Everything approved is gone and an install filled it again.
        r = try await clean(.npm, files) { c in
            try FileManager.default.removeItem(atPath: c + "/x")
            try FileManager.default.createDirectory(atPath: c + "/x", withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: c + "/x/a", contents: Data(count: 5_000))
        }
        guard case .cleaned(let t, nil) = r else { return XCTFail("\(r)") }
        XCTAssertEqual([t.deleted, t.rest!.left, t.rest!.added], [3, 0, 1])
        // Moved or rewritten is not removed.
        r = try await clean(.npm, files) { c in
            rename(c + "/x", c + "/old")
            try Data(count: 1).write(to: URL(fileURLWithPath: c + "/old/a"))
        }
        guard case .partial(let u, _) = r else { return XCTAssertEqual(r, .unchanged("nothing_removed")) }
        XCTAssertGreaterThan(u.rest!.left, 0)
    }

    func testAnUnreadableResultIsNeverASuccess() async throws {
        let r = try await clean(.npm, ["x/a", "y/b"]) { c in
            try FileManager.default.removeItem(atPath: c + "/x")
            chmod(c + "/y", 0)
        }
        chmod(home + "/.npm/_cacache/y", 0o755)
        XCTAssertEqual(r, .uncertain("unreadable"))
        // Everything is gone although the tool ended badly: the folder counts, and what the tool said is kept.
        let late = CommandError.timedOut(label: "npm", timeoutMilliseconds: 1)
        guard case .cleaned(_, "tool_timeout") = try await clean(.npm, ["a"], { unlink($0 + "/a"); throw late }) else { return XCTFail("gone") }
    }

    /// TD-4011: pip 21.2 leaves the format of newer versions. Nothing is started and no other deletion takes its place.
    func testANewerPipCacheIsRefusedAndOnlyARestIsEmpty() async throws {
        for (files, problem) in [(["http/a", "http-v2/b"], CleanupPathProblem.toolUnverified), (["selfcheck/x"], .alreadyEmpty)] {
            do {
                let r = try await clean(.pip, files) { _ in XCTFail("started") }
                XCTFail("\(r)")
            } catch { XCTAssertEqual(error as? CleanupPathProblem, problem) }
        }
        let f = PackageCacheInspector.measureAll(home: home, locator: PackageToolLocator(home: home), tools: [.pip], at: Date())
        XCTAssertEqual(f.first?.removableBytes, 0)
        XCTAssertGreaterThan(f.first?.content?.allocatedBytes ?? 0, 0)
    }

    /// M20: how a command ends decides nothing, and what is in the way right before the start does.
    func testTimeoutsLinksAndLateChanges() async throws {
        let cache = home + "/.npm/_cacache"
        try write("npm.sh")
        try write("private/keep", 7_000)
        func fresh() throws {
            try? fm.removeItem(atPath: cache)
            for f in ["a", "b"] { try write(".npm/_cacache/" + f) }
            for p in [cache + "/a", cache + "/b", cache] { try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -86_400)], ofItemAtPath: p) }
        }
        func cleaner(_ body: @escaping @Sendable (CommandSpec) throws -> Void) -> PackageCacheCleaner {
            PackageCacheCleaner(home: home, runner: Runner(body: body),
                                locator: PackageToolLocator(home: home, overrides: [.npm: .init(files: ["/bin/sh", home + "/npm.sh"], version: "11.21.3")]),
                                toolchain: { nil }, openUse: { _ in .none })
        }
        let late = CommandError.timedOut(label: "npm", timeoutMilliseconds: 1)
        // Out of time: what is really gone is read from the folder.
        try fresh()
        var c = cleaner { _ in unlink(cache + "/a"); throw late }
        var approved = try await c.observe(.npm).get()
        guard case .partial(let s, "tool_timeout") = await c.clean(.npm, approved: approved, busy: { nil }, commit: { _ in true }) else { return XCTFail("timeout") }
        XCTAssertEqual([s.deleted, Int(s.logicalBytes)], [1, 1_000])
        try fresh()
        c = cleaner { _ in throw late }
        approved = try await c.observe(.npm).get()
        var r = await c.clean(.npm, approved: approved, busy: { nil }, commit: { _ in true })
        XCTAssertEqual(r, .unchanged("tool_timeout"))

        // From here on the command must never start.
        c = cleaner { _ in XCTFail("started") }
        r = await c.clean(.npm, approved: approved, busy: { "active_build_or_test" }, commit: { _ in true })
        XCTAssertEqual(r, .refused("active_build_or_test"))
        r = await c.clean(.npm, approved: approved, busy: { nil }, commit: { _ in false })
        XCTAssertEqual(r, .refused("journal_failed"), "nothing runs without its record")
        r = await c.clean(.pip, approved: approved, busy: { nil }, commit: { _ in true })
        XCTAssertEqual(r, .refused("identity_changed"), "an approval belongs to one tool")
        // The folder was replaced: by an equal one, by a link, and through its parent.
        try fresh()
        r = await c.clean(.npm, approved: approved, busy: { nil }, commit: { _ in true })
        XCTAssertEqual(r, .refused("content_changed"), "same names and sizes, another folder")
        try fm.removeItem(atPath: cache)
        try fm.createSymbolicLink(atPath: cache, withDestinationPath: home + "/private")
        r = await c.clean(.npm, approved: approved, busy: { nil }, commit: { _ in true })
        XCTAssertEqual(r, .refused("content_changed"))
        try fm.removeItem(atPath: cache)
        try fm.moveItem(atPath: home + "/.npm", toPath: home + "/moved")
        try write("elsewhere/_cacache/a")
        try fm.createSymbolicLink(atPath: home + "/.npm", withDestinationPath: home + "/elsewhere")
        r = await c.clean(.npm, approved: approved, busy: { nil }, commit: { _ in true })
        XCTAssertEqual(r, .refused("content_changed"))
        XCTAssertTrue(fm.fileExists(atPath: home + "/private/keep") && fm.fileExists(atPath: home + "/elsewhere/_cacache/a"))
    }

    func testOnlyAPrivateFolderOfLoadvianIsAccepted() {
        let tmp = (home as NSString).deletingLastPathComponent
        XCTAssertTrue(PackageCacheCleaner.isPrivateFolder(tmp + "/loadvian-tool.abc123"))
        for p in [home, "/loadvian-tool.abc123", tmp + "/loadvian-tool.abc123/x", tmp + "/loadvian-tool.", tmp + "/../loadvian-tool.abc123"] {
            XCTAssertFalse(PackageCacheCleaner.isPrivateFolder(p), p)
        }
    }

    /// An installation that was not checked, such as a newer Python in front, does not hide a checked one.
    func testEveryInstallationIsTried() throws {
        for p in ["a", "b"] {
            try write(p + "/bin/python3")
            chmod(home + "/" + p + "/bin/python3", 0o755)
        }
        let found = PackageToolLocator(home: home, prefixes: [home + "/a", home + "/b"]).installations(.pip)
        XCTAssertEqual(found.prefix(2).map { $0.files[0] }, [home + "/a/bin/python3", home + "/b/bin/python3"])
    }

    func testTheReviewSaysWhatCanBeDone() throws {
        let now = Date(timeIntervalSince1970: 1_796_119_200)
        var context = DemoStorageFixture.context
        func candidate(_ t: PackageTool) throws -> CleanupCandidate {
            try XCTUnwrap(CleanupReviewBuilder.review(DemoStorageFixture.inventory(at: now), context: context).candidates.first { $0.target == .packageCache(tool: t) })
        }
        XCTAssertNil(try candidate(.npm).operation, "the gate is closed")
        XCTAssertEqual(try candidate(.npm).blockers, [.awaitingValidation], "possible, but not released")
        XCTAssertEqual(try candidate(.npm).cleanupClass, .requiresReview)
        XCTAssertEqual(try candidate(.pnpm).blockers, [.notExecutable], "Loadvian has no way at all")
        context.cleanableTools = [.composer]
        XCTAssertEqual(try candidate(.composer).operation, .cleanPackageCache)
        XCTAssertNil(try candidate(.npm).operation, "another tool opens nothing")
        context.cleanableTools = [.npm, .pnpm, .yarnBerry]
        XCTAssertEqual(try candidate(.npm).operation, .cleanPackageCache)
        XCTAssertEqual(try candidate(.npm).cleanupClass, .potentiallyEligible)
        XCTAssertNil(try candidate(.pnpm).operation)
        XCTAssertEqual(try candidate(.yarnBerry).cleanupClass, .protected)
        context.runningWorkloads = 1
        XCTAssertEqual(try candidate(.npm).cleanupClass, .blockedByActiveWork)
        context.runningWorkloads = nil
        XCTAssertNil(try candidate(.npm).operation, "unknown is not idle")
    }
}
