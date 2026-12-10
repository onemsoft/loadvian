import Foundation

/// Read-only description of the MCP tool surface for the native app's integration status view
/// (M4-C, S-1704). Derived from the same tool table the server lists, so the two cannot drift.
public enum MCPCapabilities {
    public struct Tool: Sendable, Hashable {
        public let name: String
        public let title: String
        public let readOnly: Bool
        /// Listed only when the server runs with `--enable-coordination`.
        public let coordination: Bool
    }

    public static var tools: [Tool] {
        Toolbox.all.map { Tool(name: $0.name, title: $0.title, readOnly: $0.readOnly, coordination: $0.coordination) }
    }

    /// Clients `loadvian mcp --print-config` has templates for. Templates only; nothing is written.
    public static let configClients = ["claude-code", "codex", "cursor"]
}
