import Darwin
import Foundation
import IPCKit

/// The trusted local user authorization surface (M4-B, Q-036).
///
/// `approval.decide` is accepted only from a peer process whose executable is one of Loadvian's own
/// approval surfaces installed next to this daemon: the native app (`SRMApp`) or the `loadvian` CLI running
/// an interactive approval command (`loadvian approvals …` / `loadvian production …` / `loadvian managed …`).
/// `loadvian mcp` (the MCP server, same binary) is refused, so no MCP tool call can ever decide an
/// approval. The CLI additionally requires an interactive terminal confirmation of a code it shows.
///
/// Boundary (documented, `docs/production-activation.md`): this binds decisions to deliberate user
/// action on Loadvian's own surfaces; it is not a security boundary against hostile code already running
/// as the same user (which could drive those surfaces), consistent with the same-user model of
/// `security-model.md`.
public struct TrustedSurfacePolicy: Sendable {
    public enum Verdict: Sendable, Hashable {
        case trusted(ApprovalSurface)
        case refused(String)
    }

    private let check: @Sendable (PeerCredentials) -> Verdict
    private let historyCheck: @Sendable (PeerCredentials) -> Verdict
    private let historySummaryCheck: @Sendable (PeerCredentials) -> Verdict
    private let optimizationCheck: @Sendable (PeerCredentials) -> Verdict
    private let cleanupCheck: @Sendable (PeerCredentials) -> Verdict

    /// `history` (M8-F.2A): who may use the AI history and project registry methods. Defaults to `check`.
    public init(check: @escaping @Sendable (PeerCredentials) -> Verdict,
                history: (@Sendable (PeerCredentials) -> Verdict)? = nil,
                historySummary: (@Sendable (PeerCredentials) -> Verdict)? = nil,
                optimization: (@Sendable (PeerCredentials) -> Verdict)? = nil,
                cleanup: (@Sendable (PeerCredentials) -> Verdict)? = nil) {
        self.check = check
        historyCheck = history ?? check
        historySummaryCheck = historySummary ?? history ?? check
        optimizationCheck = optimization ?? check
        // Without an explicit rule only the app: a CLI trusted for approvals is not trusted for cleanup.
        cleanupCheck = cleanup ?? { peer in
            let v = check(peer)
            return v == .trusted(.cli) ? .refused("cli_command_not_an_approval_surface") : v
        }
    }

    public func verify(_ peer: PeerCredentials) -> Verdict { check(peer) }

    /// M8-F.2A (D-205): AI storage history and the project registry are used only by Loadvian's own app and
    /// by `loadvian storage …` commands; never by `loadvian mcp`, an agent or another local process.
    public func verifyHistory(_ peer: PeerCredentials) -> Verdict { historyCheck(peer) }

    /// M12 (D-269): the read-only totals without paths. In addition to the surfaces above, `loadvian recommendations` and
    /// `loadvian mcp` may read them. The saved measurements, the project list with its folders, saving, registering and
    /// deleting stay with `verifyHistory`.
    public func verifyHistorySummary(_ peer: PeerCredentials) -> Verdict { historySummaryCheck(peer) }

    /// M9 (D-216): simulator optimization holds come only from Loadvian's own app and from `loadvian optimize …`
    /// (which confirms on an interactive terminal); never from `loadvian mcp`, an agent or another process.
    public func verifyOptimization(_ peer: PeerCredentials) -> Verdict { optimizationCheck(peer) }

    /// M10 (D-246): cleanup holds come only from Loadvian's own app and from `loadvian cleanup …` (which confirms on an
    /// interactive terminal); never from `loadvian mcp`, an agent or another process.
    public func verifyCleanup(_ peer: PeerCredentials) -> Verdict { cleanupCheck(peer) }

    /// The commands that ask the user before a cleanup: `cleanup`, and since M21 `maintenance` (simulator, runtime) and `artifacts`
    /// (build output of a project).
    public static let cliCleanupCommands: Set<String> = ["cleanup", "maintenance", "artifacts"]

    public static let cliOptimizationCommands: Set<String> = ["optimize"]

    /// CLI command group allowed to use the AI history methods.
    public static let cliHistoryCommands: Set<String> = ["storage"]

    /// CLI command groups allowed to read the totals. The only set with `mcp`: it can change nothing.
    public static let cliHistorySummaryCommands: Set<String> = ["storage", "recommendations", "mcp"]

    /// CLI command groups that may decide approvals (each confirms interactively on a terminal).
    public static let cliApprovalCommands: Set<String> = ["approvals", "production", "managed"]

    /// Refuses everything (tests of the refusal path; daemons without a known install location).
    public static let refuseAll = TrustedSurfacePolicy(check: { _ in .refused("no_trusted_surface") })

    /// Trusts Loadvian's own executables next to `daemonExecutable`.
    public static func installed(daemonExecutable: String) -> TrustedSurfacePolicy {
        let dir = (daemonExecutable as NSString).deletingLastPathComponent
        let cli = canonical(dir + "/loadvian")
        let apps = [dir + "/SRMApp", dir + "/../MacOS/SRMApp"].compactMap(canonical)
        return TrustedSurfacePolicy(check: { peer in
            surface(peer, cli: cli, apps: apps, commands: cliApprovalCommands)
        }, history: { peer in
            surface(peer, cli: cli, apps: apps, commands: cliHistoryCommands)
        }, historySummary: { peer in
            surface(peer, cli: cli, apps: apps, commands: cliHistorySummaryCommands)
        }, optimization: { peer in
            surface(peer, cli: cli, apps: apps, commands: cliOptimizationCommands)
        }, cleanup: { peer in
            surface(peer, cli: cli, apps: apps, commands: cliCleanupCommands)
        })
    }

    /// The peer is Loadvian's app, or the CLI next to the daemon running one of `commands`. `mcp` counts only as the command
    /// itself and only where `commands` names it; anywhere else in the arguments it refuses.
    static func surface(_ peer: PeerCredentials, cli: String?, apps: [String], commands: Set<String>) -> Verdict {
        guard peer.uid == getuid(), let pid = peer.pid, let start = peer.pidStartMicroseconds else {
            return .refused("peer_identity_unknown")
        }
        guard DarwinProcessObserver.startMicroseconds(pid: pid) == start, let path = executablePath(pid),
              let exe = canonical(path) else { return .refused("peer_executable_unknown") }
        if apps.contains(exe) { return .trusted(.app) }
        if exe == cli {
            guard let args = DarwinProcessObserver.procArgs(pid)?.arguments,
                  let command = args.dropFirst().first(where: { !$0.hasPrefix("-") }),
                  commands.contains(command), command == "mcp" || !args.contains("mcp") else {
                return .refused("cli_command_not_an_approval_surface")
            }
            return .trusted(.cli)
        }
        return .refused("peer_not_an_approval_surface")
    }

    static func canonical(_ path: String) -> String? {
        guard let r = realpath(path, nil) else { return nil }
        defer { free(r) }
        return String(cString: r)
    }

    static func executablePath(_ pid: Int32) -> String? {
        var buf = [UInt8](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 else { return nil }
        return String(decoding: buf.prefix(while: { $0 != 0 }), as: UTF8.self)
    }
}
