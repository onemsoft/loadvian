import Foundation
import SRMCLI

/// Transport-independent MCP message handler (tools only). One instance serves one stdio client;
/// requests are handled one at a time in arrival order.
public final class MCPServer {
    let toolbox: Toolbox
    /// Version agreed through `initialize` (handshake era); nil until then.
    private(set) var handshakeVersion: String?

    public init(socketPath: String, coordinationEnabled: Bool, dependencies: CLIDependencies) {
        toolbox = Toolbox(socketPath: socketPath, coordinationEnabled: coordinationEnabled, dependencies: dependencies)
    }

    /// Closes this server's coordination session, if any (stdin closed).
    public func shutdown() async {
        _ = await toolbox.link.close()
    }

    /// Handles one framed message. Returns the response (one line, no newline) or nil for
    /// notifications and client responses.
    public func handle(_ line: Data) async -> Data? {
        if line.count > MCPProtocol.maxLineBytes {
            return error(nil, .invalidRequest, "Message exceeds \(MCPProtocol.maxLineBytes) bytes")
        }
        guard let parsed = JSON.parse(line) else { return error(nil, .parseError, "Parse error") }
        if parsed is [Any] { return error(nil, .invalidRequest, "Batch requests are not supported") }
        guard let msg = parsed as? [String: Any], msg["jsonrpc"] as? String == "2.0" else {
            return error(nil, .invalidRequest, "Invalid JSON-RPC 2.0 message")
        }
        let id = msg["id"]
        guard let method = msg["method"] as? String else {
            return nil // a response to a request we never send; ignore
        }
        if let id, !(id is String), !(id is NSNumber) || CFGetTypeID(id as CFTypeRef) == CFBooleanGetTypeID() {
            return error(nil, .invalidRequest, "Invalid request id")
        }
        guard let id else { return nil } // notifications (initialized, cancelled, …) need no response
        if let p = msg["params"], !(p is [String: Any]) { return error(id, .invalidParams, "params must be an object") }
        let params = msg["params"] as? [String: Any] ?? [:]

        switch method {
        case "initialize": return initialize(id, params)
        case "ping": return result(id, [:], modern: false)
        case "server/discover", "tools/list", "tools/call":
            let modern: Bool
            switch era(params) {
            case .success(let m): modern = m
            case .failure(let e): return e.encoded(id)
            }
            switch method {
            case "server/discover": return result(id, discover(), modern: modern)
            case "tools/list": return toolsList(id, params, modern: modern)
            default: return await toolsCall(id, params, modern: modern)
            }
        default:
            return error(id, .methodNotFound, "Method not found: \(String(method.prefix(64)))")
        }
    }

    // MARK: - Lifecycle

    /// Immutable JSON-RPC error (plain JSON values only), never shared across tasks.
    struct RPCFailure: Error, @unchecked Sendable {
        let code: RPCError
        let message: String
        let data: [String: Any]?
        init(code: RPCError, message: String, data: [String: Any]? = nil) {
            self.code = code
            self.message = message
            self.data = data
        }
        func encoded(_ id: Any?) -> Data {
            var e: [String: Any] = ["code": code.rawValue, "message": message]
            if let data { e["data"] = data }
            return JSON.data(["jsonrpc": "2.0", "id": id ?? NSNull(), "error": e])
        }
    }

    /// 2026-07-28 requests carry the version in `_meta`; handshake clients rely on `initialize`.
    func era(_ params: [String: Any]) -> Result<Bool, RPCFailure> {
        let meta = params["_meta"] as? [String: Any]
        if let version = meta?[MCPProtocol.metaVersionKey] {
            guard let v = version as? String, v == MCPProtocol.modernVersion else {
                return .failure(RPCFailure(code: .unsupportedProtocolVersion, message: "Unsupported protocol version",
                                           data: ["supported": MCPProtocol.supportedVersions,
                                                  "requested": (version as? String) ?? NSNull()]))
            }
            guard meta?[MCPProtocol.metaCapabilitiesKey] is [String: Any] else {
                return .failure(RPCFailure(code: .invalidParams,
                                           message: "Missing _meta \(MCPProtocol.metaCapabilitiesKey)"))
            }
            return .success(true)
        }
        if handshakeVersion != nil { return .success(false) }
        return .failure(RPCFailure(code: .invalidParams,
                                   message: "Missing _meta \(MCPProtocol.metaVersionKey) (or call initialize first)",
                                   data: ["supported": MCPProtocol.supportedVersions]))
    }

    func initialize(_ id: Any, _ params: [String: Any]) -> Data {
        let requested = params["protocolVersion"] as? String
        // Echo a supported handshake version, otherwise offer our latest handshake version.
        let version = requested.flatMap { MCPProtocol.handshakeVersions.contains($0) ? $0 : nil }
            ?? MCPProtocol.handshakeVersions[0]
        handshakeVersion = version
        return result(id, ["protocolVersion": version,
                           "capabilities": ["tools": ["listChanged": false]],
                           "serverInfo": MCPProtocol.serverInfo,
                           "instructions": MCPProtocol.instructions], modern: false)
    }

    func discover() -> [String: Any] {
        ["supportedVersions": MCPProtocol.supportedVersions,
         "capabilities": ["tools": ["listChanged": false]],
         "instructions": MCPProtocol.instructions,
         "ttlMs": 300_000, "cacheScope": "private"]
    }

    // MARK: - Tools

    func toolsList(_ id: Any, _ params: [String: Any], modern: Bool) -> Data {
        if let cursor = params["cursor"], !(cursor is NSNull) {
            // The list fits one page; any cursor is unknown.
            return error(id, .invalidParams, "Invalid cursor")
        }
        var r: [String: Any] = ["tools": toolbox.specs.map(\.definition)]
        if modern { r["ttlMs"] = 300_000; r["cacheScope"] = "private" }
        return result(id, r, modern: modern)
    }

    func toolsCall(_ id: Any, _ params: [String: Any], modern: Bool) async -> Data {
        guard let name = params["name"] as? String else { return error(id, .invalidParams, "Missing tool name") }
        guard let spec = toolbox.spec(named: name) else {
            return error(id, .invalidParams, "Unknown tool: \(String(name.prefix(64)))")
        }
        if let a = params["arguments"], !(a is [String: Any]), !(a is NSNull) {
            return error(id, .invalidParams, "arguments must be an object")
        }
        let args = params["arguments"] as? [String: Any] ?? [:]
        var outcome: ToolOutcome
        if let problem = spec.validate(args) {
            outcome = .failure("invalid_arguments", problem)
        } else {
            outcome = await toolbox.call(spec, ToolArgs(raw: args))
        }
        var text = JSON.string(outcome.structured)
        if text.utf8.count > MCPProtocol.maxResultBytes {
            outcome = .failure("response_too_large", "Result exceeds \(MCPProtocol.maxResultBytes) bytes; narrow it with 'limit'")
            text = JSON.string(outcome.structured)
        }
        return result(id, ["content": [["type": "text", "text": text]],
                           "structuredContent": outcome.structured,
                           "isError": outcome.isError], modern: modern)
    }

    // MARK: - Encoding

    func result(_ id: Any, _ r: [String: Any], modern: Bool) -> Data {
        var r = r
        if modern {
            r["resultType"] = "complete"
            r["_meta"] = [MCPProtocol.metaServerInfoKey: MCPProtocol.serverInfo]
        }
        return JSON.data(["jsonrpc": "2.0", "id": id, "result": r])
    }

    func error(_ id: Any?, _ code: RPCError, _ message: String) -> Data {
        RPCFailure(code: code, message: message).encoded(id)
    }
}
