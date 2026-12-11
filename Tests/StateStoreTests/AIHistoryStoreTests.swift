import Foundation
import XCTest
import LeaseKit
@testable import StateStore

/// M8-C (D-177, D-178, D-180): schema v6 migration from isolated synthetic v5 stores, bounded AI
/// storage history, explicit reset and the project registry lifecycle.
final class AIHistoryStoreTests: XCTestCase {
    var dir: TempDir!
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() { dir = TempDir() }
    override func tearDown() { dir = nil }

    var dbPath: String { dir.file("authority.sqlite3") }

    func ready(_ kind: AuthorityNamespaceKind = .test, options: StateStore.Options = .init(),
               file: StaticString = #filePath, line: UInt = #line) throws -> StateStore {
        let result = StateStore.open(path: dbPath, namespaceKind: kind, now: now, options: options)
        guard case .ready(let s) = result else {
            XCTFail("not ready: \(result)", file: file, line: line)
            throw LeaseFailure(.internalError)
        }
        return s
    }

    /// A synthetic v5 store: the current schema with the additive v6 tables removed (exactly the v5 layout).
    func makeV5(_ kind: AuthorityNamespaceKind) throws -> String {
        let s = try ready(kind)
        _ = try s.registerInstance(id: "ins_v5", pid: 1, bootSession: nil, now: now)
        s.close()
        let c = try SQLiteConnection(path: dbPath, create: false)
        try c.execute("BEGIN IMMEDIATE")
        try c.execute("DROP TABLE ai_storage_snapshots")
        try c.execute("DROP TABLE ai_projects")
        _ = try c.run("UPDATE schema_meta SET value = '5' WHERE key = 'schema_version'")
        try c.execute("PRAGMA user_version = 5")
        try c.execute("COMMIT")
        let namespace = try XCTUnwrap(try c.scalarText("SELECT namespace_id FROM authority WHERE id = 1"))
        c.close()
        return namespace
    }

    func userVersion() throws -> Int64? {
        let c = try SQLiteConnection(path: dbPath, create: false)
        defer { c.close() }
        return try c.scalarInt("PRAGMA user_version")
    }

    func record(_ family: String, complete: Bool, at seconds: Double, payload: String = "{}") -> AIStorageSnapshotRecord {
        let t = Date(timeIntervalSince1970: seconds)
        return AIStorageSnapshotRecord(id: "ais_\(UUID().uuidString.prefix(8))", scanId: "scan_\(Int(seconds))", family: family,
                                       complete: complete, startedAt: t.addingTimeInterval(-5), completedAt: t,
                                       methodologyVersion: 1, catalogRevision: "rev", comparabilityKey: "k", payload: payload)
    }

    // MARK: - Migration

    func testFreshStoreIsV6WithHistoryTables() throws {
        let s = try ready()
        XCTAssertEqual(try s.statistics().schemaVersion, 6)
        XCTAssertEqual(try s.aiSnapshots(), [])
        XCTAssertEqual(try s.aiProjects(), [])
    }

    func testV5StoreMigratesToV6WithVerifiedBackupAndKeepsData() throws {
        let namespace = try makeV5(.test)
        XCTAssertEqual(try userVersion(), 5)
        let s = try ready()
        XCTAssertEqual(try s.statistics().schemaVersion, 6)
        XCTAssertEqual(try s.authority().namespaceId, namespace, "existing authority data preserved")
        let backup = try XCTUnwrap(s.preMigrationBackupPath)
        XCTAssertEqual((backup as NSString).lastPathComponent, "authority.pre-v6-from-v5.sqlite3")
        try s.saveAISnapshots([record("claude", complete: true, at: 1_800_000_000)], now: now)
        s.close()
        let b = try SQLiteConnection(path: backup, create: false)
        XCTAssertEqual(try b.scalarInt("PRAGMA user_version"), 5)
        XCTAssertEqual(try b.scalarInt("SELECT COUNT(*) FROM sqlite_master WHERE name = 'ai_storage_snapshots'"), 0)
        b.close()
    }

    func testFailedV6MigrationRollsBackAndLeavesV5() throws {
        _ = try makeV5(.test)
        let faults = StoreFaults()
        faults.fail(at: "migrate.v6")
        guard case .unavailable(let reason, _) = StateStore.open(path: dbPath, namespaceKind: .test, now: now,
                                                                options: .init(faults: faults)) else {
            return XCTFail("expected migration failure")
        }
        XCTAssertEqual(reason, .migrationFailed)
        XCTAssertEqual(try userVersion(), 5, "the transaction rolled back; the store keeps its v5 schema")
        let c = try SQLiteConnection(path: dbPath, create: false)
        XCTAssertEqual(try c.scalarInt("SELECT COUNT(*) FROM sqlite_master WHERE name LIKE 'ai_%'"), 0)
        c.close()
        XCTAssertEqual(try ready().statistics().schemaVersion, 6, "a later open retries and succeeds")
    }

    /// D-177: when the upgrade is not permitted, a default-namespace store is left byte-for-byte unchanged and
    /// no backup is written. (The v1.2.0 candidate permits it, D-209; the mechanism stays.)
    func testDefaultNamespaceUpgradeIsRefusedWhenNotAuthorized() throws {
        _ = try makeV5(.default)
        let original = try Data(contentsOf: URL(fileURLWithPath: dbPath))
        guard case .unavailable(let reason, let detail) = StateStore.open(
            path: dbPath, namespaceKind: .default, now: now,
            options: .init(permitsDefaultNamespaceUpgrade: false)) else {
            return XCTFail("expected refusal")
        }
        XCTAssertEqual(reason, .unsupportedSchema)
        XCTAssertTrue(detail.contains("not authorized"))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: dbPath)), original)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.file(PreMigrationBackup.fileName(fromVersion: 5))))
        XCTAssertEqual(try userVersion(), 5)
    }

    // MARK: - History

    func testSnapshotsRoundTripNewestFirstPerFamily() throws {
        let s = try ready()
        try s.saveAISnapshots([record("claude", complete: true, at: 100), record("codex", complete: false, at: 100)], now: now)
        try s.saveAISnapshots([record("claude", complete: true, at: 200, payload: "{\"x\":1}")], now: now)
        let claude = try s.aiSnapshots(family: "claude")
        XCTAssertEqual(claude.map(\.completedAt.timeIntervalSince1970), [200, 100])
        XCTAssertEqual(claude.first?.payload, "{\"x\":1}")
        XCTAssertEqual(try s.aiSnapshots(family: "codex").first?.complete, false)
        XCTAssertEqual(try s.aiSnapshots(completeOnly: true).count, 2)
    }

    func testRetentionIsBoundedAndPartialsNeverEvictCompleteBaselines() throws {
        let s = try ready()
        let retention = AIHistoryRetention(completePerFamily: 3, partialPerFamily: 2)
        for i in 0..<5 { try s.saveAISnapshots([record("cursor", complete: true, at: Double(1_000 + i))], retention: retention, now: now) }
        for i in 0..<6 { try s.saveAISnapshots([record("cursor", complete: false, at: Double(2_000 + i))], retention: retention, now: now) }
        let all = try s.aiSnapshots(family: "cursor")
        XCTAssertEqual(all.filter(\.complete).map(\.completedAt.timeIntervalSince1970), [1_004, 1_003, 1_002])
        XCTAssertEqual(all.filter { !$0.complete }.map(\.completedAt.timeIntervalSince1970), [2_005, 2_004])
        XCTAssertEqual(AIHistoryRetention(completePerFamily: 500, partialPerFamily: 500), AIHistoryRetention.standard,
                       "retention never exceeds 90 + 10 per family")
    }

    func testOversizedPayloadIsRefusedAndNothingIsWritten() throws {
        let s = try ready()
        let big = String(repeating: "a", count: AIHistoryRetention.maxPayloadBytes + 1)
        XCTAssertThrowsError(try s.saveAISnapshots([record("claude", complete: true, at: 1),
                                                    record("claude", complete: true, at: 2, payload: big)], now: now))
        XCTAssertEqual(try s.aiSnapshots(), [])
    }

    func testResetDeletesOnlyMeasurementHistory() throws {
        let s = try ready()
        try s.saveAISnapshots([record("claude", complete: true, at: 1)], now: now)
        _ = try s.registerAIProject(displayName: "App", rootPath: "/tmp/app", provider: nil, now: now)
        XCTAssertEqual(try s.resetAIHistory(), 1)
        XCTAssertEqual(try s.aiSnapshots(), [])
        XCTAssertEqual(try s.aiProjects().count, 1, "the registry is not history")
    }

    // MARK: - Projects

    func testProjectRegistrationLifecycle() throws {
        let s = try ready()
        let a = try s.registerAIProject(displayName: "Loadvian", rootPath: "/Users/x/loadvian", provider: "claude", now: now)
        XCTAssertTrue(a.id.hasPrefix("prj_"))
        XCTAssertThrowsError(try s.registerAIProject(displayName: "Again", rootPath: "/Users/x/loadvian", provider: nil, now: now)) {
            XCTAssertEqual($0 as? AIHistoryStoreError, .rootAlreadyRegistered)
        }
        // Duplicate display names are allowed: identity is the internal id, never the name.
        _ = try s.registerAIProject(displayName: "Loadvian", rootPath: "/Users/x/loadvian-copy", provider: nil, now: now)
        XCTAssertThrowsError(try s.registerAIProject(displayName: " ", rootPath: "/a", provider: nil, now: now))
        XCTAssertThrowsError(try s.registerAIProject(displayName: "R", rootPath: "relative", provider: nil, now: now))
        XCTAssertThrowsError(try s.registerAIProject(displayName: "R", rootPath: "/a", provider: "copilot", now: now))

        let removed = try s.unregisterAIProject(id: a.id, now: now)
        XCTAssertEqual(removed.state, "unregistered")
        XCTAssertNil(removed.rootPath, "an ended registration keeps no path")
        XCTAssertThrowsError(try s.unregisterAIProject(id: a.id, now: now)) {
            XCTAssertEqual($0 as? AIHistoryStoreError, .projectAlreadyUnregistered)
        }
        XCTAssertThrowsError(try s.unregisterAIProject(id: "prj_missing", now: now))
        XCTAssertEqual(try s.aiProjects().count, 1)
        XCTAssertEqual(try s.aiProjects(includeUnregistered: true).count, 2)
        // The root can be registered again under a new identity.
        XCTAssertNotEqual(try s.registerAIProject(displayName: "L", rootPath: "/Users/x/loadvian", provider: nil, now: now).id, a.id)
    }
}
