import Darwin
import Foundation
import IPCKit
import ResourceKit
import SRMAppCore
import SRMCLI
import SRMCore
import StorageKit
import XCTest

/// M8-E (D-191–D-195): AI Workspace presentation decisions. Synthetic home only.
final class AIWorkspacePresentationTests: XCTestCase {
    private var root = ""

    override func setUpWithError() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("srm-ai-ui-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let r = realpath(base.path, nil)!
        root = String(cString: r)
        free(r)
        try FileManager.default.createDirectory(atPath: root + "/Applications", withIntermediateDirectories: true)
        let p = root + "/home/.claude/projects/-Users-x-app/a.jsonl"
        try FileManager.default.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: p, contents: Data(repeating: 1, count: 100))
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: root) }

    private var env: StorageEnvironment {
        StorageEnvironment(
            resolver: StorageRootResolver(homeDirectory: root + "/home"),
            volume: { _ in nil }, runtimeImages: { .success([]) }, pressure: { .normal },
            activity: { t in ActivityObservation(observedAt: t, xcodeRunning: nil, xcodebuildRunning: nil, xctestRunning: nil,
                                                 simulatorAppRunning: nil, bootedDeviceCount: nil, source: "fixture") },
            environmentVariable: { _ in nil }, applicationDirectories: [root + "/Applications"], standaloneCodexLocations: [])
    }

    private func scan(_ days: Int = 90) async throws -> AIWorkspaceScanResult {
        try await AIWorkspaceService.scan(env, families: [], thresholdDays: days, projects: nil,
                                          admission: ScanAdmission(lockDirectory: root + "/lock")).get()
    }

    func testRefusalsMapToExplicitPhases() {
        func e(_ code: DiagnosticCode, _ reason: String? = nil) -> DiagnosticError {
            DiagnosticError(code: code, message: "x", context: reason.map { ["reason": $0] } ?? [:])
        }
        XCTAssertEqual(AIScanPhase.refusal(ScanAdmission.busy), .busy)
        XCTAssertEqual(AIScanPhase.refusal(ScanAdmission.busyElsewhere(holderPID: 1)), .busy)
        XCTAssertEqual(AIScanPhase.refusal(e(.unsafeConditions, ScanAdmission.Reason.lockUnavailable.rawValue)), .failed)
        XCTAssertEqual(AIScanPhase.refusal(e(.unsafeConditions)), .pressureDenied)
        XCTAssertEqual(AIScanPhase.refusal(e(.permissionDenied)), .permissionDenied)
        XCTAssertEqual(AIScanPhase.refusal(e(.commandCancelled)), .cancelled)
        XCTAssertEqual(AIScanPhase.refusal(e(.internalError)), .failed)
        XCTAssertTrue(AIScanPhase.scanning.isRunning)
        XCTAssertFalse(AIScanPhase.pressureDenied.isRunning)
    }

    func testStaleScanResultsNeverOverwriteNewerOnes() {
        var g = AIScanGeneration()
        let first = g.next()
        let second = g.next()
        XCTAssertFalse(g.isCurrent(first))
        XCTAssertTrue(g.isCurrent(second))
    }

    /// M8-F.2A (D-204): production history goes through the service; the app never opens a store itself there.
    func testHistoryGateNeverOpensProductionAndIsolatedDirectoryIsOutsideProduction() throws {
        let sock = "/tmp/loadvian-test.sock"
        XCTAssertEqual(AIHistoryFeatureGate.availability(environment: [AIHistoryFeatureGate.environmentKey: "1"], demo: true,
                                                         socketPath: sock), .demo)
        XCTAssertNil(AIHistoryAvailability.demo.history, "demo shows no real history")
        XCTAssertEqual(AIHistoryFeatureGate.availability(environment: [:], demo: false, socketPath: sock, compiledIn: true),
                       .service(socketPath: sock))
        XCTAssertEqual(AIHistoryFeatureGate.availability(environment: [AIHistoryFeatureGate.environmentKey: "1"], demo: false,
                                                         socketPath: sock, compiledIn: false), .service(socketPath: sock),
                       "release builds always use the service")
        XCTAssertEqual(AIHistoryAvailability.service(socketPath: sock).history?.backend, .service(socketPath: sock))
        guard case .isolatedDevelopment(let dir) = AIHistoryFeatureGate.availability(
            environment: [AIHistoryFeatureGate.environmentKey: "1"], demo: false, socketPath: sock, compiledIn: true) else {
            return XCTFail()
        }
        XCTAssertNoThrow(try NamespaceIsolation.validateTest(stateDirectory: dir, runtimeDirectory: nil, production: .system))
        // Regression (M8-E real-app check): `SecureDirectory.ensure(create: true)` creates one level only, so the
        // parent of the isolated directory must already exist, or history fails with permission_denied.
        var isDir: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: (dir as NSString).deletingLastPathComponent, isDirectory: &isDir))
        XCTAssertTrue(isDir.boolValue)
    }

    func testDiscoveryShowsUnavailableNotZeroAndScanShowsMeasuredValues() async throws {
        let d = AIWorkspaceSummary.make(AIWorkspaceService.discover(env, families: [], now: Date()))
        XCTAssertFalse(d.scanned)
        XCTAssertNil(d.allocated.bytes, "not scanned is unavailable, never 0")
        XCTAssertNil(d.protected.bytes)
        XCTAssertEqual(d.familyCount, 3)
        XCTAssertEqual(d.totalVariants, 5)
        let s = AIWorkspaceSummary.make(try await scan().report)
        XCTAssertTrue(s.scanned)
        XCTAssertNotNil(s.allocated.bytes)
        XCTAssertEqual(AIByteValue(.missing(unit: "bytes", source: "x", validity: .unavailable)).bytes, nil)
    }

    func testThresholdSemanticsRequireARescanForADifferentValue() async throws {
        let r = try await scan(60)
        XCTAssertEqual(AIThresholdState.evaluate(selected: 60, review: r.review), .exact(days: 60, reference: r.review.reference))
        XCTAssertEqual(AIThresholdState.evaluate(selected: 30, review: r.review), .rescanRequired(selected: 30, scanned: 60))
        XCTAssertEqual(AIThresholdState.evaluate(selected: 30, review: nil), .notScanned(selected: 30))
        XCTAssertEqual(AIThresholdState.evaluate(selected: 0, review: r.review), .invalid)
        XCTAssertEqual(AIThresholdState.evaluate(selected: 3_651, review: r.review), .invalid)
    }

    func testNothingIsSelectableAndThePreviewIsNeverExecutable() async throws {
        let r = try await scan()
        XCTAssertFalse(r.review.artifacts.isEmpty)
        for a in r.review.artifacts {
            XCTAssertFalse(AIReviewFilter.isSelectable(a))
            if a.disposition != .verifiedCleanupCandidate {
                XCTAssertFalse(AIReviewFilter.isSelectable(a, executionAuthorized: true),
                               "protected, unknown and review-required observations are never selectable")
            }
        }
        let p = AIPreviewPresentation.make(r.preview, review: r.review)
        XCTAssertFalse(p.executable)
        XCTAssertEqual(p.executionCapability, "disabled")
        XCTAssertTrue(p.zeroIsNotAFinding, "unsupported evaluation is not a verified zero")
        var f = AIReviewFilter()
        f.dispositions = [.verifiedCleanupCandidate]
        XCTAssertTrue(f.apply(r.review.artifacts).isEmpty)
        f = AIReviewFilter()
        f.families = [.cursor]
        XCTAssertTrue(f.apply(r.review.artifacts).allSatisfy { $0.family == .cursor })
    }

    func testHistoryPointsArePlottedOnlyFromSavedSnapshotsAndPathsStayPrivate() async throws {
        let r = try await scan()
        let snaps = AISnapshotBuilder.snapshots(from: r.report, scanID: "s1", startedAt: r.startedAt, completedAt: r.completedAt,
                                                privateMeasured: true)
        let grouped = Dictionary(grouping: snaps, by: \.family)
        let points = AIHistoryPoint.points(grouped)
        XCTAssertEqual(points.count, snaps.filter { $0.measurement.allocatedBytes != nil }.count)
        XCTAssertTrue(AIHistoryPoint.points([:]).isEmpty)
        XCTAssertEqual(AIPrivacy.displayLocation("~/.claude"), "~/.claude")
        XCTAssertEqual(AIPrivacy.displayLocation("/Users/someone/private/thing"), "…/thing")
        // Review rows expose display locations only, never raw scopes or absolute home paths.
        XCTAssertTrue(r.review.artifacts.allSatisfy { !AIPrivacy.displayLocation($0.rootLocation).contains(root) })
    }
    /// M8-F.1 (D-199): memory pressure, host thresholds and the resource policy are reported separately.
    func testResourceDenialsAreDistinguished() {
        XCTAssertEqual(AIResourceDenial.classify(memoryPressure: .warning, hostCondition: .warning), .memoryPressure)
        XCTAssertEqual(AIResourceDenial.classify(memoryPressure: .normal, hostCondition: .warning), .hostResources)
        XCTAssertEqual(AIResourceDenial.classify(memoryPressure: .normal, hostCondition: .policyConstrained), .resourcePolicy)
        XCTAssertEqual(AIResourceDenial.classify(memoryPressure: nil, hostCondition: .critical), .hostResources)
        let engine = ScanPolicy.detailedScanRefusal(.warning)!
        XCTAssertEqual(AIResourceDenial.classify(engine), .memoryPressure)
        XCTAssertEqual(AIScanPhase.refusal(engine), .pressureDenied)
        XCTAssertNil(AIResourceDenial.classify(ScanAdmission.busy), "busy is not a resource denial")
    }
}
