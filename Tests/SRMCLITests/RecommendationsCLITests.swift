import AdvisorKit
import Foundation
import ResourceKit
import SimulatorKit
@testable import SRMCLI
import SRMCore
import StorageKit
import XCTest

/// M11: `loadvian recommendations` with an isolated home and a socket that does not exist.
final class RecommendationsCLITests: XCTestCase {
    private var root = ""

    override func setUpWithError() throws {
        root = NSTemporaryDirectory() + "srm-advice-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: root + "/Library/Developer/Xcode/DerivedData", withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: root) }

    private func deps() -> CLIDependencies {
        let collector = HostCollector(probe: referenceProbe(pressure: 1), clock: FixedClock())
        let at = FixedClock().now(), root = root
        let runtime = SimulatorRuntime(identifier: "r", name: "iOS 26.5", platform: "iOS", version: "26.5", buildVersion: "23F73",
                                       availability: .available, isInternal: false)
        let devices = (1...2).map {
            SimulatorDevice(udid: "DE000000-0000-4000-8000-00000000000\($0)", name: "Test \($0)", state: .booted, availability: .available,
                            runtimeIdentifier: "r", deviceTypeIdentifier: nil, lastUsedAt: nil, reportedDataSizeBytes: nil)
        }
        let inventory = SimulatorInventory(runtimes: [runtime], deviceTypes: [], devices: devices, issues: [], isPartial: false, source: "t", collectedAt: at)
        let storage = StorageEnvironment(
            resolver: StorageRootResolver(homeDirectory: root), volume: { _ in nil }, runtimeImages: { .success([]) },
            pressure: { .normal },
            activity: { ActivityObservation(observedAt: $0, xcodeRunning: false, xcodebuildRunning: false, xctestRunning: false,
                                            simulatorAppRunning: false, bootedDeviceCount: nil, source: "fixture") })
        return CLIDependencies(inventory: { () async throws(DiagnosticError) -> SimulatorInventory in inventory },
                               xcode: { XcodeEnvironment(status: .available, developerDirectory: nil, xcodeVersion: nil, buildVersion: nil, issues: [], collectedAt: at) },
                               host: { collector.hostEnvironment() }, snapshot: { collector.resourceSnapshot() }, clock: FixedClock(),
                               storage: storage, socketPath: { root + "/none.sock" })
    }

    func testReportsWithoutServiceScanOrChange() async throws {
        let before = try FileManager.default.subpathsOfDirectory(atPath: root)
        let out = await RecommendationsCLI.run(["recommendations", "--json"], deps(), cache: nil)
        XCTAssertEqual(out.exitCode, .success)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(out.stdout.utf8)) as? [String: Any])
        XCTAssertEqual(json["command"] as? String, "recommendations")
        let data = try XCTUnwrap(json["data"] as? [String: Any])
        let ids = try XCTUnwrap(data["recommendations"] as? [[String: Any]]).compactMap { $0["id"] as? String }
        XCTAssertTrue(ids.contains("simulators.several_booted"), "\(ids)")
        let gaps = try XCTUnwrap(data["gaps"] as? [[String: Any]]).compactMap { $0["code"] as? String }
        XCTAssertTrue(Set(gaps).isSuperset(of: ["service_not_observed", "storage_not_scanned", "ai_not_scanned"]), "\(gaps)")
        XCTAssertEqual(try FileManager.default.subpathsOfDirectory(atPath: root), before, "nothing is written")
        let text = await RecommendationsCLI.run(["recommendations"], deps(), cache: nil).stdout
        XCTAssertTrue(text.contains("Several simulators are running"))
        XCTAssertFalse(text.contains("advice."), "a text is missing")
        XCTAssertTrue(text.hasSuffix("Advice only. Nothing was changed.\n"))
    }

    func testAnOldSavedScanGivesNoCleanupRecommendation() async throws {
        let url = URL(fileURLWithPath: root + "/scan.json")
        let at = FixedClock().now().wallClock
        for (age, found) in [(TimeInterval(60), true), (11 * 86_400, false)] {
            StorageScanCache.save(DemoStorageFixture.inventory(at: at - age), to: url)
            let input = await RecommendationsCLI.collect(deps(), socket: root + "/none.sock", cache: url)
            XCTAssertNotNil(input.storage)
            XCTAssertFalse(input.cleanupExecutable)
            let r = AdvisorEngine.evaluate(input)
            XCTAssertEqual(r.gaps.contains { $0.code == .storageStale }, !found)
            if !found { XCTAssertFalse(r.recommendations.contains { $0.category == .cleanup }) }
        }
    }

    func testOnlyItsOwnOptionsAreAccepted() async {
        for bad in [["recommendations", "apply"], ["recommendations", "--limit", "3"], ["recommendations", "--force"]] {
            let out = await SRMCommandLine.run(bad, dependencies: deps())
            XCTAssertEqual(out.exitCode, .usage, bad.joined(separator: " "))
        }
        XCTAssertTrue(SRMCommandLine.helpText.contains("recommendations "))
    }
}
