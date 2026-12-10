import Darwin
import Foundation
import XCTest
import IPCKit
import PolicyKit
import SRMCLI
import SRMDaemon
@testable import SRMMCP

/// M4-A targeted verification: protocol negotiation, invalid requests, representative read-only
/// tools, daemon disconnection, credential safety and one synthetic coordination workflow.
/// Daemons are test-owned `loadviand --test-namespace` children in private /tmp directories; no simulator
/// is booted and nothing is built or executed.
final class MCPServerTests: XCTestCase {
    var root = ""
    var daemon: Process?
    var socket: String { root + "/run/" + SRMPaths.socketFileName }

    static var products: URL { Bundle(for: MCPServerTests.self).bundleURL.deletingLastPathComponent() }

    override func setUpWithError() throws {
        var template = Array("/tmp/srmmcp.XXXXXX".utf8CString)
        root = template.withUnsafeMutableBufferPointer { mkdtemp($0.baseAddress!) }.map { String(cString: $0) } ?? ""
        XCTAssertFalse(root.isEmpty)
    }

    override func tearDown() {
        if let d = daemon, d.isRunning { d.terminate(); d.waitUntilExit() } // our own child only
        daemon = nil
        try? FileManager.default.removeItem(atPath: root)
    }

    // MARK: - Helpers

    func startDaemon() throws {
        let srmd = Self.products.appendingPathComponent("loadviand")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: srmd.path), "loadviand not built")
        let pool = PoolFixture(devices: [PoolFixture.Device(id: "synthetic-0", name: "Synthetic 0", pool: "p")])
        try JSONEncoder().encode(pool).write(to: URL(fileURLWithPath: root + "/pool.json"))
        let signals = HostSignals(pressure: .normal, swapOutBytesPerSecond: 0, cpuBusyPercent: 10,
                                  diskAvailableBytes: 200 * 1_073_741_824)
        try JSONEncoder().encode(signals).write(to: URL(fileURLWithPath: root + "/signals.json"))
        let p = Process()
        p.executableURL = srmd
        p.arguments = ["run", "--state-dir", root + "/state", "--runtime-dir", root + "/run", "--test-namespace",
                       "--tick-ms", "20", "--fixture", root + "/pool.json",
                       "--policy-fixture", root + "/signals.json"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        daemon = p
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            if let c = try? IPCClient(socketPath: socket),
               case .success? = try? c.call(.daemonHello, EmptyParams(), as: HelloResult.self) { return }
            usleep(50_000)
        }
        XCTFail("daemon did not come up")
    }

    func server(coordination: Bool = false) -> MCPServer {
        MCPServer(socketPath: socket, coordinationEnabled: coordination, dependencies: .live())
    }

    static var meta: [String: Any] { ["io.modelcontextprotocol/protocolVersion": "2026-07-28",
                                      "io.modelcontextprotocol/clientCapabilities": [String: Any]()] }

    func send(_ s: MCPServer, _ method: String, _ params: [String: Any]? = nil, id: Any = 1,
              modern: Bool = true) async throws -> [String: Any] {
        var p = params ?? [:]
        if modern { p["_meta"] = Self.meta }
        let msg: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method, "params": p]
        let handled = await s.handle(try JSONSerialization.data(withJSONObject: msg))
        let out = try XCTUnwrap(handled)
        XCTAssertFalse(out.contains(0x0A), "a stdio message must not contain a newline")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: out) as? [String: Any])
    }

    func tool(_ s: MCPServer, _ name: String, _ args: [String: Any] = [:]) async throws -> (Bool, [String: Any]) {
        let r = try await send(s, "tools/call", ["name": name, "arguments": args])
        let result = try XCTUnwrap(r["result"] as? [String: Any], "\(r)")
        let structured = try XCTUnwrap(result["structuredContent"] as? [String: Any])
        // The text block mirrors the structured content.
        let text = try XCTUnwrap(((result["content"] as? [[String: Any]])?.first)?["text"] as? String)
        XCTAssertEqual(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? NSDictionary, structured as NSDictionary)
        XCTAssertNil(Self.findKey("token", in: structured), "no credential may appear in tool output")
        return (result["isError"] as? Bool ?? true, structured)
    }

    static func findKey(_ key: String, in v: Any) -> Any? {
        if let d = v as? [String: Any] {
            if let x = d[key] { return x }
            for x in d.values { if let f = findKey(key, in: x) { return f } }
        }
        if let a = v as? [Any] { for x in a { if let f = findKey(key, in: x) { return f } } }
        return nil
    }

    func errorCode(_ r: [String: Any]) -> Int? { (r["error"] as? [String: Any])?["code"] as? Int }

    // MARK: - Protocol

    func testHandshakeAndModernNegotiation() async throws {
        let s = server()
        // Modern request before anything else: version and capabilities come from _meta.
        let discover = try await send(s, "server/discover")
        let d = try XCTUnwrap(discover["result"] as? [String: Any])
        XCTAssertEqual(d["resultType"] as? String, "complete")
        XCTAssertEqual(d["supportedVersions"] as? [String], MCPProtocol.supportedVersions)
        XCTAssertNotNil((d["capabilities"] as? [String: Any])?["tools"])
        XCTAssertEqual(d["cacheScope"] as? String, "private")
        // Unsupported modern version → -32022 with the supported list.
        var p: [String: Any] = ["_meta": ["io.modelcontextprotocol/protocolVersion": "2099-01-01",
                                          "io.modelcontextprotocol/clientCapabilities": [String: Any]()]]
        let bad = try await send(s, "tools/list", p, modern: false)
        XCTAssertEqual(errorCode(bad), -32022)
        XCTAssertEqual(((bad["error"] as? [String: Any])?["data"] as? [String: Any])?["requested"] as? String, "2099-01-01")
        // Missing _meta without a handshake → invalid params.
        do { let r = try await send(s, "tools/list", modern: false); XCTAssertEqual(errorCode(r), -32602) }
        // Missing capabilities → invalid params.
        p = ["_meta": ["io.modelcontextprotocol/protocolVersion": "2026-07-28"]]
        do { let r = try await send(s, "tools/list", p, modern: false); XCTAssertEqual(errorCode(r), -32602) }
        // Handshake era: echo a supported version, otherwise offer the newest handshake version.
        let initOld = try await send(s, "initialize", ["protocolVersion": "2025-06-18", "capabilities": [String: Any](),
                                                        "clientInfo": ["name": "t", "version": "1"]], modern: false)
        XCTAssertEqual((initOld["result"] as? [String: Any])?["protocolVersion"] as? String, "2025-06-18")
        let initNew = try await send(s, "initialize", ["protocolVersion": "1999-01-01", "capabilities": [String: Any]()],
                                     id: "x", modern: false)
        XCTAssertEqual(initNew["id"] as? String, "x")
        let ir = try XCTUnwrap(initNew["result"] as? [String: Any])
        XCTAssertEqual(ir["protocolVersion"] as? String, "2025-11-25")
        XCTAssertEqual((ir["serverInfo"] as? [String: Any])?["name"] as? String, "loadvian")
        XCTAssertNil(ir["resultType"])
        // After the handshake, requests without _meta work; notifications get no response.
        let note = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "method": "notifications/initialized"])
        let none = await s.handle(note)
        XCTAssertNil(none)
        let list = try await send(s, "tools/list", modern: false)
        let tools = try XCTUnwrap((list["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        XCTAssertEqual(tools.count, 13, "read-only surface only by default")
        for t in tools {
            XCTAssertEqual((t["inputSchema"] as? [String: Any])?["type"] as? String, "object")
            XCTAssertEqual((t["annotations"] as? [String: Any])?["readOnlyHint"] as? Bool, true)
        }
        let pong = try await send(s, "ping", modern: false)
        XCTAssertEqual(pong["result"] as? NSDictionary, [:])
    }

    func testInvalidAndUnknownRequests() async throws {
        let s = server()
        func raw(_ text: String) async throws -> [String: Any] {
            let handled = await s.handle(Data(text.utf8))
            let out = try XCTUnwrap(handled)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: out) as? [String: Any])
        }
        do { let r = try await raw("{not json"); XCTAssertEqual(errorCode(r), -32700) }
        do { let r = try await raw("[{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}]"); XCTAssertEqual(errorCode(r), -32600) }
        do { let r = try await raw("{\"jsonrpc\":\"1.0\",\"id\":1,\"method\":\"ping\"}"); XCTAssertEqual(errorCode(r), -32600) }
        do { let r = try await raw("{\"jsonrpc\":\"2.0\",\"id\":true,\"method\":\"ping\"}"); XCTAssertEqual(errorCode(r), -32600) }
        do { let r = try await send(s, "resources/list"); XCTAssertEqual(errorCode(r), -32601) }
        do { let r = try await send(s, "tools/call", ["name": "run_shell", "arguments": [String: Any]()]); XCTAssertEqual(errorCode(r), -32602) }
        // Coordination tools are not exposed without --enable-coordination.
        let hidden = try await send(s, "tools/call", ["name": "submit_workload",
                                                      "arguments": ["category": "build", "project": "p"]])
        XCTAssertEqual(errorCode(hidden), -32602)
        do { let r = try await send(s, "tools/list", ["cursor": "abc"]); XCTAssertEqual(errorCode(r), -32602) }
        // Invalid arguments are tool execution errors (isError), checked before any handler runs.
        for args: [String: Any] in [["path": "/etc"], ["limit": 0], ["limit": "5"], ["limit": 1.5], ["limit": true]] {
            let (isError, out) = try await tool(s, "list_leases", args)
            XCTAssertTrue(isError, "\(args)")
            XCTAssertEqual((out["error"] as? [String: Any])?["code"] as? String, "invalid_arguments")
        }
        let (isError, out) = try await tool(s, "evaluate_workload", ["category": "build", "project": "bad project!"])
        XCTAssertTrue(isError)
        XCTAssertEqual((out["error"] as? [String: Any])?["code"] as? String, "invalid_arguments")
        // Oversized line is refused without parsing.
        let big = await s.handle(Data(count: MCPProtocol.maxLineBytes + 1))
        XCTAssertEqual(errorCode(try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(big)) as? [String: Any])), -32600)
    }

    // MARK: - Tools

    func testReadOnlyToolsAndDaemonUnavailable() async throws {
        let s = server()
        // No daemon: actionable error, host tools still work.
        var (isError, out) = try await tool(s, "get_daemon_status")
        XCTAssertTrue(isError)
        let e = try XCTUnwrap(out["error"] as? [String: Any])
        XCTAssertEqual(e["code"] as? String, "daemon_not_running")
        XCTAssertNotNil(e["hint"])
        (isError, out) = try await tool(s, "get_host_status", ["include_rates": true])
        XCTAssertFalse(isError, "\(out)")
        XCTAssertNotNil(out["memoryPressure"])
        XCTAssertNotNil((out["rates"] as? [String: Any])?["cpuIdlePercent"])
        XCTAssertNotNil((out["swap"] as? [String: Any])?["validity"], "measurements stay labelled")
        (isError, out) = try await tool(s, "list_simulators", ["limit": 2])
        XCTAssertFalse(isError, "\(out)")
        XCTAssertLessThanOrEqual((out["devices"] as? [Any])?.count ?? 99, 2)

        try startDaemon()
        (isError, out) = try await tool(s, "get_daemon_status")
        XCTAssertFalse(isError, "\(out)")
        XCTAssertEqual((out["mcpSession"] as? [String: Any])?["open"] as? Bool, false)
        (isError, out) = try await tool(s, "get_policy_status")
        XCTAssertFalse(isError, "\(out)")
        XCTAssertNotNil(out["observation"])
        XCTAssertNil(out["configuration"], "concise by default")
        (isError, out) = try await tool(s, "list_managed_devices")
        XCTAssertFalse(isError, "\(out)")
        (isError, out) = try await tool(s, "evaluate_workload", ["category": "simulator_independent", "project": "demo"])
        XCTAssertFalse(isError, "\(out)")
        XCTAssertEqual(out["dryRun"] as? Bool, true)
        (isError, out) = try await tool(s, "get_queue_status")
        XCTAssertFalse(isError, "\(out)")
        XCTAssertEqual(out["queueLength"] as? Int, 0)
        // The CLI equivalent prints the same structured envelope.
        let cli = await SRMCommandLine.run(["queue", "status", "--json", "--socket", socket], dependencies: .live())
        XCTAssertEqual(cli.exitCode, .success)
        let env = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(cli.stdout.utf8)) as? [String: Any])
        XCTAssertEqual(env["command"] as? String, "queue status")
        XCTAssertEqual(env["ok"] as? Bool, true)
    }

    func testSyntheticCoordinationWorkflowAndDisconnect() async throws {
        try startDaemon()
        let s = server(coordination: true)
        let list = try await send(s, "tools/list")
        XCTAssertEqual(((list["result"] as? [String: Any])?["tools"] as? [Any])?.count, 20)

        var (isError, out) = try await tool(s, "submit_workload", ["category": "build", "project": "demo"])
        XCTAssertEqual((out["error"] as? [String: Any])?["code"] as? String, "no_session")
        (isError, out) = try await tool(s, "manage_session", ["action": "open", "label": "agent-test"])
        XCTAssertFalse(isError, "\(out)")
        XCTAssertEqual(out["namespaceKind"] as? String, "test")
        (isError, out) = try await tool(s, "manage_session", ["action": "open"])
        XCTAssertEqual((out["error"] as? [String: Any])?["code"] as? String, "session_already_open")

        // 1–2: query and evaluate; 4: request admission; 6: complete.
        var admitted: [String: Any] = [:]
        let deadline = Date().addingTimeInterval(5) // hysteresis right after start can say wait briefly
        repeat {
            (isError, admitted) = try await tool(s, "submit_workload", ["category": "simulator_independent", "project": "demo"])
            if admitted["status"] as? String == "admitted" { break }
            if let id = (admitted["workload"] as? [String: Any])?["id"] as? String {
                _ = try await tool(s, "update_workload", ["workload_id": id, "action": "cancel"])
            }
            try await Task.sleep(for: .milliseconds(200))
        } while Date() < deadline
        XCTAssertEqual(admitted["status"] as? String, "admitted", "\(admitted)")
        XCTAssertNotNil(admitted["guidance"])
        let workloadId = try XCTUnwrap((admitted["workload"] as? [String: Any])?["id"] as? String)
        (isError, out) = try await tool(s, "update_workload", ["workload_id": workloadId, "action": "complete"])
        XCTAssertEqual((out["error"] as? [String: Any])?["code"] as? String, "invalid_arguments")
        (isError, out) = try await tool(s, "update_workload", ["workload_id": workloadId, "action": "start"])
        XCTAssertFalse(isError, "\(out)")
        (isError, out) = try await tool(s, "update_workload",
                                        ["workload_id": workloadId, "action": "complete", "outcome": "succeeded"])
        XCTAssertFalse(isError, "\(out)")
        XCTAssertEqual((out["workload"] as? [String: Any])?["state"] as? String, "completed")

        // Lease lifecycle on a synthetic device.
        (isError, out) = try await tool(s, "manage_lease", ["action": "acquire", "pool": "p", "project": "demo", "ttl_seconds": 60])
        XCTAssertFalse(isError, "\(out)")
        let fence = try XCTUnwrap(out["fenceToken"] as? String)
        let leaseId = try XCTUnwrap((out["lease"] as? [String: Any])?["id"] as? String)
        (isError, out) = try await tool(s, "manage_lease", ["action": "renew", "lease_id": leaseId, "fence": fence])
        XCTAssertFalse(isError, "\(out)")
        (isError, out) = try await tool(s, "manage_lease", ["action": "validate", "lease_id": leaseId, "fence": fence])
        XCTAssertEqual((out["current"] as? [String: Any])?["authorized"] as? Bool, true, "\(out)")
        (isError, out) = try await tool(s, "manage_lease", ["action": "release", "lease_id": leaseId, "fence": fence])
        XCTAssertFalse(isError, "\(out)")

        // A held reservation, then the daemon goes away: the session is reported lost, never silently kept.
        (isError, out) = try await tool(s, "submit_workload", ["category": "simulator_independent", "project": "demo2"])
        XCTAssertEqual(out["status"] as? String, "admitted", "\(out)")
        daemon?.terminate()
        daemon?.waitUntilExit()
        (isError, out) = try await tool(s, "update_workload",
                                        ["workload_id": (out["workload"] as? [String: Any])?["id"] as? String ?? "x",
                                         "action": "cancel"])
        XCTAssertTrue(isError)
        XCTAssertEqual((out["error"] as? [String: Any])?["code"] as? String, "session_lost")
        (isError, out) = try await tool(s, "manage_session", ["action": "status"])
        XCTAssertEqual(out["open"] as? Bool, false)
        XCTAssertEqual(out["lastLoss"] as? String, "daemon_disconnected")
    }

    /// End to end over real stdio: the built `loadvian mcp` answers line by line and exits on EOF.
    func testStdioServerProcess() throws {
        let srm = Self.products.appendingPathComponent("loadvian")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: srm.path), "loadvian not built")
        let p = Process()
        p.executableURL = srm
        p.arguments = ["mcp", "--socket", socket]
        let input = Pipe(), output = Pipe()
        p.standardInput = input
        p.standardOutput = output
        p.standardError = FileHandle.nullDevice
        try p.run()
        let lines = [
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}"#,
            #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
            #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#,
            #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"get_daemon_status","arguments":{}}}"#,
        ]
        input.fileHandleForWriting.write(Data((lines.joined(separator: "\n") + "\n").utf8))
        try input.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0)
        let responses = data.split(separator: 0x0A).map { try? JSONSerialization.jsonObject(with: Data($0)) as? [String: Any] }
        XCTAssertEqual(responses.count, 3, "one response per request, nothing else on stdout")
        XCTAssertEqual(responses.compactMap { $0?["id"] as? Int }, [1, 2, 3])
        XCTAssertEqual(((responses[2]?["result"] as? [String: Any])?["isError"] as? Bool), true) // no daemon
    }
}
