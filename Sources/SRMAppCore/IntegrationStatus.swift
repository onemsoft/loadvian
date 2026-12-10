import Foundation
import LeaseKit

/// Agent client compatibility as recorded in the decision log (M4-C, S-1704). Only an actual
/// real-client check makes a client `verified`; nothing here is inferred from configuration files.
public enum ClientVerification: String, Sendable, Hashable {
    case verified
    case notVerified = "not_verified"
}

public struct AgentClient: Sendable, Hashable, Identifiable {
    /// Same identifier `loadvian mcp --print-config` accepts.
    public let id: String
    public let displayName: String
    public let verification: ClientVerification
    /// Decision-log entry holding the evidence, if any.
    public let evidence: String?
}

public enum IntegrationCatalog {
    public static let clients: [AgentClient] = [
        AgentClient(id: "claude-code", displayName: "Claude Code", verification: .verified, evidence: "D-093"),
        AgentClient(id: "codex", displayName: "Codex", verification: .notVerified, evidence: nil),
        AgentClient(id: "cursor", displayName: "Cursor", verification: .notVerified, evidence: nil),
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
