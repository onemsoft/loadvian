import Darwin
import SRMCore
@testable import StorageKit
import XCTest

/// M21-B: the map counts every place once, names what it did not read and never turns a part into a total.
final class StorageMapTests: XCTestCase {
    var home = ""

    override func setUpWithError() throws {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("map-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        let r = try XCTUnwrap(realpath(d.path, nil))
        home = String(cString: r)
        free(r)
    }

    override func tearDown() {
        _ = chmod(home + "/closed", 0o700)
        try? FileManager.default.removeItem(atPath: home)
    }

    func write(_ path: String, _ bytes: Int) throws {
        let u = URL(fileURLWithPath: home + "/" + path)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((0..<bytes).map { UInt8(truncatingIfNeeded: $0 &* 31) }).write(to: u)
    }

    func place(_ p: String, _ g: StorageMapGroup = .caches) -> StorageMapPlace { .init(id: p, group: g, name: p, path: home + "/" + p, location: "~/" + p) }

    func run(_ places: [StorageMapPlace], pressure: MemoryPressureState = .normal, container: APFSContainer? = nil, runtimes: [RuntimeImage]? = nil, cancelled: Bool = false) -> Result<StorageMap, DiagnosticError> {
        StorageMapScanner(home: home, places: places, pressure: { pressure }, admission: ScanAdmission(lockDirectory: nil))
            .run(container: container, runtimes: runtimes, freeBytes: 100, availableBytes: 140, now: Date(), isCancelled: { cancelled })
    }

    func testANestedPlaceIsCountedOnceAndOnItsOwn() throws {
        try write("all/a", 40_000)
        try write("all/inner/b", 80_000)
        let whole = try run([place("all")]).get()
        let split = try run([place("all"), place("all/inner")]).get()
        XCTAssertTrue(split.isComplete)
        XCTAssertEqual(split.allocatedBytes, whole.allocatedBytes)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(split.areas[1].logicalBytes), 80_000)
        XCTAssertLessThan(try XCTUnwrap(split.areas[0].logicalBytes), 80_000)
        XCTAssertEqual(split.purgeableBytes, 40)
    }

    func testHardLinksCountOnceAcrossPlacesAndClonesShowAsShared() throws {
        try write("one/a", 200_000)
        try FileManager.default.createDirectory(atPath: home + "/two", withIntermediateDirectories: true)
        XCTAssertEqual(link(home + "/one/a", home + "/two/a"), 0)
        let linked = try run([place("one"), place("two")]).get()
        XCTAssertLessThan(try XCTUnwrap(linked.areas[1].allocatedBytes), 200_000)
        XCTAssertNil(linked.areas[0].privateBytes, "a second name elsewhere: what is its own is not known")

        try write("three/a", 200_000)
        guard clonefile(home + "/three/a", home + "/three/b", 0) == 0 else { throw XCTSkip("no clones on this volume") }
        let cloned = try run([place("three")]).get().areas[0]
        XCTAssertLessThan(try XCTUnwrap(cloned.privateBytes), try XCTUnwrap(cloned.allocatedBytes))
    }

    func testWhatCannotBeReadIsNamedAndNeverZero() throws {
        try write("closed/a", 10)
        try write("open/a", 10)
        XCTAssertEqual(chmod(home + "/closed", 0), 0)
        try write("Documents/a", 10)
        try write("Projects/a", 10)
        let m = try run([place("closed"), place("open")]).get()
        XCTAssertEqual(m.areas[0].state, .noAccess)
        XCTAssertNil(m.areas[0].allocatedBytes)
        XCTAssertFalse(m.isComplete)
        // Review finding F-5: a sum with a gap is a lower bound, and so is every sum above it.
        XCTAssertTrue(m.isLowerBound(.caches))
        XCTAssertTrue(m.isLowerBound)
        XCTAssertFalse(m.isLowerBound(.simulators))
        XCTAssertFalse(try run([place("open")]).get().isLowerBound, "places that were never meant to be read are their own rows")
        let unread = m.areas.filter { $0.state == .notRead }
        XCTAssertEqual(Set(unread.map(\.name)).intersection(["Documents", "Projects"]), ["Documents", "Projects"])
        XCTAssertTrue(unread.allSatisfy { $0.allocatedBytes == nil })
    }

    func testAStoppedScanSaysSoAndPressureRefuses() throws {
        try write("a/a", 10)
        let m = try run([place("a")], cancelled: true).get()
        XCTAssertEqual(m.stop, .cancelled)
        XCTAssertTrue(m.isLowerBound(.caches))
        XCTAssertFalse(m.isComplete)
        guard case .failure = run([place("a")], pressure: .warning) else { return XCTFail("a scan at raised memory pressure") }
    }

    func testAPFSListingAndWhatIsNotExplained() throws {
        func volume(_ id: String, _ role: String, _ used: Int) -> [String: Any] { ["DeviceIdentifier": id, "Name": id, "Roles": [role], "CapacityInUse": used] }
        func plist(_ c: [[String: Any]]) throws -> Data { try PropertyListSerialization.data(fromPropertyList: ["Containers": c], format: .xml, options: 0) }
        let main: [String: Any] = ["CapacityCeiling": 1_000_000_000, "CapacityFree": 400_000_000, "Volumes": [volume("d3s1", "System", 1), volume("d3s5", "Data", 500_000_000)]]
        let other: [String: Any] = ["CapacityCeiling": 10, "CapacityFree": 1, "Volumes": [volume("d5s1", "", 9)]]
        let c = try XCTUnwrap(APFSContainer.parse(plist([other, main])))
        XCTAssertEqual(c.data?.usedBytes, 500_000_000)
        XCTAssertNil(APFSContainer.parse(try plist([main, main])), "two disks with a Data volume: not clear which one")
        XCTAssertNil(APFSContainer.parse(Data("x".utf8)))

        try write("a/a", 100_000)
        let image = RuntimeImage(imageID: "I", runtimeIdentifier: "x.iOS-26-5", version: nil, build: "B", platformIdentifier: nil, state: nil, kind: nil,
                                 reportedBytes: .valid(200_000_000, unit: "bytes", source: "t"), deletable: true, mounted: false, lastUsedAt: nil)
        let m = try run([place("a")], container: c, runtimes: [image]).get()
        let rest = try XCTUnwrap(m.elsewhere)
        XCTAssertEqual(rest.lowerBound, 500_000_000 - m.allocatedBytes)
        XCTAssertGreaterThanOrEqual(m.allocatedBytes, 200_100_000)
        XCTAssertNil(try run([place("a")]).get().elsewhere, "without the volume nothing is claimed")
    }

    func testTheFixedPlacesNeverIncludeAGuardedOne() {
        let looked = Set(StorageMapPlaces.home.map(\.2))
        for (_, p) in StorageMapPlaces.closed {
            XCTAssertFalse(looked.contains(p), p)
            XCTAssertFalse(looked.contains { $0.hasPrefix(p + "/") }, p)
        }
    }
}
