import Foundation
import LeaseKit

/// Whether an agent client works with `loadvian mcp` (S-1704, D-271). Only a real client that called the tools counts;
/// nothing is inferred from configuration files. This is not `AICompatibility`, which is about reading a tool's storage.
public enum ClientVerification: String, Sendable, Hashable, CaseIterable {
    /// An agent session of the client found and called the tools.
    case verified
    /// The client's own MCP connection found and called the tools, but no agent session was tested.
    case partial
    /// No tool call was observed.
    case unverified
}

public enum ClientCapability: String, Sendable, Hashable, CaseIterable {
    case configuration, toolDiscovery, readOnlyCalls, agentSession
}

public struct AgentClient: Sendable, Hashable, Identifiable {
    /// Same identifier `loadvian mcp --print-config` accepts.
    public let id: String
    public let displayName: String
    public let verification: ClientVerification
    /// The version the check ran with; for an unverified client the version seen without a check.
    public let observedVersion: String
    /// Day of the last check (ISO), nil without one.
    public let testedOn: String?
    public let capabilities: [ClientCapability]

    /// Prints the setup text; the user applies it.
    public var setupCommand: String { "loadvian mcp --print-config \(id)" }
}

public enum IntegrationCatalog {
    public static let clients: [AgentClient] = [
        AgentClient(id: "claude-code", displayName: "Claude Code", verification: .verified, observedVersion: "2.1.355",
                    testedOn: "2026-12-23", capabilities: [.configuration, .toolDiscovery, .readOnlyCalls, .agentSession]),
        AgentClient(id: "codex", displayName: "Codex", verification: .partial, observedVersion: "0.180.0-alpha.5",
                    testedOn: "2026-12-23", capabilities: [.configuration, .toolDiscovery, .readOnlyCalls]),
        AgentClient(id: "cursor", displayName: "Cursor", verification: .unverified, observedVersion: "3.36.4", testedOn: nil, capabilities: []),
    ]
}

/// What the daemon can actually prove about connected clients: active sessions by declared kind.
/// The kind and label are self-reported (never authenticated), so they are evidence of a session,
/// not of which agent product opened it. Read-only `loadvian mcp` use opens no daemon session at all.
public struct SessionEvidence: Sendable, Hashable {
    public var mcp: [SessionRecord]
    public var cli: [SessionRecord]
    public var other: [SessionRecord]

    public var total: Int { mcp.count + cli.count + other.count }

    public static func from(_ sessions: [SessionRecord]) -> SessionEvidence {
        let active = sessions.filter { $0.state == .active }.sorted { $0.lastSeenAt > $1.lastSeenAt }
        return SessionEvidence(mcp: active.filter { $0.clientKind == "mcp" },
                               cli: active.filter { $0.clientKind == "cli" },
                               other: active.filter { $0.clientKind != "mcp" && $0.clientKind != "cli" })
    }
}
