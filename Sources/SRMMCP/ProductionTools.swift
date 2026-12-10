import Foundation
import IPCKit
import LeaseKit
import PolicyKit
import SRMCLI
import SRMCore

/// M4-B coordination tools: approval requests, power operations on leased devices and the
/// controlled build adapter. All of them act through this server's bound session.
extension Toolbox {
    static func csv(_ s: String?) -> [String] {
        (s ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    func requestApproval(_ a: ToolArgs) async -> ToolOutcome {
        guard let op = ApprovalOperation(rawValue: a.string("operation") ?? ""), let target = a.string("target") else {
            return .failure("invalid_arguments", "'operation' and 'target' are required")
        }
        var scope = ApprovalScope()
        switch op {
        case .authorizeProject:
            let actions = Self.csv(a.string("actions") ?? "build").compactMap(BuildAction.init(rawValue:))
            scope = ApprovalScope(schemes: Self.csv(a.string("schemes")), configurations: Self.csv(a.string("configurations")),
                                  actions: actions)
        case .enrollDevice:
            scope = ApprovalScope(pool: a.string("pool"))
        case .activateProduction, .deactivateProduction, .unenrollDevice:
            return .failure("invalid_arguments", "This operation is user-initiated only (Loadvian app or terminal)")
        default:
            break
        }
        let params = ApprovalRequestParams(requestId: Self.requestId(), operation: op, target: target, scope: scope,
                                           validityMilliseconds: a.int("validity_minutes").map { Int64($0) * 60_000 })
        return outcome(await link.call(.approvalRequest, params, as: ApprovalResult.self)) { d in
            var out = d
            out["guidance"] = "Pending until the user decides in the Loadvian app or with 'loadvian approvals approve <id>' in a terminal. Poll list_approvals; never assume approval."
            return out
        }
    }

    func manageDevice(_ a: ToolArgs) async -> ToolOutcome {
        guard let action = DevicePowerAction(rawValue: a.string("action") ?? ""), let udid = a.string("device_id"),
              let approvalId = a.string("approval_id"), let leaseId = a.string("lease_id"),
              let fence = a.string("fence").flatMap(FenceText.parse) else {
            return .failure("invalid_arguments", "action, device_id, approval_id, lease_id and a valid fence are required")
        }
        guard let spec = SimctlPowerCommand.spec(udid: udid, action: action) else {
            return .failure("invalid_arguments", "device_id must be an exact device UDID")
        }
        let authorize = DevicePowerParams(requestId: Self.requestId(), deviceId: udid, action: action, phase: .authorize,
                                          approvalId: approvalId, leaseId: leaseId, fence: fence)
        let granted: DevicePowerResult
        switch await link.call(.devicePower, authorize, as: DevicePowerResult.self) {
        case .success(let r): granted = r
        case .failure(let e): return Self.failure(e)
        }
        guard granted.authorized else {
            return .failure("device_state_conflict", "Not authorized (replayed request); nothing was run")
        }
        var exit: Int32?
        if let r = try? await dependencies.commandRunner.run(spec), case .exited(let code) = r.termination { exit = code }
        let ok = exit == 0
        _ = await link.call(.devicePower, DevicePowerParams(requestId: Self.requestId(), deviceId: udid, action: action,
                                                            phase: .report, succeeded: ok), as: DevicePowerResult.self)
        guard ok else {
            return .failure("simctl_failed", "simctl \(action.rawValue) did not succeed (exit \(exit.map(String.init) ?? "-"))")
        }
        return .ok(["deviceId": udid, "action": action.rawValue, "approvalId": approvalId, "approvalConsumed": true])
    }

    // MARK: - run_build

    func runBuild(_ a: ToolArgs) async -> ToolOutcome {
        var workload: WorkloadRecord
        if let id = a.string("workload_id") {
            switch await link.call(.workloadInspect, WorkloadInspectParams(workloadId: id), as: WorkloadResult.self) {
            case .success(let r): workload = r.workload
            case .failure(let e): return Self.failure(e)
            }
            guard workload.execution != nil else { return .failure("invalid_arguments", "Not a build workload") }
        } else {
            guard let built = Self.execution(a) else {
                return .failure("invalid_arguments",
                                "give exactly one of project_path or workspace_path (absolute), and scheme")
            }
            var fence: FencingToken?
            switch (a.string("lease_id"), a.string("fence")) {
            case (nil, nil): break
            case (_?, let f?):
                guard let t = FenceText.parse(f) else { return .failure("invalid_arguments", "'fence' is not a valid token") }
                fence = t
            default: return .failure("invalid_arguments", "'lease_id' and 'fence' must be given together")
            }
            var request = built
            if fence != nil { request.destination = .leasedDevice }
            let project = a.string("project") ?? "agent-build"
            let params = WorkloadSubmitParams(requestId: Self.requestId(), category: request.action == .test ? .test : .build,
                                              project: project, leaseId: a.string("lease_id"), fence: fence,
                                              waitMilliseconds: a.int("wait_seconds").flatMap { $0 > 0 ? Int64($0) * 1_000 : nil },
                                              label: "loadvian-mcp-build", execution: request)
            switch await link.call(.workloadSubmit, params, as: WorkloadSubmitResult.self) {
            case .success(let r):
                guard let w = r.workload else {
                    return .ok(["status": r.status.rawValue, "evaluation": JSON.object(r.evaluation) as Any,
                                "guidance": Self.guidance(r.status)])
                }
                workload = w
            case .failure(let e): return Self.failure(e)
            }
        }
        // Bounded wait for admission (FIFO; never bypassed).
        let waitNanos = UInt64(max(a.int("wait_seconds") ?? 0, 0)) * 1_000_000_000
        let begin = dependencies.clock.now().monotonicNanoseconds
        while workload.state == .queued, dependencies.clock.now().monotonicNanoseconds &- begin < waitNanos {
            try? await dependencies.sleeper.sleep(nanoseconds: 1_000_000_000)
            if case .success(let r) = await link.call(.workloadInspect, WorkloadInspectParams(workloadId: workload.id),
                                                      as: WorkloadResult.self) { workload = r.workload }
        }
        guard workload.state == .admitted else {
            var out: [String: Any] = ["workloadId": workload.id, "state": workload.state.rawValue,
                                      "decision": workload.lastEvaluation.decision.rawValue,
                                      "reasons": workload.lastEvaluation.reasons.map(\.code.rawValue)]
            out["guidance"] = workload.state == .queued
                ? (workload.lastEvaluation.decision == .requestUserApproval
                    ? "Waiting for user approval: request_approval admit_workload with this workload id, then call run_build with workload_id."
                    : "Queued. Call run_build with workload_id to keep waiting, or update_workload cancel.")
                : "Not admitted; nothing was started. Respect the decision."
            return .ok(out)
        }
        let started: WorkloadResult
        switch await link.call(.workloadStart, WorkloadMutationParams(requestId: Self.requestId(), workloadId: workload.id),
                               as: WorkloadResult.self) {
        case .success(let r): started = r
        case .failure(let e): return Self.failure(e)
        }
        guard started.launchAuthorized == true, let execution = started.workload.execution else {
            return .failure("workload_state_conflict", "No launch authorization (already started); nothing was run")
        }
        guard let runner = XcodeBuildRunner(workload: started.workload,
                                            logDirectory: SimctlPowerCommand.logDirectory(derivedDataPath: execution.derivedDataPath)),
              let launched = runner.launch() else {
            _ = await link.call(.workloadComplete, WorkloadMutationParams(requestId: Self.requestId(), workloadId: workload.id,
                                                                          outcome: .failed), as: WorkloadResult.self)
            return .failure("launch_failed", "xcodebuild could not be launched; the reservation is released after the daemon confirms no process")
        }
        // Verified attach; the identity is unreadable for a moment during exec (retry, never assume).
        var attachError: String?
        for attempt in 0..<40 {
            guard case .failure(let e) = await link.call(.workloadAttach, WorkloadAttachParams(
                requestId: Self.requestId(), workloadId: workload.id, pid: launched.pid, pidStartMicroseconds: launched.start),
                                                          as: WorkloadResult.self) else {
                attachError = nil
                break
            }
            attachError = "\(e)"
            guard case .daemon(let body) = e, body.code == .executionIdentityPending, attempt < 39, runner.isRunning else { break }
            try? await dependencies.sleeper.sleep(nanoseconds: 100_000_000)
        }
        // Completion is reported in the background; if this server exits first, the daemon keeps the
        // build accounted (orphaned) until it observes the process gone.
        let link = self.link
        let clock = dependencies.clock
        let sleeper = dependencies.sleeper
        let timeout = UInt64(a.int("timeout_seconds") ?? 3_600) * 1_000_000_000
        let id = workload.id
        Task.detached {
            let start = clock.now().monotonicNanoseconds
            var timedOut = false
            while runner.isRunning {
                if clock.now().monotonicNanoseconds &- start >= timeout {
                    timedOut = true
                    runner.terminateOwnChild()
                    for _ in 0..<30 where runner.isRunning { try? await sleeper.sleep(nanoseconds: 1_000_000_000) }
                    break
                }
                try? await sleeper.sleep(nanoseconds: 1_000_000_000)
            }
            let result = runner.finished(timedOut: timedOut)
            guard result.state != "still_running" else { return }
            let ok = result.state == "exited" && result.exitStatus == 0
            // Retry while Loadvian reports the build or related processes still running (bounded); if it
            // never acknowledges, the daemon keeps the workload accounted until it observes them gone.
            for _ in 0..<25 {
                let r = await link.call(.workloadComplete, WorkloadMutationParams(requestId: Toolbox.requestId(), workloadId: id,
                                                                                  outcome: ok ? .succeeded : .failed,
                                                                                  exitStatus: result.exitStatus),
                                        as: WorkloadResult.self)
                guard case .failure(.daemon(let body)) = r, BuildRunStatus.isPending(body.code) else { break }
                try? await sleeper.sleep(nanoseconds: 2_000_000_000)
            }
        }
        var out: [String: Any] = ["workloadId": workload.id, "state": "running", "pid": launched.pid,
                                  "logPath": runner.logPath, "derivedDataPath": execution.derivedDataPath,
                                  "guidance": "Launched. Poll list_workloads with workload_id until completed or failed; read the log file for build output. Keep the lease valid for test destinations."]
        if let attachError { out["attachWarning"] = attachError }
        return .ok(out)
    }

    static func execution(_ a: ToolArgs) -> ExecutionRequest? {
        let project = a.string("project_path"), workspace = a.string("workspace_path")
        guard let container = project ?? workspace, (project == nil) != (workspace == nil), container.hasPrefix("/"),
              let scheme = a.string("scheme") else { return nil }
        let action = BuildAction(rawValue: a.string("action") ?? "build") ?? .build
        return ExecutionRequest(containerPath: container, containerKind: project != nil ? .project : .workspace,
                                scheme: scheme, configuration: a.string("configuration") ?? "Debug", action: action,
                                destination: action == .test ? .leasedDevice : .genericSimulator)
    }
}
