import Foundation
import SRMCore
@testable import StorageKit
import XCTest

final class PlanningTests: XCTestCase {
    func item(_ id: String, _ category: StorageCategory, bytes: UInt64? = 1_000_000,
              protection: Protection = .none, attribution: AttributionLevel = .confirmed,
              ownership: StorageOwnership = .xcode, complete: Bool = true) -> StorageItem {
        let m: StorageMeasurement
        if let bytes, complete {
            m = completeMeasurement(bytes, privateBytes: bytes / 2)
        } else if let bytes {
            var t = GroupTally()
            t.addAllocated(bytes)
            m = StorageInventoryBuilder.measurement(t, completeness: .init(status: .partial, reasons: ["duration_budget"]),
                                                    privateMeasured: true)
        } else {
            m = .notMeasured("test")
        }
        return StorageItem(id: id, category: category, label: id, location: "~/x/" + id, ownership: ownership,
                           attribution: attribution, measurement: m, lastObservedAt: fixedNow, protection: protection,
                           recreationCosts: StorageRiskClassifier.baseline(category).costs)
    }

    func inventory(_ items: [StorageItem], activity: ActivityObservation = idleActivity(),
                   scanned: Bool = true) -> StorageInventory {
        var inv = StorageInventory(snapshotID: "inv-test", collectedAt: fixedNow, pressure: "normal", level: .detailed,
                                   volume: nil, roots: [], items: items, devices: [],
                                   runtimes: RuntimeDependencyModel(runtimes: [], unknownRuntimeReferences: [], unmatchedImages: []),
                                   derivedData: [], scans: [], categories: [], activity: activity, issues: [], notes: [])
        if scanned {
            inv.scans = [ScanSummary(rootID: "t", durationSeconds: 0, entries: 1, stopReason: nil, incompleteReasons: [],
                                     rootError: nil, peakOpenDirectories: 1, hardLinkIdentitiesRetained: 0)]
        }
        return inv
    }

    func entry(_ plan: CleanupPlan, _ id: String) -> PlanEntry? { plan.entries.first { $0.itemID == id } }

    func testLowRiskCandidateIsStillOnlyAPreview() {
        let plan = CleanupPlanner.plan(inventory([item("logs", .simulatorLogs)]))
        let e = entry(plan, "logs")
        XCTAssertEqual(e?.disposition, .potentialCandidate)
        XCTAssertEqual(e?.risk, .low)
        XCTAssertEqual(e?.reversible, false)
        XCTAssertFalse(plan.executable)
        XCTAssertEqual(e?.requiredAuthorization, CleanupPlanner.requiredAuthorization)
        XCTAssertEqual(plan.totals.candidateReclaimable.upperBytes, 1_000_000)
        XCTAssertNil(plan.totals.candidateReclaimable.lowerBytes, "R-015: private size is not a guaranteed minimum")
        XCTAssertEqual(plan.totals.candidateReclaimable.basis, .candidateUpperBoundSum)
        XCTAssertTrue(plan.totals.candidateReclaimable.caveats.contains(.lowerBoundNotEstablished))
    }

    func testDerivedDataIsNeverPresentedAsFree() {
        let a = StorageRiskClassifier.assess(item("dd", .derivedDataBuildProducts))
        XCTAssertEqual(a.risk, .medium)
        XCTAssertTrue(a.recreationCosts.contains(.coldBuild))
    }

    func testArchivesAreProtected() {
        let p = ProtectionRules.forCategory(.xcodeArchives, attribution: .confirmed, ownership: .user, lastModified: nil,
                                            context: ProtectionContext(activity: idleActivity(), now: fixedNow))
        let plan = CleanupPlanner.plan(inventory([item("arch", .xcodeArchives, protection: p, ownership: .user)]))
        XCTAssertEqual(entry(plan, "arch")?.disposition, .protected)
        XCTAssertEqual(entry(plan, "arch")?.risk, .protected)
        XCTAssertTrue(entry(plan, "arch")?.protectionReasons.contains(.symbolicationData) ?? false)
    }

    func testActiveBuildDirectoryIsProtected() {
        var a = idleActivity()
        a.xcodebuildRunning = true
        let p = ProtectionRules.forCategory(.derivedDataIntermediates, attribution: .confirmed, ownership: .xcode,
                                            lastModified: nil, context: ProtectionContext(activity: a, now: fixedNow))
        XCTAssertEqual(p.status, .protected)
        XCTAssertEqual(p.reasons, [.possibleActiveBuild])
        let recent = ProtectionRules.forCategory(.derivedDataIntermediates, attribution: .confirmed, ownership: .xcode,
                                                 lastModified: fixedNow.wallClock.addingTimeInterval(-60),
                                                 context: ProtectionContext(activity: idleActivity(), now: fixedNow))
        XCTAssertEqual(recent.status, .protected)
        XCTAssertTrue(recent.reasons.contains(.recentActivity))
    }

    func testUnknownOwnershipIsNeverACandidate() {
        let p = ProtectionRules.forCategory(.unknownDeveloperStorage, attribution: .unknown, ownership: .unknown,
                                            lastModified: nil, context: ProtectionContext(activity: idleActivity(), now: fixedNow))
        let plan = CleanupPlanner.plan(inventory([item("u", .unknownDeveloperStorage, protection: p, attribution: .unknown,
                                                       ownership: .unknown)]))
        XCTAssertNotEqual(entry(plan, "u")?.disposition, .potentialCandidate)
        XCTAssertEqual(entry(plan, "u")?.disposition, .insufficientEvidence)
    }

    func testStaleObservationRequiresReview() {
        var stale = idleActivity(at: MeasurementTimestamp(wallClock: fixedNow.wallClock,
                                                          monotonicNanoseconds: fixedNow.monotonicNanoseconds - 300_000_000_000))
        stale.source = "old"
        let p = ProtectionRules.forCategory(.xctestDeviceClones, attribution: .confirmed, ownership: .xcode, lastModified: nil,
                                            context: ProtectionContext(activity: stale, now: fixedNow))
        XCTAssertEqual(p.status, .requiresReview)
        XCTAssertEqual(p.reasons, [.staleObservation])
        let plan = CleanupPlanner.plan(inventory([item("clones", .xctestDeviceClones, protection: p)], activity: stale))
        XCTAssertEqual(entry(plan, "clones")?.disposition, .requiresManualReview)
        XCTAssertTrue(plan.notes.contains(.activityStale))
    }

    func testIncompleteScanIsInsufficientEvidence() {
        let plan = CleanupPlanner.plan(inventory([item("logs", .simulatorLogs, complete: false),
                                                  item("idx", .derivedDataIndex, bytes: nil)], scanned: false))
        XCTAssertEqual(entry(plan, "logs")?.disposition, .insufficientEvidence)
        XCTAssertEqual(entry(plan, "idx")?.disposition, .insufficientEvidence)
        XCTAssertEqual(plan.totals.candidateCount, 0)
        XCTAssertEqual(plan.totals.candidateReclaimable.validity, .unavailable, "unknown reclaimable space stays unknown")
        XCTAssertNil(plan.totals.candidateReclaimable.upperBytes)
        XCTAssertTrue(plan.notes.contains(.inventoryNotMeasured))
    }

    func testDependencyProtection() {
        let p = Protection(status: .protected, reasons: [.runtimeRemovalDisabled, .sharedRuntime])
        let plan = CleanupPlanner.plan(inventory([item("rt", .simulatorRuntimes, protection: p, ownership: .system)]))
        XCTAssertEqual(entry(plan, "rt")?.disposition, .protected)
    }

    func testPlanIsDeterministic() throws {
        let items = [item("b", .simulatorLogs), item("a", .derivedDataIndex), item("c", .xcodeCaches)]
        let p1 = CleanupPlanner.plan(inventory(items))
        let p2 = CleanupPlanner.plan(inventory(items.reversed()))
        XCTAssertEqual(p1, p2)
        XCTAssertEqual(try SRMJSON.encoder().encode(p1), try SRMJSON.encoder().encode(p2))
        XCTAssertTrue(p1.planID.hasPrefix("plan-"))
        let filtered = CleanupPlanner.plan(inventory(items), categories: [.simulatorLogs])
        XCTAssertEqual(filtered.entries.map(\.itemID), ["b"])
        XCTAssertNotEqual(filtered.planID, p1.planID)
    }

    func testDecodedPlanCanNeverBecomeExecutable() throws {
        let plan = CleanupPlanner.plan(inventory([item("logs", .simulatorLogs)]))
        var json = String(decoding: try SRMJSON.encoder().encode(plan), as: UTF8.self)
        XCTAssertTrue(json.contains("\"executable\" : false"))
        json = json.replacingOccurrences(of: "\"executable\" : false", with: "\"executable\" : true")
        let decoded = try SRMJSON.decoder().decode(CleanupPlan.self, from: Data(json.utf8))
        XCTAssertFalse(decoded.executable)
    }

    func testPlanContainsNoDestructiveCommands() throws {
        let items = [item("logs", .simulatorLogs), item("dd", .derivedDataBuildProducts),
                     item("dev", .simulatorDeviceData, protection: Protection(status: .requiresReview, reasons: [.unavailableDevice]),
                          ownership: .user),
                     item("rt", .simulatorRuntimes, protection: Protection(status: .protected, reasons: [.runtimeRemovalDisabled]))]
        let json = String(decoding: try SRMJSON.encoder().encode(CleanupPlanner.plan(inventory(items))), as: UTF8.self)
        for forbidden in ["rm -", "rm -rf", "simctl delete", "simctl erase", "runtime delete", "unlink", "trashItem",
                          "removeItem", "sudo"] {
            XCTAssertFalse(json.contains(forbidden), "plan must not contain '\(forbidden)'")
        }
    }

    func testRiskOrderingAndBaselines() {
        XCTAssertLessThan(CleanupRisk.low, .medium)
        XCTAssertLessThan(CleanupRisk.high, .protected)
        for c in StorageCategory.allCases {
            let b = StorageRiskClassifier.baseline(c)
            XCTAssertFalse(b.costs.isEmpty, "\(c) must state its recreation cost")
        }
        XCTAssertEqual(StorageRiskClassifier.baseline(.xcodeArchives).risk, .protected)
        XCTAssertEqual(StorageRiskClassifier.baseline(.unknownDeveloperStorage).risk, .unknown)
    }
}
