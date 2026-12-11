import Darwin
import Foundation
import IPCKit
import ResourceKit
@testable import SRMCLI
import SRMCore
@testable import StorageKit
import XCTest

/// M8-C: `storage ai scan --save`, history, growth, age and the project registry through the CLI, against an
/// isolated test-namespace store in a temporary directory (synthetic home only; production never opened).
final class AIHistoryCLITests: XCTestCase {
    private var root = ""
    private var stateDir: String { root + "/state" }

    override func setUpWithError() throws {
        ScanAdmission.isolateForUnitTests()
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("srm-cli-aih-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let r = realpath(base.path, nil)!
        root = String(cString: r)
        free(r)
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: root) }

    private func file(_ rel: String, _ bytes: Int) throws {
        let p = root + "/home/" + rel
        try FileManager.default.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: p, contents: Data(repeating: 0x41, count: bytes))
    }

    private func deps() throws -> CLIDependencies {
        try FileManager.default.createDirectory(atPath: root + "/home", withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: root + "/Applications", withIntermediateDirectories: true)
        let storage = StorageEnvironment(
            resolver: StorageRootResolver(homeDirectory: root + "/home"),
            volume: { _ in nil }, runtimeImages: { .success([]) }, pressure: { .normal },
            activity: { t in ActivityObservation(observedAt: t, xcodeRunning: nil, xcodebuildRunning: nil, xctestRunning: nil,
                                                 simulatorAppRunning: nil, bootedDeviceCount: nil, source: "fixture") },
            applicationDirectories: [root + "/Applications"], standaloneCodexLocations: [])
        let collector = HostCollector(probe: referenceProbe(pressure: 1), clock: FixedClock())
        return CLIDependencies(inventory: { () async throws(DiagnosticError) -> SimulatorInventory in
                                   throw DiagnosticError(code: .measurementUnavailable, message: "unused") },
                               xcode: { XcodeEnvironment(status: .developerDirectoryInvalid, developerDirectory: nil, xcodeVersion: nil,
                                                         buildVersion: nil, issues: [], collectedAt: FixedClock().now()) },
                               host: { collector.hostEnvironment() }, snapshot: { collector.resourceSnapshot() },
                               clock: FixedClock(), storage: storage, socketPath: { "/var/empty/loadvian-test-none.sock" })
    }

    private func run(_ args: [String]) async throws -> CLIOutput {
        await SRMCommandLine.run(args, dependencies: try deps())
    }

    private func store(_ args: [String]) -> [String] { args + ["--test-namespace", "--state-dir", stateDir, "--json"] }

    private func data(_ out: CLIOutput) throws -> [String: Any] {
        let doc = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(out.stdout.utf8)) as? [String: Any])
        return try XCTUnwrap(doc["data"] as? [String: Any])
    }

    /// M8-F.2A (D-204): without `--test-namespace` history goes to the service (here: none listening, never the
    /// real one); `--state-dir` alone is refused; the production directory is never opened directly.
    func testHistoryUsesTheServiceOrAnIsolatedTestNamespaceAndNeverOpensProduction() async throws {
        for args in [["storage", "ai", "history"], ["storage", "ai", "projects", "list"], ["storage", "ai", "scan", "--save"]] {
            let out = try await run(args)
            XCTAssertEqual(out.exitCode, .unavailable, args.joined(separator: " "))
            XCTAssertTrue(out.stderr.contains("service is not running"), out.stderr)
        }
        let growth = try await run(["storage", "ai", "growth", "--state-dir", stateDir])
        XCTAssertEqual(growth.exitCode, .unavailable)
        XCTAssertTrue(growth.stderr.contains("test namespace"), growth.stderr)
        let mixed = try await run(["storage", "ai", "history", "--socket", root + "/x.sock", "--test-namespace", "--state-dir", stateDir])
        XCTAssertEqual(mixed.exitCode, .usage)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stateDir), "nothing is created without a test namespace")
        let prod = try await run(["storage", "ai", "history", "--test-namespace", "--state-dir", SRMPaths.defaultStateDirectory()])
        XCTAssertEqual(prod.exitCode, .unavailable)
        XCTAssertTrue(prod.stderr.contains("overlaps a production location"), prod.stderr)
    }

    /// TD-M8F2C-04 (D-212): history, growth and age JSON carry the measurement origin. The offline isolated
    /// store validates nothing, so it reports no service provenance.
    func testIsolatedHistoryJSONReportsMeasurementOriginWithoutServiceValidation() async throws {
        for cmd in [["storage", "ai", "history"], ["storage", "ai", "growth"], ["storage", "ai", "age"]] {
            let out = try await run(store(cmd))
            let origin = try XCTUnwrap(try data(out)["measurementOrigin"] as? [String: Any], cmd.joined(separator: " "))
            XCTAssertNil(origin["provenance"])
            XCTAssertEqual(origin["measuredBy"] as? String, "client")
            XCTAssertEqual(origin["serviceStructuralValidation"] as? Bool, false)
            XCTAssertEqual(origin["serviceMeasured"] as? Bool, false)
        }
    }

    func testScanWithoutSaveWritesNothingAndSaysSo() async throws {
        try file(".claude/settings.json", 10)
        let out = try await run(["storage", "ai", "scan", "--json"])
        XCTAssertEqual(out.exitCode, .success, out.stderr)
        let history = try XCTUnwrap(try data(out)["history"] as? [String: Any])
        XCTAssertEqual(history["saved"] as? Bool, false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stateDir))
    }

    func testRegisterScanSaveHistoryGrowthAgeAndUnregister() async throws {
        let project = root + "/work/secret-client.app"
        try FileManager.default.createDirectory(atPath: project, withIntermediateDirectories: true)
        let encoded = AIProjectNameEncoding.comparisonKey(project)
        try file(".claude/projects/\(encoded)/session-private-id.jsonl", 3_000)
        try file(".claude/settings.json", 10)

        let reg = try await run(store(["storage", "ai", "projects", "register", "--name", "Client", "--root", project]))
        XCTAssertEqual(reg.exitCode, .success, reg.stderr)
        let projectID = try XCTUnwrap(try data(reg)["projectID"] as? String)
        let dup = try await run(store(["storage", "ai", "projects", "register", "--name", "Again", "--root", project]))
        XCTAssertEqual(dup.exitCode, .usage)
        let broad = try await run(store(["storage", "ai", "projects", "register", "--name", "Root", "--root", "/"]))
        XCTAssertEqual(broad.exitCode, .usage)

        let scan = try await run(store(["storage", "ai", "scan", "--save", "--provider", "claude"]))
        XCTAssertEqual(scan.exitCode, .success, scan.stderr)
        let scanData = try data(scan)
        let history = try XCTUnwrap(scanData["history"] as? [String: Any])
        XCTAssertEqual(history["saved"] as? Bool, true)
        XCTAssertEqual((history["snapshotIDs"] as? [String])?.count, 1)
        let attribution = try XCTUnwrap(scanData["attribution"] as? [String: Any])
        XCTAssertEqual(attribution["evaluated"] as? Bool, true)

        let list = try await run(store(["storage", "ai", "projects", "list"]))
        XCTAssertEqual(list.exitCode, .success, list.stderr)
        let rows = try XCTUnwrap(try data(list)["projects"] as? [[String: Any]])
        XCTAssertEqual(rows.first?["projectID"] as? String, projectID)
        XCTAssertEqual(rows.first?["attribution"] as? String, "probable")

        let hist = try await run(store(["storage", "ai", "history"]))
        XCTAssertEqual(hist.exitCode, .success, hist.stderr)
        XCTAssertEqual((try data(hist)["snapshots"] as? [Any])?.count, 1)

        let growth = try await run(store(["storage", "ai", "growth", "--provider", "claude", "--window", "7"]))
        let g = try XCTUnwrap((try data(growth)["growth"] as? [[String: Any]])?.first)
        XCTAssertEqual(g["status"] as? String, "insufficient_history")
        XCTAssertEqual((g["scopes"] as? [Any])?.count, 0)

        let age = try await run(store(["storage", "ai", "age", "--provider", "claude"]))
        XCTAssertEqual(age.exitCode, .success, age.stderr)
        XCTAssertTrue(age.stdout.contains("modification-time"))

        for out in [reg, scan, list, hist, growth, age] {
            for leaked in ["secret-client", "session-private-id", encoded, root] {
                XCTAssertFalse(out.stdout.contains(leaked), leaked)
            }
        }

        let reset = try await run(store(["storage", "ai", "history", "reset"]))
        XCTAssertEqual(reset.exitCode, .usage, "reset needs explicit --confirm")
        let confirmed = try await run(store(["storage", "ai", "history", "reset", "--confirm"]))
        XCTAssertEqual(try data(confirmed)["deletedSnapshots"] as? Int, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root + "/home/.claude/projects/\(encoded)/session-private-id.jsonl"),
                      "provider data is never touched")

        let unreg = try await run(store(["storage", "ai", "projects", "unregister", "--id", projectID]))
        XCTAssertEqual(unreg.exitCode, .success, unreg.stderr)
        XCTAssertTrue(FileManager.default.fileExists(atPath: project), "project files are never touched")
    }

    func testRunningDaemonLockMeansNoOfflineAccess() async throws {
        try FileManager.default.createDirectory(atPath: stateDir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let lock = try InstanceLock.acquire(path: stateDir + "/" + SRMPaths.lockFileName)
        defer { lock.release() }
        let out = try await run(store(["storage", "ai", "history"]))
        XCTAssertEqual(out.exitCode, .unavailable)
        XCTAssertTrue(out.stderr.contains("instance lock"), out.stderr)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stateDir + "/" + SRMPaths.databaseFileName))
    }
}
