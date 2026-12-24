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
            if use == .inUse { XCTAssertEqual(r, .uncertain("tool_running")) }
            if stays {
                XCTAssertEqual(cleaner.reconcile(.npm, recorded: approved, folder: folder), .unknown(use == .inUse ? "tool_running" : "open_files_unknown"))
                try fm.removeItem(atPath: folder)
            }
        }
    }

    /// M20: how a command ends decides nothing, and what is in the way right before the start does.
    func testTimeoutsLinksAndLateChanges() async throws {
        struct Runner: CommandRunner {
            let body: @Sendable (CommandSpec) throws -> Void
            func run(_ spec: CommandSpec) async throws -> CommandResult {
                try body(spec)
                return CommandResult(label: spec.label, termination: .exited(0), stdout: Data(), stderr: Data())
            }
        }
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
