import Foundation
import SRMCore
@testable import StorageKit
import XCTest

/// Phase 03 acceptance corrections R-015 (reclaimable), R-016 (reason codes), R-017 (time-based
/// stop checks) and R-018 (DerivedData hash is a heuristic).
extension PlanningTests {
    // MARK: R-016

    func testReasonCodesAreStableSnakeCaseIdentifiers() {
        let pattern = try! NSRegularExpression(pattern: "^[a-z][a-z0-9_]*$")
        var seen = Set<String>()
        for code in StorageReasonCode.allCases {
            let raw = code.rawValue
            XCTAssertNotNil(pattern.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)), raw)
            XCTAssertTrue(seen.insert(raw).inserted, "duplicate code \(raw)")
        }
        // Pinned identifiers: renaming any of these breaks the JSON contract.
        XCTAssertEqual(StorageReasonCode.categoryBaseline.rawValue, "category_baseline")
        XCTAssertEqual(StorageReasonCode.lowerBoundNotEstablished.rawValue, "lower_bound_not_established")
        XCTAssertEqual(StorageReasonCode.singleUseApprovalRequired.rawValue, "single_use_approval_required")
    }

    func testPlanJSONCarriesNoSentences() throws {
        let items = [item("logs", .simulatorLogs), item("dd", .derivedDataBuildProducts, complete: false),
                     item("unk", .unknownDeveloperStorage, attribution: .unknown, ownership: .unknown),
                     item("rt", .simulatorRuntimes, protection: Protection(status: .protected, reasons: [.runtimeRemovalDisabled]))]
        let plan = CleanupPlanner.plan(inventory(items, activity: .unknown))
        let object = try JSONSerialization.jsonObject(with: try SRMJSON.encoder().encode(plan))
        let codeKeys: Set<String> = ["code", "basis", "caveats", "notes", "reversibility", "requiredAuthorization",
                                     "disposition", "risk", "protectionReasons", "recreationCosts"]
        var checked = 0
        func visit(_ value: Any, key: String?) {
            if let d = value as? [String: Any] { for (k, v) in d { visit(v, key: k) }; return }
            if let a = value as? [Any] { for v in a { visit(v, key: key) }; return }
            if let s = value as? String, let key, codeKeys.contains(key) {
                checked += 1
                XCTAssertFalse(s.contains(" "), "\(key) must be a code, got '\(s)'")
            }
        }
        visit(object, key: nil)
        XCTAssertGreaterThan(checked, 20)
        XCTAssertEqual(plan.schemaVersion, 2)
        XCTAssertEqual(plan.rulesVersion, "phase03-rules-2")
        let reasons = plan.entries.flatMap(\.reasons).map(\.code)
        XCTAssertTrue(reasons.contains(.categoryBaseline))
        XCTAssertTrue(reasons.contains(.measurementIncomplete))
        let incomplete = plan.entries.flatMap(\.reasons).first { $0.code == .measurementIncomplete }
        XCTAssertEqual(incomplete?.args["reasons"], "duration_budget", "arguments are typed identifiers, not prose")
    }

    func testOlderPlanSchemaIsRejectedNotMisread() throws {
        let plan = CleanupPlanner.plan(inventory([item("logs", .simulatorLogs)]))
        var json = String(decoding: try SRMJSON.encoder().encode(plan), as: UTF8.self)
        json = json.replacingOccurrences(of: "\"schemaVersion\" : 2", with: "\"schemaVersion\" : 1")
        XCTAssertThrowsError(try SRMJSON.decoder().decode(CleanupPlan.self, from: Data(json.utf8)))
    }

    func testReasonRoundTripsAndOmitsEmptyArguments() throws {
        let r = [StorageReason(.notMeasured), StorageReason(.topLevelEntries, ["count": "3"])]
        let data = try SRMJSON.encoder().encode(r)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.contains("\"args\" : {\n\n    }"))
        XCTAssertEqual(try SRMJSON.decoder().decode([StorageReason].self, from: data), r)
    }

    // MARK: R-015

    func testPrivateSizeIsNeverAGuaranteedMinimum() {
        let m = completeMeasurement(1_000_000, privateBytes: 1_000_000)
        XCTAssertEqual(m.privateBytes.value, 1_000_000, "private size stays a separate observation")
        XCTAssertNil(m.reclaimable.lowerBytes)
        XCTAssertEqual(m.reclaimable.upperBytes, 1_000_000)
        for c in ReclaimableEstimate.standardCaveats { XCTAssertTrue(m.reclaimable.caveats.contains(c), c.rawValue) }
        // A decoded estimate cannot smuggle a lower bound back in.
        let json = #"{"basis":"allocated_upper_bound","caveats":[],"lowerBytes":5,"upperBytes":10,"validity":"valid"}"#
        let decoded = try? SRMJSON.decoder().decode(ReclaimableEstimate.self, from: Data(json.utf8))
        XCTAssertNil(decoded?.lowerBytes)
        XCTAssertEqual(decoded?.upperBytes, 10)
        var overflow = GroupTally()
        overflow.addAllocated(UInt64.max)
        overflow.addAllocated(1)
        let o = StorageInventoryBuilder.measurement(overflow, completeness: .init(status: .complete), privateMeasured: true)
        XCTAssertNil(o.reclaimable.upperBytes)
        XCTAssertEqual(o.reclaimable.basis, .measurementOverflow)
    }

    // MARK: R-018

    func testHashMatchedDerivedDataIsLabelledHeuristicAndAuthorizesNothing() {
        var dd = item("dd", .derivedDataIndex)
        dd.attributionNotes = [StorageReason(.hashMatchesWorkspace)]
        let plan = CleanupPlanner.plan(inventory([dd]))
        let e = entry(plan, "dd")
        XCTAssertTrue(e?.reasons.contains { $0.code == .attributionHeuristic } ?? false)
        XCTAssertFalse(plan.executable)
        XCTAssertEqual(e?.requiredAuthorization, .singleUseApprovalRequired)
        XCTAssertTrue(plan.notes.contains(.candidatesNotAuthorized))
    }

    // MARK: R-017

    func testStopChecksRunOnElapsedTimeEvenBelowTheEntryInterval() throws {
        let tree = try FixtureTree("r017")
        defer { tree.cleanup() }
        for i in 0..<30 { try tree.file("f\(i)", bytes: 1) }
        let clock = Box<UInt64>(0)
        let checks = Box(0)
        let r = FileTreeScanner().scan(
            rootID: "t", rootPath: tree.root, groupDepth: 0,
            budget: ScanBudget(checkInterval: 65_536, checkIntervalSeconds: 0.25),
            startNanoseconds: 0,
            monotonicNanoseconds: { clock.update { $0 += 100_000_000 }; return clock.value },   // +100 ms per read
            shouldStop: { checks.update { $0 += 1 }; return checks.value >= 4 ? .pressureUnsafe : nil })
        XCTAssertEqual(r.stopReason, .pressureUnsafe, "time-based checks must fire with far fewer entries than checkInterval")
        XCTAssertGreaterThanOrEqual(checks.value, 4)
    }

    func testClockThatDoesNotAdvanceOrGoesBackwardsIsSafe() throws {
        let tree = try FixtureTree("r017b")
        defer { tree.cleanup() }
        for i in 0..<10 { try tree.file("f\(i)", bytes: 1) }
        let clock = Box<UInt64>(10_000_000_000)
        let r = FileTreeScanner().scan(
            rootID: "t", rootPath: tree.root, groupDepth: 0, budget: ScanBudget(checkInterval: 65_536),
            startNanoseconds: 10_000_000_000,
            monotonicNanoseconds: { clock.update { $0 &-= 1_000_000 }; return clock.value },
            shouldStop: { nil })
        XCTAssertTrue(r.isComplete)
        XCTAssertEqual(r.total.stats.files, 10)
        let b = ScanBudget(checkIntervalSeconds: .infinity)
        XCTAssertLessThanOrEqual(b.checkIntervalSeconds, 5)
        XCTAssertGreaterThanOrEqual(ScanBudget(checkIntervalSeconds: 0).checkIntervalSeconds, 0.01)
    }
}
