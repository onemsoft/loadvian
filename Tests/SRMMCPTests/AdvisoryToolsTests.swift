import Foundation
import XCTest
@testable import SRMCLI
import IPCKit
import SRMCore
@testable import SRMMCP
@testable import StorageKit

/// M12 (D-269, D-270): the advisory tools read, explain and refuse. A temporary home, no user data, no service unless named.
final class AdvisoryToolsTests: XCTestCase {
    private var root = ""

    override func setUpWithError() throws {
        if ScanAdmission.shared.lockDirectory != nil { ScanAdmission.shared = ScanAdmission(lockDirectory: nil) }
        let r = realpath(NSTemporaryDirectory(), nil)!
        root = String(cString: r) + "/adv-\(UUID().uuidString.prefix(8))"
        free(r)
        try FileManager.default.createDirectory(atPath: root + "/Applications", withIntermediateDirectories: true)
        for (rel, n) in [(".claude/projects/-Users-x-secret-client/chat-private.jsonl", 3_000), (".claude/settings.json", 20)] {
            let p = root + "/home/" + rel
            try FileManager.default.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: p, contents: Data("SECRET-CONTENT".utf8) + Data(repeating: 0x41, count: n))
        }
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: root) }

    private func server(pressure: MemoryPressureState = .normal) -> MCPServer {
        var d = CLIDependencies.live()
        let at = d.clock.now(), root = root
        d.storage = StorageEnvironment(
            resolver: StorageRootResolver(homeDirectory: root + "/home"), volume: { _ in nil }, runtimeImages: { .success([]) }, pressure: { pressure },
            activity: { ActivityObservation(observedAt: $0, xcodeRunning: nil, xcodebuildRunning: nil, xctestRunning: nil, simulatorAppRunning: nil,
                                            bootedDeviceCount: nil, source: "fixture") },
            environmentVariable: { _ in nil }, applicationDirectories: [root + "/Applications"], standaloneCodexLocations: [])
        d.inventory = { () async throws(DiagnosticError) -> SimulatorInventory in
            SimulatorInventory(runtimes: [], deviceTypes: [], devices: (1...3).map {
                SimulatorDevice(udid: "DE000000-0000-4000-8000-00000000000\($0)", name: "T\($0)", state: .shutdown, availability: .available, runtimeIdentifier: "r",
                                deviceTypeIdentifier: nil, lastUsedAt: nil, reportedDataSizeBytes: nil)
            }, issues: [], isPartial: true, source: "t", collectedAt: at)
        }
        d.providers = { [] }
        return MCPServer(socketPath: root + "/none.sock", coordinationEnabled: false, dependencies: d)
    }

    private func tool(_ s: MCPServer, _ name: String, _ args: [String: Any] = [:]) async throws -> (error: String?, out: [String: Any], text: String) {
        let msg: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": "tools/call",
                                  "params": ["name": name, "arguments": args, "_meta": MCPServerTests.meta] as [String: Any]]
        let handled = await s.handle(try JSONSerialization.data(withJSONObject: msg))
        let data = try XCTUnwrap(handled)
        let o = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let r = try XCTUnwrap(o["result"] as? [String: Any], "\(o)"), out = try XCTUnwrap(r["structuredContent"] as? [String: Any])
        return (r["isError"] as? Bool == true ? (out["error"] as? [String: Any])?["code"] as? String ?? "?" : nil, out, String(decoding: data, as: UTF8.self))
    }

    /// No tool takes a path, a budget, a profile or an approval, and none is a coordination tool.
    func testTheToolsTakeNothingThatCouldAct() {
        XCTAssertEqual(Toolbox.advisory.map(\.name), ["get_recommendations", "get_ai_workspace", "get_optimization_eligibility"])
        for t in Toolbox.advisory {
            XCTAssertFalse(t.coordination)
            XCTAssertTrue(Set(t.params.map(\.name)).isSubset(of: ["view", "limit"]), t.name)
        }
        XCTAssertLessThan(Toolbox.aiScanBudget.maxDurationSeconds, 60)
    }

    func testStorageAndReviewAreOneMeasurementWithoutPaths() async throws {
        let s = server()
        let storage = try await tool(s, "get_ai_workspace", ["view": "storage"])
        XCTAssertNil(storage.error, storage.text)
        let claude = try XCTUnwrap((storage.out["families"] as? [[String: Any]])?.first { $0["family"] as? String == "claude" })
        XCTAssertGreaterThan(claude["allocatedBytes"] as? Int ?? 0, 0)
        let review = try await tool(s, "get_ai_workspace", ["view": "cleanup", "limit": 1])
        XCTAssertNil(review.error, review.text)
        XCTAssertEqual(review.out["measuredAt"] as? String, storage.out["measuredAt"] as? String, "no second scan")
        XCTAssertEqual(review.out["executable"] as? Bool, false)
        XCTAssertEqual((review.out["plan"] as? [String: Any])?["executable"] as? Bool, false)
        XCTAssertEqual((review.out["items"] as? [Any])?.count, 1)
        let tools = try await tool(s, "get_ai_workspace", ["view": "tools"])
        XCTAssertNil(tools.error)
        for text in [storage.text, review.text, tools.text] {
            for leaked in [root, "secret-client", "chat-private", "SECRET-CONTENT", "/home/"] { XCTAssertFalse(text.contains(leaked), leaked) }
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: root + "/home/.claude/settings.json"))
    }

    func testPressureAndArgumentsAreRefused() async throws {
        for p in [MemoryPressureState.warning, .critical, .unknown(rawLevel: nil)] {
            for view in ["storage", "cleanup"] {
                let r = try await tool(server(pressure: p), "get_ai_workspace", ["view": view])
                XCTAssertNotNil(r.error, "\(p) \(view)")
                XCTAssertNil(r.out["families"])
            }
        }
        for args: [String: Any] in [[:], ["view": "files"], ["view": "storage", "path": "/etc"], ["view": "storage", "limit": 0]] {
            let r = try await tool(server(), "get_ai_workspace", args)
            XCTAssertEqual(r.error, "invalid_arguments", "\(args)")
        }
    }

    func testWithoutAServiceTheAnswerSaysSo() async throws {
        let s = server()
        for view in ["growth", "projects"] {
            let r = try await tool(s, "get_ai_workspace", ["view": view])
            XCTAssertEqual(r.error, "daemon_not_running")
            XCTAssertNotNil((r.out["error"] as? [String: Any])?["hint"])
        }
        let e = try await tool(s, "get_optimization_eligibility", ["limit": 2])
        XCTAssertNil(e.error, e.text)
        XCTAssertEqual(e.out["serviceObserved"] as? Bool, false)
        XCTAssertEqual(e.out["partial"] as? Bool, true)
        XCTAssertEqual(e.out["matched"] as? Int, 3)
        XCTAssertEqual(e.out["truncated"] as? Bool, true)
        let devices = try XCTUnwrap(e.out["simulators"] as? [[String: Any]])
        XCTAssertTrue(devices.allSatisfy { $0["previewPossible"] as? Bool == false && ($0["blockers"] as? [String])?.contains("service_unavailable") == true })
        let advice = try await tool(s, "get_recommendations")
        XCTAssertNil(advice.error, advice.text)
        XCTAssertTrue((advice.out["gaps"] as? [[String: Any]])?.contains { $0["code"] as? String == "service_not_observed" } == true)
    }

    /// Every state of the service has its own code and an explanation.
    func testServiceStatesAreDistinct() {
        for (state, code) in [(AIHistoryServiceState.notRunning, "daemon_not_running"), (.incompatible, "service_outdated"),
                              (.untrusted, "service_refused_client"), (.unavailable, "service_unavailable")] {
            let o = Toolbox.failure(DiagnosticError(code: .measurementUnavailable, message: "m", context: [AIHistoryServiceState.contextKey: state.rawValue]))
            let error = o.structured["error"] as? [String: Any]
            XCTAssertTrue(o.isError)
            XCTAssertEqual(error?["code"] as? String, code)
            XCTAssertNotNil(error?["hint"], code)
        }
    }

    /// The built `loadvian mcp` next to its own test service may read the totals.
    func testTheRealServerProcessReadsTotals() throws {
        let bin = MCPServerTests.products
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: bin.appendingPathComponent("loadviand").path), "loadviand not built")
        let base = "/tmp/adv.\(UUID().uuidString.prefix(8))"
        try FileManager.default.createDirectory(atPath: base, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(atPath: base) }
        func process(_ name: String, _ args: [String]) -> Process {
            let p = Process()
            p.executableURL = bin.appendingPathComponent(name)
            p.arguments = args
            p.standardError = FileHandle.nullDevice
            return p
        }
        let d = process("loadviand", ["run", "--state-dir", base + "/state", "--runtime-dir", base + "/run", "--test-namespace"])
        d.standardOutput = FileHandle.nullDevice
        try d.run()
        defer { d.terminate(); d.waitUntilExit() }
        let socket = base + "/run/" + SRMPaths.socketFileName
        let end = Date().addingTimeInterval(10)
        while Date() < end, !FileManager.default.fileExists(atPath: socket) { usleep(50_000) }
        let p = process("loadvian", ["mcp", "--socket", socket]), input = Pipe(), output = Pipe()
        p.standardInput = input
        p.standardOutput = output
        try p.run()
        let lines = [#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}"#,
                     #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
                     #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"get_ai_workspace","arguments":{"view":"growth"}}}"#]
        input.fileHandleForWriting.write(Data((lines.joined(separator: "\n") + "\n").utf8))
        try input.fileHandleForWriting.close()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        XCTAssertTrue(text.contains(#""savedMeasurements":0"#), text)
    }
}
