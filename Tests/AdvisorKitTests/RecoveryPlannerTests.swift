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
        RecoveryPlanner.plan(targetBytes: target * gb, availableBytes: 100 * gb, review: CleanupReview(planID: "p", createdAt: now, candidates: builds),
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
}
