import Darwin
import Foundation
import IPCKit
import LeaseKit
import PolicyKit
import SRMCore

/// M4-B commands: production activation, the trusted approval surface on the terminal, enrolled
/// real devices, and the controlled `xcodebuild` adapter.
///
/// Decisions (`approval.decide`) are accepted by the daemon only from this executable running an
/// `approvals`, `production` or `managed` command (and never from `loadvian mcp`). In addition, every
/// decision here needs an interactive terminal on stdin and stdout and the typed confirmation of a
/// random code, so an agent driving the CLI without a terminal cannot approve anything.
enum ProductionCLI {
    static let groups: Set<String> = ["production", "approvals", "managed", "build"]

    struct Parsed: Equatable {
        var words: [String] = []
        var json = false
        var socket: String?
        var scopes: [ProductionScope]?
        var pool: String?
        var schemes: [String] = []
        var configurations: [String] = []
        var actions: [BuildAction] = []
        var hours: Double?
        var state: String?
        var limit: Int?
        var project: String?
        var workspace: String?
        var projectId: String?
        var destination: BuildDestination?
        var leaseId: String?
        var fence: String?
        var sessionFile: String?
        var waitSeconds: Double?
        var timeoutSeconds: Double?
        var testNamespace = false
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
            case "--test-namespace": p.testNamespace = true
            case "--socket", "--session-file", "--project", "--workspace":
                guard let v = value(a), v.hasPrefix("/") else { return .failure(usage("\(a) needs an absolute path")) }
                switch a {
                case "--socket": p.socket = v
                case "--session-file": p.sessionFile = v
                case "--project": p.project = v
                default: p.workspace = v
                }
            case "--scopes":
                guard let v = value(a) else { return .failure(usage("--scopes needs a value")) }
                var scopes: [ProductionScope] = []
                for part in v.split(separator: ",") {
                    guard let s = ProductionScope(rawValue: String(part)) else {
                        return .failure(usage("--scopes must list: simulators, workloads"))
                    }
                    if !scopes.contains(s) { scopes.append(s) }
                }
                p.scopes = scopes
            case "--pool", "--scheme", "--configuration", "--action", "--state", "--project-id", "--destination",
                 "--lease-id", "--fence":
                guard let v = value(a) else { return .failure(usage("\(a) needs a value")) }
                switch a {
                case "--pool": p.pool = v
                case "--scheme":
                    guard ExecutionValidation.isSafeName(v) else { return .failure(usage("--scheme is not a safe name")) }
                    p.schemes.append(v)
                case "--configuration":
                    guard ExecutionValidation.isSafeName(v) else { return .failure(usage("--configuration is not a safe name")) }
                    p.configurations.append(v)
                case "--action":
                    guard let b = BuildAction(rawValue: v) else { return .failure(usage("--action must be build or test")) }
                    if !p.actions.contains(b) { p.actions.append(b) }
                case "--state": p.state = v
                case "--project-id":
                    guard LeaseIdentifiers.isSafeToken(v) else { return .failure(usage("--project-id is not a safe token")) }
                    p.projectId = v
                case "--destination":
                    switch v {
                    case "generic": p.destination = .genericSimulator
                    case "leased": p.destination = .leasedDevice
                    default: return .failure(usage("--destination must be generic or leased"))
                    }
                case "--lease-id": p.leaseId = v
                default: p.fence = v
                }
            case "--hours", "--limit", "--wait-seconds", "--timeout-seconds":
                guard let raw = value(a), let v = Double(raw), v.isFinite, v > 0 else {
                    return .failure(usage("\(a) needs a positive number"))
                }
                switch a {
                case "--hours":
                    guard v <= 24 else { return .failure(usage("--hours must be at most 24")) }
                    p.hours = v
                case "--limit":
                    guard v == v.rounded(), v <= 500 else { return .failure(usage("--limit must be 1-500")) }
                    p.limit = Int(v)
                case "--wait-seconds":
                    guard v <= 3_600 else { return .failure(usage("--wait-seconds must be 1-3600")) }
                    p.waitSeconds = v
                default:
                    guard v <= 14_400 else { return .failure(usage("--timeout-seconds must be 1-14400")) }
                    p.timeoutSeconds = v
                }
            default:
                if a.hasPrefix("-") { return .failure(usage("unknown option '\(DiagnosticSanitizer().sanitize(a))'")) }
                p.words.append(a)
            }
            i += 1
        }
        return .success(p)
    }

    static func isUDID(_ s: String) -> Bool { UUID(uuidString: s)?.uuidString == s }

    // MARK: - Running

    static func run(_ arguments: [String], _ deps: CLIDependencies) async -> CLIOutput {
        let p: Parsed
        switch parse(arguments) {
        case .success(let v): p = v
        case .failure(let e):
            return CLIOutput(exitCode: .usage, stderr: Render.errorLine(e) + "Run '\(SRMIdentity.cliName) --help' for usage.\n")
        }
        let socket = p.socket ?? deps.socketPath()
        let name = p.words.prefix(2).joined(separator: " ")
        let p4 = Phase04CLI.Parsed(words: p.words, json: p.json)
        func bad(_ m: String) -> CLIOutput { Phase04CLI.failure(p4, name, deps, usage(m), .usage) }
        switch p.words {
        case ["production", "status"]:
            return Phase04CLI.simple(p4, name, socket, deps, .productionStatus, EmptyParams(), ProductionStatusResult.self,
                                     Text.status)
        case ["production", "activate"]:
            guard let scopes = p.scopes, !scopes.isEmpty else { return bad("--scopes simulators,workloads is required") }
            return decide(p, p4, name, socket, deps, request: ApprovalRequestParams(
                requestId: Phase04CLI.requestId(), operation: .activateProduction, target: "production",
                scope: ApprovalScope(scopes: scopes)), summary: "Activate production coordination for: "
                + scopes.map(\.rawValue).joined(separator: ", "))
        case ["production", "deactivate"]:
            return decide(p, p4, name, socket, deps, request: ApprovalRequestParams(
                requestId: Phase04CLI.requestId(), operation: .deactivateProduction, target: "production"),
                summary: "Deactivate production coordination (running builds stay accounted until they exit)")
        case ["approvals", "list"]:
            return Phase04CLI.simple(p4, name, socket, deps, .approvalList, ApprovalListParams(state: p.state, limit: p.limit),
                                     ApprovalListResult.self, Text.approvals)
        case let w where w.count == 3 && w[0] == "approvals" && (w[1] == "approve" || w[1] == "deny"):
            return decideExisting(p, p4, name, socket, deps, approvalId: w[2], approve: w[1] == "approve")
        case let w where w.count == 3 && w[0] == "managed" && w[1] == "enroll":
            guard isUDID(w[2]) else { return bad("enroll needs an exact uppercase device UDID") }
            guard let pool = p.pool, LeaseIdentifiers.isSafeToken(pool) else { return bad("--pool <name> is required") }
            return decide(p, p4, name, socket, deps, request: ApprovalRequestParams(
                requestId: Phase04CLI.requestId(), operation: .enrollDevice, target: w[2], scope: ApprovalScope(pool: pool)),
                summary: "Enroll simulator \(w[2]) into pool '\(pool)' (Loadvian may then lease, and with separate approvals "
                + "boot or shut it down; it never erases, deletes or clones it)")
        case let w where w.count == 3 && w[0] == "managed" && (w[1] == "unenroll" || w[1] == "resolve"):
            guard isUDID(w[2]) else { return bad("\(w[1]) needs an exact uppercase device UDID") }
            let op: ApprovalOperation = w[1] == "unenroll" ? .unenrollDevice : .resolveQuarantine
            return decide(p, p4, name, socket, deps, request: ApprovalRequestParams(
                requestId: Phase04CLI.requestId(), operation: op, target: w[2]),
                summary: w[1] == "unenroll" ? "Unenroll simulator \(w[2]) (it becomes unmanaged again; nothing is deleted)"
                    : "Release simulator \(w[2]) from quarantine for re-verification (idle evidence is still required)")
        case let w where w.count == 3 && w[0] == "managed" && (w[1] == "boot" || w[1] == "shutdown"):
            guard isUDID(w[2]) else { return bad("\(w[1]) needs an exact uppercase device UDID") }
            return await power(p, p4, name, socket, deps, udid: w[2], action: w[1] == "boot" ? .boot : .shutdown)
        case ["managed", "authorize-project"]:
            guard let container = p.project ?? p.workspace, (p.project == nil) != (p.workspace == nil) else {
                return bad("exactly one of --project <.xcodeproj> or --workspace <.xcworkspace> is required")
            }
            guard !p.schemes.isEmpty, !p.configurations.isEmpty else {
                return bad("--scheme and --configuration are required (repeatable)")
            }
            let actions = p.actions.isEmpty ? [BuildAction.build] : p.actions
            let validity = Int64((p.hours ?? 8) * 3_600_000)
            return decide(p, p4, name, socket, deps, request: ApprovalRequestParams(
                requestId: Phase04CLI.requestId(), operation: .authorizeProject, target: container,
                scope: ApprovalScope(schemes: p.schemes, configurations: p.configurations, actions: actions),
                validityMilliseconds: validity),
                summary: "Allow Loadvian-coordinated xcodebuild for \(container)\n  schemes: \(p.schemes.joined(separator: ", "))"
                + "\n  configurations: \(p.configurations.joined(separator: ", "))\n  actions: "
                + actions.map(\.rawValue).joined(separator: ", ") + "\n  valid for \(validity / 60_000) minutes"
                + "\n  (managed DerivedData only; the project's files are never modified by Loadvian)")
        case ["build", "run"]:
            return await buildRun(p, p4, name, socket, deps)
        default:
            let shown = DiagnosticSanitizer(maxCharacters: 80).sanitize(p.words.joined(separator: " "))
            return CLIOutput(exitCode: .usage, stderr: Render.errorLine(usage("unknown command '\(shown)'"))
                             + "Run '\(SRMIdentity.cliName) --help' for usage.\n")
        }
    }

    // MARK: - Interactive confirmation (trusted terminal surface)

    /// Shows the exact operation and asks for a random code on an interactive terminal. Refuses when
    /// stdin or stdout is not a terminal (agents, pipes, scripts).
    static func confirm(_ summary: String, approve: Bool) -> Bool {
        guard isatty(STDIN_FILENO) == 1, isatty(STDOUT_FILENO) == 1 else { return false }
        let code = String(format: "%04d", Int.random(in: 0...9_999))
        print("\(approve ? "APPROVE" : "DENY"): \(summary)")
        print("Type \(code) and press Return to confirm (anything else cancels): ", terminator: "")
        fflush(stdout)
        return readLine(strippingNewline: true)?.trimmingCharacters(in: .whitespaces) == code
    }

    static func notConfirmed(_ p4: Phase04CLI.Parsed, _ name: String, _ deps: CLIDependencies) -> CLIOutput {
        Phase04CLI.failure(p4, name, deps, DiagnosticError(
            code: .unrecognized("confirmation_required"),
            message: "Not confirmed. Approvals need an interactive terminal and the typed confirmation code "
                + "(or the Loadvian app); agents and MCP tools cannot approve."), .refused)
    }

    static func decide(_ p: Parsed, _ p4: Phase04CLI.Parsed, _ name: String, _ socket: String, _ deps: CLIDependencies,
                       request: ApprovalRequestParams, summary: String) -> CLIOutput {
        guard confirm(summary, approve: true) else { return notConfirmed(p4, name, deps) }
        return Phase04CLI.simple(p4, name, socket, deps, .approvalDecide,
                                 ApprovalDecideParams(request: request, decision: .approve, surface: .cli),
                                 ApprovalResult.self, Text.approvalResult)
    }

    static func decideExisting(_ p: Parsed, _ p4: Phase04CLI.Parsed, _ name: String, _ socket: String,
                               _ deps: CLIDependencies, approvalId: String, approve: Bool) -> CLIOutput {
        guard LeaseIdentifiers.isSafeToken(approvalId) else {
            return Phase04CLI.failure(p4, name, deps, usage("invalid approval id"), .usage)
        }
        let client: IPCClient
        switch Phase04CLI.connect(socket) {
        case .success(let c): client = c
        case .failure(let e): return Phase04CLI.failure(p4, name, deps, e, Phase04CLI.exitCode(for: e))
        }
        defer { client.close() }
        do {
            let list: ApprovalListResult
            switch try client.call(.approvalList, ApprovalListParams(state: ApprovalState.pending.rawValue, limit: 500),
                                   as: ApprovalListResult.self) {
            case .success(let r): list = r
            case .failure(let e): return Phase04CLI.failure(p4, name, deps, Phase04CLI.diagnostic(e), Phase04CLI.exitCode(for: e))
            }
            guard let record = list.approvals.first(where: { $0.id == approvalId }) else {
                return Phase04CLI.failure(p4, name, deps, DiagnosticError(code: .unrecognized("approval_not_found"),
                                                                          message: "No pending approval with this id"), .refused)
            }
            guard confirm(Text.describe(record), approve: approve) else { return notConfirmed(p4, name, deps) }
            switch try client.call(.approvalDecide, ApprovalDecideParams(approvalId: approvalId,
                                                                         decision: approve ? .approve : .deny, surface: .cli),
                                   as: ApprovalResult.self) {
            case .success(let r): return Phase04CLI.success(p4, name, deps, r, Text.approvalResult)
            case .failure(let e): return Phase04CLI.failure(p4, name, deps, Phase04CLI.diagnostic(e), Phase04CLI.exitCode(for: e))
            }
        } catch {
            let d = Phase04CLI.transport(error)
            return Phase04CLI.failure(p4, name, deps, d, Phase04CLI.exitCode(for: d))
        }
    }

    // MARK: - Power (user-initiated boot / shutdown of an enrolled device)

    struct PowerOutput: Codable {
        var approval: ApprovalRecord
        var authorization: DevicePowerResult?
        var commandExitStatus: Int32?
        var report: DevicePowerResult?
    }

    static func power(_ p: Parsed, _ p4: Phase04CLI.Parsed, _ name: String, _ socket: String, _ deps: CLIDependencies,
                      udid: String, action: DevicePowerAction) async -> CLIOutput {
        let summary = action == .boot
            ? "Boot enrolled simulator \(udid) (one time; Loadvian verifies it is shut down and not leased by anyone else)"
            : "Shut down enrolled simulator \(udid) (one time; refused if it is leased by another session, a Loadvian build "
                + "targets it, or a host process such as xcodebuild/xctest/simctl references it)"
        guard confirm(summary, approve: true) else { return notConfirmed(p4, name, deps) }
        guard let spec = SimctlPowerCommand.spec(udid: udid, action: action) else {
            return Phase04CLI.failure(p4, name, deps, usage("invalid UDID"), .usage)
        }
        let client: IPCClient
        switch Phase04CLI.connect(socket) {
        case .success(let c): client = c
        case .failure(let e): return Phase04CLI.failure(p4, name, deps, e, Phase04CLI.exitCode(for: e))
        }
        defer { client.close() }
        func fail(_ e: IPCErrorBody) -> CLIOutput {
            Phase04CLI.failure(p4, name, deps, Phase04CLI.diagnostic(e), Phase04CLI.exitCode(for: e))
        }
        do {
            let approval: ApprovalRecord
            let request = ApprovalRequestParams(requestId: Phase04CLI.requestId(), operation: action.approvalOperation,
                                                target: udid)
            switch try client.call(.approvalDecide, ApprovalDecideParams(request: request, decision: .approve, surface: .cli),
                                   as: ApprovalResult.self) {
            case .success(let r): approval = r.approval
            case .failure(let e): return fail(e)
            }
            // With --lease-id/--fence/--session-file the power operation runs in the session that holds the
            // device's lease (the device is leased, so only its holder may power it); otherwise in a
            // connection-bound session of this trusted command (unleased devices only).
            if p.leaseId != nil || p.fence != nil {
                guard let file = p.sessionFile, p.leaseId != nil, let f = p.fence, Phase04CLI.parseFence(f) != nil else {
                    return Phase04CLI.failure(p4, name, deps, usage("--lease-id, a valid --fence and --session-file go together"), .usage)
                }
                if case .failure(let e) = try Phase04CLI.attachSession(client, file: file, allowOpen: false,
                                                                      expected: p.testNamespace ? .test : .default) {
                    return Phase04CLI.failure(p4, name, deps, e, e.code == .usage ? .usage : .refused)
                }
            } else {
                let open = SessionOpenParams(label: "loadvian-managed-power", clientKind: "cli", bindToConnection: true,
                                             expectedNamespaceKind: p.testNamespace ? .test : .default)
                if case .failure(let e) = try client.call(.sessionOpen, open, as: SessionOpenResult.self) { return fail(e) }
            }
            var out = PowerOutput(approval: approval)
            switch try client.call(.devicePower, DevicePowerParams(requestId: Phase04CLI.requestId(), deviceId: udid,
                                                                   action: action, phase: .authorize,
                                                                   approvalId: approval.id, leaseId: p.leaseId,
                                                                   fence: p.fence.flatMap(Phase04CLI.parseFence)),
                                   as: DevicePowerResult.self) {
            case .success(let r): out.authorization = r
            case .failure(let e): return fail(e)
            }
            guard out.authorization?.authorized == true else {
                let o = Phase04CLI.success(p4, name, deps, out, Text.power)
                return CLIOutput(exitCode: .refused, stdout: o.stdout, stderr: o.stderr)
            }
            var succeeded = false
            if let result = try? await deps.commandRunner.run(spec), case .exited(let code) = result.termination {
                out.commandExitStatus = code
                succeeded = code == 0
            }
            if case .success(let r) = try client.call(.devicePower, DevicePowerParams(
                requestId: Phase04CLI.requestId(), deviceId: udid, action: action, phase: .report, succeeded: succeeded),
                                                      as: DevicePowerResult.self) { out.report = r }
            let o = Phase04CLI.success(p4, name, deps, out, Text.power)
            return succeeded ? o : CLIOutput(exitCode: .refused, stdout: o.stdout, stderr: o.stderr)
        } catch {
            let d = Phase04CLI.transport(error)
            return Phase04CLI.failure(p4, name, deps, d, Phase04CLI.exitCode(for: d))
        }
    }

    // MARK: - build run (controlled xcodebuild)

    struct BuildOutput: Codable {
        var submit: WorkloadSubmitResult
        var workload: WorkloadRecord?
        /// `registered`, or `refused` with `attachError` (never silently assumed).
        var attach: String?
        var attachError: String?
        var outcome: XcodeBuildRunner.Outcome?
        /// xcodebuild's own exit status (nil when signalled or still running).
        var buildExitStatus: Int32?
        /// Loadvian lifecycle acknowledgement: acknowledged, pending, failed.
        var completion: BuildRunStatus.Completion?
        var completionError: String?
        var note: String?
    }

    static func executionRequest(_ p: Parsed) -> Result<(ExecutionRequest, String), DiagnosticError> {
        guard let container = p.project ?? p.workspace, (p.project == nil) != (p.workspace == nil) else {
            return .failure(usage("exactly one of --project <.xcodeproj> or --workspace <.xcworkspace> is required"))
        }
        guard p.schemes.count == 1, let scheme = p.schemes.first else { return .failure(usage("one --scheme is required")) }
        guard p.configurations.count <= 1 else { return .failure(usage("at most one --configuration")) }
        guard p.actions.count <= 1 else { return .failure(usage("at most one --action")) }
        let action = p.actions.first ?? .build
        let destination = p.destination ?? (action == .test ? .leasedDevice : .genericSimulator)
        if destination == .leasedDevice, p.leaseId == nil || p.fence == nil || p.sessionFile == nil {
            return .failure(usage("--destination leased needs --lease-id, --fence and the --session-file that holds the lease"))
        }
        let projectId = p.projectId ?? {
            let base = ((container as NSString).lastPathComponent as NSString).deletingPathExtension.lowercased()
            let token = String(base.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) && $0.isASCII ? Character($0) : "-" })
            return LeaseIdentifiers.isSafeToken(token) ? token : "project"
        }()
        return .success((ExecutionRequest(containerPath: container, containerKind: p.project != nil ? .project : .workspace,
                                          scheme: scheme, configuration: p.configurations.first ?? "Debug", action: action,
                                          destination: destination), projectId))
    }

    static func buildRun(_ p: Parsed, _ p4: Phase04CLI.Parsed, _ name: String, _ socket: String,
                         _ deps: CLIDependencies) async -> CLIOutput {
        let request: ExecutionRequest
        let projectId: String
        switch executionRequest(p) {
        case .success(let v): (request, projectId) = v
        case .failure(let e): return Phase04CLI.failure(p4, name, deps, e, .usage)
        }
        var lease: (String?, FencingToken?) = (nil, nil)
        if let l = p.leaseId, let f = p.fence {
            guard let token = Phase04CLI.parseFence(f) else {
                return Phase04CLI.failure(p4, name, deps, usage("--fence is not a valid token"), .usage)
            }
            lease = (l, token)
        }
        let client: IPCClient
        switch Phase04CLI.connect(socket) {
        case .success(let c): client = c
        case .failure(let e): return Phase04CLI.failure(p4, name, deps, e, Phase04CLI.exitCode(for: e))
        }
        defer { client.close() }
        func fail(_ e: IPCErrorBody) -> CLIOutput {
            Phase04CLI.failure(p4, name, deps, Phase04CLI.diagnostic(e), Phase04CLI.exitCode(for: e))
        }
        let expected: AuthorityNamespaceKind = p.testNamespace ? .test : .default
        do {
            if let file = p.sessionFile {
                if case .failure(let e) = try Phase04CLI.attachSession(client, file: file, allowOpen: lease.0 == nil,
                                                                      expected: expected) {
                    return Phase04CLI.failure(p4, name, deps, e, e.code == .usage ? .usage : .refused)
                }
            } else {
                // Bound to this connection: if this process dies, the session ends and the build (if
                // still running) is kept accounted as orphaned until it exits.
                let open = SessionOpenParams(label: "loadvian-build-run", clientKind: "cli", bindToConnection: true,
                                             expectedNamespaceKind: expected)
                if case .failure(let e) = try client.call(.sessionOpen, open, as: SessionOpenResult.self) { return fail(e) }
            }
            let params = WorkloadSubmitParams(requestId: Phase04CLI.requestId(), category: request.action == .test ? .test : .build,
                                              project: projectId, leaseId: lease.0, fence: lease.1,
                                              waitMilliseconds: p.waitSeconds.map { Int64($0 * 1_000) }, label: "loadvian-build-run",
                                              execution: request)
            let submitted: WorkloadSubmitResult
            switch try client.call(.workloadSubmit, params, as: WorkloadSubmitResult.self) {
            case .success(let r): submitted = r
            case .failure(let e): return fail(e)
            }
            var out = BuildOutput(submit: submitted)
            func refused(_ note: String) -> CLIOutput {
                out.note = note
                let o = Phase04CLI.success(p4, name, deps, out, Text.build)
                return CLIOutput(exitCode: .refused, stdout: o.stdout, stderr: o.stderr)
            }
            guard var workload = submitted.workload else { return refused("not admitted") }
            // Bounded wait in the FIFO queue; WAIT/DEFER/DENY are respected, never bypassed.
            let deadline = deps.clock.now().monotonicNanoseconds &+ UInt64((p.waitSeconds ?? 0) * 1e9)
            while workload.state == .queued, deps.clock.now().monotonicNanoseconds < deadline {
                try? await deps.sleeper.sleep(nanoseconds: 1_000_000_000)
                switch try client.call(.workloadInspect, WorkloadInspectParams(workloadId: workload.id), as: WorkloadResult.self) {
                case .success(let r): workload = r.workload
                case .failure(let e): return fail(e)
                }
            }
            guard workload.state == .admitted else {
                if workload.state == .queued {
                    _ = try client.call(.workloadCancel, WorkloadMutationParams(requestId: Phase04CLI.requestId(),
                                                                                workloadId: workload.id),
                                        as: WorkloadResult.self)
                }
                out.workload = workload
                return refused("not admitted within the wait; nothing was started")
            }
            // One-time launch authorization: validated again (session, reservation, lease, fence, project
            // authorization) immediately before launch.
            let started: WorkloadResult
            switch try client.call(.workloadStart, WorkloadMutationParams(requestId: Phase04CLI.requestId(),
                                                                          workloadId: workload.id),
                                   as: WorkloadResult.self) {
            case .success(let r): started = r
            case .failure(let e): return fail(e)
            }
            workload = started.workload
            out.workload = workload
            guard started.launchAuthorized == true, let execution = workload.execution else {
                return refused("no launch authorization (already started)")
            }
            let logDirectory = SimctlPowerCommand.logDirectory(derivedDataPath: execution.derivedDataPath)
            guard let runner = XcodeBuildRunner(workload: workload, logDirectory: logDirectory),
                  let launched = runner.launch() else {
                // Nothing runs: the marker scan confirms it and the reservation is released.
                _ = try client.call(.workloadComplete, WorkloadMutationParams(requestId: Phase04CLI.requestId(),
                                                                              workloadId: workload.id, outcome: .failed),
                                    as: WorkloadResult.self)
                return refused("xcodebuild could not be launched")
            }
            // Attach with verified identity; the identity is unreadable for a moment during exec.
            out.attach = "refused"
            for attempt in 0..<40 {
                switch try client.call(.workloadAttach, WorkloadAttachParams(requestId: Phase04CLI.requestId(),
                                                                             workloadId: workload.id, pid: launched.pid,
                                                                             pidStartMicroseconds: launched.start),
                                       as: WorkloadResult.self) {
                case .success(let r):
                    workload = r.workload
                    out.attach = "registered"
                    out.attachError = nil
                case .failure(let e):
                    out.attachError = e.code.rawValue
                    if e.code == .executionIdentityPending, attempt < 39, runner.isRunning {
                        try? await deps.sleeper.sleep(nanoseconds: 100_000_000)
                        continue
                    }
                }
                break
            }
            let timeout = UInt64((p.timeoutSeconds ?? 3_600) * 1e9)
            let begin = deps.clock.now().monotonicNanoseconds
            var lastBeat = begin
            var timedOut = false
            while runner.isRunning {
                let now = deps.clock.now().monotonicNanoseconds
                if now &- begin >= timeout, !timedOut {
                    timedOut = true
                    runner.terminateOwnChild()
                    // Grace for the child to stop; never assumed.
                    for _ in 0..<30 where runner.isRunning { try? await deps.sleeper.sleep(nanoseconds: 1_000_000_000) }
                    break
                }
                if now &- lastBeat >= 30_000_000_000 {
                    lastBeat = now
                    _ = try? client.call(.sessionHeartbeat, EmptyParams(), as: SessionResult.self)
                }
                try? await deps.sleeper.sleep(nanoseconds: 500_000_000)
            }
            let outcome = runner.finished(timedOut: timedOut)
            out.outcome = outcome
            if outcome.state == "still_running" {
                out.completion = .pending
                out.note = "still running after the timeout; Loadvian keeps it accounted until it exits"
                let o = Phase04CLI.success(p4, name, deps, out, Text.build)
                return CLIOutput(exitCode: .tempFailure, stdout: o.stdout, stderr: o.stderr)
            }
            out.buildExitStatus = outcome.state == "exited" ? outcome.exitStatus : nil
            let ok = outcome.state == "exited" && outcome.exitStatus == 0
            // Loadvian acknowledges only with positive evidence that the build and its related processes are
            // gone; retry within the descendant grace, then report pending (never success).
            var completion = BuildRunStatus.Completion.failed
            for attempt in 0..<25 {
                let answer: Result<WorkloadResult, IPCErrorBody>
                do {
                    answer = try client.call(.workloadComplete, WorkloadMutationParams(
                        requestId: Phase04CLI.requestId(), workloadId: workload.id, outcome: ok ? .succeeded : .failed,
                        exitStatus: outcome.exitStatus), as: WorkloadResult.self)
                } catch {
                    out.completionError = "transport"
                    break
                }
                switch answer {
                case .success(let r):
                    out.workload = r.workload
                    completion = .acknowledged
                    out.completionError = nil
                case .failure(let e):
                    out.completionError = e.code.rawValue
                    if BuildRunStatus.isPending(e.code) {
                        completion = .pending
                        if attempt < 24 {
                            _ = try? client.call(.sessionHeartbeat, EmptyParams(), as: SessionResult.self)
                            try? await deps.sleeper.sleep(nanoseconds: 2_000_000_000)
                            continue
                        }
                    } else if e.code == .workloadStateConflict,
                              case .success(let r)? = try? client.call(
                                  .workloadInspect, WorkloadInspectParams(workloadId: workload.id), as: WorkloadResult.self),
                              BuildRunStatus.endedByObservation(r.workload) {
                        out.workload = r.workload
                        completion = .acknowledged
                        out.completionError = nil
                    } else {
                        completion = .failed
                    }
                }
                break
            }
            out.completion = completion
            switch completion {
            case .acknowledged: break
            case .pending: out.note = "Loadvian keeps the workload accounted until the build and related processes are gone; check 'loadvian workloads inspect \(workload.id)'"
            case .failed: out.note = "Loadvian did not record the completion; the daemon still accounts the workload: check 'loadvian workloads inspect \(workload.id)'"
            }
            let o = Phase04CLI.success(p4, name, deps, out, Text.build)
            return CLIOutput(exitCode: BuildRunStatus.exitCode(outcome: outcome, completion: completion),
                             stdout: o.stdout, stderr: o.stderr)
        } catch {
            let d = Phase04CLI.transport(error)
            return Phase04CLI.failure(p4, name, deps, d, Phase04CLI.exitCode(for: d))
        }
    }

    // MARK: - Text (English fallback; codes stay in JSON)

    enum Text {
        static func status(_ s: ProductionStatusResult) -> String {
            var out = "Production coordination: \(s.activation.enabled ? "ACTIVE" : "not activated")"
                + " (namespace \(s.namespaceKind.rawValue))\n"
            out += "  scopes:             \(s.activation.scopes.isEmpty ? "none" : s.activation.scopes.map(\.rawValue).joined(separator: ", "))\n"
            out += "  managed devices:    \(s.managedDevices)\n"
            out += "  approvals:          \(s.pendingApprovals) pending, \(s.grantedApprovals) granted\n"
            out += "  executions:         \(s.runningExecutions) running, \(s.orphanedExecutions) orphaned (kept accounted)\n"
            if let legacy = s.legacyAuthority {
                out += "  legacy authority:   detected (\(legacy)); activation and coordination changes are refused until it stops\n"
            }
            out += "  booted idle attribution: \(s.bootedDeviceIdleAttribution ? "enabled" : "disabled (booted devices are never treated as idle)")\n"
            return out
        }

        static func describe(_ r: ApprovalRecord) -> String {
            var out = "\(r.operation.rawValue) \(r.target)"
            if let pool = r.scope.pool { out += " pool=\(pool)" }
            if let s = r.scope.scopes { out += " scopes=\(s.map(\.rawValue).joined(separator: ","))" }
            if let s = r.scope.schemes { out += " schemes=\(s.joined(separator: ","))" }
            if let c = r.scope.configurations { out += " configurations=\(c.joined(separator: ","))" }
            if let a = r.scope.actions { out += " actions=\(a.map(\.rawValue).joined(separator: ","))" }
            out += " validity=\(r.validityMilliseconds / 1_000)s"
            if let k = r.requesterKind { out += " requested by \(k)" }
            return out
        }

        static func approvals(_ r: ApprovalListResult) -> String {
            guard !r.approvals.isEmpty else { return "No approvals.\n" }
            return r.approvals.map { "\($0.id)  \($0.state.rawValue)  " + describe($0) }.joined(separator: "\n") + "\n"
        }

        static func approvalResult(_ r: ApprovalResult) -> String {
            var out = "Approval \(r.approval.id): \(r.approval.state.rawValue)  " + describe(r.approval) + "\n"
            if let a = r.activation {
                out += "  production: \(a.enabled ? "active" : "not activated"), scopes "
                    + (a.scopes.isEmpty ? "none" : a.scopes.map(\.rawValue).joined(separator: ", ")) + "\n"
            }
            if let d = r.device { out += "  device \(d.id): \(d.availability.rawValue) (\(d.ownership.rawValue))\n" }
            return out
        }

        static func power(_ o: PowerOutput) -> String {
            var out = "Approval \(o.approval.id): \(o.approval.state.rawValue)\n"
            if let a = o.authorization { out += "  authorized: \(a.authorized)\n" }
            if let c = o.commandExitStatus { out += "  simctl exit status: \(c)\n" }
            if o.report != nil { out += "  reported to the daemon\n" }
            return out
        }

        static func build(_ o: BuildOutput) -> String {
            var out = Phase05CLI.Text.submit(o.submit)
            if let w = o.workload {
                out += "Workload \(w.id): \(w.state.rawValue)" + (w.endReason.map { " (\($0.rawValue))" } ?? "")
                if let e = w.execution { out += ", execution \(e.phase.rawValue)" }
                out += "\n"
            }
            if let a = o.attach {
                out += "  attach: \(a)" + (o.attachError.map { " (\($0); the daemon identifies the build by its executable and DerivedData path)" } ?? "") + "\n"
            }
            if let r = o.outcome {
                out += "  xcodebuild: \(r.state)" + (r.exitStatus.map { ", exit \($0)" } ?? "")
                    + ", \(r.durationMilliseconds) ms\(r.timedOut ? ", timed out" : "")\n  log: \(r.logPath)\n"
            }
            if let c = o.completion {
                out += "  Loadvian completion: \(c.rawValue)" + (o.completionError.map { " (\($0))" } ?? "") + "\n"
            }
            if let n = o.note { out += "  note: \(n)\n" }
            return out
        }
    }
}
