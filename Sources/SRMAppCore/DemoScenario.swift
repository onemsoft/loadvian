import Foundation
import IPCKit
import LeaseKit
import PolicyKit

/// Drives a small synthetic workload scenario against the isolated demo (test-namespace) daemon so
/// the coordination views have something real to show: a bound session, one synthetic device lease,
/// and a bounded stream of fixture workloads that are admitted, queued, started and completed by
/// the daemon's own policy and queue. Nothing is executed: the demo only reports lifecycle steps
/// (D-081). It refuses to run against anything but a test-namespace daemon.
public actor DemoScenario {
    public enum Failure: Error, Sendable, Hashable {
        case notTestNamespace
        case call(DaemonCallFailure)
    }

    public static let maxSubmissions = 40
    /// A running demo workload is reported complete after this long.
    public static let runSeconds: Double = 12

    private let transport: DaemonTransport
    private var sessionId: String?
    private var lease: (id: String, fence: FencingToken)?
    private var sequence: Int64 = 0
    private var submissions = 0
    private var completions = 0
    private var startedAt: [String: Date] = [:]
    private var mine: Set<String> = []
    private var lastHeartbeat = Date.distantPast
    private var templates: [(WorkloadCategory, String, String?)] = [
        (.build, "DemoApp", "demo-app-debug"),
        (.test, "DemoApp", "demo-app-tests"),
        (.simulatorDependent, "DemoApp", nil),
        (.simulatorIndependent, "DemoKit", nil),
        (.build, "DemoWidgets", "demo-widgets-debug"),
        (.test, "DemoKit", "demo-kit-tests"),
    ]

    public init(socketPath: String) {
        transport = DaemonTransport(socketPath: socketPath, label: "loadvian.app.demo")
    }

    public var submitted: Int { submissions }

    /// Opens the bound demo session and takes one synthetic device lease.
    public func begin() async -> Result<Void, Failure> {
        switch await transport.connect() {
        case .success(let n) where n.hello.namespaceKind == .test: break
        case .success: return .failure(.notTestNamespace)
        case .failure(let f): return .failure(.call(f))
        }
        let open = await transport.call(.sessionOpen, SessionOpenParams(label: "demo-scenario", clientKind: "loadvian-app-demo",
                                                                        bindToConnection: true,
                                                                        expectedNamespaceKind: .test),
                                        as: SessionOpenResult.self)
        switch open {
        case .success(let r): sessionId = r.session.id
        case .failure(let f): return .failure(.call(f))
        }
        sequence += 1
        let acquire = await transport.call(.leaseAcquire, AcquireParams(requestId: "demo-lease-\(sequence)", sequence: sequence,
                                                                         pool: "demo", project: "DemoApp"),
                                           as: LeaseGrantResult.self)
        if case .success(let g) = acquire, let l = g.lease, let fence = g.fence { lease = (l.id, fence) }
        lastHeartbeat = Date()
        return .success(())
    }

    /// One step: keep the session alive, start admitted demo workloads, complete finished ones and
    /// top up the scenario (bounded by `maxSubmissions`).
    public func tick() async {
        guard sessionId != nil else { return }
        if Date().timeIntervalSince(lastHeartbeat) > 60 {
            _ = await transport.call(.sessionHeartbeat, EmptyParams(), as: SessionResult.self)
            lastHeartbeat = Date()
        }
        guard case .success(let list) = await transport.call(.workloadsList, WorkloadsListParams(limit: 200),
                                                             as: WorkloadsListResult.self) else { return }
        let now = Date()
        var active = 0
        for w in list.workloads where mine.contains(w.id) {
            switch w.state {
            case .admitted:
                active += 1
                _ = await mutate(.workloadStart, w.id, outcome: nil)
                startedAt[w.id] = now
            case .running:
                active += 1
                let started = startedAt[w.id] ?? now
                if startedAt[w.id] == nil { startedAt[w.id] = now }
                if now.timeIntervalSince(started) >= Self.runSeconds {
                    // Deterministic mix: every fifth completion is reported as failed.
                    completions += 1
                    let outcome: WorkloadOutcome = completions % 5 == 0 ? .failed : .succeeded
                    _ = await mutate(.workloadComplete, w.id, outcome: outcome)
                    startedAt[w.id] = nil
                }
            case .queued: active += 1
            default: startedAt[w.id] = nil
            }
        }
        while active < 4 && submissions < Self.maxSubmissions {
            await submitNext()
            active += 1
        }
    }

    /// Ends the scenario: closing the bound connection ends the session, its lease and its workloads.
    public func end() async {
        if sessionId != nil {
            _ = await transport.call(.sessionClose, EmptyParams(), as: SessionResult.self)
        }
        sessionId = nil
        lease = nil
        await transport.disconnect()
    }

    private func submitNext() async {
        let t = templates[submissions % templates.count]
        submissions += 1
        let leaseId = t.0.requiresDeviceLease ? lease?.id : nil
        let fence = t.0.requiresDeviceLease ? lease?.fence : nil
        let params = WorkloadSubmitParams(requestId: "demo-\(submissions)", category: t.0, project: t.1,
                                          buildIdentity: t.2, leaseId: leaseId, fence: fence,
                                          waitMilliseconds: 600_000, label: "demo-\(t.1.lowercased())-\(submissions)")
        if case .success(let r) = await transport.call(.workloadSubmit, params, as: WorkloadSubmitResult.self),
           let w = r.workload {
            mine.insert(w.id)
        }
    }

    private func mutate(_ method: IPCMethod, _ id: String, outcome: WorkloadOutcome?) async -> Bool {
        let params = WorkloadMutationParams(requestId: "\(method.rawValue)-\(id)", workloadId: id, outcome: outcome)
        if case .success = await transport.call(method, params, as: WorkloadResult.self) { return true }
        return false
    }
}
