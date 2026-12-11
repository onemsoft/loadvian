import Darwin
import Foundation
import IPCKit
import ResourceKit
@testable import SRMCLI
import SRMCore
@testable import StateStore
@testable import StorageKit
import XCTest

/// M8-E (D-189, D-190, D-193): the app's service over the M8-B/C/D engines, scan admission shared with the
/// CLI, and history only in an isolated namespace. Synthetic home only; no real provider data is read.
final class AIWorkspaceServiceTests: XCTestCase {
    private var root = ""

    override func setUpWithError() throws {
        ScanAdmission.isolateForUnitTests()
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("srm-ai-ws-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let r = realpath(base.path, nil)!
        root = String(cString: r)
        free(r)
        try FileManager.default.createDirectory(atPath: root + "/Applications", withIntermediateDirectories: true)
        for (rel, n) in [(".claude/projects/-Users-x-app/a.jsonl", 300), (".claude/settings.json", 20), (".codex/sessions/s1", 50)] {
            let p = root + "/home/" + rel
            try FileManager.default.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: p, contents: Data(repeating: 0x41, count: n))
        }
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: root) }

    private func env(pressure: MemoryPressureState = .normal) -> StorageEnvironment {
        StorageEnvironment(
            resolver: StorageRootResolver(homeDirectory: root + "/home"),
            volume: { _ in nil }, runtimeImages: { .success([]) }, pressure: { pressure },
            activity: { t in ActivityObservation(observedAt: t, xcodeRunning: nil, xcodebuildRunning: nil, xctestRunning: nil,
                                                 simulatorAppRunning: nil, bootedDeviceCount: nil, source: "fixture") },
            environmentVariable: { _ in nil },
            applicationDirectories: [root + "/Applications"], standaloneCodexLocations: [])
    }

    func testOneScanYieldsInventoryReviewAndANonExecutablePreview() async throws {
        let r = try await AIWorkspaceService.scan(env(), families: [], thresholdDays: 30, projects: nil).get()
        XCTAssertTrue(r.report.scan.performed)
        XCTAssertEqual(r.review.thresholdDays, 30)
        XCTAssertEqual(r.review.counts.verifiedCandidates, 0, "repository rules have no real candidates")
        XCTAssertFalse(r.preview.executable)
        XCTAssertEqual(r.preview.executionCapability, "disabled")
        XCTAssertNotEqual(r.review.estimate.status, "evaluated")
        XCTAssertTrue(r.review.artifacts.allSatisfy { $0.disposition != .verifiedCleanupCandidate })
        XCTAssertNil(r.report.totals.candidateBytes.value, "candidate bytes are unavailable, never 0")
        // Discovery alone never traverses.
        let d = AIWorkspaceService.discover(env(), families: [], now: Date())
        XCTAssertFalse(d.scan.performed)
        XCTAssertEqual(d.totals.measurement.completeness.status, .notScanned)
    }

    func testRefusalsAreExplicitAndPrecedeTraversal() async throws {
        let dir = root + "/admission"
        let otherProcess = ScanAdmission(lockDirectory: dir)
        try otherProcess.acquire()
        let gui = ScanAdmission(lockDirectory: dir)
        guard case .failure(let busy) = await AIWorkspaceService.scan(env(), families: [], thresholdDays: 90, projects: nil,
                                                                      admission: gui) else { return XCTFail("busy expected") }
        XCTAssertEqual(busy.context["reason"], ScanAdmission.Reason.busyOtherProcess.rawValue)
        otherProcess.release()

        // CLI and app share the same process-default admission: a held admission refuses the CLI review too.
        try ScanAdmission.shared.acquire()
        let cli = await SRMCommandLine.run(["storage", "ai", "review", "--json"], dependencies: deps())
        ScanAdmission.shared.release()
        XCTAssertNotEqual(cli.exitCode, .success)
        XCTAssertTrue(cli.stdout.contains("scan_busy_in_process"), cli.stdout)

        guard case .failure(let p) = await AIWorkspaceService.scan(env(pressure: .warning), families: [], thresholdDays: 90,
                                                                   projects: nil) else { return XCTFail("pressure") }
        XCTAssertEqual(p.code, .unsafeConditions)
        XCTAssertFalse(ScanAdmission.shared.isHeld)
        for bad in [0, 3_651] {
            guard case .failure(let e) = await AIWorkspaceService.scan(env(), families: [], thresholdDays: bad, projects: nil) else {
                return XCTFail("threshold \(bad)")
            }
            XCTAssertEqual(e.code, .usage)
        }
    }

    func testHistoryIsIsolatedAndProductionStoreIsNeverOpened() async throws {
        // RB-F1-01 (D-209): the release candidate may upgrade its own store, but this offline path still never
        // opens the production directory; production history goes through the service.
        XCTAssertTrue(StateStore.defaultNamespaceUpgradeAuthorized)
        guard case .failure(let prod) = AIWorkspaceHistory(stateDirectory: SRMPaths.defaultStateDirectory()).load() else {
            return XCTFail("production store must be refused")
        }
        XCTAssertEqual(prod.code, .operationDisabled)

        let history = AIWorkspaceHistory(stateDirectory: root + "/state")
        let project = root + "/projects/app"
        try FileManager.default.createDirectory(atPath: project, withIntermediateDirectories: true)
        guard case .failure = history.register(name: "Home", root: NSHomeDirectory(), provider: nil) else {
            return XCTFail("home folder is too broad")
        }
        let id = try history.register(name: "App", root: project, provider: .claude).get()
        let result = try await AIWorkspaceService.scan(env(), families: [], thresholdDays: 90,
                                                       projects: try history.projects().get()).get()
        let saved = try history.save(result, scanID: "scan_test1").get()
        XCTAssertTrue(saved.saved)
        let state = try history.load().get()
        XCTAssertEqual(state.projects.map(\.id), [id])
        XCTAssertEqual(state.growth[.claude]?.first?.status, .insufficientHistory, "one snapshot is not history")
        XCTAssertEqual(state.growth[.claude]?.count, AIWorkspaceHistory.growthWindows.count)

        try history.unregister(id: id).get()
        XCTAssertTrue(FileManager.default.fileExists(atPath: project), "removing a registration touches no file")
        XCTAssertGreaterThan(try history.reset().get(), 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root + "/home/.claude/settings.json"), "provider data untouched")
        XCTAssertEqual(try history.load().get().snapshots.values.reduce(0) { $0 + $1.count }, 0)
    }

    /// M8-F.1 (D-200): a history payload of another version is never reinterpreted; it is skipped and counted.
    func testHistoryPayloadOfAnotherVersionIsSkippedAndCounted() async throws {
        let history = AIWorkspaceHistory(stateDirectory: root + "/state")
        let result = try await AIWorkspaceService.scan(env(), families: [], thresholdDays: 90, projects: []).get()
        XCTAssertTrue(try history.save(result, scanID: "scan_v").get().saved)
        let saved = try history.load().get().snapshots.values.reduce(0) { $0 + $1.count }
        XCTAssertGreaterThan(saved, 0)
        let c = try SQLiteConnection(path: root + "/state/" + SRMPaths.databaseFileName, create: false)
        let changed = try c.run("UPDATE ai_storage_snapshots SET payload = replace(payload, '\"payloadVersion\":1', '\"payloadVersion\":2')")
        c.close()
        XCTAssertEqual(changed, saved)
        let state = try history.load().get()
        XCTAssertEqual(state.snapshots.values.reduce(0) { $0 + $1.count }, 0)
        XCTAssertEqual(state.undecodableSnapshots, saved)
    }

    private func deps() -> CLIDependencies {
        let collector = HostCollector(probe: referenceProbe(pressure: 1), clock: FixedClock())
        return CLIDependencies(inventory: { () async throws(DiagnosticError) -> SimulatorInventory in
                                   throw DiagnosticError(code: .measurementUnavailable, message: "unused") },
                               xcode: { XcodeEnvironment(status: .developerDirectoryInvalid, developerDirectory: nil, xcodeVersion: nil,
                                                         buildVersion: nil, issues: [], collectedAt: FixedClock().now()) },
                               host: { collector.hostEnvironment() }, snapshot: { collector.resourceSnapshot() },
                               clock: FixedClock(), storage: env())
    }
}
