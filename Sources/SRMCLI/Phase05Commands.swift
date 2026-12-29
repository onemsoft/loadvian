import Foundation
import IPCKit
import LeaseKit
import PolicyKit
import SRMCore

/// Phase 05 diagnostic commands for the resource policy engine and the workload coordinator
/// (protocol v3). Reads and dry-run evaluation work in every namespace; workload mutations are
/// accepted only by a test-namespace daemon. Execution happens in this process through a
/// `WorkloadExecutionAdapter`; only fixture commands exist in Phase 05.
enum Phase05CLI {
    static let groups: Set<String> = ["policy", "workloads", "queue"]

    struct Parsed: Equatable {
        var words: [String] = []
        var json = false
        var socket: String?
        var category: WorkloadCategory?
        var project: String?
        var buildIdentity: String?
        var leaseId: String?
        var fence: String?
        var sessionFile: String?
        var waitSeconds: Double?
        var untilAdmitted = false
        var state: String?
        var limit: Int?
        var outcome: WorkloadOutcome?
        var fixture: FixtureWorkload?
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
            case "--until-admitted": p.untilAdmitted = true
            case "--socket", "--category", "--project", "--build-identity", "--lease-id", "--fence", "--session-file",
                 "--state", "--outcome", "--fixture":
                guard let v = value(a) else { return .failure(usage("\(a) needs a value")) }
                switch a {
                case "--socket", "--session-file":
                    guard v.hasPrefix("/") else { return .failure(usage("\(a) must be an absolute path")) }
                    if a == "--socket" { p.socket = v } else { p.sessionFile = v }
                case "--category":
                    guard let c = WorkloadCategory(rawValue: v) else {
                        return .failure(usage("--category must be one of: "
                                              + WorkloadCategory.allCases.map(\.rawValue).joined(separator: ", ")))
                    }
                    p.category = c
                case "--outcome":
                    guard let o = WorkloadOutcome(rawValue: v) else {
                        return .failure(usage("--outcome must be succeeded or failed"))
                    }
                    p.outcome = o
                case "--fixture":
                    guard let f = FixtureWorkload(rawValue: v) else {
                        return .failure(usage("--fixture must be one of: "
                                              + FixtureWorkload.allCases.map(\.rawValue).joined(separator: ", ")))
                    }
                    p.fixture = f
                case "--project": p.project = v
                case "--build-identity": p.buildIdentity = v
                case "--lease-id": p.leaseId = v
                case "--fence": p.fence = v
                default: p.state = v
                }
            case "--wait-seconds", "--limit":
                guard let raw = value(a), let v = Double(raw), v.isFinite else { return .failure(usage("\(a) needs a number")) }
                if a == "--limit" {
                    guard v == v.rounded(), (1...500).contains(v) else { return .failure(usage("--limit must be 1-500")) }
                    p.limit = Int(v)
                } else {
                    guard (1...3_600).contains(v) else { return .failure(usage("--wait-seconds must be 1-3600")) }
                    p.waitSeconds = v
                }
            default:
                if a.hasPrefix("-") { return .failure(usage("unknown option '\(DiagnosticSanitizer().sanitize(a))'")) }
                p.words.append(a)
            }
            i += 1
        }
        return .success(p)
    }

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
        switch p.words {
        case ["policy", "status"]:
            return Phase04CLI.simple(p4, name, socket, deps, .policyStatus, EmptyParams(), PolicyStatusResult.self,
                                     Text.status)
        case ["policy", "evaluate"]:
            guard let category = p.category, let project = p.project else {
                return Phase04CLI.failure(p4, name, deps, usage("--category and --project are required"), .usage)
            }
            return Phase04CLI.simple(p4, name, socket, deps, .policyEvaluate,
                                     PolicyEvaluateParams(category: category, project: project,
                                                          buildIdentity: p.buildIdentity),
                                     PolicyEvaluateResult.self, { Text.evaluation($0.evaluation, dryRun: true) })
        case ["workloads", "list"]:
            return Phase04CLI.simple(p4, name, socket, deps, .workloadsList, WorkloadsListParams(state: p.state, limit: p.limit),
                                     WorkloadsListResult.self, Text.list)
        case ["queue", "status"]:
            // M4-A: read-only view of the workload admission queue (FIFO order, positions, reasons).
            return Phase04CLI.simple(p4, name, socket, deps, .workloadsList,
                                     WorkloadsListParams(state: WorkloadState.queued.rawValue, limit: p.limit),
                                     WorkloadsListResult.self, Text.list)
        case let w where w.count == 3 && w[0] == "workloads" && w[1] == "inspect":
            return Phase04CLI.simple(p4, name, socket, deps, .workloadInspect, WorkloadInspectParams(workloadId: w[2]),
                                     WorkloadResult.self, { Text.workload($0.workload) })
        case ["workloads", "submit"]:
            return submit(p, p4, name, socket, deps)
        case let w where w.count == 3 && w[0] == "workloads" && ["start", "complete", "cancel"].contains(w[1]):
            return mutate(p, p4, name, socket, deps, verb: w[1], workloadId: w[2])
        case ["workloads", "run"]:
            return await runFixture(p, p4, name, socket, deps)
        default:
            let shown = DiagnosticSanitizer(maxCharacters: 80).sanitize(p.words.joined(separator: " "))
            return CLIOutput(exitCode: .usage, stderr: Render.errorLine(usage("unknown command '\(shown)'"))
                             + "Run '\(SRMIdentity.cliName) --help' for usage.\n")
        }
    }

    /// `--lease-id` and `--fence` go together (simulator-dependent work).
    static func leaseParams(_ p: Parsed) -> Result<(String?, FencingToken?), DiagnosticError> {
        switch (p.leaseId, p.fence) {
        case (nil, nil): return .success((nil, nil))
        case (let l?, let f?):
            guard let token = Phase04CLI.parseFence(f) else { return .failure(usage("--fence is not a valid token")) }
            return .success((l, token))
        default: return .failure(usage("--lease-id and --fence must be given together"))
        }
    }

    static func submitParams(_ p: Parsed) -> Result<WorkloadSubmitParams, DiagnosticError> {
        guard let category = p.category, let project = p.project else {
            return .failure(usage("--category and --project are required"))
        }
        let lease: (String?, FencingToken?)
        switch leaseParams(p) {
        case .success(let l): lease = l
        case .failure(let e): return .failure(e)
        }
        return .success(WorkloadSubmitParams(requestId: Phase04CLI.requestId(), category: category, project: project,
                                             buildIdentity: p.buildIdentity, leaseId: lease.0, fence: lease.1,
                                             waitMilliseconds: p.waitSeconds.map { Int64($0 * 1_000) },
                                             label: "loadvian-cli"))
    }

    static func submit(_ p: Parsed, _ p4: Phase04CLI.Parsed, _ name: String, _ socket: String,
                       _ deps: CLIDependencies) -> CLIOutput {
        let params: WorkloadSubmitParams
        switch submitParams(p) {
        case .success(let v): params = v
        case .failure(let e): return Phase04CLI.failure(p4, name, deps, e, .usage)
        }
        guard let file = p.sessionFile else {
            return Phase04CLI.failure(p4, name, deps, usage("--session-file <absolute path> is required"), .usage)
        }
        guard p.untilAdmitted else {
            return withSession(p4, name, socket, deps, file: file, allowOpen: true) { (client: IPCClient) throws(IPCClientError) -> Result<CLIOutput, IPCErrorBody> in
                try client.call(.workloadSubmit, params, as: WorkloadSubmitResult.self).map {
                    Phase04CLI.success(p4, name, deps, $0, Text.submit)
                }
            }
        }
        guard let wait = p.waitSeconds else {
            return Phase04CLI.failure(p4, name, deps, usage("--until-admitted needs --wait-seconds"), .usage)
        }
        return withSession(p4, name, socket, deps, file: file, allowOpen: true) { (client: IPCClient) throws(IPCClientError) -> Result<CLIOutput, IPCErrorBody> in
            var result: WorkloadSubmitResult
            switch try client.call(.workloadSubmit, params, as: WorkloadSubmitResult.self) {
            case .success(let r): result = r
            case .failure(let e): return .failure(e)
            }
            // The daemon answers at once with a place in the queue. An agent that calls a command cannot poll well: with this
            // option the command itself ends when the work may start (V-4017).
            let deadline = deps.clock.now().monotonicNanoseconds &+ UInt64(wait * 1e9)
            while let w = result.workload, w.state == .queued {
                let method: IPCMethod
                if deps.clock.now().monotonicNanoseconds < deadline {
                    usleep(250_000)
                    method = .workloadInspect
                } else {
                    // Without its owner waiting, the entry would only hold up the others.
                    method = .workloadCancel
                }
                let next = method == .workloadInspect
                    ? try client.call(method, WorkloadInspectParams(workloadId: w.id), as: WorkloadResult.self)
                    : try client.call(method, WorkloadMutationParams(requestId: Phase04CLI.requestId(), workloadId: w.id), as: WorkloadResult.self)
                switch next {
                case .success(let r): result.workload = r.workload
                case .failure(let e): return .failure(e)
                }
            }
            let admitted = result.workload?.state == .admitted
            result.status = admitted ? .admitted : .rejected
            if let last = result.workload?.lastEvaluation { result.evaluation = last }
            let out = Phase04CLI.success(p4, name, deps, result, Text.submit)
            return .success(admitted ? out : CLIOutput(exitCode: .refused, stdout: out.stdout, stderr: out.stderr))
        }
    }

    static func mutate(_ p: Parsed, _ p4: Phase04CLI.Parsed, _ name: String, _ socket: String, _ deps: CLIDependencies,
                       verb: String, workloadId: String) -> CLIOutput {
        guard let file = p.sessionFile else {
            return Phase04CLI.failure(p4, name, deps, usage("--session-file <absolute path> is required"), .usage)
        }
        if verb == "complete", p.outcome == nil {
            return Phase04CLI.failure(p4, name, deps, usage("--outcome succeeded|failed is required"), .usage)
        }
        let method: IPCMethod = verb == "start" ? .workloadStart : (verb == "complete" ? .workloadComplete : .workloadCancel)
        let params = WorkloadMutationParams(requestId: Phase04CLI.requestId(), workloadId: workloadId,
                                            outcome: verb == "complete" ? p.outcome : nil)
        return withSession(p4, name, socket, deps, file: file, allowOpen: false) { (client: IPCClient) throws(IPCClientError) -> Result<CLIOutput, IPCErrorBody> in
            try client.call(method, params, as: WorkloadResult.self).map {
                Phase04CLI.success(p4, name, deps, $0, { Text.workload($0.workload) })
            }
        }
    }

    static func withSession(_ p4: Phase04CLI.Parsed, _ name: String, _ socket: String, _ deps: CLIDependencies,
                            file: String, allowOpen: Bool,
                            _ body: (IPCClient) throws(IPCClientError) -> Result<CLIOutput, IPCErrorBody>) -> CLIOutput {
        let client: IPCClient
        switch Phase04CLI.connect(socket) {
        case .success(let c): client = c
        case .failure(let e): return Phase04CLI.failure(p4, name, deps, e, Phase04CLI.exitCode(for: e))
        }
        defer { client.close() }
        do {
            switch try Phase04CLI.attachSession(client, file: file, allowOpen: allowOpen) {
            case .success: break
            case .failure(let e): return Phase04CLI.failure(p4, name, deps, e, e.code == .usage ? .usage : .refused)
            }
            switch try body(client) {
            case .success(let out): return out
            case .failure(let e): return Phase04CLI.failure(p4, name, deps, Phase04CLI.diagnostic(e), Phase04CLI.exitCode(for: e))
            }
        } catch {
            let d = Phase04CLI.transport(error)
            return Phase04CLI.failure(p4, name, deps, d, Phase04CLI.exitCode(for: d))
        }
    }

    // MARK: - End-to-end fixture lifecycle

    struct RunOutput: Codable {
        var submit: WorkloadSubmitResult
        var workload: WorkloadRecord?
        var execution: WorkloadExecutionResult?
    }

    /// submit → (wait in queue) → start → execute a fixture command locally → complete.
    /// Without `--session-file` the session is bound to this connection: if this process dies, the
    /// daemon ends the session and releases the reservation (the fixture child is this process's own).
    static func runFixture(_ p: Parsed, _ p4: Phase04CLI.Parsed, _ name: String, _ socket: String,
                           _ deps: CLIDependencies) async -> CLIOutput {
        guard let fixture = p.fixture else {
            return Phase04CLI.failure(p4, name, deps, usage("--fixture is required (\(FixtureWorkload.allCases.map(\.rawValue).joined(separator: "|")))"), .usage)
        }
        let params: WorkloadSubmitParams
        switch submitParams(p) {
        case .success(let v): params = v
        case .failure(let e): return Phase04CLI.failure(p4, name, deps, e, .usage)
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
            if let file = p.sessionFile {
                if case .failure(let e) = try Phase04CLI.attachSession(client, file: file, allowOpen: true) {
                    return Phase04CLI.failure(p4, name, deps, e, e.code == .usage ? .usage : .refused)
                }
            } else {
                let open = SessionOpenParams(label: "loadvian-workloads-run", clientKind: "cli", bindToConnection: true,
                                             expectedNamespaceKind: .test)
                if case .failure(let e) = try client.call(.sessionOpen, open, as: SessionOpenResult.self) { return fail(e) }
            }
            let submitted: WorkloadSubmitResult
            switch try client.call(.workloadSubmit, params, as: WorkloadSubmitResult.self) {
            case .success(let r): submitted = r
            case .failure(let e): return fail(e)
            }
            guard var workload = submitted.workload else {
                let out = Phase04CLI.success(p4, name, deps, RunOutput(submit: submitted), Text.run)
                return CLIOutput(exitCode: .refused, stdout: out.stdout, stderr: out.stderr)
            }
            // Bounded wait for queue admission (polls the daemon; never longer than the requested wait).
            let deadline = deps.clock.now().monotonicNanoseconds &+ UInt64((p.waitSeconds ?? 0) * 1e9)
            while workload.state == .queued {
                guard deps.clock.now().monotonicNanoseconds < deadline else { break }
                try? await deps.sleeper.sleep(nanoseconds: 250_000_000)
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
                let out = Phase04CLI.success(p4, name, deps, RunOutput(submit: submitted, workload: workload), Text.run)
                return CLIOutput(exitCode: .refused, stdout: out.stdout, stderr: out.stderr)
            }
            switch try client.call(.workloadStart, WorkloadMutationParams(requestId: Phase04CLI.requestId(),
                                                                          workloadId: workload.id),
                                   as: WorkloadResult.self) {
            case .success(let r): workload = r.workload
            case .failure(let e): return fail(e)
            }
            let adapter = FixtureExecutionAdapter(fixture: fixture, runner: deps.commandRunner, clock: deps.clock)
            let execution = await adapter.execute(workload)
            switch try client.call(.workloadComplete, WorkloadMutationParams(requestId: Phase04CLI.requestId(),
                                                                             workloadId: workload.id,
                                                                             outcome: execution.outcome),
                                   as: WorkloadResult.self) {
            case .success(let r): workload = r.workload
            case .failure(let e): return fail(e)
            }
            let out = Phase04CLI.success(p4, name, deps, RunOutput(submit: submitted, workload: workload, execution: execution),
                                         Text.run)
            return execution.outcome == .succeeded ? out : CLIOutput(exitCode: .refused, stdout: out.stdout, stderr: out.stderr)
        } catch {
            let d = Phase04CLI.transport(error)
            return Phase04CLI.failure(p4, name, deps, d, Phase04CLI.exitCode(for: d))
        }
    }

    // MARK: - Text rendering (English fallback; codes stay in JSON)

    enum Text {
        static func reasons(_ e: PolicyEvaluation) -> String {
            e.reasons.map { r in
                let args = r.args.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
                return "    \(r.blocking ? "-" : "·") \(r.code.rawValue): \(PolicyReasonText.english(r.code))"
                    + (args.isEmpty ? "" : " [\(args)]")
            }.joined(separator: "\n") + "\n"
        }

        static func evaluation(_ e: PolicyEvaluation, dryRun: Bool = false) -> String {
            var out = "Decision: \(e.decision.rawValue)\(dryRun ? " (dry run; nothing was reserved)" : "")"
            if let r = e.retryAfterMilliseconds { out += ", retry after \(r) ms" }
            out += "\n"
            if let s = e.signals {
                out += "  signals: pressure \(s.pressure.rawValue)"
                out += ", swap-out \(s.swapOutBytesPerSecond.map { "\(Int64($0)) B/s" } ?? "unknown")"
                out += ", cpu \(s.cpuBusyPercent.map { "\(Int($0.rounded())) %" } ?? "unknown")"
                out += ", disk \(Render.bytes(s.diskAvailableBytes))"
                out += e.observationAgeMilliseconds.map { " (age \($0) ms)" } ?? ""
                out += "\n"
            }
            return out + "  reasons:\n" + reasons(e)
        }

        static func status(_ s: PolicyStatusResult) -> String {
            var out = "Policy engine: \(s.health.rawValue), namespace \(s.namespaceKind?.rawValue ?? "unknown"), "
                + "mutations \(s.mutationsEnabled ? "enabled (test namespace)" : "disabled")\n"
            out += "  observation: \(s.observation.status.rawValue)"
            if let sig = s.observation.signals {
                out += ", pressure \(sig.pressure.rawValue)"
            }
            out += ", constrained \(s.constrained)\n"
            let reserved = s.reserved.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
            out += "  reserved:    \(reserved.isEmpty ? "none" : reserved)\n"
            out += "  queue:       \(s.queueLength)/\(s.limits.maxQueueLength)\n"
            out += "  limits:      heavy \(s.configuration.maxConcurrentHeavyWorkloads)\(s.configuration.smallBuilds.map { " (\($0.maxBuilds) for small builds)" } ?? ""), total \(s.configuration.maxConcurrentWorkloads), "
                + "per project \(s.configuration.maxHeavyWorkloadsPerProject) (hypotheses)\n"
            return out
        }

        static func workload(_ w: WorkloadRecord) -> String {
            var out = "\(w.id)  \(w.category.rawValue)  \(w.projectId)  \(w.state.rawValue)"
            if let p = w.queuePosition { out += "  queue #\(p)" }
            if let r = w.endReason { out += "  (\(r.rawValue))" }
            if let d = w.deviceId { out += "  device \(d)" }
            out += "\n  last decision: " + evaluation(w.lastEvaluation)
            return out
        }

        static func list(_ r: WorkloadsListResult) -> String {
            guard !r.workloads.isEmpty else { return "No workloads. Queue length \(r.queueLength).\n" }
            return r.workloads.map {
                "\($0.id)  \($0.category.rawValue)  \($0.projectId)  \($0.state.rawValue)"
                    + ($0.queuePosition.map { "  queue #\($0)" } ?? "")
                    + ($0.endReason.map { "  (\($0.rawValue))" } ?? "")
            }.joined(separator: "\n") + "\nQueue length \(r.queueLength).\n"
        }

        static func submit(_ r: WorkloadSubmitResult) -> String {
            var out = "Submit: \(r.status.rawValue)\(r.replayed ? " (replayed)" : "")"
            if let w = r.workload { out += "  workload \(w.id)" }
            return out + "\n" + evaluation(r.evaluation)
        }

        static func run(_ r: RunOutput) -> String {
            var out = submit(r.submit)
            if let w = r.workload { out += "Final: \(w.state.rawValue)" + (w.endReason.map { " (\($0.rawValue))" } ?? "") + "\n" }
            if let e = r.execution {
                out += "Fixture execution: \(e.outcome.rawValue), exit \(e.exitStatus.map(String.init) ?? "-"), "
                    + "\(e.durationMilliseconds) ms\n"
            }
            return out
        }
    }
}
