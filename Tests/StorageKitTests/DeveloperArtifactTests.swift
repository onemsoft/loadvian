import Darwin
import Foundation
@testable import StorageKit
import XCTest

/// M21-F and G: recognition, eligibility and removal of build output in synthetic projects inside a temporary folder.
final class DeveloperArtifactTests: XCTestCase {
    var root = ""
    let later = Date().addingTimeInterval(7_200)

    override func setUpWithError() throws {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("art-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        let r = try XCTUnwrap(realpath(d.path, nil))
        root = String(cString: r)
        free(r)
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: root) }

    func write(_ path: String, _ text: String = "x") throws {
        let u = URL(fileURLWithPath: root + "/" + path)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: u)
    }

    func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: root + "/" + path) }

    func swift(_ p: String = "pkg") throws -> ArtifactTarget {
        try write(p + "/Package.swift")
        try write(p + "/.build/workspace-state.json", #"{"version": 7, "object": {"dependencies": []}}"#)
        try write(p + "/.build/.lock", "2147483646")
        try write("locks/" + SwiftBuildLock.name(build: root + "/" + p + "/.build"), "")
        try write(p + "/.build/arm64-apple-macosx/debug/App.build/main.o", String(repeating: "o", count: 9_000))
        try write(p + "/.build/notes.log", "kept by a person")
        return .init(provider: .swiftPM, project: root + "/" + p, container: root + "/" + p + "/.build", name: "arm64-apple-macosx")
    }

    func next(_ p: String = "web") throws -> ArtifactTarget {
        try write(p + "/package.json", #"{"dependencies": {"next": "16.0.0"}}"#)
        try write(p + "/.next/build-manifest.json", #"{"pages": {}}"#)
        try write(p + "/.next/package.json", "{}")
        try write(p + "/.next/server/a.js", String(repeating: "j", count: 9_000))
        try write(p + "/.next/static/b.js")
        try installNext(in: root + "/" + p)
        return .init(provider: .nextJS, project: root + "/" + p, container: root + "/" + p, name: ".next")
    }

    func xcode(_ p: String = "ios") throws -> ArtifactTarget {
        try write(p + "/App.xcodeproj/project.pbxproj")
        let plist = try PropertyListSerialization.data(fromPropertyList: ["WorkspacePath": root + "/" + p + "/App.xcodeproj"], format: .xml, options: 0)
        try write(p + "/dd/info.plist", String(decoding: plist, as: UTF8.self))
        try write(p + "/dd/Build/Products/Debug-iphonesimulator/App.app/App")
        let db = root + "/" + p + "/dd/Build/Intermediates.noindex/XCBuildData/build.db"
        try write(p + "/dd/Build/Intermediates.noindex/XCBuildData/x")
        var header = Data("SQLite format 3\0".utf8) + Data(count: 84)
        (header[18], header[19]) = (1, 1)
        try header.write(to: URL(fileURLWithPath: db))
        return .init(provider: .xcodeBuild, project: root + "/" + p, container: root + "/" + p + "/dd", name: "Build")
    }

    func guardian(_ use: OpenUse = .none, busy: String? = nil, now: Date? = nil, next: @escaping @Sendable (String) -> String? = { _ in nil }) -> ArtifactGuard {
        let t = now ?? later
        return ArtifactGuard(openUse: { _ in use }, busy: { _ in busy }, now: { t }, lockFolder: root + "/locks", next: NextProject(running: next))
    }

    func all() throws -> [ArtifactTarget] { try [swift(), next(), xcode()] }

    // MARK: - Recognition

    func testWhatTheToolsWroteIsRecognized() throws {
        for t in try all() {
            XCTAssertEqual(ArtifactRecognizer.targets(in: t.project), [t])
            let r = guardian().review(t)
            XCTAssertEqual(r.blockers, [], t.provider.rawValue)
            XCTAssertTrue(r.isEligible)
            XCTAssertGreaterThan(try XCTUnwrap(r.allocatedBytes), 0)
            XCTAssertTrue(ArtifactTarget.isHoldTarget(t.holdTarget))
            XCTAssertFalse(t.holdTarget.contains("/"))
        }
    }

    func testANameOrAGitIgnoreIsNoProof() throws {
        try write("a/.gitignore", ".next\n.build\nbuild\n")
        try write("a/.next/x")
        try write("a/.build/arm64-apple-macosx/debug/x")
        try write("a/build/x")
        XCTAssertEqual(ArtifactRecognizer.targets(in: root + "/a"), [])
        // One piece of evidence missing at a time.
        let cases: [(() throws -> ArtifactTarget, String)] = [
            (swift, "Package.swift"), (swift, ".build/workspace-state.json"), (swift, ".build/arm64-apple-macosx/debug"),
            (next, "package.json"), (next, ".next/build-manifest.json"), (next, ".next/server"),
            (xcode, "App.xcodeproj"), (xcode, "dd/info.plist"), (xcode, "dd/Build/Intermediates.noindex/XCBuildData/build.db"),
        ].map { f, p in ({ try f("case-" + UUID().uuidString) }, p) }
        for (make, piece) in cases {
            let t = try make()
            try FileManager.default.removeItem(atPath: t.project + "/" + piece)
            XCTAssertEqual(ArtifactRecognizer.targets(in: t.project), [], piece)
            XCTAssertFalse(guardian().review(t).isEligible, piece)
        }
    }

    func testDerivedDataOfAnotherProjectIsNotOurs() throws {
        let t = try xcode()
        let plist = try PropertyListSerialization.data(fromPropertyList: ["WorkspacePath": "/elsewhere/App.xcodeproj"], format: .xml, options: 0)
        try plist.write(to: URL(fileURLWithPath: t.container + "/info.plist"))
        XCTAssertEqual(ArtifactRecognizer.targets(in: t.project), [])
    }

    // MARK: - Eligibility

    func testWhatStopsEveryKind() throws {
        for t in try all() {
            func blockers(_ g: ArtifactGuard) -> [ArtifactBlocker] { g.review(t).blockers }
            XCTAssertEqual(blockers(guardian(.inUse)), [.inUse])
            XCTAssertEqual(blockers(guardian(.unknown)), [.useUnknown])
            XCTAssertEqual(blockers(guardian(busy: "x")), [.toolRunning])
            XCTAssertEqual(blockers(guardian(busy: "toolchain_unverified")), [.toolchainUnverified])
            XCTAssertEqual(blockers(guardian(now: Date())), [.recentActivity])
            let folder = String(t.path.dropFirst(root.count + 1))
            let inside = folder + (t.provider == .nextJS ? "/server/" : t.provider == .swiftPM ? "/release/" : "/Products/")
            for (name, expected) in [("App.ipa", ArtifactBlocker.distribution), ("data.sqlite", .protectedContent), ("work.patch", .protectedContent), (".env", .protectedContent), ("Old.xcarchive/x", .protectedContent), ("App.app.dSYM/x", .distribution)] {
                try write(inside + name)
                XCTAssertTrue(blockers(guardian()).contains(expected), "\(t.provider.rawValue) \(name)")
                try FileManager.default.removeItem(atPath: root + "/" + inside + name.split(separator: "/")[0])
            }
            try write(folder + "/my notes.txt")
            XCTAssertEqual(blockers(guardian()), [.unexpectedContent], "a file of the user on the first level")
        }
    }

    func testTrackedOrUnclearGitStops() throws {
        let t = try next()
        try write("web/.git/HEAD", "ref: refs/heads/main")
        XCTAssertEqual(guardian().review(t).blockers, [.gitUnknown], "a repository without an index proves nothing")
        try gitIndex(["package.json"]).write(to: URL(fileURLWithPath: root + "/web/.git/index"))
        XCTAssertTrue(guardian().review(t).isEligible)
        try gitIndex([".next/server/a.js", "package.json"]).write(to: URL(fileURLWithPath: root + "/web/.git/index"))
        XCTAssertEqual(guardian().review(t).blockers, [.trackedByGit])
        try Data("DIRC".utf8).write(to: URL(fileURLWithPath: root + "/web/.git/index"))
        XCTAssertEqual(guardian().review(t).blockers, [.gitUnknown])
        for (name, damage) in [("one bit", { $0[70] ^= 1 }), ("the checksum", { $0[$0.count - 1] ^= 1 }), ("no checksum (index.skipHash)", { d in d.replaceSubrange(d.count - 20..<d.count, with: Data(count: 20)) }),
                               ("cut", { $0.removeLast(8) }), ("more behind it", { $0.append(0) })] as [(String, (inout Data) -> Void)] {
            var d = gitIndex(["package.json"])
            damage(&d)
            try d.write(to: URL(fileURLWithPath: root + "/web/.git/index"))
            XCTAssertEqual(guardian().review(t).blockers, [.gitUnknown], name)
        }
        try gitIndex(["package.json"]).write(to: URL(fileURLWithPath: root + "/web/.git/index"))
        XCTAssertTrue(guardian().review(t).isEligible)
        for name in ["index.lock", "sharedindex.0"] {
            try write("web/.git/" + name)
            XCTAssertEqual(guardian().review(t).blockers, [.gitUnknown], name)
            try FileManager.default.removeItem(atPath: root + "/web/.git/" + name)
        }
        try FileManager.default.removeItem(atPath: root + "/web/.git")
        try write("web/.git", "gitdir: /elsewhere")
        XCTAssertEqual(guardian().review(t).blockers, [.gitUnknown], "a linked worktree")
    }

    /// N-1 (b): git stores the bytes of a name; one that is no text is no answer, wherever it stands before the end.
    func testANameThatIsNoTextIsNoAnswer() throws {
        for bad in [[0xFF], [0x61, 0x2F, 0xC3, 0x28], [0xED, 0xA0, 0x80], [0xC0, 0xAF]] as [[UInt8]] {
            let d = gitIndex(names: [bad, Array("b".utf8)])
            XCTAssertNotNil(GitIndex.checksum([UInt8](d)))
            XCTAssertNil(GitIndex.tracks("a/.next", index: [UInt8](d)))
        }
        let t = try next()
        try write("web/.git/HEAD", "ref: refs/heads/main")
        try gitIndex(names: [Array("package.json".utf8), [0x73, 0xFF, 0x2E, 0x6A, 0x73]]).write(to: URL(fileURLWithPath: root + "/web/.git/index"))
        let r = guardian().review(t)
        XCTAssertEqual(r.blockers, [.gitUnknown])
        XCTAssertFalse(r.isEligible)
    }

    func testAChangeOfTheIndexEndsTheApproval() throws {
        let index = URL(fileURLWithPath: root + "/web/.git/index")
        let t = try next()
        try write("web/.git/HEAD", "ref: refs/heads/main")
        try gitIndex(["package.json"]).write(to: index)
        let id = try approved(t)
        XCTAssertNotNil(id.gitIndex)
        // Before the removal, also when the folder itself is not concerned, and when the index or the repository is gone.
        for change in [{ try gitIndex(["package.json", "src/a.js"]).write(to: index) }, { try FileManager.default.removeItem(at: index) },
                       { try FileManager.default.removeItem(atPath: self.root + "/web/.git") }] as [() throws -> Void] {
            try change()
            guard case .refused = ArtifactRemover(guardian()).remove(id, token: "cln_1", saveManifest: { _ in true }, commit: { XCTFail("committed"); return true }) else { return XCTFail() }
            XCTAssertTrue(exists("web/.next/server/a.js"))
        }
        // While the folder is already in staging: it goes back.
        for (n, d) in [gitIndex(["package.json", "z"]), gitIndex([".next/server/a.js"]), Data("DIRC".utf8)].enumerated() {
            try write("web/.git/HEAD", "ref: refs/heads/main")
            try gitIndex(["package.json"]).write(to: index)
            let time = later
            let g = ArtifactGuard(openUse: {
                if $0.contains(StagingArea.name) { try? d.write(to: index) }
                return .none
            }, busy: { _ in nil }, now: { time }, lockFolder: nil, next: NextProject { _ in nil })
            XCTAssertEqual(ArtifactRemover(g).remove(try approved(t), token: "cln_x\(n)", saveManifest: { _ in true }, commit: { XCTFail("committed"); return true }), .restored("git_index_changed"))
            XCTAssertTrue(exists("web/.next/server/a.js"))
        }
    }

    // MARK: - Next.js (TD-4022)

    func testABuildOrServerOfNextStops() throws {
        let t = try next()
        for lock in NextProject.locks {
            try write("web/.next/" + lock)
            XCTAssertTrue(guardian().review(t).isEligible, "left by a build that was killed: nobody holds it")
            let fd = open(t.path + "/" + lock, O_RDONLY)
            XCTAssertEqual(flock(fd, LOCK_EX | LOCK_NB), 0)
            XCTAssertEqual(guardian().review(t).blockers, [.toolRunning], lock)
            close(fd)
        }
        XCTAssertEqual(guardian(next: { _ in NextProcesses.running }).review(t).blockers, [.toolRunning])
        XCTAssertEqual(guardian(next: { _ in NextProcesses.unknown }).review(t).blockers, [.useUnknown])
    }

    func testANextThatTakesNoLockIsRefused() throws {
        let t = try next()
        let n = "web/node_modules/"
        for gone in ["next/dist/build/lockfile.js", "@next/swc-darwin-arm64/next-swc.darwin-arm64.node", "next/dist/server/lib/router-utils/setup-dev-bundler.js", "next/dist/build/index.js", "next"] {
            try FileManager.default.removeItem(atPath: root + "/" + n + gone)
            XCTAssertEqual(guardian().review(t).blockers, [.interlockUnavailable], gone)
            try installNext(in: root + "/web")
        }
        try installNext(in: root + "/web", config: "lockDistDir: false,")
        XCTAssertEqual(guardian().review(t).blockers, [.interlockUnavailable])
        try installNext(in: root + "/web")
        try write("web/next.config.ts", "export default { experimental: { lockDistDir: false } }")
        XCTAssertEqual(guardian().review(t).blockers, [.interlockUnavailable])
        try write("web/next.config.ts", "export default {}")
        XCTAssertTrue(guardian().review(t).isEligible)
        // Installed at the root of a monorepo.
        try FileManager.default.moveItem(atPath: root + "/web/node_modules", toPath: root + "/node_modules")
        XCTAssertTrue(guardian().review(t).isEligible)
    }

    /// Everything that can begin between the review and the move, seen after the move.
    func testABuildThatBeganJustBeforeTheMovePutsTheFolderBack() throws {
        let time = later
        // A build that has its lock: the file is made and taken after the contents were compared, so the comparison finds it too.
        let t = try next()
        try write("web/.next/lock")
        let id = try approved(t)
        final class Box: @unchecked Sendable { var fd: Int32 = -1; var moved = false }
        let box = Box(), path = t.path
        func g(_ late: @escaping @Sendable () -> Void = {}, next: @escaping @Sendable (Bool) -> String? = { _ in nil }, project: @escaping @Sendable (Bool) -> OpenUse = { _ in .none }) -> ArtifactGuard {
            ArtifactGuard(openUse: {
                if $0.contains(StagingArea.name) {
                    box.moved = true
                    late()
                    return .none
                }
                return project(box.moved)
            }, busy: { _ in nil }, now: { time }, lockFolder: nil, next: NextProject { _ in next(box.moved) })
        }
        func attempt(_ g: ArtifactGuard, _ token: String) -> BuildRemovalResult {
            box.moved = false
            return ArtifactRemover(g).remove(id, token: token, saveManifest: { _ in true }, commit: { XCTFail("committed"); return true })
        }
        // The descriptor was opened before the move and the lock is taken after it, as a build does that is just between the two.
        box.fd = open(path + "/lock", O_RDONLY)
        XCTAssertEqual(attempt(g({ _ = flock(box.fd, LOCK_EX | LOCK_NB) }), "cln_a"), .restored("build_lock_busy"))
        close(box.fd)
        XCTAssertEqual(attempt(g(next: { $0 ? NextProcesses.running : nil }), "cln_b"), .restored("next_running"))
        XCTAssertEqual(attempt(g(next: { $0 ? NextProcesses.unknown : nil }), "cln_c"), .restored("use_unknown"))
        XCTAssertEqual(attempt(g(project: { $0 ? .inUse : .none }), "cln_d"), .restored("in_use"))
        XCTAssertEqual(attempt(g(project: { $0 ? .unknown : .none }), "cln_e"), .restored("use_unknown"))
        XCTAssertTrue(exists("web/.next/server/a.js"))
        XCTAssertFalse(exists("web/" + StagingArea.name))
        // One that began after the move made its own folder. Nothing is overwritten and nothing is deleted.
        let r = attempt(g({ try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false) }, next: { $0 ? NextProcesses.running : nil }), "cln_f")
        guard case .preserved("next_running", let location) = r else { return XCTFail("\(r)") }
        XCTAssertTrue(FileManager.default.fileExists(atPath: root + "/web/.loadvian-cleanup/cln_f/.next/server/a.js"), location)
        XCTAssertTrue(exists("web/.next"))
        // The lock file of a build that was killed is no obstacle.
        try FileManager.default.removeItem(atPath: root + "/web/.next")
        try FileManager.default.moveItem(atPath: root + "/web/.loadvian-cleanup/cln_f/.next", toPath: path)
        try FileManager.default.removeItem(atPath: root + "/web/" + StagingArea.name)
        box.moved = false
        guard case .removed = ArtifactRemover(g()).remove(id, token: "cln_g", saveManifest: { _ in true }, commit: { true }) else { return XCTFail("not removed") }
        XCTAssertFalse(exists("web/.next"))
    }

    func testNextIsFoundAmongRunningPrograms() {
        struct P { var program: String?, args: [String]?, cwd = "/elsewhere", started: String? = nil }
        func problem(_ p: P) -> String? {
            let calls = ProcessCalls(pids: { b, _ in
                b.storeBytes(of: 4_242, as: pid_t.self)
                return 4
            }, info: { _, flavor, _, buffer, size in
                if flavor == PROC_PIDVNODEPATHINFO {
                    var v = proc_vnodepathinfo()
                    withUnsafeMutableBytes(of: &v.pvi_cdir.vip_path) { $0.copyBytes(from: p.cwd.utf8) }
                    withUnsafeBytes(of: &v) { buffer!.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
                }
                return size
            }, descriptor: { _, _, _, _ in 0 }, program: { _ in p.program })
            return NextProcesses(calls: calls, home: "/Users/me", arguments: { _ in p.args }, started: { _ in p.started }).problem("/Users/me/Sites/mono/web")
        }
        let node = "/opt/homebrew/bin/node"
        let cases: [(String, P, String?)] = [
            ("its own title", P(program: node, args: ["next-server (v16.4.6)", "", ""]), "next_running"), ("a build", P(program: node, args: ["next-build (v16.4.6)"]), "next_running"),
            ("the command", P(program: node, args: ["node", "/x/node_modules/.bin/next", "dev"]), "next_running"), ("a worker", P(program: "/Applications/E.app/Contents/MacOS/E", args: ["E", "/x/node_modules/next/dist/compiled/jest-worker/processChild.js"]), "next_running"),
            ("a server of the project", P(program: node, args: ["node", "/Users/me/Sites/mono/web/server.js"]), "next_running"), ("started in the project", P(program: node, args: ["node", "s.js"], cwd: "/Users/me/Sites/mono/web"), "next_running"),
            ("started in the monorepo", P(program: "/x/bun", args: ["bun", "s.js"], cwd: "/Users/me/Sites/mono"), "next_running"),
            ("another project", P(program: node, args: ["node", "s.js"], cwd: "/Users/me/Sites/mono/webshop"), nil), ("started at home", P(program: node, args: ["node", "s.js"], cwd: "/Users/me"), nil),
            ("started at the root", P(program: node, args: ["node", "s.js"], cwd: "/"), nil), ("a branch with that name", P(program: "/usr/bin/git", args: ["git", "checkout", "next"]), nil),
            ("a script that mentions it", P(program: "/bin/zsh", args: ["zsh", "-c", "ls /x/node_modules/next/dist/"]), nil),
            ("no arguments", P(program: node, args: nil), "use_unknown"), ("no program", P(program: nil, args: []), "use_unknown"),
            ("updated while it runs", P(program: nil, args: ["x"], started: "/Users/me/Apps/x"), nil),
            ("a node updated while it runs", P(program: nil, args: ["node", "s.js"], cwd: "/Users/me/Sites/mono/web", started: node), "next_running"),
        ]
        for (name, p, expected) in cases { XCTAssertEqual(problem(p), expected, name) }
    }

    /// TD-4029: a server started from elsewhere, with a relative path, an option, a URL or through a symbolic link.
    func testAnArgumentIsComparedAsARealPath() throws {
        try write("web/server.js")
        try write("other/x.js")
        try FileManager.default.createSymbolicLink(atPath: root + "/link", withDestinationPath: root + "/web")
        let root = root
        func problem(_ args: [String], cwd: String) -> String? {
            let calls = ProcessCalls(pids: { b, _ in
                b.storeBytes(of: 4_242, as: pid_t.self)
                return 4
            }, info: { _, flavor, _, buffer, size in
                if flavor == PROC_PIDVNODEPATHINFO {
                    var v = proc_vnodepathinfo()
                    withUnsafeMutableBytes(of: &v.pvi_cdir.vip_path) { $0.copyBytes(from: cwd.utf8) }
                    withUnsafeBytes(of: &v) { buffer!.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
                }
                return size
            }, descriptor: { _, _, _, _ in 0 }, program: { _ in "/x/node" })
            return NextProcesses(calls: calls, home: root, arguments: { _ in args }).problem(root + "/web")
        }
        for a in [["../web/server.js"], ["../link/server.js"], [root + "/link/server.js"], ["--dir=../web"], ["--dir", "../web"], ["file://" + root + "/link/server.js"]] {
            XCTAssertEqual(problem(["node"] + a, cwd: root + "/other"), "next_running", a.joined())
        }
        XCTAssertNil(problem(["node", "x.js", "--port=1"], cwd: root + "/other"))
        XCTAssertEqual(problem(["node", "server.js"], cwd: root + "/web/sub"), "next_running")
    }

    /// D-447: symbols of a release build stay; the parts beside them go one by one.
    func testBesideReleaseSymbolsOnlyThePartsWithoutThemAreOffered() throws {
        _ = try swift()
        try FileManager.default.removeItem(atPath: root + "/pkg/.build/arm64-apple-macosx")
        let out = root + "/pkg/.build/out"
        for f in ["PIF.cache/x", "Intermediates.noindex/a.o", "ModuleCache.noindex/m.pcm", "Products/Debug/app", "Products/Debug/app.dSYM/x"] { try write("pkg/.build/out/" + f) }
        XCTAssertEqual(ArtifactRecognizer.targets(in: root + "/pkg").map(\.path), [out])
        try write("pkg/.build/out/Products/Release/app.dSYM/x")
        let parts = ArtifactRecognizer.targets(in: root + "/pkg")
        XCTAssertEqual(parts.map(\.path), ArtifactRecognizer.swiftParts.map { out + "/" + $0 })
        for t in parts {
            XCTAssertEqual(ArtifactRecognizer.target(at: t.path), t)
            let r = guardian().review(t)
            XCTAssertEqual(r.blockers, [], t.name)
            guard case .removed = ArtifactRemover(guardian()).remove(try XCTUnwrap(r.identity), token: "cln_" + t.name.prefix(1), saveManifest: { _ in true }, commit: { true }) else { return XCTFail(t.name) }
            XCTAssertFalse(FileManager.default.fileExists(atPath: t.path))
        }
        XCTAssertTrue(exists("pkg/.build/out/Products/Release/app.dSYM/x"))
        try write("pkg/.build/out/Intermediates.noindex/Release/app.dSYM/x")
        XCTAssertEqual(guardian().review(parts[0]).blockers, [.distribution], "symbols in an unknown place stay")
        let fd = open(root + "/locks/" + SwiftBuildLock.name(build: root + "/pkg/.build"), O_RDONLY)
        defer { close(fd) }
        try FileManager.default.removeItem(atPath: out + "/Intermediates.noindex/Release")
        XCTAssertEqual(flock(fd, LOCK_EX | LOCK_NB), 0)
        XCTAssertEqual(guardian().review(parts[0]).blockers, [.toolRunning])
    }

    /// D-458, found in V-4015: a database among the products kept 0.4 GB of intermediates that hold none.
    func testAProtectedFileKeepsTheProductsAndNotTheRest() throws {
        _ = try swift()
        try FileManager.default.removeItem(atPath: root + "/pkg/.build/arm64-apple-macosx")
        let out = root + "/pkg/.build/out"
        for f in ["PIF.cache/x", "Intermediates.noindex/a.o", "ModuleCache.noindex/m.pcm", "Products/Debug/T.xctest/fixture.sqlite3"] { try write("pkg/.build/out/" + f) }
        var all = guardian().reviews(root + "/pkg")
        XCTAssertEqual(all.map(\.target.path), [out, out + "/Intermediates.noindex", out + "/ModuleCache.noindex"])
        XCTAssertEqual(all[0].blockers, [.protectedContent])
        XCTAssertTrue(all[1].isEligible && all[2].isEligible)
        let t = try XCTUnwrap(ArtifactRecognizer.target(at: out + "/Intermediates.noindex"))
        XCTAssertEqual(guardian().review(try XCTUnwrap(ArtifactRecognizer.target(at: out + "/Products/Debug"))).blockers, [.protectedContent])
        guard case .removed = ArtifactRemover(guardian()).remove(try approved(t), token: "cln_p", saveManifest: { _ in true }, commit: { true }) else { return XCTFail("not removed") }
        XCTAssertFalse(exists("pkg/.build/out/Intermediates.noindex"))
        XCTAssertTrue(exists("pkg/.build/out/Products/Debug/T.xctest/fixture.sqlite3"))
        try write("pkg/.build/out/ModuleCache.noindex/own.sqlite")
        all = guardian().reviews(root + "/pkg")
        XCTAssertEqual(all.map(\.target.path), [out])
        XCTAssertNil(ArtifactRecognizer.target(at: out + "/PIF.cache"))
    }

    // MARK: - node_modules (D-446)

    func modules(_ p: String = "app") throws -> ArtifactTarget {
        try write(p + "/package.json", #"{"dependencies": {"a": "^1.0.0"}}"#)
        let a = #""version": "1.0.0", "resolved": "https://registry.npmjs.org/a/-/a-1.0.0.tgz", "integrity": "sha512-a""#
        let b = #""version": "2.0.0", "resolved": "https://registry.npmjs.org/@s/b/-/b-2.0.0.tgz", "integrity": "sha512-b""#
        try write(p + "/package-lock.json", #"{"lockfileVersion": 3, "packages": {"": {"dependencies": {"a": "^1.0.0"}}, "node_modules/a": {\#(a)}, "node_modules/a/node_modules/@s/b": {\#(b)}, "node_modules/win": {"version": "1.0.0", "optional": true}}}"#)
        try write(p + "/node_modules/.package-lock.json", #"{"lockfileVersion": 3, "packages": {"node_modules/a": {\#(a)}, "node_modules/a/node_modules/@s/b": {\#(b)}}}"#)
        try write(p + "/node_modules/a/package.json", "{}")
        try write(p + "/node_modules/a/index.js", String(repeating: "j", count: 9_000))
        try write(p + "/node_modules/a/test/node_modules/fixture/x.js")
        try write(p + "/node_modules/a/node_modules/@s/b/package.json", "{}")
        try write(p + "/node_modules/a/node_modules/.bin/b")
        try write(p + "/node_modules/.cache/x/y.json")
        return .init(provider: .nodeModules, project: root + "/" + p, container: root + "/" + p, name: "node_modules")
    }

    func modulesGuard(_ use: ProjectUseState = .inactive, next: @escaping @Sendable (String) -> String? = { _ in nil }) -> ArtifactGuard {
        var g = guardian(next: next)
        g.projectUse = { _, _ in use }
        return g
    }

    func testNodeModulesNeedMoreThanALockFile() throws {
        let t = try modules()
        XCTAssertEqual(ArtifactRecognizer.targets(in: t.project), [t])
        XCTAssertEqual(modulesGuard().review(t).blockers, [])
        XCTAssertEqual(modulesGuard(.active).review(t).blockers, [.projectActive])
        XCTAssertEqual(modulesGuard(.unknown).review(t).blockers, [.projectActive])
        XCTAssertEqual(modulesGuard(next: { _ in "next_running" }).review(t).blockers, [.toolRunning])
        XCTAssertEqual(guardian().review(t).blockers, [.projectActive], "a new project is not unused")

        func with(_ name: String, _ expected: [ArtifactBlocker], _ change: () throws -> Void) throws {
            try? FileManager.default.removeItem(atPath: root + "/app")
            _ = try modules()
            try change()
            XCTAssertEqual(modulesGuard().review(t).blockers, expected, name)
        }
        func replace(_ file: String, _ a: String, _ b: String) throws { try write(file, try String(contentsOfFile: root + "/" + file, encoding: .utf8).replacingOccurrences(of: a, with: b)) }
        try with("no lock file", [.notReproducible]) { try FileManager.default.removeItem(atPath: root + "/app/package-lock.json") }
        try with("another version", [.notReproducible]) { try replace("app/package-lock.json", "2.0.0", "2.0.1") }
        try with("another checksum", [.notReproducible]) { try replace("app/package-lock.json", "sha512-b", "sha512-c") }
        try with("another source", [.notReproducible]) { for f in ["app/package-lock.json", "app/node_modules/.package-lock.json"] { try replace(f, "https://registry.npmjs.org/a", "https://example.com/a") } }
        try with("package.json asks for more", [.notReproducible]) { try write("app/package.json", #"{"dependencies": {"a": "^1.0.0", "c": "1"}}"#) }
        try with("another manager", [.notReproducible]) { try write("app/yarn.lock") }
        try with("an own folder", [.unexpectedContent]) { try write("app/node_modules/mine/x.js") }
        try with("an own file", [.unexpectedContent]) { try write("app/node_modules/notes.txt") }
        try with("a linked package", [.unexpectedContent]) { try FileManager.default.createSymbolicLink(atPath: root + "/app/node_modules/mine", withDestinationPath: root) }
        try with("an own folder in a package", [.unexpectedContent]) { try write("app/node_modules/a/node_modules/mine/x.js") }
        try with("a missing package", [.modifiedFiles]) { try FileManager.default.removeItem(atPath: root + "/app/node_modules/a/node_modules/@s/b") }
        try with("a database in a cache", [.protectedContent]) { try write("app/node_modules/.cache/x.sqlite") }
        for f in ["index.js", "package.json", "new.js"] {
            try with("changed later: " + f, [.modifiedFiles]) {
                try write("app/node_modules/a/" + f)
                try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(1_200)], ofItemAtPath: root + "/app/node_modules/a/" + f)
            }
        }
    }

    /// D-454: recent work does not count, use at this moment does, and nothing else gets weaker.
    func testDeepCleanupLooksAtUseNowOnly() throws {
        let t = try modules()
        func deep(changed: Date? = Date(), use: OpenUse = .none, next: String? = nil) -> ArtifactGuard {
            let at = later
            var g = ArtifactGuard(openUse: { _ in use }, busy: { _ in nil }, now: { at }, lockFolder: nil, next: NextProject(running: { _ in next }))
            g.projectUse = { _, _ in .active }
            g.projectChanged = { _ in changed }
            XCTAssertFalse(g.review(t).isEligible, "the ordinary cleanup keeps it")
            g.deep = true
            return g
        }
        XCTAssertEqual(deep().review(t).blockers, [])
        XCTAssertEqual(deep(changed: later.addingTimeInterval(-3_000)).review(t).blockers, [.recentActivity])
        XCTAssertEqual(deep(changed: nil).review(t).blockers, [.useUnknown])
        XCTAssertEqual(deep(use: .inUse).review(t).blockers, [.inUse])
        XCTAssertEqual(deep(use: .unknown).review(t).blockers, [.useUnknown])
        XCTAssertEqual(deep(next: "next_running").review(t).blockers, [.toolRunning])
        XCTAssertEqual(deep(next: "use_unknown").review(t).blockers, [.useUnknown])
        // Work that begins after the approval stops the removal.
        let id = try XCTUnwrap(deep().review(t).identity)
        guard case .refused("recent_activity") = ArtifactRemover(deep(changed: later)).remove(id, token: "cln_d", saveManifest: { _ in true }, commit: { true }) else { return XCTFail("not refused") }
        try write("app/node_modules/mine/x.js")
        XCTAssertEqual(deep().review(t).blockers, [.unexpectedContent])
        try FileManager.default.removeItem(atPath: root + "/app/node_modules/mine")
        guard case .removed = ArtifactRemover(deep()).remove(try XCTUnwrap(deep().review(t).identity), token: "cln_e", saveManifest: { _ in true }, commit: { true }) else { return XCTFail("not removed") }
        XCTAssertTrue(exists("app/package-lock.json"))
    }

    func testTheLastChangeOfAProjectIsOfItsOwnFiles() throws {
        _ = try modules()
        let old = Date().addingTimeInterval(-90_000)
        for f in ["package.json", "package-lock.json"] { try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: root + "/app/" + f) }
        XCTAssertEqual(try XCTUnwrap(ProjectTouch.lastChange(root + "/app")).timeIntervalSince(old), 0, accuracy: 2, "node_modules does not count")
        try write("app/src/a.ts")
        XCTAssertGreaterThan(try XCTUnwrap(ProjectTouch.lastChange(root + "/app")), old.addingTimeInterval(80_000))
        XCTAssertNil(ProjectTouch.lastChange(root + "/none"))
    }

    /// TD-4038: macOS takes SwiftPM's lock file out of the temporary folder.
    func testOldSwiftOutputWithoutItsLockFile() throws {
        let t = try swift()
        let lock = root + "/locks/" + SwiftBuildLock.name(build: t.container)
        try FileManager.default.removeItem(atPath: lock)
        func g(_ makes: Bool, running: Bool? = false) -> ArtifactGuard {
            var g = guardian()
            (g.makesSwiftLock, g.swiftRunning) = (makes, { running })
            return g
        }
        XCTAssertEqual(g(false).review(t).blockers, [.interlockUnavailable])
        XCTAssertEqual(g(true, running: true).review(t).blockers, [.interlockUnavailable])
        XCTAssertEqual(g(true, running: nil).review(t).blockers, [.interlockUnavailable])
        XCTAssertEqual(g(true).review(t).blockers, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: lock), "a review writes nothing")
        let id = try XCTUnwrap(g(true).review(t).identity)
        var heldWhileDeleting = false
        guard case .removed = ArtifactRemover(g(true)).remove(id, token: "cln_s", saveManifest: { _ in true }, commit: {
            let fd = open(lock, O_RDWR | O_CREAT, 0o644)
            heldWhileDeleting = fd >= 0 && flock(fd, LOCK_EX | LOCK_NB) != 0
            close(fd)
            return true
        }) else { return XCTFail("not removed") }
        XCTAssertTrue(heldWhileDeleting, "a build of SwiftPM waits for the same file")
        XCTAssertTrue(FileManager.default.fileExists(atPath: lock), "SwiftPM leaves it as well")
    }

    func testNodeModulesGoAndAnInstallationThatIsFoundLateStops() throws {
        let t = try modules()
        let id = try XCTUnwrap(modulesGuard().review(t).identity)
        let path = t.path
        let late = modulesGuard(next: { _ in FileManager.default.fileExists(atPath: path) ? nil : "next_running" })
        guard case .restored("next_running") = ArtifactRemover(late).remove(id, token: "cln_a", saveManifest: { _ in true }, commit: { true }) else { return XCTFail("not refused") }
        XCTAssertTrue(exists("app/node_modules/a/index.js"), "put back")
        let again = try XCTUnwrap(modulesGuard().review(t).identity)
        guard case .removed = ArtifactRemover(modulesGuard()).remove(again, token: "cln_b", saveManifest: { _ in true }, commit: { true }) else { return XCTFail("not removed") }
        XCTAssertFalse(exists("app/node_modules"))
        XCTAssertTrue(exists("app/package-lock.json"))
    }

    func testArgumentsEndBeforeTheEnvironment() {
        let bytes = withUnsafeBytes(of: Int32(2)) { Array($0) } + Array("/bin/node\0\0\0node\0a b\0SECRET=1\0".utf8)
        XCTAssertEqual(NextProcesses.parse(bytes), ["node", "a b"])
        XCTAssertNil(NextProcesses.parse(Array(bytes.prefix(18))))
        XCTAssertNotNil(NextProcesses.arguments(getpid()))
        XCTAssertNotNil(NextProcesses.started(getpid()))
    }

    /// Review finding F-1: git stores `Büro` composed, a folder made by the Finder is stored decomposed.
    func testTrackedOutputIsFoundInEveryFormOfItsName() throws {
        let made = "Bu\u{308}ro I\u{307}s\u{327}/web", stored = "B\u{FC}ro \u{130}\u{15F}/web"
        XCTAssertNotEqual(Array(made.utf8), Array(stored.utf8))
        let t = try next(made)
        try write(".git/HEAD", "ref: refs/heads/main")
        for (name, tracked) in [(stored, true), (made, true), (stored.uppercased(), true), ("B\u{FC}ro/web", false), ("Buro Is/web", false)] {
            try gitIndex(["README.md", name + "/.next/server/a.js"]).write(to: URL(fileURLWithPath: root + "/.git/index"))
            XCTAssertEqual(guardian().review(t).blockers, tracked ? [.trackedByGit] : [], name)
        }
    }

    func testTheIndexIsReadEntryByEntry() {
        func tracks(_ d: Data, _ p: String = "a/.next") -> Bool? { GitIndex.tracks(p, index: [UInt8](d)) }
        for v in [2, 3] as [UInt8] {
            XCTAssertEqual(tracks(gitIndex(["a/.next/x", "b"], version: v)), true)
            XCTAssertEqual(tracks(gitIndex(["a/.nextx/y", "a/x.next/y", "b/a/.next/x", "a"], version: v), "a/.next"), true, "an entry `a` is a submodule or a sparse folder")
            XCTAssertEqual(tracks(gitIndex(["a/.nextx/y", "a/x.next/y", "b/a/.next/x"], version: v)), false)
            XCTAssertEqual(tracks(gitIndex([String(repeating: "l", count: 5_000), "a/.next/x"], version: v)), true)
        }
        XCTAssertEqual(tracks(gitIndex(["a/"], mode: [0, 0, 0x40, 0])), true, "a folder of a sparse index")
        XCTAssertEqual(tracks(gitIndex([])), false)
        // Not understood is no answer.
        XCTAssertNil(tracks(gitIndex(["b"], version: 4)))
        XCTAssertNil(tracks(gitIndex(["b", "c"], hashBytes: 32)))
        XCTAssertNil(tracks(gitIndex(["b", "c"]).prefix(100)))
        XCTAssertNil(tracks(gitIndex(["b"], mode: [1, 2, 3, 4])))
        let some = [0, 0, 0, 2, 1, 1] as [UInt8]
        XCTAssertEqual(tracks(gitIndex(["b"], extensions: Array("TREE".utf8) + some + Array("sdir".utf8) + [0, 0, 0, 0])), false)
        for e in ["link", "zzzz"] { XCTAssertNil(tracks(gitIndex(["b"], extensions: Array(e.utf8) + some)), e) }
        XCTAssertNil(tracks(gitIndex(["b"], extensions: Array("TREE".utf8) + [0, 0, 0, 9, 1])), "an extension that ends too early")
    }

    /// F-3: exactly the kinds that `docs/storage-cleanup.md` §11 names.
    func testKeysAndDocumentsInsideRefuse() throws {
        let t = try swift()
        for name in ["server.pem", "App.key", "x.mobileprovision", "letter.rtf", "Offer.DOC", "id_ed25519", "cert.p12", ".env"] {
            let p = "pkg/.build/arm64-apple-macosx/debug/App.build/deep/" + name
            try write(p)
            XCTAssertEqual(guardian().review(t).blockers, [.protectedContent], name)
            try FileManager.default.removeItem(atPath: root + "/" + p)
        }
        try write("pkg/.build/arm64-apple-macosx/debug/App.build/files.txt")
        XCTAssertTrue(guardian().review(t).isEligible, "plain text is written by build tools")
    }

    /// F-4: SwiftPM writes symbols beside every program. Only those of a debug build can be made again without a loss.
    func testSymbolsOfADebugPackageBuildAreReplaceable() throws {
        let t = try swift()
        try write("pkg/.build/arm64-apple-macosx/debug/App.dSYM/Contents/Resources/DWARF/App")
        let r = guardian().review(t)
        XCTAssertEqual(r.blockers, [])
        try write("pkg/.build/arm64-apple-macosx/release/App.dSYM/Contents/Info.plist")
        XCTAssertEqual(guardian().review(t).blockers, [.distribution])
        for (path, stays) in [("Products/Debug/A.dSYM", false), ("Products/Release/A.dSYM", true), ("Products/Debug/x/A.dSYM", true), ("debug/A.bcsymbolmap", true),
                              ("Intermediates.noindex/A.dSYM", true), ("A.dSYM", true), ("Products/Debug/A", false)] {
            XCTAssertEqual(BuildProductsLayout.isSwiftPackageDistributionSymbols(path), stays, path)
        }
        XCTAssertTrue(BuildProductsLayout.isDistributionSymbols("Products/Debug/A.dSYM"), "unchanged for Xcode")
    }

    func testAServerBuildAndLinksStop() throws {
        let t = try next()
        try write("web/.next/standalone/server.js")
        XCTAssertEqual(guardian().review(t).blockers, [.distribution])
        let s = try swift()
        try FileManager.default.moveItem(atPath: s.path, toPath: root + "/moved")
        try FileManager.default.createSymbolicLink(atPath: s.path, withDestinationPath: root + "/moved")
        XCTAssertFalse(guardian().review(s).isEligible)
        XCTAssertFalse(guardian().review(.init(provider: .swiftPM, project: root + "/pkg", container: root + "/pkg/../pkg/.build", name: "arm64-apple-macosx")).isEligible)
    }

    func testABuildThatHoldsItsLockStops() throws {
        let t = try swift()
        let lock = root + "/locks/" + SwiftBuildLock.name(build: t.container)
        let fd = open(lock, O_RDONLY)
        XCTAssertEqual(flock(fd, LOCK_EX | LOCK_NB), 0)
        XCTAssertEqual(guardian().review(t).blockers, [.toolRunning])
        close(fd)
        XCTAssertTrue(guardian().review(t).isEligible)
        // A build with another temporary folder: only its number is seen.
        try write("pkg/.build/.lock", "\(getpid())")
        XCTAssertEqual(guardian().review(t).blockers, [.toolRunning])
        for unclear in ["", "x", "-1"] {
            try write("pkg/.build/.lock", unclear)
            XCTAssertEqual(guardian().review(t).blockers, [.interlockUnavailable])
        }
        try FileManager.default.removeItem(atPath: root + "/pkg/.build/.lock")
        XCTAssertTrue(guardian().review(t).isEligible, "SwiftPM often takes its number away")
        try FileManager.default.removeItem(atPath: lock)
        XCTAssertEqual(guardian().review(t).blockers, [.interlockUnavailable])
        XCTAssertFalse(FileManager.default.fileExists(atPath: lock), "never created by Loadvian")
    }

    // MARK: - Removal

    func approved(_ t: ArtifactTarget) throws -> ArtifactIdentity { try XCTUnwrap(guardian().review(t).identity) }

    func testOnlyTheApprovedFolderGoes() throws {
        for t in try all() {
            let id = try approved(t)
            var list: Data?
            let r = ArtifactRemover(guardian()).remove(id, token: "cln_1", saveManifest: { list = $0; return true }, commit: { true })
            guard case .removed(let s) = r else { return XCTFail("\(t.provider.rawValue) \(r)") }
            XCTAssertEqual(s.failed, 0)
            XCTAssertNotNil(BuildManifest(try XCTUnwrap(list), digest: id.content.digest), "the saved list is the approved one")
            XCTAssertFalse(FileManager.default.fileExists(atPath: t.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: t.container + "/" + StagingArea.name), "nothing of Loadvian stays in the project")
        }
        for kept in ["pkg/Package.swift", "pkg/.build/notes.log", "pkg/.build/workspace-state.json", "web/package.json", "ios/App.xcodeproj/project.pbxproj", "ios/dd/info.plist"] { XCTAssertTrue(exists(kept), kept) }
    }

    func testAChangeAfterTheApprovalStops() throws {
        let changes: [(String, (ArtifactTarget) throws -> Void)] = [
            ("a new file", { try Data("n".utf8).write(to: URL(fileURLWithPath: $0.path + "/server/new.js")) }),
            ("another folder with the name", { t in
                try FileManager.default.copyItem(atPath: t.path, toPath: t.path + "-copy")
                try FileManager.default.removeItem(atPath: t.path)
                try FileManager.default.moveItem(atPath: t.path + "-copy", toPath: t.path)
            }),
            ("a changed project", { try Data(#"{"dependencies": {"next": "17.0.0"}}"#.utf8).write(to: URL(fileURLWithPath: $0.project + "/package.json")) }),
        ]
        for (n, (name, change)) in changes.enumerated() {
            let t = try next("web\(n)")
            let id = try approved(t)
            try change(t)
            let r = ArtifactRemover(guardian()).remove(id, token: "cln_1", saveManifest: { _ in true }, commit: { true })
            XCTAssertEqual(r, .refused("content_changed"), name)
            XCTAssertTrue(FileManager.default.fileExists(atPath: t.path + "/server/a.js"))
        }
    }

    func testAUseThatIsFoundLatePutsTheFolderBack() throws {
        let t = try next()
        let id = try approved(t)
        // Quiet for the project, in use once the folder is sealed in staging.
        let time = later
        let g = ArtifactGuard(openUse: { $0.contains(StagingArea.name) ? .inUse : .none }, busy: { _ in nil }, now: { time }, lockFolder: nil, next: NextProject { _ in nil })
        XCTAssertEqual(ArtifactRemover(g).remove(id, token: "cln_1", saveManifest: { _ in true }, commit: { true }), .restored("open_files"))
        XCTAssertTrue(exists("web/.next/server/a.js"))
        XCTAssertFalse(exists("web/" + StagingArea.name))
        XCTAssertEqual(ArtifactRemover(guardian()).remove(try approved(t), token: "cln_2", saveManifest: { _ in false }, commit: { true }), .refused("manifest_failed"))
        XCTAssertEqual(ArtifactRemover(guardian()).remove(try approved(t), token: "cln_3", saveManifest: { _ in true }, commit: { false }), .restored("journal_failed"))
        XCTAssertTrue(exists("web/.next/server/a.js"))
    }

    func testAnInterruptedMoveIsPutBack() throws {
        let t = try next()
        let id = try approved(t)
        // As a crash directly after the move leaves it.
        try FileManager.default.createDirectory(atPath: t.container + "/" + StagingArea.name + "/cln_1", withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        XCTAssertEqual(chmod(t.container + "/" + StagingArea.name, 0o700), 0)
        try FileManager.default.moveItem(atPath: t.path, toPath: t.container + "/" + StagingArea.name + "/cln_1/.next")
        XCTAssertEqual(ArtifactRemover(guardian()).reconcile(id, token: "cln_1", committed: false), .restored)
        XCTAssertTrue(exists("web/.next/server/a.js"))
        XCTAssertFalse(exists("web/" + StagingArea.name))
        XCTAssertEqual(ArtifactRemover(guardian()).reconcile(id, token: "cln_1", committed: false), .notApplied)
        try FileManager.default.removeItem(atPath: t.path)
        XCTAssertEqual(ArtifactRemover(guardian()).reconcile(id, token: "cln_1", committed: true), .completed)
        XCTAssertEqual(ArtifactRemover(guardian()).reconcile(id, token: "cln_1", committed: false), .unknown("object_not_found"))
    }

    // MARK: - What finished work leaves

    func testWorktreesFromTheRepositorysOwnFiles() throws {
        try write("repo/.git/HEAD", "ref: refs/heads/main")
        XCTAssertEqual(GitWorktree.read(repository: root + "/repo"), [])
        try write("repo/.git/worktrees/one/gitdir", root + "/one/.git\n")
        try write("repo/.git/worktrees/one/HEAD", "ref: refs/heads/feature/x\n")
        try write("one/.git", "gitdir: ...")
        try write("repo/.git/worktrees/two/gitdir", root + "/two/.git\n")
        try write("repo/.git/worktrees/two/HEAD", "0123456789\n")
        try write("repo/.git/worktrees/two/locked")
        let w = try XCTUnwrap(GitWorktree.read(repository: root + "/repo"))
        XCTAssertEqual(w.map(\.branch), ["feature/x", nil])
        XCTAssertEqual(w.map(\.exists), [true, false])
        XCTAssertEqual(w.map(\.locked), [false, true])
        XCTAssertNil(GitWorktree.read(repository: root + "/none"))
    }

    /// D-449: git's own command appears only when nothing that exists only there would go with it.
    func testAWorktreeIsGivenBackOnlyWhenNothingIsLost() throws {
        try write("re po/.git/HEAD", "ref: refs/heads/main")
        let admin = "re po/.git/worktrees/one/"
        try write(admin + "gitdir", root + "/it's/.git\n")
        try write(admin + "HEAD", "ref: refs/heads/x\n")
        XCTAssertTrue(FileManager.default.createFile(atPath: root + "/" + admin + "index", contents: gitIndex(["Sources/A.swift", "README"])))
        try write("it's/.git", "gitdir: ...")
        for f in ["Sources/a.swift", "README", ".build/debug/x.o"] { try write("it's/" + f) }
        func review(_ use: OpenUse = .none) throws -> WorktreeReview {
            WorktreeReview.review(try XCTUnwrap(GitWorktree.read(repository: root + "/re po")?.first), use: { _ in use })
        }
        let good = try review()
        XCTAssertEqual(good.reasons, [])
        XCTAssertEqual(good.unknownToGit, [".build"])
        XCTAssertEqual(good.command, "git -C '\(root)/re po' worktree remove '\(root)/it'\\''s'")
        XCTAssertFalse(try XCTUnwrap(good.command).contains("force"))
        XCTAssertEqual(try review(.inUse).reasons, [.inUse])
        XCTAssertEqual(try review(.unknown).reasons, [.unreadable])
        XCTAssertNil(try review(.unknown).command)

        // F-5: what only this folder has.
        for f in [".swiftpm/xcode/x.xcscheme", ".build/arm64-apple-macosx/release/x.dSYM/Contents/Info.plist"] {
            try write("it's/" + f)
            XCTAssertEqual(try review().reasons, [.ownFiles], f)
            try FileManager.default.removeItem(atPath: root + "/it's/" + (f.hasPrefix(".swiftpm") ? ".swiftpm" : ".build/arm64-apple-macosx"))
        }
        try write("it's/.build/arm64-apple-macosx/debug/x.dSYM/Contents/Info.plist")
        XCTAssertEqual(try review().reasons, [])
        try write("it's/Sources/.env", "KEY=1")
        XCTAssertEqual(try review().reasons, [.ownFiles])
        XCTAssertEqual(try review().unknownToGit, [".build", "Sources/.env"])
        try FileManager.default.removeItem(atPath: root + "/it's/Sources/.env")
        try write(admin + "MERGE_HEAD")
        XCTAssertEqual(try review().reasons, [.operationRunning])
        try FileManager.default.removeItem(atPath: root + "/" + admin + "MERGE_HEAD")
        try write(admin + "HEAD", "0123456789\n")
        XCTAssertEqual(try review().reasons, [.noBranch])
        try write(admin + "HEAD", "ref: refs/heads/x\n")
        try write(admin + "index", "damaged")
        XCTAssertEqual(try review().reasons, [.unreadable])

        try FileManager.default.removeItem(atPath: root + "/it's")
        XCTAssertEqual(try review().command, "git -C '\(root)/re po' worktree prune")
        XCTAssertNotNil(try review().previewCommand)
        try write(admin + "gitdir", "/Volumes/Away/one/.git\n")
        XCTAssertNil(try review().command, "the disk may only be disconnected")
        try write(admin + "gitdir", root + "/mount/one/.git\n")
        XCTAssertNil(try review().command, "the folder above is gone as well")
        try write(admin + "gitdir", "/dev/one/.git\n")
        XCTAssertNil(try review().command, "another volume")
    }

    func testTheTemporaryFolderOfAnAIToolIsAnOwnFolder() throws {
        XCTAssertNil(AITemporaryWork.folder(in: root))
        try write("claude-\(getuid())/s/x")
        XCTAssertEqual(AITemporaryWork.folder(in: root), root + "/claude-\(getuid())")
        try FileManager.default.moveItem(atPath: root + "/claude-\(getuid())", toPath: root + "/real")
        try FileManager.default.createSymbolicLink(atPath: root + "/claude-\(getuid())", withDestinationPath: root + "/real")
        XCTAssertNil(AITemporaryWork.folder(in: root), "a link")
    }

    func testOnlyAMarkedCopyInItsOwnPlaceIsABuildCopy() throws {
        try write("tmp/work/Package.swift")
        XCTAssertEqual(BuildCopy.find(in: root + "/tmp"), [], "a source tree without the marker belongs to somebody")
        try write("tmp/work/" + BuildCopy.marker, #"{"version":1,"source":"/src","createdBy":"closed_window.sh","path":"\#(root)/tmp/work"}"#)
        XCTAssertEqual(BuildCopy.find(in: root + "/tmp").map(\.source), ["/src"])
        try FileManager.default.moveItem(atPath: root + "/tmp/work", toPath: root + "/tmp/moved")
        XCTAssertEqual(BuildCopy.find(in: root + "/tmp"), [])
        XCTAssertFalse(ArtifactProvider.buildCopy.hasEngine)
        XCTAssertEqual(guardian().review(.init(provider: .buildCopy, project: "/x", container: "/x", name: "y")).blockers, [.displayOnly])
    }
}
