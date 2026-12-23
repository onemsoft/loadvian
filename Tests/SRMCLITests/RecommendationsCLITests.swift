import AdvisorKit
import Darwin
import Foundation
import IPCKit
import ResourceKit
import SimulatorKit
@testable import SRMCLI
import SRMCore
import SRMDaemon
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

    /// A real isolated service behind a relay that lets single requests fail, like a busy store or a timeout would.
    func testAFailedServiceRequestStaysUnknown() throws {
        let base = "/private/tmp/adv-\(UUID().uuidString.prefix(8))"
        try FileManager.default.createDirectory(atPath: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: base) }
        let server = DaemonServer(configuration: DaemonConfiguration(stateDirectory: base + "/state", runtimeDirectory: base + "/run", namespaceKind: .test,
                                                                     fixture: nil, tickIntervalMilliseconds: 50),
                                  trustedSurface: .refuseAll)
        try server.start()
        defer { server.stop() }
        let socket = base + "/run/" + SRMPaths.socketFileName
        func read(_ failing: Set<String>) throws -> AdvisorCoordination {
            let relay = try FailingRelay(path: base + "/relay.sock", to: socket, failing: failing)
            defer { relay.stop() }
            return try XCTUnwrap(RecommendationsCLI.observe(relay.path, deps()), "\(failing): still connected")
        }
        let all = try read([])
        XCTAssertFalse(all.partial)
        XCTAssertEqual(all.leasedDevices, [])
        XCTAssertEqual(all.activeWorkloads, 0)

        let leases = try read(["leases.list"])
        XCTAssertNil(leases.leasedDevices)
        XCTAssertEqual(leases.activeWorkloads, 0, "the other answers stay")
        let work = try read(["workloads.list", "policy.status"])
        XCTAssertNil(work.activeWorkloads)
        XCTAssertNil(work.queuedWorkloads)
        XCTAssertNil(work.constrained)
        XCTAssertEqual(work.leasedDevices, [])
        let pool = try read(["pool.list", "approval.list"])
        XCTAssertNil(pool.managedDevices)
        XCTAssertNil(pool.quarantinedDevices)
        XCTAssertNil(pool.pendingApprovals)
        for x in [leases, work, pool] {
            XCTAssertTrue(x.partial)
            XCTAssertFalse(x.useIsKnown)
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

/// Forwards frames to a service and answers the named methods with an error.
final class FailingRelay: @unchecked Sendable {
    let path: String
    private let listener: Int32

    init(path: String, to target: String, failing: Set<String>) throws {
        self.path = path
        unlink(path)
        listener = try UnixSocket.listen(path: path)
        let listener = listener
        Thread {
            while let fd = try? UnixSocket.accept(listener, timeoutMilliseconds: 5_000) {
                Thread { Self.serve(fd, target, failing) }.start()
            }
        }.start()
    }

    func stop() {
        shutdown(listener, SHUT_RDWR)
        close(listener)
        unlink(path)
    }

    private static func serve(_ fd: Int32, _ target: String, _ failing: Set<String>) {
        defer { close(fd) }
        guard let up = try? UnixSocket.connect(path: target) else { return }
        defer { close(up) }
        func read(_ s: Int32) -> Data? {
            try? FrameIO.readFrame(s, limit: 1 << 20, idleTimeoutMilliseconds: 5_000, frameTimeoutMilliseconds: 5_000).get()
        }
        func write(_ s: Int32, _ d: Data) -> Bool {
            guard let f = try? FrameCodec.encode(d, limit: 1 << 20), case .success = FrameIO.writeAll(s, f, timeoutMilliseconds: 5_000) else { return false }
            return true
        }
        while let request = read(fd) {
            let o = (try? JSONSerialization.jsonObject(with: request) as? [String: Any]) ?? [:]
            if let m = o["method"] as? String, failing.contains(m) {
                let e = #"{"v":\#(IPCProtocol.version),"id":"\#(o["id"] as? String ?? "")","ok":false,"error":{"code":"store_busy","args":{},"retryable":true}}"#
                guard write(fd, Data(e.utf8)) else { return }
            } else {
                guard write(up, request), let answer = read(up), write(fd, answer) else { return }
            }
        }
    }
}
