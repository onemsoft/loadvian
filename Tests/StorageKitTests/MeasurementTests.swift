import Darwin
import Foundation
import SRMCore
@testable import StorageKit
import XCTest

final class MeasurementTests: XCTestCase {
    var tree: FixtureTree!

    override func setUpWithError() throws { tree = try FixtureTree() }
    override func tearDown() { tree.cleanup() }

    func testEmptyDirectory() throws {
        let r = scanOnce(tree.root)
        XCTAssertTrue(r.isComplete)
        XCTAssertNil(r.rootError)
        XCTAssertEqual(r.total.stats.files, 0)
        XCTAssertEqual(r.total.logicalBytes, 0)
        let m = StorageInventoryBuilder.measurement(r.total, completeness: StorageInventoryBuilder.rootCompleteness(r),
                                                    privateMeasured: true)
        XCTAssertEqual(m.logicalBytes.value, 0, "a measured zero is a real zero")
        XCTAssertEqual(m.completeness.status, .complete)
    }

    func testNormalAndNestedFilesGroupedByFirstComponent() throws {
        try tree.file("a/one.bin", bytes: 1_000)
        try tree.file("a/deep/two.bin", bytes: 5_000)
        try tree.file("b/three.bin", bytes: 7_000)
        try tree.file("top.bin", bytes: 10)
        let r = scanOnce(tree.root, groupDepth: 1)
        XCTAssertTrue(r.isComplete)
        XCTAssertEqual(r.groups["a"]?.logicalBytes, 6_000)
        XCTAssertEqual(r.groups["b"]?.logicalBytes, 7_000)
        XCTAssertEqual(r.groups[""]?.logicalBytes, 10)
        XCTAssertEqual(r.total.stats.files, 4)
        XCTAssertEqual(r.total.logicalBytes, 13_010)
        XCTAssertGreaterThanOrEqual(r.total.allocatedBytes, r.total.logicalBytes - 10, "blocks cover written data")
    }

    func testLogicalAndAllocatedDifferForSmallFiles() throws {
        try tree.file("small.txt", bytes: 1)
        let r = scanOnce(tree.root, groupDepth: 0)
        XCTAssertEqual(r.total.logicalBytes, 1)
        XCTAssertNotEqual(r.total.allocatedBytes, r.total.logicalBytes, "allocation is block-granular")
    }

    func testSparseFileCountsLogicalLengthButFewBlocks() throws {
        let p = tree.path("sparse.img")
        let fd = open(p, O_CREAT | O_WRONLY, 0o644)
        XCTAssertGreaterThanOrEqual(fd, 0)
        XCTAssertEqual(ftruncate(fd, 200 * 1_048_576), 0)
        close(fd)
        let r = scanOnce(tree.root, groupDepth: 0)
        XCTAssertEqual(r.total.logicalBytes, 200 * 1_048_576)
        XCTAssertLessThan(r.total.allocatedBytes, 1_048_576)
        XCTAssertEqual(r.total.stats.sparseFiles, 1)
    }

    func testHardLinksCountedOnceAndPrivateSizeUnknown() throws {
        try tree.file("data/original.bin", bytes: 10_000)
        try tree.hardlink("data/link1.bin", to: "data/original.bin")
        try tree.hardlink("data/link2.bin", to: "data/original.bin")
        let r = scanOnce(tree.root, groupDepth: 0)
        XCTAssertEqual(r.total.stats.files, 1)
        XCTAssertEqual(r.total.stats.hardLinkedFiles, 1)
        XCTAssertEqual(r.total.stats.duplicateHardLinks, 2)
        XCTAssertEqual(r.total.logicalBytes, 10_000)
        let m = StorageInventoryBuilder.measurement(r.total, completeness: .init(status: .complete), privateMeasured: true)
        XCTAssertNil(m.privateBytes.value, "private size of hard-linked files is not attributable")
        XCTAssertTrue(m.reclaimable.caveats.contains(.hardLinksMayRetainBlocks))
    }

    func testSymbolicLinksAreNeverFollowed() throws {
        let outside = try FixtureTree("outside")
        defer { outside.cleanup() }
        try outside.file("big.bin", bytes: 3_000_000)
        try tree.file("inside.bin", bytes: 100)
        try tree.symlink("escape", to: outside.root)
        try tree.symlink("escape-file", to: outside.path("big.bin"))
        let r = scanOnce(tree.root, groupDepth: 0)
        XCTAssertEqual(r.total.stats.symlinks, 2)
        XCTAssertEqual(r.total.stats.files, 1)
        XCTAssertLessThan(r.total.logicalBytes, 3_000_000, "symlink targets outside the root are not counted")
    }

    func testSymlinkLoopTerminates() throws {
        try tree.symlink("a", to: "b")
        try tree.symlink("b", to: "a")
        try tree.dir("d")
        try tree.symlink("d/self", to: "..")
        let r = scanOnce(tree.root)
        XCTAssertTrue(r.isComplete)
        XCTAssertEqual(r.total.stats.symlinks, 3)
    }

    func testPermissionFailureMakesScanPartial() throws {
        try tree.file("locked/secret.bin", bytes: 100)
        XCTAssertEqual(chmod(tree.path("locked"), 0o000), 0)
        let r = scanOnce(tree.root)
        XCTAssertFalse(r.isComplete)
        XCTAssertTrue(r.incompleteReasons.contains("permission_denied"))
        let m = StorageInventoryBuilder.measurement(r.groups["locked"]!, completeness: StorageInventoryBuilder.rootCompleteness(r),
                                                    privateMeasured: true)
        XCTAssertEqual(m.completeness.status, .partial)
        XCTAssertNil(m.allocatedBytes.value, "a partial size is never reported as the total")
        XCTAssertEqual(m.reclaimable.validity, .unavailable)
    }

    func testDisappearingFilesAreDetected() throws {
        for i in 0..<60 { try tree.file(String(format: "f%02d", i), bytes: 10) }
        // Call 1 is the scanner's pre-open stop check; call 2 is the first check during traversal,
        // after readdir has buffered the directory, so the remaining entries vanish mid-scan.
        let calls = Box(0)
        let r = scanOnce(tree.root, groupDepth: 0, budget: ScanBudget(checkInterval: 1)) {
            calls.value += 1
            if calls.value == 2 {
                // Test-owned fixture files only.
                for i in 10..<60 { unlink(self.tree.path(String(format: "f%02d", i))) }
            }
            return nil
        }
        XCTAssertGreaterThan(r.total.stats.vanishedEntries, 0)
        XCTAssertTrue(r.incompleteReasons.contains("vanished"))
    }

    func testEntryBudgetStopsWithPartialResult() throws {
        for i in 0..<100 { try tree.file("d/f\(i)", bytes: 1) }
        let r = scanOnce(tree.root, budget: ScanBudget(maxEntries: 10))
        XCTAssertEqual(r.stopReason, .entryBudget)
        XCTAssertFalse(r.isComplete)
        let m = StorageInventoryBuilder.measurement(r.total, completeness: StorageInventoryBuilder.rootCompleteness(r),
                                                    privateMeasured: true)
        XCTAssertNil(m.logicalBytes.value)
        XCTAssertEqual(m.completeness.reasons, ["entry_budget"])
    }

    func testNumericOverflowSaturatesAndInvalidates() {
        var t = GroupTally()
        t.addAllocated(UInt64.max - 10)
        t.addAllocated(100)
        XCTAssertTrue(t.overflow)
        XCTAssertEqual(t.allocatedBytes, UInt64.max)
        let m = StorageInventoryBuilder.measurement(t, completeness: .init(status: .complete), privateMeasured: true)
        XCTAssertNil(m.allocatedBytes.value)
        XCTAssertEqual(m.completeness.status, .partial)
        XCTAssertEqual(StorageInventoryBuilder.saturatingSum([UInt64.max, 1]), UInt64.max)
    }

    func testReclaimableIsUnknownWhenIncompleteAndARangeWhenComplete() {
        var t = GroupTally()
        t.addLogical(10_000)
        t.addAllocated(12_288)
        t.addPrivate(4_096)
        t.stats.files = 1
        let complete = StorageInventoryBuilder.measurement(t, completeness: .init(status: .complete), privateMeasured: true)
        // R-015: private size stays a separate observation and is never claimed as a minimum.
        XCTAssertEqual(complete.privateBytes.value, 4_096)
        XCTAssertNil(complete.reclaimable.lowerBytes)
        XCTAssertEqual(complete.reclaimable.upperBytes, 12_288)
        XCTAssertEqual(complete.reclaimable.basis, .allocatedUpperBound)
        XCTAssertTrue(complete.reclaimable.caveats.contains(.lowerBoundNotEstablished))
        XCTAssertTrue(complete.reclaimable.caveats.contains(.snapshotsMayRetainBlocks))
        XCTAssertEqual(complete.observedFreeDelta.validity, .unsupported, "no cleanup ran: no observed delta")
        let partial = StorageInventoryBuilder.measurement(t, completeness: .init(status: .partial, reasons: ["cancelled"]),
                                                          privateMeasured: true)
        XCTAssertNil(partial.reclaimable.upperBytes)
        XCTAssertNil(partial.reclaimable.lowerBytes)
        let missing = StorageMeasurement.notMeasured("x")
        XCTAssertEqual(missing.allocatedBytes.validity, .skipped)
        XCTAssertNil(missing.allocatedBytes.value, "not measured is never zero")
    }

    func testAPFSClonesSharePrivateBlocks() throws {
        try tree.file("orig.bin", bytes: 1_048_576, random: true)
        guard copyfile(tree.path("orig.bin"), tree.path("clone.bin"), nil, copyfile_flags_t(COPYFILE_CLONE_FORCE)) == 0 else {
            throw XCTSkip("volume does not support clones")
        }
        let r = scanOnce(tree.root, groupDepth: 0)
        let m = StorageInventoryBuilder.measurement(r.total, completeness: StorageInventoryBuilder.rootCompleteness(r),
                                                    privateMeasured: true)
        guard let priv = m.privateBytes.value, let alloc = m.allocatedBytes.value else {
            throw XCTSkip("private size not supported on this volume")
        }
        XCTAssertGreaterThanOrEqual(alloc, 2 * 1_048_576, "allocated counts each clone fully")
        XCTAssertLessThan(priv, 1_048_576, "cloned blocks are not private to either file")
    }

    func testRootValidation() throws {
        XCTAssertEqual(scanOnce("relative/path").rootError, "root_not_absolute")
        XCTAssertEqual(scanOnce(tree.root + "/../x").rootError, "root_not_canonical")
        try tree.dir("real")
        try tree.symlink("alias", to: tree.path("real"))
        XCTAssertNotNil(scanOnce(tree.path("alias")).rootError, "a root reached through a symlink is rejected")
        XCTAssertEqual(scanOnce(tree.path("missing")).rootError, "not_found")
    }

    func testTraversalCannotLeaveRootThroughDotDotNames() throws {
        // Directory entries are names, never paths: `..` is skipped and nothing above the root is visited.
        let outside = try FixtureTree("parent")
        defer { outside.cleanup() }
        try outside.file("sibling.bin", bytes: 50_000)
        try tree.file("x.bin", bytes: 1)
        let r = scanOnce(tree.root, groupDepth: 0)
        XCTAssertEqual(r.total.logicalBytes, 1)
    }

    func testDirectoryReplacedBySymlinkBeforeStatIsNotFollowed() throws {
        let outside = try FixtureTree("target")
        defer { outside.cleanup() }
        try outside.file("payload.bin", bytes: 2_000_000)
        try tree.file("victim/a.bin", bytes: 10)
        let swapped = Box(false)
        let r = scanOnce(tree.root, budget: ScanBudget(checkInterval: 1)) {
            if !swapped.value {
                swapped.value = true
                try? FileManager.default.removeItem(atPath: self.tree.path("victim"))
                try? self.tree.symlink("victim", to: outside.root)
            }
            return nil
        }
        XCTAssertLessThan(r.total.logicalBytes, 2_000_000)
        XCTAssertEqual(r.total.stats.symlinks, 1)
    }

    func testMountBoundariesAreNotCrossed() throws {
        // /System/Volumes holds separate APFS volumes; only their directory entries are stat'ed.
        guard FileManager.default.fileExists(atPath: "/System/Volumes") else { throw XCTSkip("no /System/Volumes") }
        let r = scanOnce("/System/Volumes", groupDepth: 0, budget: ScanBudget(maxEntries: 200, maxDepth: 2,
                                                                              measurePrivateSize: false))
        XCTAssertGreaterThan(r.total.stats.skippedMountPoints, 0)
        XCTAssertTrue(r.incompleteReasons.contains("mount_boundary"))
    }

    func testGroupLimitAndHardLinkTableAndDepthLimitAreBounded() throws {
        for i in 0..<5 { try tree.file("g\(i)/f", bytes: 1) }
        let groups = scanOnce(tree.root, budget: ScanBudget(maxGroups: 2))
        XCTAssertLessThanOrEqual(groups.groups.count, 3)
        XCTAssertNotNil(groups.groups[TreeScanResult.otherGroupKey()])
        XCTAssertTrue(groups.incompleteReasons.contains("group_limit"))

        try tree.file("h/a", bytes: 1)
        try tree.hardlink("h/b", to: "h/a")
        let links = scanOnce(tree.root, budget: ScanBudget(maxHardLinkIdentities: 0))
        XCTAssertEqual(links.hardLinkIdentitiesRetained, 0)
        XCTAssertTrue(links.incompleteReasons.contains("hardlink_table_full"))

        try tree.file("n/1/2/3/4/5/deep.bin", bytes: 1)
        let depth = scanOnce(tree.root, budget: ScanBudget(maxDepth: 3))
        XCTAssertGreaterThan(depth.total.stats.skippedDepth, 0)
        XCTAssertLessThanOrEqual(depth.peakOpenDirectories, 3)
        XCTAssertTrue(depth.incompleteReasons.contains("depth_limit"))
    }

    func testDuplicateFilesystemIdentitiesAcrossGroupsCountOnce() throws {
        try tree.file("one/a.bin", bytes: 4_000)
        try tree.dir("two")
        try tree.hardlink("two/a-link.bin", to: "one/a.bin")
        let r = scanOnce(tree.root)
        XCTAssertEqual(r.total.logicalBytes, 4_000)
        XCTAssertEqual(r.total.stats.duplicateHardLinks, 1)
    }
}
