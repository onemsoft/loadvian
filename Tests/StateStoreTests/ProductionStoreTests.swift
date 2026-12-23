import Foundation
import XCTest
import LeaseKit
@testable import StateStore

/// M4-B: schema v3 migration, persisted production activation (disabled by default) and the
/// ownership rules for user-enrolled real devices.
final class ProductionStoreTests: XCTestCase {
    var dir: TempDir!
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let udid = "0F4E2A1C-1111-4222-8333-944455556666"

    override func setUp() { dir = TempDir() }
    override func tearDown() { dir = nil }

    var dbPath: String { dir.file("authority.sqlite3") }

    var instances = 0

    func open(_ kind: AuthorityNamespaceKind, file: StaticString = #filePath, line: UInt = #line) throws -> StateStore {
        let result = StateStore.open(path: dbPath, namespaceKind: kind, now: now)
        guard case .ready(let s) = result else {
            XCTFail("store not ready: \(result)", file: file, line: line)
            throw LeaseFailure(.internalError)
        }
        instances += 1
        _ = try s.registerInstance(id: "ins_\(instances)", pid: 1, bootSession: nil, now: now)
        return s
    }

    func code(_ body: () throws -> Void) -> LeaseReasonCode? {
        do { try body(); return nil } catch let f as LeaseFailure { return f.code } catch { return .internalError }
    }

    /// M7-B.2 (D-157): a v4 store (M7-B.1 layout) with a stored cleanup operation migrates to v5 in one
    /// transaction; the row is kept with no identity (recovery never acts on it automatically); new rows
    /// store and return the identity.
    func testV4CleanupOperationsMigrateToV5WithIdentityColumns() throws {
        let s0 = try open(.test)
        s0.close()
        let c = try SQLiteConnection(path: dbPath, create: false)
        try c.execute("BEGIN IMMEDIATE")
        try c.execute("DROP TABLE cleanup_operations")
        // The synthetic v4 layout has no v6 tables either (M8-C).
        try c.execute("DROP TABLE ai_storage_snapshots")
        try c.execute("DROP TABLE ai_projects")
        for statement in StoreSchema.v4 { try c.execute(statement) }
        _ = try c.run("INSERT INTO cleanup_operations (id, kind, target, plan_id, operation, state, generation, app_instance_id, "
                      + "owner_pid, owner_start_us, uncertain_reason, created_at_ms, updated_at_ms) VALUES ('clr_old', "
                      + "'derived_data', 'App-abcdefghijklmnopqrstuvwxyzab', 'p', 'trash_derived_data', 'executing', 'ins_0', "
                      + "'app-1', 1, 2, NULL, 0, 0)")
        _ = try c.run("UPDATE schema_meta SET value = '4' WHERE key = 'schema_version'")
        try c.execute("PRAGMA user_version = 4")
        try c.execute("COMMIT")
        c.close()

        let s = try open(.test)
        XCTAssertEqual(try s.statistics().schemaVersion, StoreSchema.currentVersion)
        let old = try XCTUnwrap(try s.cleanupOperations().first)
        XCTAssertEqual(old.id, "clr_old")
        XCTAssertNil(old.identity, "v4 rows carry no identity")
        var row = old
        row.id = "clr_new"
        row.identity = CleanupOperationRow.Identity(rootDevice: UInt64.max, rootInode: 7, targetDevice: 1, targetInode: 1 << 63)
        try s.saveCleanupOperation(row)
        XCTAssertEqual(try s.cleanupOperations().first { $0.id == "clr_new" }?.identity, row.identity,
                       "64-bit identities round-trip")
        s.close()
    }

    private func operation(_ id: String, _ name: String) -> CleanupOperationRow {
        CleanupOperationRow(id: id, kind: "simulator", target: udid, planId: "p", operation: name, state: "executing", generation: "g",
                            appInstanceId: "a", ownerPid: 1, ownerStartMicroseconds: 1, uncertainReason: nil, createdAt: now, updatedAt: now)
    }

    private func version(_ change: String? = nil) throws -> Int64? {
        let c = try SQLiteConnection(path: dbPath, create: false)
        defer { c.close() }
        if let change { try c.execute(change) }
        return try c.scalarInt("PRAGMA user_version")
    }

    /// M9-R1 (H-05, D-224): an unresolved optimization closes the store to schema 6 binaries that do not know it.
    func testUnresolvedOptimizationFencesTheStoreAgainstOlderBinaries() throws {
        var s = try open(.test)
        try s.saveCleanupOperation(operation("old", "delete_unavailable_simulator"))
        XCTAssertFalse(try s.isDowngradeFenced(), "rows every version understands do not fence")
        try s.saveCleanupOperation(operation("a", "optimize_simulator"))
        try s.saveCleanupOperation(operation("b", "restore_simulator"))
        XCTAssertTrue(try s.isDowngradeFenced())
        XCTAssertTrue(try s.deleteCleanupOperation("a"))
        XCTAssertTrue(try s.isDowngradeFenced(), "one is left")
        s.close()
        XCTAssertEqual(try version(), StoreSchema.fencedVersion)
        s = try open(.test)
        XCTAssertEqual(try s.cleanupOperations().count, 2, "this version reads it as before")
        XCTAssertTrue(try s.isDowngradeFenced())
        XCTAssertTrue(try s.deleteCleanupOperation("b"))
        XCTAssertFalse(try s.isDowngradeFenced())
        // M10: an interrupted permanent removal is unknown to older binaries too.
        try s.saveCleanupOperation(operation("c", "delete_build_products"))
        XCTAssertTrue(try s.isDowngradeFenced())
        XCTAssertTrue(try s.deleteCleanupOperation("c"))
        XCTAssertFalse(try s.isDowngradeFenced())
        s.close()
        XCTAssertEqual(try version(), StoreSchema.currentVersion)

        // Written by the first M9 build, without a fence: closed at the next start.
        s = try open(.test)
        try s.saveCleanupOperation(operation("c", "optimize_simulator"))
        s.close()
        XCTAssertEqual(try version("DELETE FROM schema_meta WHERE key = 'downgrade_fence'; PRAGMA user_version = 6"), 6)
        s = try open(.test)
        XCTAssertTrue(try s.isDowngradeFenced())
        s.close()
        // The number alone is not the fence: an unknown schema 7 stays refused and untouched.
        XCTAssertEqual(try version("DELETE FROM schema_meta WHERE key = 'downgrade_fence'"), 7)
        guard case .unavailable(let reason, _) = StateStore.open(path: dbPath, namespaceKind: .test, now: now) else { return XCTFail("opened") }
        XCTAssertEqual(reason, .unsupportedSchema)
        XCTAssertEqual(try version(), 7)
    }

    /// The row and its fence are one transaction.
    func testAFailedWriteLeavesNeitherRowNorFence() throws {
        let faults = StoreFaults()
        let result = StateStore.open(path: dbPath, namespaceKind: .test, now: now, options: .init(faults: faults))
        guard case .ready(let s) = result else { return XCTFail("\(result)") }
        faults.failNextWrites(1)
        XCTAssertThrowsError(try s.saveCleanupOperation(operation("a", "optimize_simulator")))
        XCTAssertEqual(try s.cleanupOperations(), [])
        XCTAssertFalse(try s.isDowngradeFenced())
        s.close()
    }

    /// A genuine v2 test store with one synthetic device migrates to v3 in one transaction, keeps the
    /// device, its availability row and foreign keys, and adds the ownership trigger and activation row.
    func testV2StoreWithDevicesMigratesToV3() throws {
        let c = try SQLiteConnection(path: dbPath, create: true)
        _ = try c.scalarText("PRAGMA journal_mode = WAL")
        try c.execute("BEGIN IMMEDIATE")
        for statement in StoreSchema.v1 + StoreSchema.v2 { try c.execute(statement) }
        _ = try c.run("INSERT INTO schema_meta (key, value) VALUES ('application', ?), ('schema_version', '2'), ('created_at_ms', '0')",
                      [.text(StoreSchema.applicationTag)])
        _ = try c.run("INSERT INTO authority (id, namespace_id, namespace_kind, epoch, recovery_reason, recovery_since_ms, "
                      + "updated_at_ms) VALUES (1, 'ns_v2', 'test', 1, NULL, NULL, 0)")
        _ = try c.run("INSERT INTO pools (name, created_at_ms) VALUES ('p', 0)")
        _ = try c.run("INSERT INTO managed_devices (id, name, pool, ownership, device_type, runtime, fence_generation, "
                      + "enrolled_at_ms) VALUES ('synthetic-a', 'A', 'p', 'synthetic_fixture', NULL, NULL, 3, 0)")
        _ = try c.run("INSERT INTO device_availability (device_id, state, reason, since_ms) VALUES ('synthetic-a', 'available', 'enrolled', 0)")
        _ = try c.run("INSERT INTO ownership_evidence (device_id, kind, detail, recorded_at_ms) VALUES ('synthetic-a', 'fixture', 'synthetic', 0)")
        try c.execute("PRAGMA user_version = 2")
        try c.execute("COMMIT")
        c.close()

        let s = try open(.test)
        XCTAssertEqual(try s.statistics().schemaVersion, StoreSchema.currentVersion, "v2 migrates through v3 to the current schema")
        let d = try XCTUnwrap(try s.device("synthetic-a"))
        XCTAssertEqual(d.ownership, .syntheticFixture)
        XCTAssertEqual(d.fenceGeneration, 3)
        XCTAssertEqual(d.availability, .available)
        XCTAssertEqual(try s.invariantViolations(), [])
        s.close()
        let raw = try SQLiteConnection(path: dbPath, create: false)
        XCTAssertEqual(try raw.scalarInt("SELECT COUNT(*) FROM pragma_foreign_key_check"), 0)
        XCTAssertThrowsError(try raw.run("UPDATE managed_devices SET ownership = 'user_enrolled'"), "ownership is immutable")
        XCTAssertThrowsError(try raw.run("UPDATE managed_devices SET fence_generation = 1"), "fence never decreases")
        XCTAssertEqual(try raw.scalarInt("SELECT enabled FROM production_activation WHERE id = 1"), 0)
        raw.close()
    }

    /// Production activation is persisted, disabled by default, scoped, and exists only in the default
    /// namespace. Default-namespace mutations are refused until their scope is activated.
    func testActivationIsPersistedScopedAndDisabledByDefault() throws {
        var s = try open(.default)
        XCTAssertEqual(try s.activation(), .disabled)
        XCTAssertEqual(code { _ = try s.enrollUserDevice(udid: self.udid, name: "iPhone", pool: "p", deviceType: nil,
                                                         runtime: nil, approvalId: "apr_1", now: self.now) },
                       .productionNotActivated)
        _ = try s.setActivation(enabled: true, scopes: [.workloads], approvalId: "apr_2", now: now)
        XCTAssertEqual(code { _ = try s.enrollUserDevice(udid: self.udid, name: "iPhone", pool: "p", deviceType: nil,
                                                         runtime: nil, approvalId: "apr_3", now: self.now) },
                       .productionNotActivated, "the simulators scope is separate from the workloads scope")
        _ = try s.setActivation(enabled: true, scopes: [.simulators, .workloads], approvalId: "apr_4", now: now)
        s.close()
        s = try open(.default)
        let a = try s.activation()
        XCTAssertTrue(a.enabled)
        XCTAssertEqual(Set(a.scopes), [.simulators, .workloads])
        XCTAssertEqual(a.approvalId, "apr_4")
        s.close()
    }

    /// Enrollment is explicit, exact (canonical UDID) and starts in reconciliation; ownership must
    /// match the namespace; unenrolling never deletes anything.
    func testUserEnrollmentRules() throws {
        let s = try open(.default)
        _ = try s.setActivation(enabled: true, scopes: [.simulators], approvalId: "apr_1", now: now)
        XCTAssertEqual(code { _ = try s.enrollUserDevice(udid: self.udid.lowercased(), name: "x", pool: "p", deviceType: nil,
                                                         runtime: nil, approvalId: "apr_2", now: self.now) },
                       .invalidIdentifier)
        let d = try s.enrollUserDevice(udid: udid, name: "iPhone 17 Pro", pool: "p", deviceType: nil, runtime: "iOS 26.5",
                                       approvalId: "apr_3", now: now)
        XCTAssertEqual(d.ownership, .userEnrolled)
        XCTAssertEqual(d.availability, .reconciling, "never leasable before fresh idle evidence")
        XCTAssertEqual(code { _ = try s.enrollFixture([FixtureDeviceSpec(id: "synthetic-x", name: "X", pool: "p")],
                                                      now: self.now) }, .notTestNamespace)
        XCTAssertEqual(try s.invariantViolations(), [])
        let gone = try s.unenrollUserDevice(udid: udid, approvalId: "apr_4", now: now)
        XCTAssertEqual(gone.availability, .unavailable)
        XCTAssertNotNil(try s.device(udid), "unenrolling keeps the record (nothing is deleted)")
        s.close()

        // A test namespace never accepts user enrollment.
        let t = TempDir()
        guard case .ready(let ts) = StateStore.open(path: t.file("t.sqlite3"), namespaceKind: .test, now: now) else {
            return XCTFail("test store")
        }
        _ = try ts.registerInstance(id: "ins_2", pid: 1, bootSession: nil, now: now)
        XCTAssertNotNil(code { _ = try ts.enrollUserDevice(udid: self.udid, name: "x", pool: "p", deviceType: nil,
                                                           runtime: nil, approvalId: "apr_5", now: self.now) })
        ts.close()
    }
}
