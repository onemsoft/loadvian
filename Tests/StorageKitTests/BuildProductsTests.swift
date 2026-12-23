#if LOADVIAN_CLEANUP_EXECUTION
import Darwin
import Foundation
@testable import StorageKit
import XCTest

/// M10: the real remover on real files, in disposable temporary homes only.
final class BuildProductsTests: XCTestCase {
    static let dd = "App-abcdefghijklmnopqrstuvwxyzab"
    static let toolchain = BuildToolchain(version: "27.3", build: "27C47")
    static let token = "clr_" + String(repeating: "0", count: 32)

    final class Box<T>: @unchecked Sendable {
        var value: T
        init(_ v: T) { value = v }
    }

    let fm = FileManager.default
    var home = ""
    var children: [Process] = []
    var root: String { home + "/Library/Developer/Xcode/DerivedData" }
    var project: String { root + "/" + Self.dd }
    var build: String { project + "/Build" }
    var staging: String { root + "/.loadvian-cleanup" }
    var resolver: StorageRootResolver { StorageRootResolver(homeDirectory: home) }

    override func setUpWithError() throws {
        let t = fm.temporaryDirectory.appendingPathComponent("m10-build-\(UUID().uuidString)")
        try fm.createDirectory(at: t, withIntermediateDirectories: true)
        let r = try XCTUnwrap(realpath(t.path, nil))
        home = String(cString: r)
        free(r)
        try write("Build/Products/Debug/App.app/App", 20_000)
        try write("Build/Intermediates.noindex/App.build/a.o", 9_000)
        try write("Index.noindex/DataStore/x", 500)
        try write("info.plist", 100)
        try fm.createDirectory(atPath: build + "/Intermediates.noindex/XCBuildData", withIntermediateDirectories: true)
        try sqlite(build + "/Intermediates.noindex/XCBuildData/build.db", "CREATE TABLE t(x); INSERT INTO t VALUES(1);")
        try write("../../../outside.txt", 700)
        try fm.createSymbolicLink(atPath: build + "/Products/Debug/link", withDestinationPath: home + "/Library/Developer/outside.txt")
    }

    override func tearDownWithError() throws {
        for p in children where p.isRunning { p.terminate() }
        guard home.contains("/m10-build-") else { return }
        if let e = fm.enumerator(atPath: home) { for case let f as String in e { lchflags(home + "/" + f, 0) } }
        try? fm.removeItem(atPath: home)
    }

    func write(_ relative: String, _ bytes: Int) throws {
        let p = project + "/" + relative
        try fm.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: bytes).write(to: URL(fileURLWithPath: p))
    }

    @discardableResult
    func sqlite(_ db: String, _ sql: String) throws -> String { try Self.runSQLite(db, sql) }

    static func runSQLite(_ db: String, _ sql: String) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        p.arguments = [db, sql]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        try p.run()
        let d = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: d, as: UTF8.self)
    }

    func observe(_ t: BuildToolchain? = BuildProductsTests.toolchain) -> Result<CleanupIdentity, CleanupPathProblem> {
        BuildProductsGuard.observe(Self.dd, resolver: resolver, toolchain: t)
    }

    func remover(busy: String? = nil, openUse: OpenUse = .none) -> BuildProductsRemover {
        BuildProductsRemover(rootPath: root, busy: { busy }, openUse: { _ in openUse })
    }

    func ids(_ i: CleanupIdentity) -> (build: FileIdentity, root: FileIdentity) {
        switch i {
        case .buildProducts(_, _, let b, let r, _, _), .buildLeftover(_, let b, let r, _), .directory(_, let b, let r): (b, r)
        case .simulator: fatalError()
        }
    }

    func reconcile(_ i: CleanupIdentity, committed: Bool) -> BuildReconcileResult {
        var project: FileIdentity?
        if case .buildProducts(_, let p, _, _, _, _) = i { project = p }
        return remover().reconcile(directory: Self.dd, approved: ids(i).build, project: project, root: ids(i).root, token: Self.token, committed: committed)
    }

    func original(_ i: CleanupIdentity) -> OriginalBuild { OriginalBuild(build: ids(i).build, root: ids(i).root, startedAt: Date()) }

    func finish(_ left: CleanupIdentity, _ o: OriginalBuild, openUse: OpenUse = .none) -> BuildRemovalResult {
        remover(openUse: openUse).finishRemoving(token: Self.token, approved: left, original: o, commit: { true })
    }

    var removing: String { staging + "/" + Self.token + ".removing/Build" }

    /// Leaves exactly the app's executable behind, as a real deletion failure does.
    func partial() throws -> CleanupIdentity {
        XCTAssertEqual(chflags(build + "/Products/Debug/App.app/App", UInt32(UF_IMMUTABLE)), 0)
        let id = try observe().get()
        guard case .partial(let s, "remove_failed", _) = remover().remove(directory: Self.dd, approved: id, token: Self.token, commit: { true })
        else { throw CocoaError(.featureUnsupported) }
        XCTAssertEqual(s.failed, 1)
        XCTAssertGreaterThan(s.deleted, 3)
        XCTAssertEqual(chflags(removing + "/Products/Debug/App.app/App", 0), 0)
        return id
    }

    func problem(_ r: Result<CleanupIdentity, CleanupPathProblem>) -> CleanupPathProblem? {
        if case .failure(let p) = r { p } else { nil }
    }

    // MARK: What may be removed

    func testOnlyKnownBuildOutputOfAVerifiedXcodeIsAccepted() throws {
        let c = try XCTUnwrap(try observe().get().content)
        XCTAssertEqual(c.files, 3)
        XCTAssertEqual(c.symbolicLinks, 1)
        XCTAssertGreaterThanOrEqual(c.logicalBytes, 29_000)
        XCTAssertEqual(problem(observe(nil)), .toolchainUnverified)
        XCTAssertEqual(problem(observe(BuildToolchain(version: "27.4", build: "27E1"))), .toolchainUnverified)

        for (path, expected) in [("ProfileData", CleanupPathProblem.unexpectedContent), ("Products/Debug/.git", .protectedContent),
                                 ("Products/App.xcarchive", .protectedContent), ("Products/T.xcresult", .protectedContent)] {
            try fm.createDirectory(atPath: build + "/" + path, withIntermediateDirectories: true)
            XCTAssertEqual(problem(observe()), expected, path)
            try fm.removeItem(atPath: build + "/" + path)
        }
        for (path, expected) in [("notes.txt", CleanupPathProblem.unexpectedContent), ("Products/.env", .protectedContent),
                                 ("Products/key.p12", .protectedContent)] {
            try write("Build/" + path, 5)
            XCTAssertEqual(problem(observe()), expected, path)
            try fm.removeItem(atPath: build + "/" + path)
        }
        XCTAssertEqual(mkfifo(build + "/Products/pipe", 0o600), 0)
        XCTAssertEqual(problem(observe()), .unexpectedContent)
        try fm.removeItem(atPath: build + "/Products/pipe")
        XCTAssertNil(problem(observe()))
    }

    func testWithoutTheVerifiedDatabaseLockNothingIsOffered() throws {
        let db = build + "/Intermediates.noindex/XCBuildData/build.db"
        try sqlite(db, "PRAGMA journal_mode=WAL;")
        XCTAssertEqual(problem(observe()), .interlockUnavailable)
        try fm.removeItem(atPath: db)
        XCTAssertEqual(problem(observe()), .interlockUnavailable)
    }

    func testLinksInThePathAreRefused() throws {
        try fm.moveItem(atPath: build, toPath: home + "/elsewhere")
        try fm.createSymbolicLink(atPath: build, withDestinationPath: home + "/elsewhere")
        XCTAssertEqual(problem(observe()), .symbolicLink)
        XCTAssertEqual(problem(BuildProductsGuard.observe("../x", resolver: resolver, toolchain: Self.toolchain)), .invalidName)
    }

    // MARK: Removal

    func testRemovesExactlyTheApprovedFolderAndNothingBehindLinks() throws {
        let shared = home + "/shared.o"
        try fm.linkItem(atPath: build + "/Intermediates.noindex/App.build/a.o", toPath: shared)
        let id = try observe().get()
        XCTAssertEqual(id.content?.hardLinkedFiles, 1)
        var committed = 0
        guard case .removed(let s) = remover().remove(directory: Self.dd, approved: id, token: Self.token, commit: { committed += 1; return true })
        else { return XCTFail("not removed") }
        XCTAssertEqual(committed, 1)
        XCTAssertFalse(fm.fileExists(atPath: build))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: staging), [])
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: shared)).count, 9_000)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: home + "/Library/Developer/outside.txt")).count, 700)
        XCTAssertTrue(fm.fileExists(atPath: project + "/Index.noindex/DataStore/x"))
        XCTAssertTrue(fm.fileExists(atPath: project + "/info.plist"))
        XCTAssertEqual(s.deleted, (id.content?.entries ?? 0) + 1)
        XCTAssertEqual(s.failed + s.skipped, 0)
        XCTAssertEqual(s.allocatedBytes, id.content?.allocatedBytes, "the hard-linked file freed nothing and is not counted")
        XCTAssertEqual(reconcile(id, committed: true), .completed)
        XCTAssertEqual(reconcile(id, committed: false), .unknown("object_not_found"), "only the record says who deleted it")
    }

    func testAnyChangeAfterTheApprovalPutsEverythingBack() throws {
        let file = "Build/Intermediates.noindex/App.build/a.o"
        let changes: [() throws -> Void] = [
            { try self.write("Build/Products/new", 1) },
            { try self.write(file, 9_000) },   // same size, new modification time
            { XCTAssertEqual(chmod(self.project + "/" + file, 0o600), 0) },
            { try self.fm.removeItem(atPath: self.build + "/Products/Debug/link") },
        ]
        for (n, change) in changes.enumerated() {
            let id = try observe().get()
            try change()
            let now = try observe().get()
            XCTAssertNotEqual(id, now, "\(n)")
            XCTAssertEqual(remover().remove(directory: Self.dd, approved: id, token: Self.token, commit: { XCTFail("committed"); return true }),
                           .restored("content_changed"), "\(n)")
            XCTAssertEqual(try observe().get(), now, "back unchanged")
        }
    }

    func testAFolderSwappedAtTheLastMomentIsNotDeleted() throws {
        let id = try observe().get()
        var r = remover()
        let (build, home, project) = (build, home, project)
        r.beforeStage = {
            try? FileManager.default.moveItem(atPath: build, toPath: home + "/original")
            try? FileManager.default.createDirectory(atPath: build, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: build + "/precious", contents: Data("x".utf8))
        }
        XCTAssertEqual(r.remove(directory: Self.dd, approved: id, token: Self.token, commit: { true }), .restored("identity_changed"))
        XCTAssertTrue(fm.fileExists(atPath: project + "/Build/precious"))
        XCTAssertTrue(fm.fileExists(atPath: home + "/original/Products"))
    }

    func testANewBuildFolderIsNeverOverwrittenWhenPuttingBack() throws {
        let id = try observe().get()
        var r = remover(openUse: .inUse)
        let build = build
        r.afterStage = { try? FileManager.default.createDirectory(atPath: build + "/Products", withIntermediateDirectories: true) }
        guard case .preserved("open_files", _) = r.remove(directory: Self.dd, approved: id, token: Self.token, commit: { true })
        else { return XCTFail("expected preserved") }
        XCTAssertTrue(fm.fileExists(atPath: staging + "/" + Self.token + "/Build/Products/Debug/App.app/App"))
        guard case .preserved = reconcile(id, committed: false) else { return XCTFail("still preserved") }
        try fm.removeItem(atPath: build)
        XCTAssertEqual(reconcile(id, committed: false), .restored)
        XCTAssertEqual(try observe().get(), id)
    }

    // MARK: Active use

    func testARunningBuildAndLoadvianExcludeEachOther() throws {
        let db = build + "/Intermediates.noindex/XCBuildData/build.db"
        let id = try observe().get()
        // Another process has the database in a transaction, as a build does.
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        p.arguments = [db]
        let (input, output) = (Pipe(), Pipe())
        p.standardInput = input
        p.standardOutput = output
        try p.run()
        children.append(p)
        input.fileHandleForWriting.write(Data("BEGIN IMMEDIATE;\nSELECT 'ready';\n".utf8))
        XCTAssertFalse(output.fileHandleForReading.availableData.isEmpty)
        XCTAssertEqual(remover().remove(directory: Self.dd, approved: id, token: Self.token, commit: { true }), .refused("build_database_busy"))
        input.fileHandleForWriting.closeFile()
        p.waitUntilExit()

        // While Loadvian works, the other process is locked out.
        let answer = Box("")
        var r = remover(openUse: .inUse)
        r.beforeStage = { answer.value = (try? Self.runSQLite(db, "BEGIN IMMEDIATE;")) ?? "" }
        XCTAssertEqual(r.remove(directory: Self.dd, approved: id, token: Self.token, commit: { true }), .restored("open_files"))
        XCTAssertTrue(answer.value.contains("locked"), answer.value)
        XCTAssertEqual(try sqlite(db, "BEGIN IMMEDIATE; SELECT x FROM t; COMMIT;"), "1\n", "released afterwards")
    }

    func testBuildToolsAndUnknownUseRefuse() throws {
        let id = try observe().get()
        for code in ["active_build_or_test", "activity_unknown"] {
            XCTAssertEqual(remover(busy: code).remove(directory: Self.dd, approved: id, token: Self.token, commit: { true }), .refused(code))
        }
        XCTAssertEqual(remover(openUse: .unknown).remove(directory: Self.dd, approved: id, token: Self.token, commit: { true }),
                       .restored("open_files_unknown"))
        XCTAssertEqual(try observe().get(), id)
    }

    func testTheScannerSeesARealProcess() throws {
        XCTAssertNotEqual(OpenHandleScanner.scan(under: build), .inUse)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/tail")
        p.arguments = ["-f", build + "/Products/Debug/App.app/App"]
        p.standardOutput = Pipe()
        try p.run()
        children.append(p)
        var seen = OpenUse.none
        for _ in 0..<50 where seen != .inUse {
            usleep(50_000)
            seen = OpenHandleScanner.scan(under: build)
        }
        XCTAssertEqual(seen, .inUse)
    }

    // MARK: Interruption and partial failure

    func testCancelAndJournalFailureBeforeTheCommitPutBack() throws {
        let id = try observe().get()
        XCTAssertEqual(remover().remove(directory: Self.dd, approved: id, token: Self.token, commit: { false }), .restored("journal_failed"))
        XCTAssertEqual(remover().remove(directory: Self.dd, approved: id, token: Self.token, commit: { true }, isCancelled: { true }),
                       .restored("cancelled"))
        XCTAssertEqual(try observe().get(), id)
        XCTAssertEqual(reconcile(id, committed: true), .notApplied)
    }

    func testWhatCannotBeDeletedIsReportedAndFinishedOnlyWithANewApproval() throws {
        let id = try partial()
        let o = original(id)
        XCTAssertFalse(fm.fileExists(atPath: build), "out of the way of builds")
        guard case .partial = reconcile(id, committed: true) else { return XCTFail("still partial") }

        let left = try remover().observeLeftover(token: Self.token, original: o).get()
        XCTAssertEqual(left.content?.files, 1)
        XCTAssertEqual(chmod(removing + "/Products/Debug/App.app/App", 0o600), 0)
        XCTAssertEqual(finish(left, o), .refused("content_changed"))
        // Something that was never part of the operation.
        fm.createFile(atPath: removing + "/added", contents: Data())
        let before = OriginalBuild(build: o.build, root: o.root, startedAt: Date(timeIntervalSinceNow: -60))
        try fm.setAttributes([.creationDate: Date(timeIntervalSinceNow: -600)], ofItemAtPath: removing + "/Products/Debug/App.app/App")
        for d in ["/Products", "/Products/Debug", "/Products/Debug/App.app"] {
            try fm.setAttributes([.creationDate: Date(timeIntervalSinceNow: -600)], ofItemAtPath: removing + d)
        }
        XCTAssertEqual(problem(remover().observeLeftover(token: Self.token, original: before)), .unexpectedContent)
        try fm.removeItem(atPath: removing + "/added")
        let again = try remover().observeLeftover(token: Self.token, original: before).get()
        XCTAssertEqual(finish(again, before, openUse: .inUse), .refused("open_files"))
        XCTAssertEqual(remover().finishRemoving(token: Self.token, approved: again, original: before, commit: { false }), .refused("journal_failed"))
        guard case .removed = finish(again, before) else { return XCTFail("not finished") }
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: staging), [])
    }

    func testCancellingDuringTheDeletionCountsWhatWasSkipped() throws {
        let id = try observe().get()
        let started = Box(false)
        let calls = Box(0)
        guard case .partial(let s, "cancelled", _) = remover().remove(
            directory: Self.dd, approved: id, token: Self.token, commit: { started.value = true; return true },
            isCancelled: { if started.value { calls.value += 1 }; return calls.value > 3 })
        else { return XCTFail("expected partial") }
        XCTAssertGreaterThan(s.skipped, 0)
        XCTAssertEqual(s.failed, 0)
        guard case .partial = reconcile(id, committed: true) else { return XCTFail("partial") }
    }

    func testAnInterruptedMoveIsPutBack() throws {
        let id = try observe().get()
        try stageByHand()
        XCTAssertEqual(reconcile(id, committed: false), .restored)
        XCTAssertEqual(try observe().get(), id)
        // Something else under the staging name is never touched.
        try fm.createDirectory(atPath: staging + "/" + Self.token + "/Build", withIntermediateDirectories: true)
        XCTAssertEqual(reconcile(id, committed: false), .unknown("unexpected_staged_object"))
        XCTAssertTrue(fm.fileExists(atPath: staging + "/" + Self.token + "/Build"))
    }

    func stageByHand(_ suffix: String = "") throws {
        try fm.createDirectory(atPath: staging, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.createDirectory(atPath: staging + "/" + Self.token + suffix, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.moveItem(atPath: build, toPath: staging + "/" + Self.token + suffix + "/Build")
    }

    /// Interrupted directly after the staging entry was made, or directly before it was removed.
    func testAnEmptyStagingEntryIsNoLeftover() throws {
        let id = try observe().get()
        try fm.createDirectory(atPath: staging + "/" + Self.token, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        XCTAssertEqual(chmod(staging, 0o700), 0)
        XCTAssertEqual(reconcile(id, committed: false), .notApplied)
        try fm.removeItem(atPath: build)
        try fm.createDirectory(atPath: staging + "/" + Self.token + ".removing", withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        XCTAssertEqual(reconcile(id, committed: true), .completed)
        XCTAssertEqual(reconcile(id, committed: true), .completed)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: staging), [])
    }

    // MARK: M10-R1: only the approved entries

    /// What another process does to the folder while Loadvian deletes it. The hooks get a descriptor, because the sealed
    /// folder cannot be reached by path.
    func testWhatIsAddedOrChangedDuringTheDeletionStays() throws {
        let app = "Products/Debug/App.app/App"
        @Sendable func put(_ fd: Int32, _ name: String, _ text: String, _ flags: Int32 = O_CREAT | O_EXCL) {
            let f = openat(fd, name, O_WRONLY | flags, 0o644)
            XCTAssertGreaterThanOrEqual(f, 0)
            _ = text.withCString { Darwin.write(f, $0, strlen($0)) }
            close(f)
        }
        // (name, file that must survive, its text, change)
        let cases: [(String, String, String, @Sendable (Int32) -> Void)] = [
            ("added", "Products/Debug/App.app/new", "precious", { put($0, "new", "precious") }),
            ("replaced", app, "precious", { put($0, "tmp", "precious"); renameat($0, "tmp", $0, "App") }),
            ("rewritten", app, "precious", { fd in
                // Same object, same size, same modification time.
                var st = stat()
                fstatat(fd, "App", &st, 0)
                put(fd, "App", "precious", 0)
                let times = [st.st_atimespec, st.st_mtimespec]
                XCTAssertEqual(utimensat(fd, "App", times, 0), 0)
            }),
            ("written", app, "precious", { put($0, "App", "precious", 0) }),
            ("linked away", app, "", { fd in unlinkat(fd, "App", 0); symlinkat("/etc/hosts", fd, "App") }),
        ]
        for late in [false, true] {
            // After the first check only the size and the modification time can show a rewrite, because Loadvian's own rename
            // sets the change time: restoring the modification time in that moment is a stated limit (storage-cleanup.md §10.2).
            for (name, survivor, text, change) in cases where !(late && name == "rewritten") {
                let id = try observe().get()
                var r = remover()
                let hook: @Sendable (String, Int32) -> Void = { if $0 == app { change($1) } }
                if late { r.beforeTake = hook } else { r.beforeEntry = hook }
                guard case .partial(let s, "changed_during_removal", _) = r.remove(directory: Self.dd, approved: id, token: Self.token, commit: { true })
                else { return XCTFail("\(name) \(late)") }
                XCTAssertGreaterThan(s.failed, 0)
                var st = stat()
                XCTAssertEqual(lstat(removing + "/" + survivor, &st), 0, "\(name) \(late)")
                if !text.isEmpty {
                    XCTAssertTrue(try String(decoding: Data(contentsOf: URL(fileURLWithPath: removing + "/" + survivor)), as: UTF8.self).hasPrefix(text), name)
                }
                XCTAssertEqual(try String(contentsOfFile: "/etc/hosts", encoding: .utf8).isEmpty, false)
                try fm.removeItem(atPath: staging)
                try write("Build/" + app, 20_000)
                try write("Build/Intermediates.noindex/App.build/a.o", 9_000)
                try fm.createDirectory(atPath: build + "/Intermediates.noindex/XCBuildData", withIntermediateDirectories: true)
                try sqlite(build + "/Intermediates.noindex/XCBuildData/build.db", "CREATE TABLE t(x);")
            }
        }
    }

    func testAFolderSwappedDuringTheDeletionStays() throws {
        let id = try observe().get()
        var r = remover()
        r.beforeEntry = { path, fd in
            guard path == "Products/Debug" else { return }
            renameat(fd, "Debug", fd, "moved")
            mkdirat(fd, "Debug", 0o755)
            close(openat(fd, "Debug/precious", O_CREAT | O_WRONLY, 0o644))
        }
        guard case .partial(let s, "changed_during_removal", _) = r.remove(directory: Self.dd, approved: id, token: Self.token, commit: { true })
        else { return XCTFail("expected partial") }
        XCTAssertTrue(fm.fileExists(atPath: removing + "/Products/Debug/precious"))
        XCTAssertTrue(fm.fileExists(atPath: removing + "/Products/moved/App.app/App"), "not found under its approved name, so not deleted")
        XCTAssertGreaterThan(s.failed, 0)
    }

    func testNothingInTheStagedFolderCanBeOpenedByPathWhileLoadvianWorks() throws {
        let id = try observe().get()
        let results = Box<[Int32]>([])
        let reach: @Sendable (String) -> Void = { path in
            for p in [path, path + "/Products/Debug/App.app/App"] {
                let fd = Darwin.open(p, O_RDONLY)
                results.value.append(fd >= 0 ? 0 : errno)
                if fd >= 0 { close(fd) }
            }
        }
        var r = BuildProductsRemover(rootPath: root, busy: { nil }, openUse: { reach($0); return .none })
        r.afterCommit = reach
        // Recovery and observation by another process do not open it either.
        let (other, o, root) = (remover(), original(id), ids(id).root)
        let answers = Box<[String]>([])
        r.beforeEntry = { path, _ in
            guard path == "Products" else { return }
            answers.value = ["\(other.reconcile(directory: Self.dd, approved: o.build, project: nil, root: root, token: Self.token, committed: true))",
                             "\(other.observeLeftover(token: Self.token, original: o))"]
            reach(other.stager.stagingLocation + "/" + Self.token + ".removing/Build")
        }
        guard case .removed = r.remove(directory: Self.dd, approved: id, token: Self.token, commit: { true }) else { return XCTFail("not removed") }
        XCTAssertEqual(results.value, Array(repeating: EACCES, count: 6))
        XCTAssertTrue(answers.value.first?.contains("operation_running") ?? false, "\(answers.value)")
        XCTAssertTrue(answers.value.last?.contains("failure") ?? false, "\(answers.value)")
    }

    func testTwoNamesOfOneFileInsideTheFolderAreBothRemoved() throws {
        try fm.linkItem(atPath: build + "/Products/Debug/App.app/App", toPath: build + "/Products/Debug/copy")
        let id = try observe().get()
        guard case .removed(let s) = remover().remove(directory: Self.dd, approved: id, token: Self.token, commit: { true })
        else { return XCTFail("not removed") }
        XCTAssertEqual(s.deleted, (id.content?.entries ?? 0) + 1)
    }

    // MARK: M10-R1: identities of continuation and recovery

    func testAnotherFolderWithTheSameNameIsNotFinished() throws {
        let id = try partial()
        let o = original(id)
        let left = try remover().observeLeftover(token: Self.token, original: o).get()
        // The same contents in another folder.
        try fm.moveItem(atPath: removing, toPath: home + "/kept")
        try fm.copyItem(atPath: home + "/kept", toPath: removing)
        XCTAssertEqual(problem(remover().observeLeftover(token: Self.token, original: o)), .identityChanged)
        XCTAssertEqual(finish(left, o), .refused("identity_changed"))
        // Not even with an approval that names the new folder.
        let other = OriginalBuild(build: try identity(removing), root: o.root, startedAt: Date())
        let forged = try remover().observeLeftover(token: Self.token, original: other).get()
        XCTAssertEqual(finish(forged, o), .refused("identity_changed"))
        XCTAssertEqual(reconcile(id, committed: true), .unknown("unexpected_staged_object"))
        XCTAssertTrue(fm.fileExists(atPath: removing + "/Products/Debug/App.app/App"))
        // The whole staging entry replaced.
        try fm.moveItem(atPath: staging + "/" + Self.token + ".removing", toPath: home + "/envelope")
        try fm.createDirectory(atPath: removing + "/precious", withIntermediateDirectories: true)
        XCTAssertEqual(finish(left, o), .refused("identity_changed"))
        XCTAssertTrue(fm.fileExists(atPath: removing + "/precious"))
    }

    func identity(_ path: String) throws -> FileIdentity {
        var st = stat()
        XCTAssertEqual(lstat(path, &st), 0)
        return DerivedDataStager.identity(st)
    }

    func testAnotherProjectFolderWithTheSameNameGetsNothingBack() throws {
        let id = try observe().get()
        try stageByHand()
        try fm.moveItem(atPath: project, toPath: home + "/original-project")
        try write("info.plist", 7)
        XCTAssertEqual(reconcile(id, committed: false), .unknown("project_changed"))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: project), ["info.plist"])
        XCTAssertTrue(fm.fileExists(atPath: staging + "/" + Self.token + "/Build/Products/Debug/App.app/App"))
        // Without a record of the project folder nothing is put back either.
        XCTAssertEqual(remover().reconcile(directory: Self.dd, approved: ids(id).build, project: nil, root: ids(id).root, token: Self.token, committed: false),
                       .unknown("identity_missing"))
        // The project folder is gone: kept.
        try fm.removeItem(atPath: project)
        guard case .preserved = reconcile(id, committed: false) else { return XCTFail("expected preserved") }
        // The original one is back.
        try fm.moveItem(atPath: home + "/original-project", toPath: project)
        XCTAssertEqual(reconcile(id, committed: false), .restored)
        XCTAssertEqual(try observe().get(), id)
    }

    // MARK: M10-R1: measurement

    func testFreeSpaceIsOnlyComparedOnTheSameVolume() throws {
        let here = try XCTUnwrap(VolumeSpace.read(root))
        XCTAssertEqual(here.folder, try identity(root))
        XCTAssertGreaterThan(here.availableBytes, 0)
        var later = here
        later.availableBytes += 5
        XCTAssertEqual(VolumeSpace.comparable(here, later, in: here.folder)?.after, here.availableBytes + 5)
        // A really different volume of this Mac (the sealed system volume).
        let system = try XCTUnwrap(VolumeSpace.read("/"))
        XCTAssertNotEqual(system.volume, here.volume)
        XCTAssertNil(VolumeSpace.comparable(here, system, in: here.folder))
        XCTAssertNil(VolumeSpace.comparable(system, system, in: here.folder), "measured somewhere else")
        later.volume = UUID()
        XCTAssertNil(VolumeSpace.comparable(here, later, in: here.folder), "another volume under the same name")
        XCTAssertNil(VolumeSpace.comparable(here, nil, in: here.folder))
        XCTAssertNil(VolumeSpace.read(root + "/none"))
    }

    // MARK: Test home

    func testCleanupRunsOnlyInAMarkedFolderThatIsNoUsersHome() throws {
        func problem(_ p: String, _ homes: [String] = []) -> CleanupTestHome.Problem? {
            do throws(CleanupTestHome.Problem) { _ = try CleanupTestHome(p, userHomes: homes); return nil } catch { return error }
        }
        XCTAssertEqual(problem("relative"), .notAbsolute)
        XCTAssertEqual(problem(home + "/none"), .unavailable)
        XCTAssertEqual(problem(home), .notMarked)
        fm.createFile(atPath: home + "/" + CleanupTestHome.markerName, contents: Data())
        XCTAssertNil(problem(home))
        XCTAssertEqual(problem(home, [home]), .userHome)
        XCTAssertEqual(problem(home, [home + "/users/me"]), .userHome, "nor a folder that contains one")
        XCTAssertNotNil(problem("/"))
        XCTAssertNotNil(problem(NSHomeDirectory(), CleanupTestHome.userHomes()))
        let link = home + "-link"
        try fm.createSymbolicLink(atPath: link, withDestinationPath: home)
        defer { try? fm.removeItem(atPath: link) }
        XCTAssertEqual(problem(link, [home]), .userHome, "a link does not hide it")
    }
}
#endif
