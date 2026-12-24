import Darwin
import Foundation
@testable import StorageKit
import XCTest

/// M19: what discovery finds in synthetic folders, and what it must never suggest.
final class DiscoveryTests: XCTestCase {
    let fm = FileManager.default
    var home = ""
    var root: String { home + "/work" }
    let now = Date()

    override func setUpWithError() throws {
        let r = realpath(NSTemporaryDirectory(), nil)!
        home = String(cString: r) + "/m19d-\(UUID().uuidString.prefix(8))"
        free(r)
        try fm.createDirectory(atPath: root, withIntermediateDirectories: true)
    }

    override func tearDown() {
        guard home.contains("/m19d-") else { return }
        try? fm.removeItem(atPath: home)
    }

    @discardableResult
    func write(_ path: String, _ data: Data = Data("x".utf8), days: Double = 100) throws -> String {
        let p = root + "/" + path
        try fm.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try data.write(to: URL(fileURLWithPath: p))
        try touch(p, days: days)
        return p
    }

    func touch(_ p: String, days: Double) throws {
        let t = timeval(tv_sec: Int(now.addingTimeInterval(-days * 86_400).timeIntervalSince1970), tv_usec: 0)
        XCTAssertEqual(utimes(p, [t, t]), 0)
    }

    func index(_ paths: [String], version: UInt8 = 2) -> Data { Data("DIRC".utf8) + [0, 0, 0, version, 0, 0, 0, 1] + Data(paths.joined(separator: "\0").utf8) }

    func project(_ name: String, tracked: [String] = ["package.json"], version: UInt8 = 2, lock: Bool = true, git: Bool = true, days: Double = 100, depDays: Double = 90) throws {
        try write(name + "/package.json", days: days)
        try write(name + "/index.js", days: days)
        if lock { try write(name + "/package-lock.json", days: days) }
        try write(name + "/node_modules/a/index.js", Data(repeating: 1, count: 100_000), days: depDays)
        if git {
            try write(name + "/.git/HEAD", days: days)
            try write(name + "/.git/index", index(tracked, version: version), days: days)
        }
    }

    func look(_ o: DiscoveryOptions = .init(), opened: Date? = nil, openUse: @escaping @Sendable ([String]) -> Set<String>? = { _ in [] }) -> DiscoveryReport {
        Discovery(options: o, now: now, lastOpened: { _ in opened }, openUse: openUse).run([root], home: home)
    }

    func testDependencyFoldersNeedEveryProof() throws {
        try project("good")
        try project("nolock", lock: false)
        try project("tracked", tracked: ["node_modules/a/index.js"])
        try project("newindex", version: 4)
        try project("nogit", git: false)
        try project("active", days: 2)
        try project("ran", depDays: 3)
        try project("split")
        try write("split/.git/sharedindex.abc")
        try project("nested")
        try write("nested/node_modules/.git/HEAD")
        let r = look()
        let by = Dictionary(uniqueKeysWithValues: r.projects.map { (($0.path as NSString).lastPathComponent, $0) })
        func cls(_ n: String) -> DiscoveryClass? { by[n]?.dependencies.first?.assessment }
        XCTAssertEqual(cls("good"), .regenerable)
        XCTAssertEqual(cls("nolock"), .review)
        XCTAssertEqual(cls("tracked"), .protected)
        XCTAssertEqual(cls("newindex"), .unknown, "an index that cannot be read proves nothing")
        XCTAssertEqual(cls("ran"), .protected, "run every day without an edit")
        XCTAssertEqual(cls("split"), .unknown)
        XCTAssertEqual(cls("nested"), .unknown)
        XCTAssertEqual(cls("nogit"), .unknown, "one date alone is no proof")
        XCTAssertEqual(cls("active"), .protected)
        XCTAssertEqual(by["good"]?.dependencies.first?.files, 1)
        XCTAssertEqual(r.regenerableBytes, by["good"]?.dependencyBytes)
        XCTAssertTrue(r.isComplete)
    }

    func testARunningProgramMakesAProjectActive() throws {
        try project("p")
        let path = root + "/p"
        XCTAssertEqual(look { $0 == [path] ? [path] : [] }.projects.first?.use, .active)
        XCTAssertEqual(look { _ in nil }.projects.first?.dependencies.first?.assessment, .unknown)
        XCTAssertEqual(look().projects.first?.use, .inactive)
        // The real lookup, with a program that works in the folder.
        try project("q")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sleep")
        p.arguments = ["60"]
        p.currentDirectoryURL = URL(fileURLWithPath: path)
        try p.run()
        defer { p.terminate() }
        XCTAssertEqual(OpenHandleScanner.used([path, root + "/q"]), [path])
    }

    func testSharedStorageIsNoGain() throws {
        try project("p")
        let store = try write("store/a", Data(repeating: 3, count: 400_000))
        XCTAssertEqual(clonefile(store, root + "/p/node_modules/a/clone.js", 0), 0)
        try fm.linkItem(atPath: store, toPath: root + "/p/node_modules/a/hard.js")
        let d = try XCTUnwrap(look().projects.first?.dependencies.first)
        XCTAssertEqual([d.files, d.sharedFiles], [3, 2])
        XCTAssertLessThan(d.ownBytes, 200_000, "only the file of its own")
        XCTAssertGreaterThanOrEqual(d.ownBytes, 100_000)
        XCTAssertGreaterThan(d.allocatedBytes, 400_000)
    }

    func testAReadDateAloneNeverMeansUnused() throws {
        var o = DiscoveryOptions()
        o.largeFileBytes = 1_000
        let p = try write("old.bin", Data(repeating: 7, count: 2_000), days: 400)
        let read = timeval(tv_sec: Int(now.timeIntervalSince1970) - 300 * 86_400, tv_usec: 0), changed = timeval(tv_sec: Int(now.timeIntervalSince1970) - 400 * 86_400, tv_usec: 0)
        XCTAssertEqual(utimes(p, [read, changed]), 0)
        XCTAssertEqual(look(o).largeFiles.first?.assessment, .unknown)
    }

    func testNamesAloneAreNotEnough() throws {
        try write("shop/composer.json")
        try write("shop/vendor/customers.csv")
        try write("plain/node_modules/a.js")
        try write("shop/.env", Data("SECRET".utf8))
        let r = look()
        XCTAssertEqual(r.projects.map(\.dependencies.count), [0], "a vendor folder without Composer's files is the user's own")
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(r), as: UTF8.self).contains(".env"))
    }

    func testLargeFilesAreNeverJudgedByOneDate() throws {
        var o = DiscoveryOptions()
        o.largeFileBytes = 1_000
        let d = Data(repeating: 7, count: 2_000)
        for n in ["old.bin", "movie.mov", "dump.sql", "key.p12", "setup.dmg"] { try write(n, d, days: 400) }
        func cls(_ r: DiscoveryReport) -> [String: DiscoveryClass] {
            Dictionary(uniqueKeysWithValues: r.largeFiles.map { (($0.path as NSString).lastPathComponent, $0.assessment) })
        }
        let one = cls(look(o))
        XCTAssertEqual(one["old.bin"], .unknown)
        XCTAssertEqual(one["setup.dmg"], .review)
        XCTAssertEqual([one["movie.mov"], one["dump.sql"], one["key.p12"]], [.protected, .protected, .protected])
        XCTAssertEqual(cls(look(o, opened: now.addingTimeInterval(-300 * 86_400)))["old.bin"], .review, "two dates agree")
        XCTAssertEqual(cls(look(o, opened: now.addingTimeInterval(-86_400)))["old.bin"], .unknown)
        XCTAssertEqual(cls(look(o, opened: now.addingTimeInterval(-86_400)))["setup.dmg"], .unknown)
    }

    func testDuplicatesShareNoStorageAndAreReadOnlyWhenAsked() throws {
        var o = DiscoveryOptions()
        o.duplicateMinimumBytes = 1_000
        var a = Data(repeating: 1, count: 300_000)
        let p = try write("a.bin", a)
        try write("b.bin", a)
        XCTAssertEqual(clonefile(p, root + "/clone.bin", 0), 0)
        try fm.linkItem(atPath: p, toPath: root + "/hard.bin")
        // Same size and same ends, another middle.
        a[150_000] = 9
        try write("c.bin", a)
        XCTAssertNil(look(o).comparedFiles, "no contents without the user's request")
        o.findDuplicates = true
        let r = look(o)
        XCTAssertEqual(r.duplicates.count, 1)
        let g = try XCTUnwrap(r.duplicates.first)
        XCTAssertEqual(g.paths.count, 3, "\(g.paths)")
        XCTAssertFalse(g.paths.contains { $0.hasSuffix("c.bin") })
        XCTAssertGreaterThan(g.reclaimableUpperBytes, 0)
        XCTAssertLessThan(g.reclaimableUpperBytes, 2 * 300_000, "a clone and a hard link free nothing")
    }

    func testLimitsStopTheRunAndSaySo() throws {
        for i in 0..<20 { try write("f\(i)") }
        var o = DiscoveryOptions()
        o.maxEntries = 5
        XCTAssertEqual(look(o).stop, .entryBudget)
        XCTAssertFalse(look(o).isComplete)
    }

    func testLinksAreNotFollowedAndPrivateFoldersNotEntered() throws {
        try fm.createDirectory(atPath: home + "/other", withIntermediateDirectories: true)
        try Data(repeating: 1, count: 5_000).write(to: URL(fileURLWithPath: home + "/other/big.bin"))
        try fm.createSymbolicLink(atPath: root + "/link", withDestinationPath: home + "/other")
        try write(".claude/projects/big.bin", Data(repeating: 1, count: 5_000))
        try write("Fotos.photoslibrary/originals/big.bin", Data(repeating: 1, count: 5_000))
        var o = DiscoveryOptions()
        o.largeFileBytes = 1_000
        XCTAssertEqual(look(o).largeFiles, [])
    }

    func testOnlyOrdinaryFoldersCanBeAdded() throws {
        try fm.createDirectory(atPath: home + "/.ssh", withIntermediateDirectories: true)
        try fm.createDirectory(atPath: home + "/Library/Mail", withIntermediateDirectories: true)
        for (p, e) in [("/", DiscoveryFolder.Problem.tooBroad), (home, .tooBroad), ((home as NSString).deletingLastPathComponent, .tooBroad), ("/Users", .tooBroad),
                       ("/System/Library", .protected), ("/usr/bin", .protected), (home + "/.ssh", .protected), (home + "/Library/Mail", .protected), (home + "/none", .notAFolder)] {
            XCTAssertEqual(DiscoveryFolder.check(p, home: home), .failure(e), p)
        }
        try fm.createSymbolicLink(atPath: root + "/ssh", withDestinationPath: home + "/.ssh")
        XCTAssertEqual(DiscoveryFolder.check(root + "/ssh", home: home), .failure(.protected), "a link is judged by its target")
        XCTAssertEqual(DiscoveryFolder.check(root, home: home), .success(root))
        XCTAssertEqual(DiscoveryFolder.outermost(["/a/b/c", "/a/b", "/a/bc"]), ["/a/b", "/a/bc"])
    }

    func testBuildDataOfAMissingProject() throws {
        let dd = home + "/Library/Developer/Xcode/DerivedData/"
        func make(_ name: String, _ workspace: String) throws {
            try fm.createDirectory(atPath: dd + name, withIntermediateDirectories: true)
            try PropertyListSerialization.data(fromPropertyList: ["WorkspacePath": workspace], format: .xml, options: 0).write(to: URL(fileURLWithPath: dd + name + "/info.plist"))
        }
        let here = "Here-" + String(repeating: "a", count: 28), gone = "Gone-" + String(repeating: "b", count: 28), disk = "Disk-" + String(repeating: "c", count: 28)
        try make(here, root)
        try make(gone, root + "/none/App.xcodeproj")
        try make(disk, "/Volumes/not-there-m19/App.xcodeproj")
        let o = Discovery.orphans(resolver: StorageRootResolver(homeDirectory: home))
        XCTAssertEqual(o.map(\.directory), [disk, gone])
        XCTAssertEqual(o.map(\.assessment), [.unknown, .review])
    }

    func testGrowthKeepsNumbersOnlyAndIsBounded() {
        var g = StorageGrowth()
        let day = 86_400.0
        for i in 0..<70 { g.add(.init(at: Date(timeIntervalSince1970: Double(i) * day + 43_200), bytes: ["a": UInt64(i * 10), "b": 5])) }
        XCTAssertEqual(g.points.count, StorageGrowth.maxPoints)
        g.add(.init(at: g.points.last!.at.addingTimeInterval(60), bytes: ["a": 700, "new": 1]))
        XCTAssertEqual(g.points.count, StorageGrowth.maxPoints, "one point a day")
        let c = g.changes(days: 30)
        XCTAssertEqual(c.map(\.key), ["a"], "an area without an earlier value shows no change")
        XCTAssertEqual(c.first?.delta, 700 - 400)
    }
}
