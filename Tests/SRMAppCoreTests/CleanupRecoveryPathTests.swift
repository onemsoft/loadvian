#if LOADVIAN_CLEANUP_EXECUTION
import Darwin
import Foundation
import IPCKit
@testable import SRMAppCore
@testable import StorageKit
import XCTest

/// M7-B.2 (H4): the product reconciliation path — `CleanupReconciler` → `LiveCleanupSystem` →
/// `DerivedDataStager` — driven by the identity record the service persisted, over a disposable temporary
/// DerivedData root and a fake Trash. The real DerivedData folder and the real Trash are never touched.
final class CleanupRecoveryPathTests: XCTestCase {
    static let dd = "App-abcdefghijklmnopqrstuvwxyzab"
    let fm = FileManager.default
    var base: String!
    var root: String { base + "/DerivedData" }
    var staging: String { root + "/" + DerivedDataStager.stagingName }
    var trash: String { base + "/FakeTrash" }
    var coordination: CleanupExecutorTests.MockCoordination!

    override func setUpWithError() throws {
        let t = fm.temporaryDirectory.appendingPathComponent("m7b2-recovery-\(UUID().uuidString)")
        try fm.createDirectory(at: t, withIntermediateDirectories: true)
        let r = try XCTUnwrap(realpath(t.path, nil))
        base = String(cString: r)
        free(r)
        try fm.createDirectory(atPath: root + "/" + Self.dd + "/Build", withIntermediateDirectories: true)
        try fm.createDirectory(atPath: trash, withIntermediateDirectories: true)
        coordination = CleanupExecutorTests.MockCoordination()
    }

    override func tearDownWithError() throws {
        if let base, base.contains("/m7b2-recovery-") { try? fm.removeItem(atPath: base) }
    }

    func identity(_ path: String) throws -> FileIdentity {
        var st = stat()
        guard lstat(path, &st) == 0 else { throw CocoaError(.fileNoSuchFile) }
        return FileIdentity(device: UInt64(bitPattern: Int64(st.st_dev)), inode: UInt64(st.st_ino))
    }

    /// The record `cleanup.begin` persisted for the approved directory.
    func record() throws -> CleanupIdentityRecord {
        let r = try identity(root)
        let o = try identity(root + "/" + Self.dd)
        return CleanupIdentityRecord(rootDevice: r.device, rootInode: r.inode, targetDevice: o.device, targetInode: o.inode)
    }

    var system: LiveCleanupSystem {
        let dir = trash
        return LiveCleanupSystem(derivedDataRoot: root, deliver: { _ in throw CocoaError(.featureUnsupported) },
                                 locate: { DerivedDataStager.lookup(in: dir, $0, limit: 100) })
    }

    func stage(_ token: String) throws {
        if !fm.fileExists(atPath: staging) {
            try fm.createDirectory(atPath: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        }
        try fm.moveItem(atPath: root + "/" + Self.dd, toPath: staging + "/" + token)
    }

    func run(_ op: CleanupReservation) async -> CleanupReconciler.Summary? {
        coordination.stored = [op]
        return await CleanupReconciler.run(system: system, coordination: coordination, pending: []).0
    }

    func exists(_ p: String) -> Bool { var st = stat(); return lstat(p, &st) == 0 }

    /// Interrupted after staging (crash, lost response): the verified object is put back; the hold is released.
    func testInterruptedOperationIsRestoredFromThePersistedIdentity() async throws {
        let rec = try record()
        try stage("clr_1")
        let s = await run(CleanupExecutorTests.op("clr_1", .derivedData, Self.dd, identity: rec))
        XCTAssertEqual(s?.resolved, 1)
        XCTAssertEqual(coordination.reconciled.map(\.1), [.notApplied])
        XCTAssertTrue(exists(root + "/" + Self.dd + "/Build"))
        XCTAssertEqual(try identity(root + "/" + Self.dd).inode, rec.targetInode)
    }

    /// The same object in the Trash is the only evidence of completion.
    func testCompletionNeedsTheObjectInTheTrash() async throws {
        let rec = try record()
        try fm.moveItem(atPath: root + "/" + Self.dd, toPath: base + "/elsewhere")
        var s = await run(CleanupExecutorTests.op("clr_2", .derivedData, Self.dd, identity: rec))
        XCTAssertEqual(s?.attention, ["clr_2": "object_not_found"], "absent paths alone are not completion")
        XCTAssertTrue(coordination.reconciled.isEmpty)
        try fm.moveItem(atPath: base + "/elsewhere", toPath: trash + "/App")
        s = await run(CleanupExecutorTests.op("clr_2", .derivedData, Self.dd, identity: rec))
        XCTAssertEqual(coordination.reconciled.map(\.1), [.completed])
        XCTAssertEqual(s?.resolved, 1)
    }

    /// A replaced root or a substituted staged object: nothing is moved, the hold stays, guidance is given.
    func testReplacedRootAndSubstitutedStagedObjectAreLeftUntouched() async throws {
        let rec = try record()
        try stage("clr_3")
        try fm.moveItem(atPath: root, toPath: base + "/OldRoot")
        try fm.createDirectory(atPath: root, withIntermediateDirectories: true)
        var s = await run(CleanupExecutorTests.op("clr_3", .derivedData, Self.dd, identity: rec))
        XCTAssertEqual(s?.attention, ["clr_3": "root_replaced"])
        XCTAssertTrue(exists(base + "/OldRoot/" + DerivedDataStager.stagingName + "/clr_3/Build"))

        try fm.removeItem(atPath: root)
        try fm.moveItem(atPath: base + "/OldRoot", toPath: root)
        try fm.moveItem(atPath: staging + "/clr_3", toPath: base + "/parked")
        try fm.createDirectory(atPath: staging + "/clr_3/Other", withIntermediateDirectories: true)
        s = await run(CleanupExecutorTests.op("clr_3", .derivedData, Self.dd, identity: rec))
        XCTAssertEqual(s?.attention, ["clr_3": "unexpected_staged_object"])
        XCTAssertTrue(exists(staging + "/clr_3/Other"))
        XCTAssertFalse(exists(root + "/" + Self.dd), "the unexpected object was not put in its place")
        XCTAssertTrue(coordination.reconciled.isEmpty)
    }

    /// A record without identity (schema v4 row) is never acted on automatically.
    func testMissingPersistedIdentityIsNeverActedOn() async throws {
        try stage("clr_4")
        let s = await run(CleanupExecutorTests.op("clr_4", .derivedData, Self.dd, identity: nil))
        XCTAssertEqual(s?.attention, ["clr_4": "identity_missing"])
        XCTAssertTrue(exists(staging + "/clr_4/Build"))
        XCTAssertTrue(coordination.reconciled.isEmpty)
    }
}
#endif
