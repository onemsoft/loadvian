#if LOADVIAN_CLEANUP_DEVELOPMENT
import Darwin
import Foundation
import SRMCore
@testable import StorageKit
import XCTest

/// M7-B.1 (H4): descriptor-based staging, exercised only inside disposable temporary directories. The
/// "Trash" here is another temporary directory; the real Trash is never touched.
final class DerivedDataStagingTests: XCTestCase {
    static let dd = "App-abcdefghijklmnopqrstuvwxyzab"
    var base: String!
    var root: String { base + "/DerivedData" }
    var trashDir: String { base + "/FakeTrash" }
    let fm = FileManager.default

    override func setUpWithError() throws {
        let t = fm.temporaryDirectory.appendingPathComponent("m7b1-staging-\(UUID().uuidString)")
        try fm.createDirectory(at: t, withIntermediateDirectories: true)
        let r = try XCTUnwrap(realpath(t.path, nil))
        base = String(cString: r)
        free(r)
        try fm.createDirectory(atPath: root + "/" + Self.dd + "/Build", withIntermediateDirectories: true)
        try fm.createDirectory(atPath: trashDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        // Disposable test directory only (created above under the temporary directory).
        if let base, base.hasPrefix(fm.temporaryDirectory.resolvingSymlinksInPath().path) || base.contains("/m7b1-staging-") {
            try? fm.removeItem(atPath: base)
        }
    }

    func identity(_ path: String) throws -> FileIdentity {
        var st = stat()
        guard lstat(path, &st) == 0 else { throw CocoaError(.fileNoSuchFile) }
        return FileIdentity(device: UInt64(bitPattern: Int64(st.st_dev)), inode: UInt64(st.st_ino))
    }

    func approved() throws -> CleanupIdentity {
        .directory(canonicalPath: root + "/" + Self.dd, identity: try identity(root + "/" + Self.dd), root: try identity(root))
    }

    func fakeTrash() -> @Sendable (String) throws -> String {
        let dir = trashDir
        return { path in
            let dest = dir + "/" + UUID().uuidString
            try FileManager.default.moveItem(atPath: path, toPath: dest)
            return dest
        }
    }

    /// The Trash lookup also only reads the disposable fake Trash.
    func stager(_ deliver: (@Sendable (String) throws -> String)? = nil) -> DerivedDataStager {
        let dir = trashDir
        return DerivedDataStager(rootPath: root, deliver: deliver ?? fakeTrash(),
                                 locate: { DerivedDataStager.lookup(in: dir, $0, limit: 100) })
    }

    func exists(_ p: String) -> Bool { var st = stat(); return lstat(p, &st) == 0 }
    func trashCount() -> Int { (try? fm.contentsOfDirectory(atPath: trashDir).count) ?? -1 }

    func testMovesExactlyTheApprovedObjectAndVerifiesTheTrashItem() throws {
        let a = try approved()
        guard case .trashed(let result) = stager().trash(directory: Self.dd, approved: a, token: "clr_1") else {
            return XCTFail("expected trashed")
        }
        XCTAssertFalse(exists(root + "/" + Self.dd))
        guard case .directory(_, let object, _) = a else { return XCTFail() }
        XCTAssertEqual(try identity(result), object, "the Trash item is the approved object")
        XCTAssertTrue(exists(result + "/Build"))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: root + "/" + DerivedDataStager.stagingName), [])
    }

    /// A directory substituted after the last observation (between the check and the move) is put back.
    func testDirectorySubstitutedAfterObservationIsPutBackNotTrashed() throws {
        let a = try approved()
        let dir = root + "/" + Self.dd
        let parked = base + "/parked"
        var s = stager()
        s.beforeStage = {
            let fm = FileManager.default
            try? fm.moveItem(atPath: dir, toPath: parked)
            try? fm.createDirectory(atPath: dir + "/Other", withIntermediateDirectories: true)
        }
        XCTAssertEqual(s.trash(directory: Self.dd, approved: a, token: "clr_1"), .restored("identity_changed"))
        XCTAssertTrue(exists(dir + "/Other"), "the substitute is back at its name")
        XCTAssertTrue(exists(parked + "/Build"), "the approved object was not touched")
        XCTAssertEqual(trashCount(), 0)
    }

    /// A symbolic link substituted at the name is moved as a link (never followed) and put back.
    func testSymlinkSubstitutionNeverFollowsAndIsPutBack() throws {
        let a = try approved()
        let dir = root + "/" + Self.dd
        let outside = base + "/outside"
        try fm.createDirectory(atPath: outside + "/keep", withIntermediateDirectories: true)
        var s = stager()
        s.beforeStage = {
            let fm = FileManager.default
            try? fm.moveItem(atPath: dir, toPath: dir + ".parked-not-a-project")
            try? fm.createSymbolicLink(atPath: dir, withDestinationPath: outside)
        }
        XCTAssertEqual(s.trash(directory: Self.dd, approved: a, token: "clr_1"), .restored("identity_changed"))
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: dir), outside)
        XCTAssertTrue(exists(outside + "/keep"), "the link target was never moved")
        XCTAssertEqual(trashCount(), 0)
    }

    /// If the name is taken again while a wrong object sits in staging, it is preserved there, never deleted.
    func testDisplacedObjectIsPreservedWhenItsNameIsTaken() throws {
        let a = try approved()
        let dir = root + "/" + Self.dd
        var s = stager()
        s.beforeStage = {
            let fm = FileManager.default
            try? fm.moveItem(atPath: dir, toPath: dir + ".parked-not-a-project")
            try? fm.createDirectory(atPath: dir + "/Substitute", withIntermediateDirectories: true)
        }
        s.afterStage = {
            let fm = FileManager.default
            try? fm.createDirectory(atPath: dir + "/Recreated", withIntermediateDirectories: true)
        }
        let staged = root + "/" + DerivedDataStager.stagingName + "/clr_1"
        XCTAssertEqual(s.trash(directory: Self.dd, approved: a, token: "clr_1"), .preserved("identity_changed", location: staged))
        XCTAssertTrue(exists(staged + "/Substitute"), "kept in staging")
        XCTAssertTrue(exists(dir + "/Recreated"), "the new object at the name is untouched")
        XCTAssertEqual(trashCount(), 0)
        // M7-B.2: recovery acts only on the approved object. The substituted staged object is not it: never put
        // back, also not once the name is free; the hold stays.
        guard case .directory(_, let object, let rootID) = a else { return XCTFail() }
        XCTAssertEqual(stager().reconcile(directory: Self.dd, approved: object, root: rootID, token: "clr_1"),
                       .unknown("unexpected_staged_object"))
        try fm.moveItem(atPath: dir, toPath: base + "/user-moved")
        XCTAssertEqual(stager().reconcile(directory: Self.dd, approved: object, root: rootID, token: "clr_1"),
                       .unknown("unexpected_staged_object"))
        XCTAssertTrue(exists(staged + "/Substitute"), "left untouched")
        XCTAssertFalse(exists(dir))
    }

    /// Ancestor substitution: a different directory object at the root path is refused before anything moves.
    func testRootSubstitutionAndSymlinkedAncestorsAreRefused() throws {
        let a = try approved()
        try fm.moveItem(atPath: root, toPath: base + "/OriginalRoot")
        try fm.createDirectory(atPath: root + "/" + Self.dd, withIntermediateDirectories: true)
        XCTAssertEqual(stager().trash(directory: Self.dd, approved: a, token: "clr_1"), .refused("root_changed"))
        XCTAssertTrue(exists(base + "/OriginalRoot/" + Self.dd + "/Build"))

        try fm.removeItem(atPath: root)
        try fm.createSymbolicLink(atPath: root, withDestinationPath: base + "/OriginalRoot")
        XCTAssertEqual(stager().trash(directory: Self.dd, approved: a, token: "clr_2"), .refused("root_unavailable"),
                       "O_NOFOLLOW_ANY: no symbolic link in any component")
        XCTAssertEqual(trashCount(), 0)
    }

    func testStagingConflictsNeverOverwriteAndUnsafeStagingIsRefused() throws {
        let a = try approved()
        let staging = root + "/" + DerivedDataStager.stagingName
        try fm.createDirectory(atPath: staging + "/clr_1/existing", withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: staging)
        XCTAssertEqual(stager().trash(directory: Self.dd, approved: a, token: "clr_1"), .refused("staging_conflict"))
        XCTAssertTrue(exists(staging + "/clr_1/existing"))
        XCTAssertTrue(exists(root + "/" + Self.dd + "/Build"))
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: staging)
        XCTAssertEqual(stager().trash(directory: Self.dd, approved: a, token: "clr_2"), .refused("staging_unsafe"))
        XCTAssertEqual(stager().trash(directory: "../escape", approved: a, token: "clr_3"), .refused("invalid_name"))
        XCTAssertEqual(stager().trash(directory: Self.dd, approved: a, token: "../x"), .refused("invalid_name"))
    }

    func testTrashFailureRestoresAndUnverifiedTrashResultIsUncertain() throws {
        let a = try approved()
        let failing: @Sendable (String) throws -> String = { _ in throw CocoaError(.fileWriteNoPermission) }
        XCTAssertEqual(stager(failing).trash(directory: Self.dd, approved: a, token: "clr_1"), .restored("trash_failed"))
        XCTAssertTrue(exists(root + "/" + Self.dd + "/Build"))

        // A "Trash" that reports some other object (e.g. a copy) is not accepted as success.
        let dir = trashDir
        let copying: @Sendable (String) throws -> String = { _ in
            let dest = dir + "/copy"
            try FileManager.default.createDirectory(atPath: dest, withIntermediateDirectories: true)
            return dest
        }
        XCTAssertEqual(stager(copying).trash(directory: Self.dd, approved: a, token: "clr_2"),
                       .uncertain("trash_identity_unverified"))
        XCTAssertTrue(exists(root + "/" + DerivedDataStager.stagingName + "/clr_2/Build"), "nothing deleted")
    }

    /// Crash recovery: a staged object is put back if its name is free; otherwise state is reported.
    func testReconcileAfterInterruption() throws {
        let a = try approved()
        guard case .directory(_, let object, let rootID) = a else { return XCTFail() }
        XCTAssertEqual(stager().reconcile(directory: Self.dd, approved: object, root: rootID, token: "clr_9"), .notApplied)
        let staging = root + "/" + DerivedDataStager.stagingName
        try fm.createDirectory(atPath: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try fm.moveItem(atPath: root + "/" + Self.dd, toPath: staging + "/clr_9") // interrupted after staging
        XCTAssertEqual(stager().reconcile(directory: Self.dd, approved: object, root: rootID, token: "clr_9"), .restored)
        XCTAssertEqual(try identity(root + "/" + Self.dd), object)
        // M7-B.2: absent from its location and staging is not "completed" without evidence.
        try fm.moveItem(atPath: root + "/" + Self.dd, toPath: base + "/elsewhere")
        XCTAssertEqual(stager().reconcile(directory: Self.dd, approved: object, root: rootID, token: "clr_9"),
                       .unknown("object_not_found"))
        try fm.moveItem(atPath: base + "/elsewhere", toPath: trashDir + "/gone")
        XCTAssertEqual(stager().reconcile(directory: Self.dd, approved: object, root: rootID, token: "clr_9"), .completed,
                       "the same object found in the Trash")
        let unreadable = DerivedDataStager(rootPath: root, deliver: fakeTrash(), locate: { _ in .unknown })
        XCTAssertEqual(unreadable.reconcile(directory: Self.dd, approved: object, root: rootID, token: "clr_9"),
                       .unknown("trash_unreadable"))
    }

    /// M7-B.2: a root replaced since the operation started is detected; nothing in either root is touched.
    func testReconcileDetectsAReplacedRoot() throws {
        let a = try approved()
        guard case .directory(_, let object, let rootID) = a else { return XCTFail() }
        let staging = root + "/" + DerivedDataStager.stagingName
        try fm.createDirectory(atPath: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try fm.moveItem(atPath: root + "/" + Self.dd, toPath: staging + "/clr_7")
        try fm.moveItem(atPath: root, toPath: base + "/OldRoot")
        try fm.createDirectory(atPath: root, withIntermediateDirectories: true)
        XCTAssertEqual(stager().reconcile(directory: Self.dd, approved: object, root: rootID, token: "clr_7"),
                       .unknown("root_replaced"))
        XCTAssertTrue(exists(base + "/OldRoot/" + DerivedDataStager.stagingName + "/clr_7/Build"), "preserved where it is")
        XCTAssertFalse(exists(root + "/" + Self.dd))
    }
}
#endif
