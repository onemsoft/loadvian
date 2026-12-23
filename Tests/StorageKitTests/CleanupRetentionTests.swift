import Darwin
import Foundation
import SRMCore
@testable import StorageKit
import XCTest

/// TD-M10-02 (D-292): what the user may remove from the cleanup records, and that everything else stays.
final class CleanupRetentionTests: XCTestCase {
    let fm = FileManager.default
    var home = ""
    var journal: FileCleanupJournal { FileCleanupJournal(homeDirectory: home) }
    var resolver: StorageRootResolver { StorageRootResolver(homeDirectory: home) }
    var staging: String { home + "/Library/Developer/Xcode/DerivedData/.loadvian-cleanup" }

    override func setUpWithError() throws {
        let r = try XCTUnwrap(realpath(NSTemporaryDirectory(), nil))
        home = String(cString: r) + "/retention-\(UUID().uuidString.prefix(8))"
        free(r)
        try fm.createDirectory(atPath: staging, withIntermediateDirectories: true)
    }

    override func tearDown() {
        guard home.contains("/retention-") else { return }
        try? fm.removeItem(atPath: home)
    }

    static func id(_ n: Int) -> String { "clr_" + String(repeating: "0", count: 30) + String(format: "%02d", n) }

    @discardableResult
    func add(_ n: Int, folder: String? = nil, outcome: CleanupOutcome? = .deleted, leftover: Bool = false, continues: Int? = nil) throws -> String {
        let id = Self.id(n)
        let directory = folder ?? "App\(n)-x"
        let f = FileIdentity(device: 1, inode: 2)
        let target: CleanupTarget = continues.map { .buildLeftover(operationID: Self.id($0), directory: directory) } ?? .buildProducts(directory: directory)
        var r = CleanupJournalRecord(id: id, operation: .deleteBuildProducts, target: target, directory: directory, label: "App", location: "~/x", planID: "p",
                                     approvalID: "a", surface: .terminalConfirmation, identity: .directory(canonicalPath: "/x", identity: f, root: f), startedAt: Date())
        if let outcome {
            r.phase = .finished
            r.result = CleanupItemResult(approvalID: "a", operation: .deleteBuildProducts, target: target, label: "App", location: "~/x", outcome: outcome,
                                         failures: [], errorCode: nil, estimatedBytes: nil, freeBytesBefore: nil, freeBytesAfter: nil, startedAt: Date(), finishedAt: Date())
        }
        r.hasLeftover = leftover
        try journal.save(r)
        if continues == nil { try journal.saveManifest(Data(repeating: 0x41, count: 9_000), for: id) }
        return id
    }

    func names() throws -> Set<String> { Set(try fm.contentsOfDirectory(atPath: journal.directory.path).filter { $0 != CleanupJournalLock.fileName }) }

    func exclusive() throws -> CleanupJournalLock {
        guard case .held(let l) = journal.beginRetention() else { throw CocoaError(.fileLocking) }
        return l
    }

    func testListsGoAndTheHistoryStaysUntilItIsAskedFor() throws {
        let a = try add(1), b = try add(2, outcome: .refused)
        let plan = try journal.retentionPlan(.lists, heldFolders: [], resolver: resolver).get()
        XCTAssertEqual([plan.lists, plan.records, plan.kept], [2, 0, 0])
        XCTAssertGreaterThanOrEqual(plan.bytes, 18_000)
        let r = try journal.prune(plan, heldFolders: [], resolver: resolver, under: exclusive()).get()
        XCTAssertEqual([r.lists, r.records, r.failed], [2, 0, 0])
        XCTAssertEqual(r.bytes, plan.bytes)
        XCTAssertEqual(try names(), [a + ".json", b + ".json"])
        XCTAssertTrue(try journal.retentionPlan(.lists, heldFolders: [], resolver: resolver).get().items.isEmpty)
        let all = try journal.retentionPlan(.history, heldFolders: [], resolver: resolver).get()
        XCTAssertEqual(try journal.prune(all, heldFolders: [], resolver: resolver, under: exclusive()).get().records, 2)
        XCTAssertEqual(try names(), [])
    }

    func testEverythingThatMayStillBeNeededStays() throws {
        try add(1, outcome: nil)
        try add(2, outcome: .partiallyDeleted, leftover: true)
        try add(3, outcome: .uncertain)
        try add(4, outcome: .preserved)
        try add(5)                                   // held by the service
        try add(6)                                   // complete folder still in staging
        try fm.createDirectory(atPath: staging + "/" + Self.id(6), withIntermediateDirectories: true)
        try add(7)                                   // rest still in staging, whatever the record says
        try fm.createDirectory(atPath: staging + "/" + Self.id(7) + ".removing", withIntermediateDirectories: true)
        try add(8, folder: "Same-x")                 // the first operation of an unfinished continuation
        try add(9, folder: "Same-x", outcome: nil, continues: 8)
        try add(10, folder: "Rest-x", outcome: .partiallyDeleted, leftover: true)
        try fm.createDirectory(atPath: staging + "/" + Self.id(10) + ".removing", withIntermediateDirectories: true)
        try add(11, folder: "Rest-x", outcome: .partiallyDeleted, continues: 10)
        let free = try add(12)
        let before = try names()
        let plan = try journal.retentionPlan(.history, heldFolders: ["App5-x"], resolver: resolver).get()
        XCTAssertEqual(plan.items.map(\.id), [free])
        XCTAssertEqual(plan.kept, 11)
        _ = try journal.prune(plan, heldFolders: ["App5-x"], resolver: resolver, under: exclusive()).get()
        XCTAssertEqual(try names(), before.subtracting([free + ".json", free + ".manifest"]))
    }

    /// The user approved a plan; an operation that is held or unfinished by now is taken out again, and nothing is added.
    func testThePlanIsCheckedAgainAndNeverGrows() throws {
        let a = try add(1), b = try add(2)
        let plan = try journal.retentionPlan(.history, heldFolders: [], resolver: resolver).get()
        let c = try add(3)
        _ = try journal.prune(plan, heldFolders: ["App1-x"], resolver: resolver, under: exclusive()).get()
        XCTAssertEqual(try names(), [a + ".json", a + ".manifest", c + ".json", c + ".manifest"])
        XCTAssertNil(journal.load(b))
    }

    func testAnUnreadableRecordOrAnUnreadableRootKeepsEverything() throws {
        try add(1)
        let plan = try journal.retentionPlan(.history, heldFolders: [], resolver: resolver).get()
        try Data("{".utf8).write(to: journal.url(Self.id(2)))
        let before = try names()
        XCTAssertEqual(journal.retentionPlan(.lists, heldFolders: [], resolver: resolver), .failure(.unreadableRecords))
        XCTAssertEqual(journal.prune(plan, heldFolders: [], resolver: resolver, under: try exclusive()), .failure(.unreadableRecords))
        XCTAssertEqual(try names(), before)
        try fm.removeItem(at: journal.url(Self.id(2)))
        XCTAssertEqual(chmod(staging, 0), 0)
        defer { chmod(staging, 0o700) }
        XCTAssertEqual(try journal.retentionPlan(.history, heldFolders: [], resolver: resolver).get().items, [], "staging unknown")
    }

    /// Ends before every single removal in turn. A list never stays behind without its record, and a later run completes it.
    func testAnInterruptionAtAnyStepLeavesNothingUnfindable() throws {
        for stop in 0...5 {
            for n in 1...2 { try add(n) }
            try Data("x".utf8).write(to: journal.directory.appendingPathComponent(".\(Self.id(1)).json.abc.tmp"))
            let plan = try journal.retentionPlan(.history, heldFolders: [], resolver: resolver).get()
            var steps = 0
            _ = try journal.prune(plan, heldFolders: [], resolver: resolver, under: exclusive(), proceed: { _ in steps += 1; return steps <= stop }).get()
            let left = try names()
            XCTAssertEqual(left.count, 5 - stop, "\(stop)")
            for list in left where list.hasSuffix(".manifest") {
                XCTAssertTrue(left.contains(list.replacingOccurrences(of: ".manifest", with: ".json")), "\(stop) \(list)")
            }
            let rest = try journal.retentionPlan(.history, heldFolders: [], resolver: resolver).get()
            _ = try journal.prune(rest, heldFolders: [], resolver: resolver, under: exclusive()).get()
            XCTAssertEqual(try names(), [], "\(stop)")
        }
    }

    func testRetentionAndOperationsOfOtherProcessesExcludeEachOther() throws {
        try add(1)
        var use: CleanupJournalLock.Attempt? = journal.beginUse(create: true)
        guard case .held? = use else { return XCTFail("free") }
        guard case .held = journal.beginUse(create: false) else { return XCTFail("operations do not exclude each other") }
        guard case .busy = journal.beginRetention() else { return XCTFail("an operation runs") }
        use = nil
        // A real second process with the exclusive lock.
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/lockf")
        p.arguments = ["-k", journal.directory.path + "/" + CleanupJournalLock.fileName, "/bin/cat"]
        let hold = Pipe()
        p.standardInput = hold
        p.standardOutput = FileHandle.nullDevice
        try p.run()
        defer { if p.isRunning { p.terminate() } }
        func waitFor(_ busy: Bool) -> Bool {
            for _ in 0..<200 {
                if case .busy = journal.beginUse(create: false) { if busy { return true } } else if !busy { return true }
                usleep(10_000)
            }
            return false
        }
        XCTAssertTrue(waitFor(true), "the other process holds it")
        guard case .busy = journal.beginRetention() else { return XCTFail("two retentions") }
        try hold.fileHandleForWriting.close()
        p.waitUntilExit()
        XCTAssertTrue(waitFor(false), "ends with the process")
    }

    func testNoFolderIsMadeForReading() {
        guard case .unavailable = journal.beginUse(create: false) else { return XCTFail() }
        guard case .unavailable = journal.beginRetention() else { return XCTFail() }
        XCTAssertFalse(fm.fileExists(atPath: journal.directory.path))
    }

    // MARK: D-291

    func testOnlyALongKnownPauseCountsAsUnused() {
        let now = Date()
        func ago(_ days: Double) -> Date { now.addingTimeInterval(-days * 86_400) }
        func use(_ accessed: Date?, _ modified: [Date?], complete: Bool = true) -> ProjectUse {
            ProjectUse.assess(lastAccessed: accessed, modified: modified, complete: complete, at: now).use
        }
        XCTAssertEqual(use(ago(15), [ago(20), nil]), .unused)
        XCTAssertEqual(use(ago(13.9), [ago(20)]), .recent)
        XCTAssertEqual(use(ago(20), [ago(30), ago(1)]), .recent)
        XCTAssertEqual(use(nil, [ago(300)]), .unknown, "never old without Xcode's date")
        XCTAssertEqual(use(nil, [ago(2)]), .recent)
        XCTAssertEqual(use(ago(100), [ago(300)], complete: false), .unknown)
        XCTAssertEqual(use(now.addingTimeInterval(86_400), []), .recent)
        XCTAssertEqual(use(nil, []), .unknown)
    }
}
