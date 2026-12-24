import AdvisorKit
import Foundation
import HostIntelKit
import SRMCore
@testable import SRMAppCore
@testable import StorageKit
import XCTest

/// M7-B dashboard: unknown is never zero, partial items are never summed, roots never overlap,
/// demo mode never scans, and every cleanup code has EN/TR text.
final class StorageDashboardTests: XCTestCase {
    let now = MeasurementTimestamp(wallClock: Date(timeIntervalSince1970: 1_800_000_000), monotonicNanoseconds: 1)

    func item(_ id: String, _ c: StorageCategory, _ bytes: UInt64?, complete: Bool = true) -> StorageItem {
        var t = GroupTally()
        t.logicalBytes = (bytes ?? 0) / 2
        t.allocatedBytes = bytes ?? 0
        let m = bytes == nil ? StorageMeasurement.notMeasured("t")
            : StorageInventoryBuilder.measurement(t, completeness: .init(status: complete ? .complete : .partial,
                                                                         reasons: complete ? [] : ["cancelled"]),
                                                  privateMeasured: false)
        return StorageItem(id: id, category: c, label: id, location: "~/x", ownership: .xcode, attribution: .confirmed,
                           measurement: m, lastObservedAt: now, protection: .none, recreationCosts: [])
    }

    func inventory(_ items: [StorageItem]) -> StorageInventory {
        StorageInventory(snapshotID: "s", collectedAt: now, pressure: "normal", level: .detailed, volume: nil, roots: [],
                         items: items, devices: [],
                         runtimes: RuntimeDependencyModel(runtimes: [], unknownRuntimeReferences: [], unmatchedImages: []),
                         derivedData: [], scans: [], categories: [], activity: .unknown, issues: [], notes: [])
    }

    func testUnknownIsNeverZeroAndPartialIsNeverSummed() throws {
        let d = StorageDashboard.make(inventory([
            item("a", .derivedDataIndex, 1_000), item("b", .derivedDataBuildProducts, 9_000, complete: false),
            item("c", .xctestResults, nil),
        ]), review: nil)
        let dd = try XCTUnwrap(d.groups.first { $0.group == .derivedData })
        XCTAssertEqual(dd.allocatedBytes, 1_000)
        XCTAssertEqual(dd.measuredItems, 1)
        XCTAssertEqual(dd.totalItems, 2)
        XCTAssertFalse(dd.isComplete)
        let tests = try XCTUnwrap(d.groups.first { $0.group == .testResults })
        XCTAssertNil(tests.allocatedBytes, "not measured is unknown, not 0")
        XCTAssertEqual(d.largest.map(\.id), ["a"], "only complete measurements are ranked")
        XCTAssertNil(d.totalCapacityBytes)
    }

    func testAllowListedRootsNeverOverlap() {
        let paths = StorageRoot.all.map { $0.homeRelativePath + "/" }
        for (i, a) in paths.enumerated() {
            for (j, b) in paths.enumerated() where i != j {
                XCTAssertFalse(b.hasPrefix(a), "\(a) contains \(b): totals would count files twice")
            }
        }
    }

    func testDemoNeverStartsAScanAndPinsPersistLocally() {
        XCTAssertEqual(DeviceMeasurementGate.refusal(isDemo: true, hostCondition: .headroom, policyConstrained: false), .demo)
        let d = UserDefaults(suiteName: "m7b-\(UUID().uuidString)")!
        let pins = DevicePins().toggling("5f1c0000-0000-4000-8000-00000000000a")
        pins.save(d)
        XCTAssertTrue(DevicePins.load(d).contains("5F1C0000-0000-4000-8000-00000000000A"))
        XCTAssertFalse(pins.toggling("5F1C0000-0000-4000-8000-00000000000A").contains("5F1C0000-0000-4000-8000-00000000000A"))
    }

    func testEveryCleanupCodeHasEnglishAndTurkishText() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/SRMApp/Resources/Localizable.xcstrings")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let strings = try XCTUnwrap(json["strings"] as? [String: Any])
        var keys: [String] = []
        keys += CleanupClass.allCases.map { "cleanup.class.\($0.rawValue)" }
        keys += CleanupBlocker.allCases.map { "cleanup.blocker.\($0.rawValue)" }
        keys += CleanupOperation.allCases.map { "cleanup.op.\($0.rawValue)" }
        keys += CleanupPreflightFailure.allCases.map { "cleanup.preflight.\($0.rawValue)" }
        keys += ["moved_to_trash", "deleted", "refused", "failed", "cancelled", "uncertain", "preserved", "partially_deleted", "nothing_removed"].map { "cleanup.outcome.\($0)" }
        keys += ["regenerated_on_demand", "cold_build", "reindex", "redownload", "recreate_device", "user_data_loss",
                 "symbolication_loss", "diagnostics_loss", "unknown"].map { "cleanup.cost.\($0)" }
        keys += ["recoverable_from_trash", "irreversible", "not_executable"].map { "cleanup.rev.\($0)" }
        keys += StorageGroup.allCases.map { "storage.group.\($0.rawValue)" }
        keys += SpaceExclusion.allCases.map { "smart.reason.\($0.rawValue)" }
        keys += SpaceExclusion.allCases.filter { !$0.allowsManualChoice }.map { "smart.reason.\($0.rawValue).why" }
        keys += CleanupRunSummary.Gain.allCases.map { "smart.gain.\($0.rawValue)" }
        keys += ProjectActivityProblem.allCases.map { "cleanup.code.\($0.rawValue)" }
        // M19
        keys += [CleanupPathProblem.toolMissing, .toolUnverified, .alreadyEmpty, .recentlyChanged].map { "cleanup.code.\($0.rawValue)" }
        keys += ["cleanup.code.rest_left", "cleanup.code.nothing_removed", "cleanup.result.left", "cleanup.result.kept", "cleanup.result.added"]
        keys += DiscoveryClass.allCases.map { "discover.class.\($0.rawValue)" } + DiscoveryReason.allCases.map { "discover.reason.\($0.rawValue)" }
        keys += ["entry_budget", "duration_budget", "pressure_unsafe", "cancelled", "unreadable"].map { "discover.stop.\($0)" }
        keys += QuitRefusal.allCases.map { "quit.refusal.\($0.rawValue)" }
        for k in keys { XCTAssertNotNil(strings[k], k) }
    }

    func testDemoInventoryIsSyntheticAndExercisesEveryClass() throws {
        let inv = DemoStorageFixture.inventory(at: Date(timeIntervalSince1970: 1_796_119_200))
        XCTAssertTrue(inv.devices.allSatisfy { $0.udid.hasPrefix(DemoStorageFixture.udidPrefix) })
        XCTAssertTrue(inv.items.allSatisfy { $0.location.hasPrefix("~/") && !$0.location.contains(NSHomeDirectory()) })
        let review = CleanupReviewBuilder.review(inv, context: DemoStorageFixture.context)
        XCTAssertEqual(review.candidates.first { $0.target == .simulator(udid: DemoStorageFixture.unavailableDevice) }?.cleanupClass,
                       .potentiallyEligible)
        XCTAssertEqual(review.candidates.first { $0.target == .simulator(udid: DemoStorageFixture.leasedDevice) }?.cleanupClass,
                       .blockedByActiveWork)
        XCTAssertEqual(review.candidates.first { $0.target == .simulator(udid: DemoStorageFixture.availableDevice) }?.cleanupClass,
                       .protected)
        XCTAssertEqual(review.candidates.first { $0.target == .derivedData(directory: "DemoShop-aaaaaaaaaaaaaaaaaaaaaaaaaaaa") }?
            .cleanupClass, .potentiallyEligible)
        XCTAssertNotEqual(review.candidates.first { $0.target == .derivedData(directory: "DemoGame-cccccccccccccccccccccccccccc") }?
            .cleanupClass, .potentiallyEligible, "active build and partial measurement")
        XCTAssertTrue(review.candidates.filter { $0.cleanupClass == .potentiallyEligible }.allSatisfy { DemoStorageFixture.isSynthetic($0.target) })

        let d = StorageDashboard.make(inv, review: review)
        let dd = try XCTUnwrap(d.groups.first { $0.group == .derivedData })
        XCTAssertFalse(dd.isComplete, "the partial DemoGame index is not summed")
        let items = StorageDashboard.items(in: .derivedData, of: inv)
        XCTAssertEqual(items.first?.id, "derived-data:DemoShop-aaaaaaaaaaaaaaaaaaaaaaaaaaaa/Build/Products")
        XCTAssertEqual(items.last?.measurement.completeness.status, .partial, "incomplete items last, never ranked")
    }
}
