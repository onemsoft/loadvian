@testable import AdvisorKit
import Foundation
@testable import StorageKit
import XCTest

/// M21-C: the plan never counts what is protected or not understood, and says so when a goal cannot be reached.
final class RecoveryPlannerTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let gb: UInt64 = 1_000_000_000

    func build(_ name: String, _ size: UInt64, use: ProjectUse = .unused, active: Bool = false) -> CleanupCandidate {
        CleanupCandidate(target: .buildProducts(directory: name), category: .derivedDataBuildProducts, label: name, location: "~/Library/Developer/Xcode/DerivedData/" + name,
                         cleanupClass: active ? .blockedByActiveWork : .potentiallyEligible, operation: .deleteBuildProducts, blockers: active ? [.recentActivity] : [], reasons: [], risk: .low,
                         allocatedBytes: size * gb, reclaimableUpperBytes: size * gb, recreationCosts: [.coldBuild], dataLoss: false, reversibility: .irreversible, measuredAt: now - 60, use: use, lastUsed: now - 90 * 86_400)
    }

    func area(_ location: String, _ group: StorageMapGroup, _ size: UInt64?, state: StorageMapState = .complete) -> StorageMapArea {
        StorageMapArea(id: "t:" + location, group: group, name: location, location: location, state: state, allocatedBytes: size.map { $0 * gb }, privateBytes: size.map { $0 * gb })
    }

    func plan(_ target: UInt64, builds: [CleanupCandidate] = [], areas: [StorageMapArea] = [], runtimes: [RuntimeAssessment] = []) -> RecoveryPlan {
        RecoveryPlanner.plan(targetBytes: target * gb, freeBytes: 100 * gb, review: CleanupReview(planID: "p", createdAt: now, candidates: builds),
                             map: StorageMap(collectedAt: now, seconds: 1, entries: 1, areas: areas), runtimes: runtimes, discovery: nil, now: now)
    }

    func testTheFourAnswers() {
        let own = [build("a", 5), build("b", 10)]
        let browser = [area("~/Library/Caches/Google", .browsers, 20)]
        XCTAssertEqual(plan(90, builds: own).status, .alreadyFree)
        XCTAssertTrue(plan(90, builds: own).candidates.allSatisfy { !$0.chosen })
        let small = plan(104, builds: own)
        XCTAssertEqual(small.status, .reachable)
        XCTAssertEqual(small.candidates.filter(\.chosen).map(\.name), ["a"], "no more than the goal needs")
        let both = plan(130, builds: own, areas: browser)
        XCTAssertEqual(both.status, .withManualSteps)
        XCTAssertEqual(both.executableUpperBytes, 15 * gb)
        XCTAssertEqual(both.manualUpperBytes, 20 * gb)
        let far = plan(200, builds: own, areas: browser)
        XCTAssertEqual(far.status, .notReachable)
        XCTAssertEqual(far.shortfallBytes, 65 * gb)
    }

    func testProtectedAndUnknownNeverCarryAGain() {
        let p = plan(500, builds: [build("busy", 50, active: true)], areas: [
            area("~/.claude", .ai, 80), area("~/Library/Developer/Xcode/Archives", .xcode, 30), area("~/Documents", .notRead, nil, state: .notRead),
            area("~/Library/Developer/CoreSimulator/Devices", .simulators, 40), area("/private/tmp", .temporary, 10, state: .partial),
        ])
        XCTAssertEqual(p.executableUpperBytes + p.manualUpperBytes, 0)
        XCTAssertEqual(p.shortfallBytes, 400 * gb)
        for c in p.candidates where c.kind == .protected || c.kind == .unknown { XCTAssertNil(c.recoverableUpperBytes, c.name) }
        func one(_ l: String) -> RecoveryCandidate? { p.candidates.first { $0.location == l } }
        XCTAssertEqual(one("~/.claude")?.kind, .protected)
        XCTAssertEqual(one("~/Library/Developer/Xcode/Archives")?.kind, .protected)
        XCTAssertEqual(one("~/Documents")?.kind, .unknown)
        XCTAssertEqual(one("~/Library/Developer/CoreSimulator/Devices")?.kind, .investigate)
        XCTAssertEqual(one("~/Library/Developer/CoreSimulator/Devices")?.losesData, true)
        XCTAssertEqual(one("/private/tmp")?.limits.contains(.partialMeasurement), true)
        XCTAssertEqual(p.candidates.first { $0.name == "busy" }?.kind, .protected)
    }

    func testAPlaceWithListedItemsIsNotCountedAgain() {
        let p = plan(300, builds: [build("a", 5)], areas: [area("~/Library/Developer/Xcode/DerivedData", .builds, 60)])
        XCTAssertEqual(p.candidates.count, 1)
    }

    func testRuntimesFollowTheirAssessment() {
        func runtime(_ u: RuntimeUse, _ b: [RuntimeBlocker]) -> RuntimeAssessment { .init(runtimeIdentifier: "x.iOS-1-\(u.rawValue)", image: nil, use: u, blockers: b, devices: [], reportedBytes: 8 * gb) }
        let p = plan(300, runtimes: [runtime(.unused, []), runtime(.inUse, [.deviceReference]), runtime(.protected, [.requiredByLoadvian]), runtime(.unknown, [.contradictory])])
        XCTAssertEqual(p.manualUpperBytes, 8 * gb, "only the unused one")
        XCTAssertEqual(p.candidates(.manual).first?.route, .xcodeComponents)
        XCTAssertEqual(p.candidates(.protected).count, 2)
        XCTAssertTrue(p.candidates.allSatisfy { !$0.needsApproval }, "nothing that Loadvian would do")
    }

    func testItemsThatOnlyTheUserMayChooseCanStillReachAGoalByHand() {
        let p = plan(110, builds: [build("recent", 20, use: .recent)])
        XCTAssertEqual(p.candidates.first?.kind, .executable)
        XCTAssertFalse(p.candidates[0].chosen, "used lately: never chosen for the user")
        XCTAssertEqual(p.executableUpperBytes, 0)
    }

    func dependency(_ path: String, _ size: UInt64) -> DependencyFolder {
        DependencyFolder(path: path, name: "x", allocatedBytes: size * gb, ownBytes: size * gb, sharedFiles: 0, files: 1, complete: true, assessment: .regenerable, reasons: [])
    }

    func testWhatHasAnEngineAndAnOpenGateIsExecutable() {
        var d = DiscoveryReport(folders: ["/p"], collectedAt: now)
        d.projects = [ProjectFinding(path: "/p/a", markers: [], use: .inactive, dependencies: [dependency("/p/a/.build", 7), dependency("/p/a/node_modules", 3)])]
        let r = RuntimeAssessment(runtimeIdentifier: "x.iOS-1", image: .init(imageID: "i", runtimeIdentifier: "x.iOS-1", build: "b"), use: .unused, blockers: [], devices: [], reportedBytes: 8 * gb)
        let p = RecoveryPlanner.plan(targetBytes: 109 * gb, freeBytes: 100 * gb, purgeableBytes: 50 * gb, review: nil, map: nil, runtimes: [r], discovery: d,
                                     removable: ["/p/a/.build/out"], runtimeRemoval: true, dated: true, now: now)
        XCTAssertEqual(p.status, .reachable)
        XCTAssertEqual(p.neededBytes, 9 * gb, "what macOS may free never counts")
        XCTAssertTrue(p.purgeableWouldDo)
        XCTAssertEqual(p.executableUpperBytes, 15 * gb)
        XCTAssertEqual(p.smartUpperBytes, 0)
        XCTAssertEqual(Set(p.candidates.filter(\.chosen).compactMap(\.route)), [.runtimeRemoval, .projectFolders])
        XCTAssertEqual(p.candidates(.manual).map(\.location), ["/p/a/node_modules"])
        XCTAssertTrue(p.candidates.allSatisfy { $0.limits.contains(.dated) })
    }

    func testTheSnapshotKeepsTheLastCompleteLookAndDropsWhatIsGone() throws {
        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path + "/snap-" + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: home) }
        try FileManager.default.createDirectory(atPath: home + "/p/node_modules", withIntermediateDirectories: true)
        let store = StorageSnapshotStore(home: home)
        XCTAssertNil(store.load(now: now))
        XCTAssertFalse(store.save(now: now))
        var d = DiscoveryReport(folders: [home + "/p"], collectedAt: now - 50)
        d.projects = [ProjectFinding(path: home + "/p", markers: [], use: .inactive, dependencies: [dependency(home + "/p/node_modules", 1), dependency(home + "/p/gone", 1)])]
        let full = StorageMap(collectedAt: now - 100, seconds: 1, entries: 1, areas: [])
        XCTAssertTrue(store.save(map: full, review: CleanupReview(planID: "p", createdAt: now - 10, candidates: [build("gone", 5)]), discovery: d, now: now))
        var early = StorageMap(collectedAt: now - 1, seconds: 1, entries: 1, areas: [])
        early.stop = .cancelled
        store.save(map: early, now: now)
        let s = try XCTUnwrap(store.load(now: now))
        XCTAssertEqual(s.map, full, "a look that ended early does not replace a complete one")
        XCTAssertEqual(s.review?.candidates.count, 0)
        XCTAssertEqual(s.discovery?.projects.first?.dependencies.map(\.path), [home + "/p/node_modules"])
        XCTAssertEqual(s.measuredAt, now - 100)
        XCTAssertNil(store.load(now: now - 1_000), "from the future")
        try Data("{".utf8).write(to: store.url)
        XCTAssertNil(store.load(now: now))
    }

    /// What grew is told only between two complete looks that lie apart.
    func testTheStoredMapKnowsWhatGrew() throws {
        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path + "/snap-" + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: home) }
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
        let store = StorageSnapshotStore(home: home)
        func map(_ ago: Double, _ sizes: [(String, UInt64, StorageMapState)]) -> StorageMap {
            StorageMap(collectedAt: now - ago, seconds: 1, entries: 1, areas: sizes.map { StorageMapArea(id: $0.0, group: .ai, name: $0.0, location: "~", state: $0.2, allocatedBytes: $0.1) })
        }
        store.save(map: map(200_000, [("a", 1, .complete), ("b", 10, .complete), ("c", 1, .partial)]), now: now)
        XCTAssertNil(store.load(now: now)?.largestGrowth)
        store.save(map: map(100_000, [("a", 6, .complete), ("b", 9, .complete), ("c", 900, .complete), ("ai-temporary:claude", 7, .complete)]), now: now)
        let first = try XCTUnwrap(MapFacts.make(store.load(now: now)))
        XCTAssertEqual([first.before, first.after, first.aiTemporaryBytes], [1, 6, 7])
        XCTAssertEqual(first.grownID, "a", "c was not complete before")
        XCTAssertEqual(first.since, now - 200_000)
        store.save(map: map(99_000, [("a", 8, .complete)]), now: now)
        XCTAssertEqual(MapFacts.make(store.load(now: now))?.since, now - 200_000, "minutes apart: still compared with the older one")
        XCTAssertNil(MapFacts.make(nil))
    }
}
