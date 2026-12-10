import Foundation
import IPCKit
import LeaseKit
import SRMCore

/// Phase 04 diagnostic commands. They talk to a running `loadviand` over its Unix socket only; they
/// never open the state store directly and never start a daemon. Lease mutations (acquire, renew,
/// release) are accepted only by a daemon running in an isolated test namespace.
enum Phase04CLI {
    static let groups: Set<String> = ["daemon", "pool", "sessions", "leases"]

    struct Parsed: Equatable {
        var words: [String] = []
        var json = false
        var socket: String?
        var limit: Int?
        var state: String?
        var pool: String?
        var device: String?
        var project: String?
        var ttlSeconds: Double?
        var wait = false
        var waitSeconds: Double?
        var fence: String?
        var sessionFile: String?
        /// M4-B: lease commands against the default namespace (`--production`); the daemon still refuses
        /// unless the user activated the simulators scope. Without it the CLI expects a test namespace.
        var production = false

        var expectedNamespace: AuthorityNamespaceKind { production ? .default : .test }
    }

    static func usage(_ m: String) -> DiagnosticError { DiagnosticError(code: .usage, message: m) }

    static func parse(_ arguments: [String]) -> Result<Parsed, DiagnosticError> {
        var p = Parsed()
        var i = 0
        func value(_ name: String) -> String? {
            guard i + 1 < arguments.count else { return nil }
            i += 1
            return arguments[i]
        }
        while i < arguments.count {
            let a = arguments[i]
            switch a {
            case "--json": p.json = true
            case "--wait": p.wait = true
            case "--production": p.production = true
            case "--socket", "--state", "--pool", "--device", "--project", "--fence", "--session-file":
                guard let v = value(a) else { return .failure(usage("\(a) needs a value")) }
                switch a {
                case "--socket":
                    guard v.hasPrefix("/") else { return .failure(usage("--socket must be an absolute path")) }
                    p.socket = v
                case "--state": p.state = v
                case "--pool": p.pool = v
                case "--device": p.device = v
                case "--project": p.project = v
                case "--session-file":
                    guard v.hasPrefix("/") else { return .failure(usage("--session-file must be an absolute path")) }
                    p.sessionFile = v
                default: p.fence = v
                }
            case "--limit", "--ttl", "--wait-seconds":
                guard let raw = value(a), let v = Double(raw), v.isFinite else {
                    return .failure(usage("\(a) needs a number"))
                }
                switch a {
                case "--limit":
                    guard v == v.rounded(), (1...500).contains(v) else { return .failure(usage("--limit must be 1-500")) }
                    p.limit = Int(v)
                case "--ttl":
                    guard (1...28_800).contains(v) else { return .failure(usage("--ttl must be 1-28800 seconds")) }
                    p.ttlSeconds = v
                default:
                    guard (1...3_600).contains(v) else { return .failure(usage("--wait-seconds must be 1-3600")) }
                    p.waitSeconds = v
                }
            default:
                if a.hasPrefix("-") {
                    return .failure(usage("unknown option '\(DiagnosticSanitizer().sanitize(a))'"))
                }
                p.words.append(a)
            }
            i += 1
        }
        return .success(p)
    }

    // MARK: - Running

    static func run(_ arguments: [String], _ deps: CLIDependencies) -> CLIOutput {
        let p: Parsed
        switch parse(arguments) {
        case .success(let v): p = v
        case .failure(let e):
            return CLIOutput(exitCode: .usage, stderr: Render.errorLine(e) + "Run '\(SRMIdentity.cliName) --help' for usage.\n")
        }
        let socket = p.socket ?? deps.socketPath()
        let name = p.words.prefix(2).joined(separator: " ")
        switch p.words {
        case ["daemon", "status"]:
            return simple(p, name, socket, deps, .daemonStatus, EmptyParams(), DaemonStatusResult.self, Text.status)
        case ["pool", "list"]:
            return simple(p, name, socket, deps, .poolList, EmptyParams(), PoolListResult.self, Text.pool)
        case ["sessions", "list"]:
            return simple(p, name, socket, deps, .sessionsList, ListParams(state: p.state, limit: p.limit),
                          SessionsListResult.self, Text.sessions)
        case ["leases", "list"]:
            return simple(p, name, socket, deps, .leasesList,
                          ListParams(state: p.state, deviceId: p.device, limit: p.limit), LeasesListResult.self, Text.leases)
        case let w where w.count == 3 && w[0] == "leases" && w[1] == "inspect":
            return simple(p, name, socket, deps, .leasesInspect, LeaseInspectParams(leaseId: w[2]), LeaseInspectResult.self,
                          Text.inspect)
        case ["leases", "acquire"]:
            return acquire(p, name, socket, deps)
        case let w where w.count == 3 && w[0] == "leases" && (w[1] == "renew" || w[1] == "release"):
            return renewOrRelease(p, name, socket, deps, leaseId: w[2], release: w[1] == "release")
        case let w where w.count == 3 && w[0] == "leases" && w[1] == "validate":
            return validate(p, name, socket, deps, leaseId: w[2])
        default:
            let shown = DiagnosticSanitizer(maxCharacters: 80).sanitize(p.words.joined(separator: " "))
            return CLIOutput(exitCode: .usage, stderr: Render.errorLine(usage("unknown command '\(shown)'"))
                             + "Run '\(SRMIdentity.cliName) --help' for usage.\n")
        }
    }

    static func connect(_ socket: String) -> Result<IPCClient, DiagnosticError> {
        do {
            return .success(try IPCClient(socketPath: socket))
        } catch {
            return .failure(transport(error))
        }
    }

    static func transport(_ error: IPCClientError) -> DiagnosticError {
        switch error {
        case .daemonNotRunning:
            DiagnosticError(code: .unrecognized("daemon_not_running"),
                            message: "No loadviand daemon is listening on the socket (start it with 'loadviand run')")
        case .socket(let e):
            DiagnosticError(code: .unrecognized("socket_error"), message: "Socket error", context: ["detail": e.description])
        case .frame:
            DiagnosticError(code: .invalidOutput, message: "Connection closed or timed out")
        case .invalidResponse:
            DiagnosticError(code: .invalidOutput, message: "Invalid response from the daemon")
        case .encodingFailed:
            DiagnosticError(code: .internalError, message: "Could not encode the request")
        }
    }

    static func diagnostic(_ e: IPCErrorBody) -> DiagnosticError {
        DiagnosticError(code: .unrecognized(e.code.rawValue), message: LeaseReasonText.english(e.code), context: e.args)
    }

    static func exitCode(for e: IPCErrorBody) -> ExitCode {
        if e.retryable { return .tempFailure }
        switch e.code {
        case .invalidParams, .invalidIdentifier, .ttlOutOfRange, .unknownMethod: return .usage
        case .recoveryMode, .storeUnavailable, .notTestNamespace, .unsupportedProtocolVersion: return .unavailable
        case .internalError: return .software
        default: return .refused
        }
    }

    static func exitCode(for e: DiagnosticError) -> ExitCode {
        switch e.code.rawValue {
        case "daemon_not_running", "socket_error": .unavailable
        default: ExitCode.forDiagnostic(e.code)
        }
    }

    static func failure(_ p: Parsed, _ name: String, _ deps: CLIDependencies, _ e: DiagnosticError, _ code: ExitCode)
        -> CLIOutput {
        if p.json {
            let env = Envelope<EmptyParams>(command: name, generatedAt: deps.clock.now().wallClock, ok: false, data: nil,
                                            errors: [e])
            return CLIOutput(exitCode: code, stdout: Render.json(env))
        }
        return CLIOutput(exitCode: code, stderr: Render.errorLine(e))
    }

    static func success<R: Encodable>(_ p: Parsed, _ name: String, _ deps: CLIDependencies, _ value: R,
                                      _ text: (R) -> String) -> CLIOutput {
        if p.json {
            let env = Envelope(command: name, generatedAt: deps.clock.now().wallClock, ok: true, data: value, errors: [])
            return CLIOutput(exitCode: .success, stdout: Render.json(env))
        }
        return CLIOutput(exitCode: .success, stdout: text(value))
    }

    static func simple<P: Encodable, R: Codable>(_ p: Parsed, _ name: String, _ socket: String, _ deps: CLIDependencies,
                                                 _ method: IPCMethod, _ params: P, _ type: R.Type,
                                                 _ text: (R) -> String) -> CLIOutput {
        let client: IPCClient
        switch connect(socket) {
        case .success(let c): client = c
        case .failure(let e): return failure(p, name, deps, e, exitCode(for: e))
        }
        defer { client.close() }
        do {
            switch try client.call(method, params, as: R.self) {
            case .success(let r): return success(p, name, deps, r, text)
            case .failure(let e): return failure(p, name, deps, diagnostic(e), exitCode(for: e))
            }
        } catch {
            let d = transport(error)
            return failure(p, name, deps, d, exitCode(for: d))
        }
    }

    // MARK: - Lease mutations (test namespace only)

    struct AcquireOutput: Codable {
        var result: LeaseGrantResult
        var sessionId: String
        /// Where the session credentials are kept (0600 file). The token itself is never printed (F-07).
        var sessionFile: String
        /// Compact fencing token for `leases renew/release/validate --fence`. Not a secret on its own:
        /// it is only accepted together with the owning session.
        var fenceToken: String?
    }

    /// `namespace:instance:epoch:generation:device` (the device id may itself contain ':').
    static func fenceString(_ t: FencingToken) -> String {
        "\(t.namespaceId):\(t.authorityInstanceId):\(t.epoch):\(t.generation):\(t.deviceId)"
    }

    static func parseFence(_ s: String) -> FencingToken? {
        let parts = s.split(separator: ":", maxSplits: 4, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 5, let epoch = Int64(parts[2]), let gen = Int64(parts[3]), !parts[4].isEmpty,
              LeaseIdentifiers.isSafeToken(parts[0]), LeaseIdentifiers.isSafeToken(parts[1]),
              LeaseIdentifiers.isSafeToken(parts[4]) else { return nil }
        return FencingToken(namespaceId: parts[0], authorityInstanceId: parts[1], epoch: epoch, deviceId: parts[4],
                            generation: gen)
    }

    /// Attaches a detached CLI session kept in a private credential file (F-07, Q-030): resumes it if
    /// the file exists, otherwise (acquire only) opens a new unbound session and writes the file
    /// (0600, created exclusively, never through a symlink). Returns the session id and the next
    /// mutation sequence number. Same-user processes can still read the file: cooperative only.
    static func attachSession(_ client: IPCClient, file: String, allowOpen: Bool,
                              expected: AuthorityNamespaceKind = .test)
        throws(IPCClientError) -> Result<(String, Int64), DiagnosticError> {
        switch SessionCredentialFile.read(path: file) {
        case .success(let creds):
            switch try client.call(.sessionResume, SessionResumeParams(sessionId: creds.sessionId, token: creds.token,
                                                                       expectedNamespaceKind: expected),
                                   as: SessionResult.self) {
            case .success(let s): return .success((s.session.id, s.session.lastRequestSequence + 1))
            case .failure(let e): return .failure(diagnostic(e))
            }
        case .failure(.missing) where allowOpen:
            break
        case .failure(let e):
            return .failure(usage(e.message))
        }
        switch try client.call(.sessionOpen, SessionOpenParams(label: "loadvian-cli", clientKind: "cli", bindToConnection: false,
                                                               expectedNamespaceKind: expected),
                               as: SessionOpenResult.self) {
        case .success(let r):
            if case .failure(let e) = SessionCredentialFile.create(
                path: file, SessionCredentialFile.Contents(sessionId: r.session.id, token: r.token)) {
                // Do not leave an unreachable session holding authority.
                _ = try client.call(.sessionClose, EmptyParams(), as: SessionResult.self)
                return .failure(usage(e.message))
            }
            return .success((r.session.id, 1))
        case .failure(let e): return .failure(diagnostic(e))
        }
    }

    static func requestId() -> String { "cli-" + UUID().uuidString.lowercased() }

    static func acquire(_ p: Parsed, _ name: String, _ socket: String, _ deps: CLIDependencies) -> CLIOutput {
        guard let project = p.project else { return failure(p, name, deps, usage("--project is required"), .usage) }
        guard (p.pool == nil) != (p.device == nil) else {
            return failure(p, name, deps, usage("give exactly one of --pool or --device"), .usage)
        }
        guard let file = p.sessionFile else {
            return failure(p, name, deps, usage("--session-file <absolute path> is required"), .usage)
        }
        let client: IPCClient
        switch connect(socket) {
        case .success(let c): client = c
        case .failure(let e): return failure(p, name, deps, e, exitCode(for: e))
        }
        defer { client.close() }
        do {
            let session: (String, Int64)
            switch try attachSession(client, file: file, allowOpen: true, expected: p.expectedNamespace) {
            case .success(let s): session = s
            case .failure(let e): return failure(p, name, deps, e, e.code == .usage ? .usage : .refused)
            }
            let params = AcquireParams(requestId: requestId(), sequence: session.1, pool: p.pool, deviceId: p.device,
                                       project: project, ttlMilliseconds: p.ttlSeconds.map { Int64($0 * 1_000) },
                                       wait: p.wait ? true : nil, waitMilliseconds: p.waitSeconds.map { Int64($0 * 1_000) })
            switch try client.call(.leaseAcquire, params, as: LeaseGrantResult.self) {
            case .success(let r):
                let out = AcquireOutput(result: r, sessionId: session.0, sessionFile: file,
                                        fenceToken: r.fence.map(fenceString))
                return success(p, name, deps, out, Text.acquire)
            case .failure(let e):
                return failure(p, name, deps, diagnostic(e), exitCode(for: e))
            }
        } catch {
            let d = transport(error)
            return failure(p, name, deps, d, exitCode(for: d))
        }
    }

    static func renewOrRelease(_ p: Parsed, _ name: String, _ socket: String, _ deps: CLIDependencies, leaseId: String,
                               release: Bool) -> CLIOutput {
        guard let raw = p.fence, let fence = parseFence(raw) else {
            return failure(p, name, deps, usage("--fence <token> is required (printed by 'leases acquire')"), .usage)
        }
        guard let file = p.sessionFile else {
            return failure(p, name, deps, usage("--session-file <absolute path> is required"), .usage)
        }
        let client: IPCClient
        switch connect(socket) {
        case .success(let c): client = c
        case .failure(let e): return failure(p, name, deps, e, exitCode(for: e))
        }
        defer { client.close() }
        do {
            let sequence: Int64
            switch try attachSession(client, file: file, allowOpen: false, expected: p.expectedNamespace) {
            case .success(let s): sequence = s.1
            case .failure(let e): return failure(p, name, deps, e, e.code == .usage ? .usage : .refused)
            }
            let params = LeaseFenceParams(requestId: requestId(), sequence: sequence, leaseId: leaseId, fence: fence,
                                          ttlMilliseconds: p.ttlSeconds.map { Int64($0 * 1_000) })
            switch try client.call(release ? .leaseRelease : .leaseRenew, params, as: LeaseResult.self) {
            case .success(let r): return success(p, name, deps, r, Text.lease)
            case .failure(let e): return failure(p, name, deps, diagnostic(e), exitCode(for: e))
            }
        } catch {
            let d = transport(error)
            return failure(p, name, deps, d, exitCode(for: d))
        }
    }

    static func validate(_ p: Parsed, _ name: String, _ socket: String, _ deps: CLIDependencies,
                         leaseId: String) -> CLIOutput {
        guard let raw = p.fence, let fence = parseFence(raw) else {
            return failure(p, name, deps, usage("--fence <token> is required (printed by 'leases acquire')"), .usage)
        }
        guard let file = p.sessionFile else {
            return failure(p, name, deps, usage("--session-file <absolute path> is required"), .usage)
        }
        let client: IPCClient
        switch connect(socket) {
        case .success(let c): client = c
        case .failure(let e): return failure(p, name, deps, e, exitCode(for: e))
        }
        defer { client.close() }
        do {
            switch try attachSession(client, file: file, allowOpen: false, expected: p.expectedNamespace) {
            case .success: break
            case .failure(let e): return failure(p, name, deps, e, e.code == .usage ? .usage : .refused)
            }
            switch try client.call(.leaseValidate, LeaseValidateParams(leaseId: leaseId, fence: fence),
                                   as: LeaseValidateResult.self) {
            case .success(let r):
                let out = success(p, name, deps, r, Text.validate)
                // Exit 0 only when new managed work is authorized now (active phase).
                return r.current.authorized ? out : CLIOutput(exitCode: .refused, stdout: out.stdout, stderr: out.stderr)
            case .failure(let e): return failure(p, name, deps, diagnostic(e), exitCode(for: e))
            }
        } catch {
            let d = transport(error)
            return failure(p, name, deps, d, exitCode(for: d))
        }
    }

    // MARK: - Text rendering

    enum Text {
        static func date(_ d: Date?) -> String {
            guard let d else { return "-" }
            return ISO8601DateFormatter().string(from: d)
        }

        static func status(_ s: DaemonStatusResult) -> String {
            var out = "loadviand \(s.daemonVersion) protocol \(s.protocolVersion)\n"
            out += "  instance:    \(s.instanceId) (pid \(s.process.pid))\n"
            out += "  namespace:   \(s.namespaceKind?.rawValue ?? "unknown") epoch \(s.epoch.map { String($0) } ?? "-")\n"
            out += "  mode:        \(s.mode.rawValue)"
            if let r = s.recoveryReason { out += " (\(r.rawValue): \(LeaseReasonText.english(r)))" }
            out += "\n  uptime:      \(String(format: "%.1f", s.uptimeSeconds)) s\n"
            out += "  sessions:    \(s.activeSessions) active\n"
            out += "  connections: \(s.connections.active)/\(s.connections.maximum) active, \(s.connections.accepted) accepted\n"
            if let st = s.store {
                out += "  store:       schema v\(st.schemaVersion), \(st.journalMode), \(Render.bytes(st.databaseBytes)), "
                    + "\(st.managedDevices) devices, \(st.activeLeases) active leases\n"
            }
            out += "  memory:      phys_footprint \(Render.bytes(s.process.physFootprintBytes))\n"
            return out
        }

        static func pool(_ r: PoolListResult) -> String {
            var out = "Namespace \(r.namespaceKind?.rawValue ?? "unknown"), mode \(r.mode.rawValue)\n"
            if r.devices.isEmpty {
                out += "No managed devices.\n"
            } else {
                out += "Managed devices:\n"
                for d in r.devices {
                    out += "  \(d.device.id)  \(d.device.pool)  \(d.effectiveAvailability.rawValue)  "
                        + "\(d.effectiveReason.rawValue)  fence \(d.device.fenceGeneration)"
                        + (d.activeLeaseId.map { "  lease \($0)" } ?? "") + "\n"
                }
            }
            let o = r.observedUnmanaged
            out += "Observed simulators (unmanaged, never touched): \(o.status.rawValue)"
            if o.status == .fresh || o.status == .stale { out += ", \(o.devices.count) devices" }
            return out + "\n"
        }

        static func sessions(_ r: SessionsListResult) -> String {
            guard !r.sessions.isEmpty else { return "No sessions.\n" }
            return r.sessions.map { s in
                "\(s.id)  \(s.state.rawValue)  \(s.clientKind)  \(s.label ?? "-")  bound=\(s.boundToConnection)  "
                    + "created \(date(s.createdAt))\n"
            }.joined()
        }

        static func leases(_ r: LeasesListResult) -> String {
            guard !r.leases.isEmpty else { return "No leases.\n" }
            return r.leases.map(leaseLine).joined()
        }

        static func leaseLine(_ l: LeaseRecord) -> String {
            "\(l.id)  \(l.state.rawValue)\(l.endReason.map { "(\($0.rawValue))" } ?? "")  device \(l.deviceId)  "
                + "fence \(l.fence)  project \(l.project)  expires \(date(l.expiresAt))\n"
        }

        static func inspect(_ r: LeaseInspectResult) -> String {
            var out = leaseLine(r.lease)
            if let d = r.device { out += "  device: \(d.id) \(d.availability.rawValue) (\(d.availabilityReason.rawValue))\n" }
            if let s = r.session { out += "  session: \(s.id) \(s.state.rawValue)\n" }
            for e in r.events.reversed() {
                out += "  \(date(e.at))  \(e.kind)  \(e.reason?.rawValue ?? "")\n"
            }
            return out
        }

        static func acquire(_ o: AcquireOutput) -> String {
            var out = ""
            switch o.result.status {
            case .granted:
                if let l = o.result.lease { out += "Granted " + leaseLine(l) }
                if let f = o.fenceToken { out += "fence: \(f)\n" }
            case .queued:
                if let q = o.result.queue { out += "Queued \(q.id) in pool \(q.pool)\n" }
            }
            out += "session: \(o.sessionId) (credentials in \(o.sessionFile))\n"
            return out
        }

        static func lease(_ r: LeaseResult) -> String {
            leaseLine(r.lease) + "  phase: \(r.current.phase.rawValue)\(r.replayed ? " (replayed)" : "")\n"
        }

        static func validate(_ r: LeaseValidateResult) -> String {
            leaseLine(r.lease) + "  phase: \(r.current.phase.rawValue), authorized: \(r.current.authorized)\n"
        }
    }
}
