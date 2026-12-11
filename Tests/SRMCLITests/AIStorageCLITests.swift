import Darwin
import Foundation
import ResourceKit
@testable import SRMCLI
import SRMCore
@testable import StorageKit
import XCTest

/// M8-B: `loadvian storage ai` parsing and privacy-safe output (synthetic home only).
final class AIStorageCLITests: XCTestCase {
    private var root = ""

    override func setUpWithError() throws {
        ScanAdmission.isolateForUnitTests()
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("srm-cli-ai-\(UUID().uuidString)")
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

    private func deps(pressure: MemoryPressureState = .normal, env: [String: String] = [:]) throws -> CLIDependencies {
        try FileManager.default.createDirectory(atPath: root + "/home", withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: root + "/Applications", withIntermediateDirectories: true)
        let storage = StorageEnvironment(
            resolver: StorageRootResolver(homeDirectory: root + "/home"),
            volume: { _ in nil }, runtimeImages: { .success([]) }, pressure: { pressure },
            activity: { t in ActivityObservation(observedAt: t, xcodeRunning: nil, xcodebuildRunning: nil, xctestRunning: nil,
                                                 simulatorAppRunning: nil, bootedDeviceCount: nil, source: "fixture") },
            environmentVariable: { env[$0] },
            applicationDirectories: [root + "/Applications"], standaloneCodexLocations: [])
        let collector = HostCollector(probe: referenceProbe(pressure: 1), clock: FixedClock())
        return CLIDependencies(inventory: { () async throws(DiagnosticError) -> SimulatorInventory in
                                   throw DiagnosticError(code: .measurementUnavailable, message: "unused") },
                               xcode: { XcodeEnvironment(status: .developerDirectoryInvalid, developerDirectory: nil, xcodeVersion: nil,
                                                         buildVersion: nil, issues: [], collectedAt: FixedClock().now()) },
                               host: { collector.hostEnvironment() }, snapshot: { collector.resourceSnapshot() },
                               clock: FixedClock(), storage: storage)
    }

    func testParsingAcceptsOnlyValidProvidersAndOptions() {
        guard case .success(let i) = SRMCommandLine.parse(["storage", "ai", "scan", "--provider", "cursor", "--json"]) else {
            return XCTFail("parse")
        }
        XCTAssertEqual(i.command, .storageAIScan)
        XCTAssertEqual(i.options.providers, ["cursor"])
        if case .success = SRMCommandLine.parse(["storage", "ai", "scan", "--provider", "copilot"]) { XCTFail("unknown provider") }
        if case .success = SRMCommandLine.parse(["storage", "ai", "scan", "--category", "derived-data-index"]) {
            XCTFail("--category is not valid for storage ai scan")
        }
        if case .success = SRMCommandLine.parse(["storage", "ai", "providers", "--max-entries", "5000"]) {
            XCTFail("--max-entries is not valid for storage ai providers")
        }
        if case .success = SRMCommandLine.parse(["storage", "scan", "--provider", "claude"]) { XCTFail("--provider only for ai") }
        XCTAssertTrue(SRMCommandLine.helpText.contains("storage ai scan"))
    }

    func testScanJSONIsPrivacySafeAndKeepsUnavailableValues() async throws {
        try file(".claude/projects/-Users-someone-secret-client-project/abc123-session.jsonl", 2_000)
        try file(".claude/settings.json", 100)
        try file(".codex/auth.json", 50)
        try file(".codex/sessions/2026/12/11/rollout-private-id.jsonl", 3_000)
        let out = await SRMCommandLine.run(["storage", "ai", "scan", "--json"],
                                           dependencies: try deps(env: ["CODEX_HOME": "/"]))
        XCTAssertEqual(out.exitCode, .success, out.stderr)
        for secret in ["secret-client-project", "abc123", "rollout-private-id", "Users-someone", root] {
            XCTAssertFalse(out.stdout.contains(secret), secret)
        }
        let doc = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(out.stdout.utf8)) as? [String: Any])
        let data = try XCTUnwrap(doc["data"] as? [String: Any])
        let totals = try XCTUnwrap(data["totals"] as? [String: Any])
        let candidate = try XCTUnwrap(totals["candidateBytes"] as? [String: Any])
        XCTAssertEqual(candidate["validity"] as? String, "unsupported")
        XCTAssertNil(candidate["value"])
        XCTAssertEqual((data["cleanup"] as? [String: Any])?["capability"] as? String, "unsupported")
        let providers = try XCTUnwrap(data["providers"] as? [[String: Any]])
        XCTAssertTrue(providers.allSatisfy { ($0["discovery"] as? [String: Any])?["status"] as? String == "not_installed" })
        let codex = try XCTUnwrap(providers.first { ($0["discovery"] as? [String: Any])?["variant"] as? String == "codex-cli" })
        XCTAssertEqual(codex["assumedConfiguration"] as? String, "unknown")
        XCTAssertNil(codex["effectiveConfiguration"])
        XCTAssertEqual(codex["configurationEvidence"] as? String, "loadvian-process-environment-only")
        XCTAssertEqual(codex["runningProviderConfiguration"] as? String, "not_verified")
        let claude = try XCTUnwrap(providers.first { ($0["discovery"] as? [String: Any])?["variant"] as? String == "claude-code-cli" })
        XCTAssertEqual(claude["assumedConfiguration"] as? String, "assumed_default")
        XCTAssertTrue(out.stdout.contains("rejected_unsafe"))
        XCTAssertFalse(out.stdout.contains("\"value\" : \"/\""))
        let categories = try XCTUnwrap(data["categories"] as? [[String: Any]])
        XCTAssertTrue(categories.allSatisfy { $0["disposition"] as? String == "protected" })
        let cursor = try XCTUnwrap((data["families"] as? [[String: Any]])?.first { $0["family"] as? String == "cursor" })
        let cursorAllocated = try XCTUnwrap((cursor["measurement"] as? [String: Any])?["allocatedBytes"] as? [String: Any])
        XCTAssertNil(cursorAllocated["value"], "absent roots are not measured as zero")
    }

    func testScanIsRefusedUnderPressureAndProvidersNeedNoScan() async throws {
        let refused = await SRMCommandLine.run(["storage", "ai", "scan"], dependencies: try deps(pressure: .warning))
        XCTAssertEqual(refused.exitCode, .tempFailure)
        let providers = await SRMCommandLine.run(["storage", "ai", "providers"], dependencies: try deps(pressure: .warning))
        XCTAssertEqual(providers.exitCode, .success)
        XCTAssertTrue(providers.stdout.contains("Claude Code CLI"))
        XCTAssertTrue(providers.stdout.contains("not_installed"))
    }

    // MARK: M8-D review and plan

    func testReviewAndPlanParsing() {
        guard case .success(let i) = SRMCommandLine.parse(["storage", "ai", "review", "--provider", "cursor", "--older-than", "60"]) else {
            return XCTFail("parse")
        }
        XCTAssertEqual(i.command, .storageAIReview)
        XCTAssertEqual(i.options.olderThan, 60)
        guard case .success(let p) = SRMCommandLine.parse(["storage", "ai", "plan", "--older-than", "180", "--json"]) else {
            return XCTFail("parse plan")
        }
        XCTAssertEqual(p.command, .storageAIPlan)
        for bad in [["storage", "ai", "review", "--older-than", "0"], ["storage", "ai", "review", "--older-than", "3651"],
                    ["storage", "ai", "review", "--older-than", "30.5"], ["storage", "ai", "scan", "--older-than", "30"],
                    ["storage", "ai", "plan", "--save"], ["storage", "ai", "apply"], ["storage", "ai", "plan", "--force"]] {
            if case .success = SRMCommandLine.parse(bad) { XCTFail(bad.joined(separator: " ")) }
        }
        XCTAssertTrue(SRMCommandLine.helpText.contains("storage ai review"))
    }

    func testReviewAndPlanOutputIsPrivacySafeAndNeverExecutable() async throws {
        try file(".claude/projects/-Users-someone-secret-client-project/abc123-session.jsonl", 2_000)
        try file(".claude/debug/abc123-session-debug.txt", 500)
        try file(".codex/sessions/2026/12/11/rollout-private-id.jsonl", 3_000)
        try file(".local/share/claude/versions/2.1.300", 100)
        for args in [["storage", "ai", "review", "--json", "--older-than", "60"], ["storage", "ai", "plan", "--json"],
                     ["storage", "ai", "review"], ["storage", "ai", "plan"]] {
            let out = await SRMCommandLine.run(args, dependencies: try deps())
            XCTAssertEqual(out.exitCode, .success, out.stderr)
            for secret in ["secret-client-project", "abc123", "rollout-private-id", "Users-someone", root] {
                XCTAssertFalse(out.stdout.contains(secret), "\(args): \(secret)")
            }
        }
        let plan = await SRMCommandLine.run(["storage", "ai", "plan", "--json"], dependencies: try deps())
        let doc = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(plan.stdout.utf8)) as? [String: Any])
        let data = try XCTUnwrap(doc["data"] as? [String: Any])
        XCTAssertEqual(data["executable"] as? Bool, false)
        XCTAssertEqual(data["executionCapability"] as? String, "disabled")
        XCTAssertEqual(data["status"] as? String, "unsupported")
        XCTAssertEqual((data["entries"] as? [Any])?.count, 0)
        XCTAssertEqual(data["synthetic"] as? Bool, false)
        let review = await SRMCommandLine.run(["storage", "ai", "review", "--json"], dependencies: try deps())
        let rdata = try XCTUnwrap((try JSONSerialization.jsonObject(with: Data(review.stdout.utf8)) as? [String: Any])?["data"]
                                  as? [String: Any])
        XCTAssertEqual((rdata["counts"] as? [String: Any])?["verifiedCandidates"] as? Int, 0)
        XCTAssertEqual(rdata["thresholdDays"] as? Int, 90)
        let runtimes = try XCTUnwrap(rdata["runtimes"] as? [[String: Any]])
        XCTAssertEqual(runtimes.first?["version"] as? String, "2.1.300")
        XCTAssertEqual(runtimes.first?["disposition"] as? String, "review_required")
        // Refused under memory pressure like every detailed scan; nothing partial is invented.
        let refused = await SRMCommandLine.run(["storage", "ai", "review"], dependencies: try deps(pressure: .warning))
        XCTAssertNotEqual(refused.exitCode, .success)
    }
}
