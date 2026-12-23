import Foundation
import SRMCore

/// Model Context Protocol constants (verified against modelcontextprotocol.io, 2026-12-10, D-091).
///
/// The server speaks both eras over stdio:
/// - **2026-07-28** (stateless): no handshake; every request carries `_meta` with the protocol
///   version and client capabilities; `server/discover` describes the server.
/// - **2025-11-25 and earlier** (handshake): `initialize` + `notifications/initialized`, then requests
///   without per-request `_meta`.
public enum MCPProtocol {
    public static let modernVersion = "2026-07-28"
    /// Handshake revisions accepted by `initialize`, newest first.
    public static let handshakeVersions = ["2025-11-25", "2025-06-18", "2025-03-26"]
    public static var supportedVersions: [String] { [modernVersion] + handshakeVersions }

    /// One JSON-RPC message per line; longer lines are rejected without being parsed.
    public static let maxLineBytes = 1 << 20
    /// Tool results above this size are refused (narrow the request with `limit`).
    public static let maxResultBytes = 256 * 1024

    static let metaVersionKey = "io.modelcontextprotocol/protocolVersion"
    static let metaCapabilitiesKey = "io.modelcontextprotocol/clientCapabilities"
    static let metaClientInfoKey = "io.modelcontextprotocol/clientInfo"
    static let metaServerInfoKey = "io.modelcontextprotocol/serverInfo"

    static let serverName = "loadvian"
    static let serverTitle = "Loadvian"

    static var serverInfo: [String: Any] {
        ["name": serverName, "title": serverTitle, "version": SRMIdentity.version]
    }

    static let instructions = """
    Local resource coordination for iOS development on this Mac. Query host resources and simulator \
    inventory before heavy work; ask the daemon's policy with evaluate_workload and respect its decision \
    (allow, reuse, wait, defer, deny). The daemon is the only coordination authority. This server never runs \
    shell commands; with coordination enabled it runs only the controlled xcodebuild adapter (run_build) and \
    simctl boot/shutdown of a leased, user-approved device (manage_device). Production coordination is \
    disabled until the user activates it; approvals are decided only by the user (request_approval asks). \
    get_recommendations, get_ai_workspace and get_optimization_eligibility are advice for the user: no tool \
    deletes anything or optimizes a simulator, and only the user does that in the app or terminal. \
    Loadvian coordinates only work that goes through it; it does not control other commands or agents.
    """
}

/// JSON-RPC 2.0 error codes used by the server.
enum RPCError: Int {
    case parseError = -32700
    case invalidRequest = -32600
    case methodNotFound = -32601
    case invalidParams = -32602
    case internalError = -32603
    /// 2026-07-28: requested protocol version is not supported.
    case unsupportedProtocolVersion = -32022
}

/// Foundation JSON helpers. Request ids keep their exact JSON type (number or string).
enum JSON {
    static func parse(_ data: Data) -> Any? {
        try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }

    /// Compact, single-line, key-sorted JSON (stdio framing forbids embedded newlines; JSON
    /// serialization escapes newlines inside strings).
    static func data(_ value: Any) -> Data {
        (try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes]))
            ?? Data("{}".utf8)
    }

    static func string(_ value: Any) -> String { String(decoding: data(value), as: UTF8.self) }

    /// Converts an Encodable value through the project's canonical coder (ISO dates, sorted keys).
    static func object<T: Encodable>(_ value: T) -> Any {
        guard let data = try? SRMJSON.encoder(pretty: false).encode(value), let obj = parse(data) else { return NSNull() }
        return obj
    }
}
