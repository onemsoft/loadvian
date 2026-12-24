import AdvisorKit
import Darwin
import Foundation
import IPCKit
import LeaseKit
import PolicyKit
@testable import ProviderKit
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

    /// S-3007: a simulator whose last optimization did not end is not offered for optimizing, although nobody asked for
    /// its status.
    func testAnUnfinishedOptimizationIsNotOfferedAgain() async throws {
        var d = deps()
        let first = "DE000000-0000-4000-8000-000000000001", second = "DE000000-0000-4000-8000-000000000002"
        d.unfinishedOptimizations = { [first.lowercased()] }
        let input = await RecommendationsCLI.collect(d, socket: root + "/none.sock", cache: nil)
        let facts = try XCTUnwrap(input.simulators?.devices)
        XCTAssertEqual(facts.first { $0.udid == first }?.optimization, OptimizationFact(alreadyChanged: true, needsRecovery: true, refusal: nil))
        XCTAssertNil(facts.first { $0.udid == second }?.optimization)

        // The engine proposes nothing for such a fact and reports the interruption (AdvisorEngineTests).
        let known = AdvisorCoordination(observedAt: input.now, activeWorkloads: 0, leasedDevices: [], managedDevices: [])
        let e = OptimizationEligibility.make(now: Date(), simulators: try XCTUnwrap(input.simulators), tool: nil,
                                             coordination: known, pressure: .normal)
        XCTAssertTrue(e.simulators.first { $0.udid == first }?.blockers.contains("recovery_needed") == true)
        XCTAssertFalse(e.simulators.first { $0.udid == second }?.blockers.contains("recovery_needed") == true)
    }

    /// M12 (D-270): eligibility names every known reason and claims nothing about what it did not see.
    func testOptimizationEligibility() async throws {
        func device(_ n: Int, state: DeviceState = .booted, verified: Bool = true, available: Bool? = true) -> SimulatorFact {
            SimulatorFact(udid: "U\(n)", name: "S\(n)", state: state, available: available, runtimeID: "r", runtimeName: "iOS", optimizationVerified: verified)
        }
        let facts = SimulatorFacts(observedAt: Date(), devices: [device(1), device(2), device(3, state: .shutdown, verified: false), device(4, available: nil)])
        func make(_ c: AdvisorCoordination?, _ a: ProviderAvailability?, _ p: MemoryPressureState = .normal) -> [String: [String]] {
            let tool = a.map { ProviderStatus(providerID: "simslim", displayName: "SimSlim", availability: $0, executable: nil, version: "0.16.0", testedVersionRange: "0.16.0",
                                              compatibility: .tested, readOnly: true, capabilities: [], categories: nil, features: nil, errors: [], notes: []) }
            let e = OptimizationEligibility.make(now: Date(), simulators: facts, tool: tool, coordination: c, pressure: p)
            XCTAssertTrue(e.simulators.allSatisfy { $0.previewPossible == $0.blockers.isEmpty })
            return Dictionary(uniqueKeysWithValues: e.simulators.map { ($0.udid, $0.blockers) })
        }
        let free = AdvisorCoordination(observedAt: Date(), leasedDevices: ["U2"])
        let ok = make(free, .available)
        XCTAssertEqual(ok, ["U1": [], "U2": ["active_lease"], "U3": ["runtime_unsupported", "not_running"], "U4": ["device_not_available"]])
        XCTAssertEqual(make(free, nil)["U1"], [], "no other tool is needed (D-299)")
        XCTAssertEqual(make(free, .incompatible, .critical)["U1"], ["memory_pressure"])
        XCTAssertEqual(make(free, .available, .unknown(rawLevel: nil))["U1"], ["memory_pressure"])
        XCTAssertEqual(make(nil, .available)["U1"], ["service_unavailable"])
        XCTAssertEqual(make(AdvisorCoordination(observedAt: Date(), recovery: true), .available)["U1"], ["service_unavailable"])
        XCTAssertEqual(make(AdvisorCoordination(observedAt: Date(), leasedDevices: nil), .available)["U1"], ["activity_unknown"])

        let before = try FileManager.default.subpathsOfDirectory(atPath: root)
        let out = await SRMCommandLine.run(["optimize", "eligibility", "--json"], dependencies: deps())
        XCTAssertEqual(out.exitCode, .success, out.stderr)
        XCTAssertTrue(out.stdout.contains("service_unavailable"))
        XCTAssertEqual(try FileManager.default.subpathsOfDirectory(atPath: root), before, "nothing is written")
        let refused = await SRMCommandLine.run(["optimize", "eligibility", "--profile", "maximum"], dependencies: deps())
        XCTAssertEqual(refused.exitCode, .usage)
    }

    func testAnOldSavedScanGivesNoCleanupRecommendation() async throws {
        let url = URL(fileURLWithPath: root + "/scan.json")
        let at = FixedClock().now().wallClock
        for (age, found) in [(TimeInterval(60), true), (11 * 86_400, false)] {
            StorageScanCache.save(DemoStorageFixture.inventory(at: at - age), to: url)
            let input = await RecommendationsCLI.collect(deps(), socket: root + "/none.sock", cache: url)
            XCTAssertNotNil(input.storage)
            XCTAssertTrue(input.cleanupExecutable, "follows the release gate (D-304)")
            let r = AdvisorEngine.evaluate(input)
            XCTAssertEqual(r.gaps.contains { $0.code == .storageStale }, !found)
            if !found { XCTAssertFalse(r.recommendations.contains { $0.category == .cleanup }) }
        }
    }

    /// The workload list holds the newest 200 entries, ended ones included. Older running work is outside of it.
    func testActiveWorkOutsideAFullPageIsNeverZero() throws {
        func work(_ n: Int, _ state: WorkloadState) -> WorkloadRecord {
            WorkloadRecord(id: "wkl_\(n)", sessionId: "ses_x", requestId: "r\(n)", category: .build, projectId: "p", buildIdentity: nil, leaseId: nil,
                           deviceId: nil, label: nil, state: state, lastEvaluation: PolicyEvaluation(decision: .allow, reasons: []), createdAt: Date())
        }
        func policy(_ reserved: [String: Int]) -> PolicyStatusResult {
            PolicyStatusResult(namespaceKind: .test, health: .normal, mutationsEnabled: true, observation: .unavailable,
                               constrained: false, reserved: reserved, queueLength: 0, lastHeavyAdmissionAgoMilliseconds: nil, configuration: .standard, limits: CoordinatorLimits())
        }
        let full = WorkloadsListResult(workloads: (0..<200).map { work($0, .completed) }, queueLength: 0)
        let short = WorkloadsListResult(workloads: Array(full.workloads.prefix(199)), queueLength: 0)
        func read(_ list: WorkloadsListResult?, _ p: PolicyStatusResult?, leases: [LeaseRecord]? = []) -> AdvisorCoordination {
            .make(at: Date(), mode: .normal, devices: [], leases: leases, policy: p, workloads: list, pendingApprovals: 0)
        }
        XCTAssertEqual(read(full, policy(["build": 1])).activeWorkloads, 1, "the service's own count wins")
        XCTAssertEqual(read(nil, policy(["build": 1])).activeWorkloads, 1)
        XCTAssertNil(read(full, nil).activeWorkloads, "a full page proves nothing")
        XCTAssertEqual(read(short, nil).activeWorkloads, 0)
        XCTAssertEqual(read(WorkloadsListResult(workloads: [work(1, .running)], queueLength: 0), policy([:])).activeWorkloads, 1)
        XCTAssertEqual(read(full, policy([:])).activeWorkloads, 0)

        // Recommendations and the cleanup review take the same number.
        let now = Date(), inv = DemoStorageFixture.inventory(at: now)
        func eligible(_ c: AdvisorCoordination) -> Int {
            CleanupReviewBuilder.review(inv, context: CleanupReviewContext(leasedDevices: c.leasedDevices, managedDevices: c.managedDevices, runningWorkloads: c.activeWorkloads))
                .candidates.filter { $0.target.projectDirectory != nil && $0.cleanupClass == .potentiallyEligible }.count
        }
        XCTAssertGreaterThan(eligible(read(short, nil)), 0)
        XCTAssertEqual(eligible(read(full, nil)), 0)
        XCTAssertEqual(eligible(read(full, policy(["build": 1]))), 0)
        XCTAssertFalse(read(full, nil).useIsKnown)

        // The same for a full page of leases.
        let lease = LeaseRecord(id: "lse_x", deviceId: "D", sessionId: "ses_x", project: "p", epoch: 1, fence: 1, state: .active, endReason: nil, createdAt: now,
                                expiresAt: now, renewedAt: nil, endedAt: nil, ttlMilliseconds: 1, renewCount: 0)
        XCTAssertNil(read(short, nil, leases: Array(repeating: lease, count: 100)).leasedDevices)
        XCTAssertEqual(read(short, nil, leases: Array(repeating: lease, count: 99)).leasedDevices?.count, 1)

        // Through the socket, as the CLI reads it.
        try withService { socket, base in
            let list = try SRMJSON.encoder(pretty: false).encode(full)
            for (failing, answers, expected) in [(Set<String>(), ["policy.status": try SRMJSON.encoder(pretty: false).encode(policy(["build": 1]))], 1), (["policy.status"], [:], nil)]
                as [(Set<String>, [String: Data], Int?)] {
                let relay = try FailingRelay(path: base + "/relay.sock", to: socket, failing: failing, answers: answers.merging(["workloads.list": list]) { a, _ in a })
                defer { relay.stop() }
                XCTAssertEqual(try XCTUnwrap(RecommendationsCLI.observe(relay.path, deps())).activeWorkloads, expected)
            }
        }
    }

    private func withService(_ body: (_ socket: String, _ base: String) throws -> Void) throws {
        let base = "/private/tmp/adv-\(UUID().uuidString.prefix(8))"
        try FileManager.default.createDirectory(atPath: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: base) }
        let server = DaemonServer(configuration: DaemonConfiguration(stateDirectory: base + "/state", runtimeDirectory: base + "/run", namespaceKind: .test,
                                                                     fixture: nil, tickIntervalMilliseconds: 50),
                                  trustedSurface: .refuseAll)
        try server.start()
        defer { server.stop() }
        try body(base + "/run/" + SRMPaths.socketFileName, base)
    }

    /// A real isolated service behind a relay that lets single requests fail, like a busy store or a timeout would.
    func testAFailedServiceRequestStaysUnknown() throws {
        try withService { socket, base in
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
        let pool = try read(["pool.list", "production.status"])
        XCTAssertNil(pool.managedDevices)
        XCTAssertNil(pool.quarantinedDevices)
        XCTAssertNil(pool.pendingApprovals)
        for x in [leases, work, pool] {
            XCTAssertTrue(x.partial)
            XCTAssertFalse(x.useIsKnown)
        }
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

/// Forwards frames to a service; answers the `failing` methods with an error and those in `answers` with a given result.
final class FailingRelay: @unchecked Sendable {
    let path: String
    private let listener: Int32

    init(path: String, to target: String, failing: Set<String>, answers: [String: Data] = [:]) throws {
        self.path = path
        unlink(path)
        listener = try UnixSocket.listen(path: path)
        let listener = listener
        Thread {
            while let fd = try? UnixSocket.accept(listener, timeoutMilliseconds: 5_000) {
                Thread { Self.serve(fd, target, failing, answers) }.start()
            }
        }.start()
    }

    func stop() {
        shutdown(listener, SHUT_RDWR)
        close(listener)
        unlink(path)
    }

    private static func serve(_ fd: Int32, _ target: String, _ failing: Set<String>, _ answers: [String: Data]) {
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
            } else if let m = o["method"] as? String, let result = answers[m] {
                let head = #"{"v":\#(IPCProtocol.version),"id":"\#(o["id"] as? String ?? "")","ok":true,"result":"#
                guard write(fd, Data(head.utf8) + result + Data("}".utf8)) else { return }
            } else {
                guard write(up, request), let answer = read(up), write(fd, answer) else { return }
            }
        }
    }
}
