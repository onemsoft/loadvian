import Foundation

/// Example client configurations printed by `loadvian mcp --print-config`. They are text for the user to
/// review and apply; nothing here reads or writes any client configuration file. No credentials or
/// session tokens are involved: the server keeps its daemon session in memory only.
enum AgentConfig {
    static func example(client: String, executable: String, coordination: Bool) -> String? {
        let args = coordination ? ["mcp", "--enable-coordination"] : ["mcp"]
        let argsJSON = "[" + args.map { "\"\($0)\"" }.joined(separator: ", ") + "]"
        let argv = args.joined(separator: " ")
        switch client {
        case "claude-code":
            return """
            # Claude Code (tools called from a session with 2.1.355, 2026-12-23)
            # Local scope (this project, stored in ~/.claude.json):
            claude mcp add --transport stdio --scope local loadvian -- \(executable) \(argv)

            # Or project scope: .mcp.json at the project root (requires approval in Claude Code):
            {
              "mcpServers": {
                "loadvian": {
                  "command": "\(executable)",
                  "args": \(argsJSON)
                }
              }
            }

            # Verify: claude mcp list   (or /mcp inside a session)

            """
        case "codex":
            return """
            # OpenAI Codex (config.toml read and tools called with 0.180.0-alpha.5, 2026-12-23; no agent session tested)
            # codex mcp add loadvian -- \(executable) \(argv)
            # or in config.toml (usually ~/.codex/config.toml):
            [mcp_servers.loadvian]
            command = "\(executable)"
            args = \(argsJSON)
            startup_timeout_sec = 10
            tool_timeout_sec = 60

            """
        case "cursor":
            return """
            // Cursor: tool calls UNVERIFIED (3.33.38 read this file on 2026-12-10; 3.36.4 was not tested).
            // Commonly .cursor/mcp.json (project) or ~/.cursor/mcp.json (global):
            {
              "mcpServers": {
                "loadvian": {
                  "command": "\(executable)",
                  "args": \(argsJSON)
                }
              }
            }

            """
        default:
            return nil
        }
    }
}
