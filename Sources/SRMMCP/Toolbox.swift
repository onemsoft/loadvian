import Foundation
import IPCKit
import LeaseKit
import PolicyKit
import SRMCLI
import SRMCore

/// Result of one tool call: structured content plus the MCP `isError` flag.
struct ToolOutcome {
    var structured: [String: Any]
    var isError: Bool

    static func ok(_ s: [String: Any]) -> ToolOutcome {
        var s = s
        s["ok"] = true
        return ToolOutcome(structured: s, isError: false)
    }

    static func failure(_ code: String, _ message: String, retryable: Bool = false) -> ToolOutcome {
        var e: [String: Any] = ["code": code, "message": message, "retryable": retryable]
        if let hint = Hints.text[code] { e["hint"] = hint }
        return ToolOutcome(structured: ["ok": false, "error": e], isError: true)
    }
}

/// Actionable next steps for common error codes (English; MCP schemas and codes stay English, D-045).
enum Hints {
    static let text: [String: String] = [
        "daemon_not_running": "Start the coordination daemon with 'loadviand run' (or 'Start Daemon' in the app). Host, simulator and storage tools work without it.",
        "socket_error": "Check that the daemon socket path is correct ('loadvian mcp --socket <path>').",
        "not_test_namespace": "This operation exists only in an isolated test namespace.",
        "production_mutations_disabled": "Production coordination is not activated. Only the user can activate it ('loadvian production activate' in a terminal, or the Loadvian app); an agent cannot.",
        "production_not_activated": "Production coordination is not activated for this scope. Only the user can activate it ('loadvian production activate' or the Loadvian app).",
        "approval_not_granted": "Ask the user: request_approval, then wait until list_approvals shows it granted (approve in the Loadvian app or 'loadvian approvals approve <id>' in a terminal).",
        "project_not_authorized": "The user must authorize Loadvian builds for this project, scheme, configuration and action first (request_approval operation authorize_project).",
        "device_unverified": "The device has no recent idle evidence yet; retry in a few seconds.",
        "execution_still_running": "The build process is still running; Loadvian keeps it accounted. Wait for it to exit.",
        "no_session": "Open a coordination session first: manage_session with action 'open'.",
        "session_lost": "The daemon connection broke; the daemon ended the session and released its reservations and leases. Open a new session and re-evaluate.",
        "recovery_mode": "The daemon is in recovery mode; only observation is available until it is restarted normally.",
        "unsafe_conditions": "Retry later when memory pressure is normal.",
        "method_requires_newer_protocol": "The running daemon is older than this command; the user should start the service of the same Loadvian version.",
        "unsupported_protocol_version": "The running service and this command are from different Loadvian versions. The user should quit Loadvian and start the service of the same version.",
        "service_outdated": "The running service is from an older Loadvian and does not have this information. The user should start the service of the same version. Nothing was sent to it.",
        "service_refused_client": "Only the loadvian command installed next to the running service may read this. Use the loadvian command of that installation as the MCP server.",
        "service_unavailable": "The service is in recovery or its store cannot be used now. Nothing was changed.",
    ]
}

/// Tool registry and handlers. Read-only tools reuse the CLI command implementations (same data,
/// same validation, same daemon calls); coordination tools go through the one bound daemon session
/// in `CoordinationLink`. M4-B: `run_build` launches only the controlled `xcodebuild` adapter (typed
/// fields, argv only, after the daemon's one-time start authorization) and `manage_device` runs only
/// `simctl boot|shutdown <UDID>` after the daemon consumed a user approval. No tool accepts an
/// executable, a shell string or free-form build arguments, and no tool can decide an approval.
final class Toolbox {
    let socketPath: String
    let coordinationEnabled: Bool
    let dependencies: CLIDependencies
    let link: CoordinationLink
    let aiScans = AIScanCache()

    init(socketPath: String, coordinationEnabled: Bool, dependencies: CLIDependencies) {
        self.socketPath = socketPath
        self.coordinationEnabled = coordinationEnabled
        self.dependencies = dependencies
        link = CoordinationLink(socketPath: socketPath)
    }

    // MARK: - Contracts

    static let categories = WorkloadCategory.allCases.map(\.rawValue)
    static let verbose = ToolParam(name: "verbose", kind: .boolean,
                                   description: "Include secondary detail (default false: concise)")
    static func limit(_ d: Int, _ max: Int) -> ToolParam {
        ToolParam(name: "limit", kind: .integer, description: "Maximum entries to return (default \(d))", range: 1...max)
    }

    static let all: [ToolSpec] = base.filter { !$0.coordination } + advisory + base.filter(\.coordination)

    private static let base: [ToolSpec] = [
        ToolSpec(name: "get_host_status", title: "Host status",
                 description: "Host, Xcode, memory pressure, swap occupancy, CPU and disk activity, volume capacity and simulator counts. Memory pressure (kernel level) is the primary signal; swap occupancy is informational.",
                 params: [ToolParam(name: "include_rates", kind: .boolean,
                                    description: "Sample twice, 1 s apart, for CPU %, swap-in/out and disk rates (default true)"),
                          verbose]),
        ToolSpec(name: "get_storage_summary", title: "Storage summary",
                 description: "Lightweight developer-storage summary by category (no recursive scan, no file listing). Sizes distinguish reported/allocated; unknown stays unknown.",
                 params: [verbose]),
        ToolSpec(name: "plan_storage_recovery", title: "Storage recovery plan",
                 description: "Read-only plan of recoverable Xcode DerivedData and package caches: what could be removed, what needs review, what is protected and why. Runs a bounded scan of DerivedData (refused under memory pressure). Sizes are upper bounds. Nothing is removed, and no tool can remove or approve anything: only the user can, in the app or with `loadvian cleanup`.",
                 params: [limit(20, 100)]),
        ToolSpec(name: "get_provider_status", title: "Provider status",
                 description: "Optional optimization providers (SimSlim) with availability and enabled read-only capabilities. Optimizing a simulator is not available here: only the user can do it, in the app or with `loadvian optimize`."),
        ToolSpec(name: "list_simulators", title: "Simulator inventory",
                 description: "Simulator devices from simctl (read-only; never boots). Real devices are unmanaged observations.",
                 params: [ToolParam(name: "state", kind: .string, description: "Filter by state, e.g. Booted or Shutdown",
                                    maxLength: 32),
                          ToolParam(name: "runtime", kind: .string, description: "Filter by runtime substring, e.g. iOS-26",
                                    maxLength: 64),
                          limit(50, 200),
                          ToolParam(name: "include_runtimes", kind: .boolean, description: "Also list installed runtimes")]),
        ToolSpec(name: "get_daemon_status", title: "Daemon status",
                 description: "Coordination daemon mode (normal/recovery), namespace (default/test), epoch, store, connections, and this MCP server's own coordination session, if any."),
        ToolSpec(name: "list_managed_devices", title: "Managed pool",
                 description: "Managed devices with effective availability and observed unmanaged simulators (from the daemon)."),
        ToolSpec(name: "list_leases", title: "Leases",
                 description: "Exclusive device leases, newest first, optionally with sessions. Never includes credentials.",
                 params: [ToolParam(name: "state", kind: .string, description: "active or ended", allowed: ["active", "ended"]),
                          ToolParam(name: "device_id", kind: .string, description: "Filter by device id", identifier: true),
                          limit(20, 100),
                          ToolParam(name: "include_sessions", kind: .boolean, description: "Also list sessions")]),
        ToolSpec(name: "get_policy_status", title: "Policy status",
                 description: "Admission policy health, the daemon's current signals (pressure, swap-out rate, CPU, disk) with freshness, reservations and queue length.",
                 params: [verbose]),
        ToolSpec(name: "evaluate_workload", title: "Evaluate workload",
                 description: "Dry run of the admission policy for a planned workload; reserves nothing. Decision is allow, reuse, wait, defer or deny with reason codes (request_user_approval behaves like wait until an approval surface exists). Proceed only on allow or reuse.",
                 params: [ToolParam(name: "category", kind: .string, description: "Workload category", allowed: categories),
                          ToolParam(name: "project", kind: .string, description: "Project identifier", identifier: true),
                          ToolParam(name: "build_identity", kind: .string, description: "Optional build identity (scheme/config)",
                                    identifier: true)],
                 required: ["category", "project"]),
        ToolSpec(name: "list_workloads", title: "Workloads",
                 description: "Coordinated workloads with state, queue position and last decision; give workload_id for one workload.",
                 params: [ToolParam(name: "workload_id", kind: .string, description: "Inspect one workload", identifier: true),
                          ToolParam(name: "state", kind: .string, description: "Filter by state",
                                    allowed: WorkloadState.allCases.map(\.rawValue)),
                          limit(20, 100)]),
        ToolSpec(name: "get_production_status", title: "Production status",
                 description: "Whether the user activated production coordination (disabled by default), managed device count, pending/granted approvals and running/orphaned Loadvian builds.",
                 params: []),
        ToolSpec(name: "list_approvals", title: "Approvals",
                 description: "Approval requests and their state (pending, granted, denied, applied, consumed, expired, revoked). Approvals are decided only by the user in the Loadvian app or an interactive terminal.",
                 params: [ToolParam(name: "state", kind: .string, description: "Filter by state",
                                    allowed: ["pending", "granted", "denied", "applied", "consumed", "expired", "revoked"]),
                          limit(20, 100)]),
        ToolSpec(name: "get_queue_status", title: "Admission queue",
                 description: "Queued workloads in FIFO admission order with positions and blocking reasons.",
                 params: [limit(20, 100)]),
        // Coordination contracts (test namespace; production only after user activation, M4-B).
        ToolSpec(name: "manage_session", title: "Coordination session",
                 description: "Open, inspect or close this agent's coordination session. The session is bound to this MCP server's daemon connection: if the agent exits, the daemon releases everything it held. Test namespace, or a production daemon the user activated (M4-B).",
                 params: [ToolParam(name: "action", kind: .string, description: "open, status or close",
                                    allowed: ["open", "status", "close"]),
                          ToolParam(name: "label", kind: .string, description: "Descriptive label (not authenticated)",
                                    identifier: true)],
                 required: ["action"], readOnly: false, idempotent: false, coordination: true),
        ToolSpec(name: "submit_workload", title: "Request admission",
                 description: "Atomically evaluate and reserve admission for a workload, or queue it (wait_seconds > 0), or get a rejection. Status admitted means a reservation is held until update_workload complete/cancel. Nothing is executed. Test namespace, or a production daemon the user activated (M4-B).",
                 params: [ToolParam(name: "category", kind: .string, description: "Workload category", allowed: categories),
                          ToolParam(name: "project", kind: .string, description: "Project identifier", identifier: true),
                          ToolParam(name: "build_identity", kind: .string, description: "Optional build identity", identifier: true),
                          ToolParam(name: "lease_id", kind: .string, description: "Lease for simulator_dependent work",
                                    identifier: true),
                          ToolParam(name: "fence", kind: .string, description: "Fence token of that lease", maxLength: 256),
                          ToolParam(name: "wait_seconds", kind: .integer,
                                    description: "Queue for up to this many seconds instead of rejecting (0 = no queue)",
                                    range: 0...3_600)],
                 required: ["category", "project"], readOnly: false, idempotent: false, coordination: true),
        ToolSpec(name: "update_workload", title: "Update workload",
                 description: "start (admitted → running, re-validates the reservation), complete (with outcome) or cancel a workload owned by this session; complete/cancel release the reservation.",
                 params: [ToolParam(name: "workload_id", kind: .string, description: "Workload id", identifier: true),
                          ToolParam(name: "action", kind: .string, description: "start, complete or cancel",
                                    allowed: ["start", "complete", "cancel"]),
                          ToolParam(name: "outcome", kind: .string, description: "Required for complete",
                                    allowed: ["succeeded", "failed"])],
                 required: ["workload_id", "action"], readOnly: false, idempotent: false, coordination: true),
        ToolSpec(name: "manage_lease", title: "Device lease",
                 description: "acquire (by pool or device), renew, release or validate an exclusive device lease for this session. Decide on current.authorized, never on a historical status. Test namespace (synthetic devices) or user-enrolled devices of an activated production daemon (M4-B).",
                 params: [ToolParam(name: "action", kind: .string, description: "acquire, renew, release or validate",
                                    allowed: ["acquire", "renew", "release", "validate"]),
                          ToolParam(name: "project", kind: .string, description: "acquire: project identifier", identifier: true),
                          ToolParam(name: "pool", kind: .string, description: "acquire: pool name", identifier: true),
                          ToolParam(name: "device_id", kind: .string, description: "acquire: device id", identifier: true),
                          ToolParam(name: "lease_id", kind: .string, description: "renew/release/validate: lease id",
                                    identifier: true),
                          ToolParam(name: "fence", kind: .string, description: "renew/release/validate: fence token",
                                    maxLength: 256),
                          ToolParam(name: "ttl_seconds", kind: .integer, description: "acquire/renew: lease TTL", range: 1...86_400),
                          ToolParam(name: "wait_seconds", kind: .integer, description: "acquire: wait in the device queue",
                                    range: 0...3_600)],
                 required: ["action"], readOnly: false, idempotent: false, coordination: true),
        ToolSpec(name: "request_approval", title: "Request user approval",
                 description: "Ask the user to approve one exact operation. Creates a pending request only; this tool can never approve. The user decides in the Loadvian app or with 'loadvian approvals approve <id>' in a terminal. Poll list_approvals for the decision.",
                 params: [ToolParam(name: "operation", kind: .string, description: "Operation to approve",
                                    allowed: ["authorize_project", "admit_workload", "boot_device", "shutdown_device",
                                              "enroll_device", "resolve_quarantine"]),
                          ToolParam(name: "target", kind: .string,
                                    description: "authorize_project: absolute .xcodeproj/.xcworkspace path; admit_workload: workload id; device operations: exact device UDID",
                                    maxLength: 1_024),
                          ToolParam(name: "pool", kind: .string, description: "enroll_device: pool name", identifier: true),
                          ToolParam(name: "schemes", kind: .string, description: "authorize_project: comma-separated scheme names",
                                    maxLength: 512),
                          ToolParam(name: "configurations", kind: .string,
                                    description: "authorize_project: comma-separated configurations", maxLength: 256),
                          ToolParam(name: "actions", kind: .string, description: "authorize_project: build, test or build,test",
                                    allowed: ["build", "test", "build,test"]),
                          ToolParam(name: "validity_minutes", kind: .integer, description: "Requested validity once granted",
                                    range: 1...1_440)],
                 required: ["operation", "target"], readOnly: false, idempotent: false, coordination: true),
        ToolSpec(name: "manage_device", title: "Boot or shut down a leased device",
                 description: "Boot or shut down a Loadvian-managed simulator this session holds an active lease on, using a user-granted single-use approval (request_approval boot_device/shutdown_device). The daemon checks the observed state; shutdown is refused while a build or any host process uses the device.",
                 params: [ToolParam(name: "action", kind: .string, description: "boot or shutdown", allowed: ["boot", "shutdown"]),
                          ToolParam(name: "device_id", kind: .string, description: "Device UDID", identifier: true),
                          ToolParam(name: "approval_id", kind: .string, description: "Granted approval id", identifier: true),
                          ToolParam(name: "lease_id", kind: .string, description: "Active lease on the device", identifier: true),
                          ToolParam(name: "fence", kind: .string, description: "Fence token of that lease", maxLength: 256)],
                 required: ["action", "device_id", "approval_id", "lease_id", "fence"], readOnly: false, idempotent: false,
                 coordination: true),
        ToolSpec(name: "run_build", title: "Run a coordinated build",
                 description: "Request admission for and start one controlled xcodebuild build or test of a user-authorized project (typed fields only; managed DerivedData; -jobs 2; tests without parallel testing). Returns once the process is launched (or not admitted); poll list_workloads for completion. Respect WAIT/DEFER/DENY. To continue a queued build, call again with workload_id.",
                 params: [ToolParam(name: "workload_id", kind: .string, description: "Continue a previously queued build",
                                    identifier: true),
                          ToolParam(name: "project_path", kind: .string, description: "Absolute .xcodeproj path", maxLength: 1_024),
                          ToolParam(name: "workspace_path", kind: .string, description: "Absolute .xcworkspace path", maxLength: 1_024),
                          ToolParam(name: "scheme", kind: .string, description: "Shared or user scheme name", maxLength: 64),
                          ToolParam(name: "configuration", kind: .string, description: "Build configuration (default Debug)",
                                    maxLength: 64),
                          ToolParam(name: "action", kind: .string, description: "build or test", allowed: ["build", "test"]),
                          ToolParam(name: "project", kind: .string, description: "Project identifier for policy accounting",
                                    identifier: true),
                          ToolParam(name: "lease_id", kind: .string, description: "Leased destination: lease id", identifier: true),
                          ToolParam(name: "fence", kind: .string, description: "Leased destination: fence token", maxLength: 256),
                          ToolParam(name: "wait_seconds", kind: .integer, description: "Wait for admission (0 = no queue)",
                                    range: 0...600),
                          ToolParam(name: "timeout_seconds", kind: .integer, description: "Build timeout (default 3600)",
                                    range: 60...14_400)],
                 readOnly: false, idempotent: false, coordination: true),
    ]

    var specs: [ToolSpec] { Self.all.filter { coordinationEnabled || !$0.coordination } }

    func spec(named name: String) -> ToolSpec? { specs.first { $0.name == name } }

    // MARK: - Dispatch

    func call(_ spec: ToolSpec, _ a: ToolArgs) async -> ToolOutcome {
        switch spec.name {
        case "get_host_status": return await hostStatus(a)
        case "get_recommendations": return await recommendations()
        case "get_ai_workspace": return await aiWorkspace(a)
        case "get_optimization_eligibility": return await optimizationEligibility(a)
        case "get_storage_summary": return await storageSummary(a)
        case "plan_storage_recovery": return await storagePlan(a)
        case "get_provider_status": return shape(await cli(["providers", "list"])) { Compact.apply($0) as? [String: Any] ?? [:] }
        case "list_simulators": return await simulators(a)
        case "get_daemon_status": return await daemonStatus()
        case "list_managed_devices":
            return shape(await cli(["pool", "list"], daemon: true)) { Compact.apply($0) as? [String: Any] ?? [:] }
        case "list_leases": return await leases(a)
        case "get_policy_status": return policyStatus(await cli(["policy", "status"], daemon: true), verbose: a.bool("verbose", default: false))
        case "evaluate_workload":
            var w = ["policy", "evaluate", "--category", a.string("category")!, "--project", a.string("project")!]
            if let b = a.string("build_identity") { w += ["--build-identity", b] }
            return shape(await cli(w, daemon: true)) { $0 }
        case "list_workloads":
            if let id = a.string("workload_id") { return shape(await cli(["workloads", "inspect", id], daemon: true)) { $0 } }
            var w = ["workloads", "list", "--limit", String(a.int("limit") ?? 20)]
            if let s = a.string("state") { w += ["--state", s] }
            return shape(await cli(w, daemon: true)) { $0 }
        case "get_queue_status":
            return shape(await cli(["queue", "status", "--limit", String(a.int("limit") ?? 20)], daemon: true)) { d in
                var out = d
                out["entries"] = (d["workloads"] as? [[String: Any]] ?? []).map { w -> [String: Any] in
                    let e = w["lastEvaluation"] as? [String: Any]
                    return ["workloadId": w["id"] as Any, "category": w["category"] as Any, "project": w["projectId"] as Any,
                            "queuePosition": w["queuePosition"] as Any, "createdAt": w["createdAt"] as Any,
                            "decision": e?["decision"] as Any,
                            "reasons": (e?["reasons"] as? [[String: Any]] ?? []).compactMap { $0["code"] }]
                }
                out["workloads"] = nil
                return out
            }
        case "manage_session": return await manageSession(a)
        case "submit_workload": return await submitWorkload(a)
        case "update_workload": return await updateWorkload(a)
        case "manage_lease": return await manageLease(a)
        case "get_production_status":
            return shape(await cli(["production", "status"], daemon: true)) { $0 }
        case "list_approvals":
            var w = ["approvals", "list", "--limit", String(a.int("limit") ?? 20)]
            if let st = a.string("state") { w += ["--state", st] }
            return shape(await cli(w, daemon: true)) { $0 }
        case "request_approval": return await requestApproval(a)
        case "manage_device": return await manageDevice(a)
        case "run_build": return await runBuild(a)
        default: return .failure("unknown_tool", "Unknown tool")
        }
    }

    // MARK: - CLI reuse

    struct CLIRun {
        var exitCode: ExitCode
        var envelopes: [[String: Any]]
        var stderr: String
    }

    /// Runs an existing CLI command in-process with `--json` and parses its envelope(s).
    func cli(_ words: [String], daemon: Bool = false) async -> CLIRun {
        var args = words + ["--json"]
        if daemon { args += ["--socket", socketPath] }
        // Streaming commands (`resources watch`) write through `deps.write`; capture it so stdout
        // carries nothing but MCP messages.
        let sink = OutputSink()
        var deps = dependencies
        deps.write = { sink.append($0) }
        var out = await SRMCommandLine.run(args, dependencies: deps)
        out.stdout = sink.text + out.stdout
        // One (pretty-printed) document, or NDJSON for `resources watch`.
        let docs: [[String: Any]]
        if let one = JSON.parse(Data(out.stdout.utf8)) as? [String: Any] {
            docs = [one]
        } else {
            docs = out.stdout.split(separator: "\n").compactMap { JSON.parse(Data($0.utf8)) as? [String: Any] }
        }
        return CLIRun(exitCode: out.exitCode, envelopes: docs, stderr: out.stderr)
    }

    func shape(_ r: CLIRun, _ body: ([String: Any]) -> [String: Any]) -> ToolOutcome {
        guard let env = r.envelopes.first else {
            let line = r.stderr.split(separator: "\n").first.map(String.init) ?? "no output"
            return .failure(r.exitCode == .usage ? "invalid_arguments" : "internal_error", line)
        }
        let errors = (env["errors"] as? [[String: Any]]) ?? []
        if let data = env["data"] as? [String: Any] {
            var s = body(data)
            if !errors.isEmpty { s["warnings"] = errors.map(Self.briefError) }
            return .ok(s)
        }
        let first = errors.first.map(Self.briefError) ?? ["code": "internal_error", "message": "command failed"]
        return .failure(first["code"] as? String ?? "internal_error", first["message"] as? String ?? "",
                         retryable: r.exitCode == .tempFailure)
    }

    static func briefError(_ e: [String: Any]) -> [String: Any] {
        var out: [String: Any] = ["code": e["code"] as Any, "message": e["message"] as Any]
        if let c = e["context"] as? [String: Any], !c.isEmpty { out["context"] = c }
        return out
    }

    // MARK: - Read-only tools

    func hostStatus(_ a: ToolArgs) async -> ToolOutcome {
        let verbose = a.bool("verbose", default: false)
        let status = await cli(["status"])
        let snapshot = await cli(["resources", "snapshot"])
        var outcome = shape(status) { $0 }
        guard !outcome.isError else { return outcome }
        var s = outcome.structured
        if let snap = snapshot.envelopes.first?["data"] as? [String: Any] {
            var memory = snap["memory"] as? [String: Any] ?? [:]
            // Pressure and swap are already reported at the top level.
            if !verbose { memory["vmCounters"] = nil; memory["pressure"] = nil; memory["swap"] = nil }
            s["memory"] = memory
            s["cpu"] = snap["cpu"]
            s["loadAverages"] = snap["loadAverages"]
            s["volume"] = snap["volume"]
            if verbose { s["notes"] = snap["notes"] }
        }
        if a.bool("include_rates", default: true) {
            let watch = await cli(["resources", "watch", "--count", "2", "--interval", "1"])
            // NDJSON: first sample has no previous one; the second carries the interval rates.
            if let tick = watch.envelopes.dropFirst().first?["data"] as? [String: Any] {
                var rates = tick["rates"] as? [String: Any] ?? [:]
                if !verbose { for k in ["fromSequence", "toSequence", "intervalIssue"] { rates[k] = nil } }
                s["rates"] = rates
            } else {
                s["rates"] = ["validity": "unavailable"]
            }
        }
        outcome.structured = Compact.apply(s) as? [String: Any] ?? s
        if verbose == false { outcome.structured["host"] = Self.hostBrief(outcome.structured["host"]) }
        return outcome
    }

    static func hostBrief(_ h: Any?) -> Any {
        guard let h = h as? [String: Any] else { return NSNull() }
        var out: [String: Any] = [:]
        for k in ["modelIdentifier", "architecture", "osProductVersion", "osBuildVersion", "physicalMemoryBytes",
                  "logicalCPUCount", "physicalCPUCount"] where h[k] != nil {
            out[k] = h[k]
        }
        return out.isEmpty ? h : out
    }

    func storageSummary(_ a: ToolArgs) async -> ToolOutcome {
        let verbose = a.bool("verbose", default: false)
        return shape(await cli(["storage", "summary"])) { d in
            // Never return the item, device or root listings (no filesystem inventory over MCP).
            var out: [String: Any] = [:]
            for k in ["level", "pressure", "volume", "categories", "runtimes", "issues", "collectedAt"] { out[k] = d[k] }
            out["counts"] = ["items": (d["items"] as? [Any])?.count as Any, "devices": (d["devices"] as? [Any])?.count as Any,
                             "roots": (d["roots"] as? [Any])?.count as Any]
            if verbose { out["notes"] = d["notes"]; out["activity"] = d["activity"] }
            return Compact.apply(out) as? [String: Any] ?? out
        }
    }

    func storagePlan(_ a: ToolArgs) async -> ToolOutcome {
        let limit = a.int("limit") ?? 20
        return shape(await cli(["cleanup", "plan"], daemon: true)) { d in
            let items = (d["items"] as? [[String: Any]]) ?? []
            var byClass: [String: Int] = [:]
            for i in items { byClass[i["assessment"] as? String ?? "unknown", default: 0] += 1 }
            var out: [String: Any] = ["counts": byClass, "truncated": items.count > limit]
            for k in ["planId", "createdAt", "serviceObserved", "recoverableUpperBytes"] { out[k] = d[k] }
            // Folder names, sizes and codes; no paths.
            out["items"] = items.prefix(limit).map { i in
                i.filter { ["folder", "scope", "assessment", "allocatedBytes", "operation", "loadvianCanRun", "blockers", "recreationCosts"].contains($0.key) }
            }
            return Compact.apply(out) as? [String: Any] ?? out
        }
    }

    func simulators(_ a: ToolArgs) async -> ToolOutcome {
        let limit = a.int("limit") ?? 50
        var outcome = shape(await cli(["devices", "list"])) { d in
            var devices = (d["devices"] as? [[String: Any]]) ?? []
            if let st = a.string("state")?.lowercased() {
                devices = devices.filter { ($0["state"] as? String)?.lowercased() == st }
            }
            if let rt = a.string("runtime")?.lowercased() {
                devices = devices.filter { ($0["runtimeIdentifier"] as? String)?.lowercased().contains(rt) == true }
            }
            var byState: [String: Int] = [:]
            for dev in devices { byState[dev["state"] as? String ?? "unknown", default: 0] += 1 }
            let shown = devices.prefix(limit).map { dev -> [String: Any] in
                let runtime = (dev["runtimeIdentifier"] as? String)?.split(separator: ".").last.map(String.init)
                return ["udid": dev["udid"] as Any, "name": dev["name"] as Any, "state": dev["state"] as Any,
                        "runtime": runtime as Any,
                        "available": ((dev["availability"] as? [String: Any])?["status"] as? String) == "available"]
            }
            return ["matched": devices.count, "returned": shown.count, "truncated": devices.count > shown.count,
                    "byState": byState, "devices": shown, "isPartial": d["isPartial"] as Any,
                    "managed": false, "note": "All simulators are unmanaged observations; leasing applies only to managed pool devices."]
        }
        if !outcome.isError, a.bool("include_runtimes", default: false) {
            let rt = shape(await cli(["runtimes", "list"])) { d in
                ["runtimes": ((d["runtimes"] as? [[String: Any]]) ?? []).map {
                    ["identifier": $0["identifier"] as Any, "name": $0["name"] as Any, "platform": $0["platform"] as Any,
                     "version": $0["version"] as Any,
                     "available": (($0["availability"] as? [String: Any])?["status"] as? String) == "available"]
                }]
            }
            outcome.structured["runtimes"] = rt.isError ? rt.structured["error"] : rt.structured["runtimes"]
        }
        return outcome
    }

    func sessionInfo() async -> [String: Any] {
        let st = await link.status
        var s: [String: Any] = ["coordinationEnabled": coordinationEnabled, "open": st.sessionId != nil]
        if let id = st.sessionId { s["sessionId"] = id; s["boundToConnection"] = true }
        if let ns = st.namespaceKind { s["namespaceKind"] = ns }
        if let loss = st.lastLoss { s["lastLoss"] = loss }
        return s
    }

    func daemonStatus() async -> ToolOutcome {
        var outcome = shape(await cli(["daemon", "status"], daemon: true)) { Compact.apply($0) as? [String: Any] ?? [:] }
        outcome.structured["mcpSession"] = await sessionInfo()
        return outcome
    }

    func leases(_ a: ToolArgs) async -> ToolOutcome {
        let limit = String(a.int("limit") ?? 20)
        var w = ["leases", "list", "--limit", limit]
        if let s = a.string("state") { w += ["--state", s] }
        if let d = a.string("device_id") { w += ["--device", d] }
        var outcome = shape(await cli(w, daemon: true)) { Compact.apply($0) as? [String: Any] ?? [:] }
        if !outcome.isError, a.bool("include_sessions", default: false) {
            let s = shape(await cli(["sessions", "list", "--limit", limit], daemon: true)) { Compact.apply($0) as? [String: Any] ?? [:] }
            outcome.structured["sessions"] = s.isError ? s.structured["error"] : s.structured["sessions"]
        }
        return outcome
    }

    func policyStatus(_ r: CLIRun, verbose: Bool) -> ToolOutcome {
        shape(r) { d in
            var out = d
            if !verbose { out["configuration"] = nil; out["limits"] = nil }
            return Compact.apply(out) as? [String: Any] ?? out
        }
    }

    // MARK: - Coordination tools (test namespace only)

    static func requestId() -> String { "mcp-" + UUID().uuidString.lowercased() }

    func outcome<R: Encodable>(_ r: Result<R, LinkError>, _ body: ([String: Any]) -> [String: Any] = { $0 }) -> ToolOutcome {
        switch r {
        case .success(let v): return .ok(body(JSON.object(v) as? [String: Any] ?? [:]))
        case .failure(let e): return Self.failure(e)
        }
    }

    static func failure(_ e: LinkError) -> ToolOutcome {
        switch e {
        case .noSession: return .failure("no_session", "No coordination session is open")
        case .sessionAlreadyOpen: return .failure("session_already_open", "This MCP server already has an open session")
        case .productionMutationsDisabled:
            return .failure("production_mutations_disabled", "The daemon is not in an isolated test namespace")
        case .daemonNotRunning:
            return .failure("daemon_not_running", "No loadviand daemon is listening on the socket", retryable: true)
        case .sessionLost:
            return .failure("session_lost", "The daemon connection was lost; the session has ended", retryable: true)
        case .transport(let d):
            return .failure("daemon_unreachable", "Transport error: \(String(d.prefix(120)))", retryable: true)
        case .daemon(let body):
            var o = ToolOutcome.failure(body.code.rawValue, LeaseReasonText.english(body.code), retryable: body.retryable)
            if !body.args.isEmpty, var err = o.structured["error"] as? [String: Any] {
                err["context"] = body.args
                o.structured["error"] = err
            }
            return o
        }
    }

    /// Replaces the structured fence object with its compact token text.
    static func withFenceText(_ d: [String: Any], _ fence: FencingToken?) -> [String: Any] {
        var out = d
        out["fence"] = nil
        if let fence { out["fenceToken"] = FenceText.format(fence) }
        return out
    }

    func manageSession(_ a: ToolArgs) async -> ToolOutcome {
        switch a.string("action") {
        case "open":
            switch await link.open(label: a.string("label")) {
            case .success(let s):
                return .ok(["sessionId": s.sessionId, "namespaceKind": s.namespaceKind, "boundToConnection": true,
                            "heartbeatIntervalMilliseconds": s.heartbeatMs,
                            "note": "Bound to this MCP server's connection; the token is never exposed. Closing the session or losing the connection releases its reservations and leases."])
            case .failure(let e): return Self.failure(e)
            }
        case "close":
            switch await link.close() {
            case .success(let id): return .ok(["sessionId": id, "closed": true])
            case .failure(let e): return Self.failure(e)
            }
        default:
            return .ok(await sessionInfo())
        }
    }

    static func guidance(_ status: WorkloadSubmitStatus) -> String {
        switch status {
        case .admitted:
            "Reservation held. Call update_workload start, then complete (or cancel) when done; do not start heavy work without it."
        case .queued:
            "Queued. Poll list_workloads with workload_id; proceed only when state is admitted. Cancel if no longer needed."
        case .rejected:
            "Not admitted. Respect the decision: wait/defer means retry later after re-evaluating; deny means do not run it."
        }
    }

    func submitWorkload(_ a: ToolArgs) async -> ToolOutcome {
        guard let category = WorkloadCategory(rawValue: a.string("category") ?? "") else {
            return .failure("invalid_arguments", "unknown category")
        }
        var fence: FencingToken?
        switch (a.string("lease_id"), a.string("fence")) {
        case (nil, nil): break
        case (_?, let f?):
            guard let t = FenceText.parse(f) else { return .failure("invalid_arguments", "'fence' is not a valid token") }
            fence = t
        default: return .failure("invalid_arguments", "'lease_id' and 'fence' must be given together")
        }
        let wait = a.int("wait_seconds").flatMap { $0 > 0 ? Int64($0) * 1_000 : nil }
        let params = WorkloadSubmitParams(requestId: Self.requestId(), category: category, project: a.string("project")!,
                                          buildIdentity: a.string("build_identity"), leaseId: a.string("lease_id"),
                                          fence: fence, waitMilliseconds: wait, label: "loadvian-mcp")
        let r = await link.call(.workloadSubmit, params, as: WorkloadSubmitResult.self)
        if case .success(let v) = r {
            return outcome(r) { d in var out = d; out["guidance"] = Self.guidance(v.status); return out }
        }
        return outcome(r)
    }

    func updateWorkload(_ a: ToolArgs) async -> ToolOutcome {
        let action = a.string("action")!
        let method: IPCMethod
        var outcomeValue: WorkloadOutcome?
        switch action {
        case "start": method = .workloadStart
        case "cancel": method = .workloadCancel
        default:
            guard let o = a.string("outcome").flatMap(WorkloadOutcome.init(rawValue:)) else {
                return .failure("invalid_arguments", "'outcome' (succeeded or failed) is required for complete")
            }
            method = .workloadComplete
            outcomeValue = o
        }
        let params = WorkloadMutationParams(requestId: Self.requestId(), workloadId: a.string("workload_id")!,
                                            outcome: outcomeValue)
        return outcome(await link.call(method, params, as: WorkloadResult.self))
    }

    func manageLease(_ a: ToolArgs) async -> ToolOutcome {
        let action = a.string("action")!
        if action == "acquire" {
            guard let project = a.string("project") else { return .failure("invalid_arguments", "'project' is required") }
            guard (a.string("pool") == nil) != (a.string("device_id") == nil) else {
                return .failure("invalid_arguments", "give exactly one of 'pool' or 'device_id'")
            }
            let wait = a.int("wait_seconds").flatMap { $0 > 0 ? Int64($0) * 1_000 : nil }
            let params = AcquireParams(requestId: Self.requestId(), sequence: await link.nextSequence(),
                                       pool: a.string("pool"), deviceId: a.string("device_id"), project: project,
                                       ttlMilliseconds: a.int("ttl_seconds").map { Int64($0) * 1_000 },
                                       wait: wait != nil ? true : nil, waitMilliseconds: wait)
            let r = await link.call(.leaseAcquire, params, as: LeaseGrantResult.self)
            let fence: FencingToken? = (try? r.get())?.fence
            return outcome(r) { Self.withFenceText($0, fence) }
        }
        guard let leaseId = a.string("lease_id"), let raw = a.string("fence") else {
            return .failure("invalid_arguments", "'lease_id' and 'fence' are required for \(action)")
        }
        guard let fence = FenceText.parse(raw) else { return .failure("invalid_arguments", "'fence' is not a valid token") }
        if action == "validate" {
            let r = await link.call(.leaseValidate, LeaseValidateParams(leaseId: leaseId, fence: fence),
                                    as: LeaseValidateResult.self)
            return outcome(r)
        }
        let params = LeaseFenceParams(requestId: Self.requestId(), sequence: await link.nextSequence(), leaseId: leaseId,
                                      fence: fence, ttlMilliseconds: a.int("ttl_seconds").map { Int64($0) * 1_000 })
        let r = await link.call(action == "release" ? .leaseRelease : .leaseRenew, params, as: LeaseResult.self)
        let newFence: FencingToken? = (try? r.get())?.fence
        return outcome(r) { Self.withFenceText($0, newFence) }
    }
}

/// Thread-safe text collector for captured CLI output.
final class OutputSink: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = ""
    func append(_ s: String) { lock.lock(); buffer += s; lock.unlock() }
    var text: String { lock.lock(); defer { lock.unlock() }; return buffer }
}
