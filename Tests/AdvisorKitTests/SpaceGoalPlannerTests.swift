import AdvisorKit
import Foundation
@testable import StorageKit
import XCTest

/// v1.4.0 M15-C: what Smart Optimize picks, what it never picks, and why. Synthetic candidates only.
final class SpaceGoalPlannerTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let gb: UInt64 = 1_000_000_000

    func build(_ name: String, _ size: Double?, days: Double = 30, use: ProjectUse? = .unused, _ edit: (inout CleanupCandidate) -> Void = { _ in }) -> CleanupCandidate {
        let bytes = size.map { UInt64($0 * Double(gb)) }
        var c = CleanupCandidate(target: .buildProducts(directory: name), category: .derivedDataBuildProducts, label: name, location: "~/" + name,
                                 cleanupClass: .potentiallyEligible, operation: .deleteBuildProducts, blockers: [], reasons: [], risk: .low,
                                 allocatedBytes: bytes, reclaimableUpperBytes: bytes, recreationCosts: [.coldBuild, .symbolicationLoss], dataLoss: false,
                                 reversibility: .irreversible, measuredAt: now - 60, use: use, lastUsed: now - days * 86_400)
        edit(&c)
        return c
    }

    func plan(_ c: [CleanupCandidate], _ goal: SpaceGoal = .recommended) -> SpacePlan {
        SpaceGoalPlanner.plan(CleanupReview(planID: "p", createdAt: now, candidates: c), goal: goal, now: now)
    }

    func names(_ p: SpacePlan) -> [String] { p.picks.map(\.candidate.label) }

    func testRecommendedTakesEverythingWorthwhileInAFixedOrder() {
        let c = [build("new", 9, days: 15), build("old", 1, days: 90), build("tiny", 0.05), build("same-small", 2, days: 40), build("same-large", 3, days: 40)]
        let p = plan(c)
        XCTAssertEqual(names(p), ["old", "same-large", "same-small", "new"], "longest unused first, then larger")
        XCTAssertEqual(p.picks.map(\.priority), [1, 2, 3, 4])
        XCTAssertEqual(p.pickedUpperBytes, 15 * gb)
        XCTAssertEqual(p.status, .ready)
        XCTAssertEqual(p.excluded.map(\.reason), [.smallBenefit])
        for _ in 0..<20 { XCTAssertEqual(plan(c.shuffled()), p, "the order of the input does not matter") }
    }

    func testWhatIsNeverPicked() {
        func one(_ c: CleanupCandidate) -> SpaceExclusion? {
            for goal in [SpaceGoal.recommended, .bytes(500 * gb)] {
                let p = plan([c], goal)
                XCTAssertTrue(p.picks.isEmpty, c.label)
                XCTAssertNotEqual(p.status, .ready)
            }
            return plan([c], .bytes(500 * gb)).excluded.first?.reason
        }
        let cases: [(CleanupCandidate, SpaceExclusion)] = [
            (build("active", 5) { $0.cleanupClass = .blockedByActiveWork; $0.blockers = [.recentActivity] }, .activeWork),
            (build("protected", 5) { $0.cleanupClass = .protected; $0.blockers = [.pinned] }, .protected),
            (build("evidence", 5) { $0.cleanupClass = .insufficientEvidence }, .insufficientEvidence),
            (build("review", 5) { $0.cleanupClass = .requiresReview }, .requiresReview),
            (build("closed", 5) { $0.cleanupClass = .requiresReview; $0.blockers = [.awaitingValidation] }, .awaitingValidation),
            (build("blocker", 5) { $0.blockers = [.activityUnknown] }, .notSupported),
            (build("no-op", 5) { $0.operation = nil }, .notSupported),
            (build("trash", 5) { $0.target = .derivedData(directory: "trash"); $0.operation = .trashDerivedData }, .notSupported),
            (build("simulator", 5) { $0.target = .simulator(udid: "x"); $0.operation = .deleteUnavailableSimulator }, .notSupported),
            (build("data", 5) { $0.dataLoss = true }, .losesData),
            (build("diagnostics", 5) { $0.recreationCosts += [.diagnosticsLoss] }, .losesData),
            (build("cost-unknown", 5) { $0.recreationCosts = [.unknown] }, .losesData),
            (build("no-cost", 5) { $0.recreationCosts = [] }, .losesData),
            (build("unmeasured", nil), .sizeUnknown),
            (build("recent", 5, days: 2, use: .recent), .recentlyUsed),
            (build("unknown", 5, use: .unknown), .useUnknown),
            (build("no-use", 5, use: nil), .useUnknown),
            (build("stale", 5) { $0.measuredAt = self.now - 6 * 3_600 - 1 }, .staleEvidence),
            (build("undated", 5) { $0.measuredAt = nil }, .staleEvidence),
            (build("future", 5) { $0.measuredAt = self.now + 60 }, .staleEvidence),
        ]
        for (c, reason) in cases { XCTAssertEqual(one(c), reason, c.label) }
        XCTAssertEqual(plan([cases[17].0]).status, .staleEvidence)
        XCTAssertEqual(plan(cases.map(\.0), .bytes(1)).picks, [], "a goal never relaxes a rule")
        // The user may still take what only lacks a recommendation, never what is blocked or unsupported.
        XCTAssertEqual(Set(SpaceExclusion.allCases.filter(\.allowsManualChoice)), [.recentlyUsed, .useUnknown, .staleEvidence, .smallBenefit, .notNeeded])
    }

    func testAGoalTakesNoMoreThanNecessary() {
        // The longest unused one is far too large for 10 GB.
        let c = [build("huge", 40, days: 200), build("a", 6, days: 100), build("b", 5, days: 50), build("c", 4, days: 20)]
        let p = plan(c, .bytes(10 * gb))
        XCTAssertEqual(names(p), ["a", "b"])
        XCTAssertEqual(p.pickedUpperBytes, 11 * gb)
        XCTAssertEqual(p.excluded.map(\.reason), [.notNeeded, .notNeeded])
        XCTAssertFalse(p.exceedsGoal)
        // One item that fits better than several.
        XCTAssertEqual(names(plan([build("x", 7), build("y", 7), build("z", 10.5)], .bytes(10 * gb))), ["z"])
        // A pick that a later one makes unnecessary is dropped.
        XCTAssertEqual(names(plan([build("first", 1, days: 90), build("second", 9.5, days: 80), build("third", 9.9, days: 70)], .bytes(10 * gb))), ["first", "second"])
        XCTAssertEqual(names(plan([build("first", 2, days: 90), build("second", 3, days: 80), build("third", 8, days: 70)], .bytes(10 * gb))), ["first", "third"])
        // Nothing smaller is enough: the one large item, and the plan says so.
        let only = plan([build("huge", 40), build("a", 6)], .bytes(10 * gb))
        XCTAssertEqual(names(only), ["huge"])
        XCTAssertTrue(only.exceedsGoal)
        // Small items count for a goal.
        XCTAssertEqual(plan([build("tiny", 0.05)], .bytes(gb / 100)).picks.count, 1)
    }

    /// Whatever the sizes are: reached when possible, and less than twice the goal unless one item alone is larger.
    func testEveryGoalIsCoveredWithABoundedExcess() {
        var g = SystemRandomNumberGenerator()
        for _ in 0..<300 {
            let sizes = (0..<Int.random(in: 1...9, using: &g)).map { _ in Double.random(in: 0.01...20, using: &g) }
            let c = sizes.enumerated().map { build("p\($0.offset)", $0.element, days: Double.random(in: 15...300, using: &g)) }
            let goal = UInt64.random(in: 1...60 * gb, using: &g)
            let p = plan(c, .bytes(goal))
            if p.suitableUpperBytes < goal {
                XCTAssertEqual(p.status, .belowGoal)
                XCTAssertEqual(p.picks.count, c.count)
            } else {
                XCTAssertEqual(p.status, .ready)
                XCTAssertGreaterThanOrEqual(p.pickedUpperBytes, goal)
                XCTAssertTrue(p.pickedUpperBytes < 2 * goal || p.picks.count == 1, "\(sizes) \(goal)")
                for x in p.picks { XCTAssertLessThan(p.pickedUpperBytes - (x.candidate.reclaimableUpperBytes ?? 0), goal, "no pick is unnecessary") }
            }
        }
    }

    func testCheaperItemsAreUsedUpBeforeMoreExpensiveOnes() {
        func costly(_ n: String, _ s: Double) -> CleanupCandidate { build(n, s, days: 300) { $0.recreationCosts = [.redownload] } }
        XCTAssertEqual(names(plan([costly("download", 10), build("build", 11, days: 20)], .bytes(10 * gb))), ["build"])
        XCTAssertEqual(names(plan([costly("download", 7), build("build", 4)], .bytes(10 * gb))), ["build", "download"])
        XCTAssertEqual(names(plan([costly("download", 10), build("build", 4)], .bytes(10 * gb))), ["download"], "the build output alone would be for nothing")
        XCTAssertEqual(names(plan([costly("download", 10), build("build", 4)])), ["build", "download"])
    }

    func testAnUnreachableGoalSaysHowMuchIsPossible() {
        let p = plan([build("a", 4), build("b", 2), build("recent", 30, days: 1, use: .recent)], .bytes(20 * gb))
        XCTAssertEqual(p.status, .belowGoal)
        XCTAssertEqual(p.pickedUpperBytes, 6 * gb)
        XCTAssertEqual(p.manualChoices.map(\.candidate.label), ["recent"])
        XCTAssertEqual(plan([], .bytes(gb)).status, .nothingSuitable)
        XCTAssertEqual(plan([build("a", 4)], .bytes(0)).picks, [])
    }

    /// A project folder and its build output are one thing; its folder alone has no operation.
    func testAProjectIsListedOnce() {
        let folder = build("App", 5) { $0.target = .derivedData(directory: "App"); $0.operation = .trashDerivedData }
        let p = plan([folder, build("App", 3)])
        XCTAssertEqual(p.picks.map(\.candidate.target), [.buildProducts(directory: "App")])
        XCTAssertEqual(p.excluded, [])
        let blocked = build("App", 3) { $0.cleanupClass = .blockedByActiveWork; $0.operation = nil }
        XCTAssertEqual(plan([folder, blocked]).excluded.map(\.candidate), [blocked], "nothing counts twice")
        XCTAssertEqual(plan([folder]).excluded.map(\.reason), [.notSupported])
    }
}
