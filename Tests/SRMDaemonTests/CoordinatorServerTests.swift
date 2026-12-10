import Darwin
import Foundation
import XCTest
import IPCKit
import LeaseKit
import PolicyKit
import SRMCore
@testable import SRMDaemon

/// Phase 05 over the real Unix socket: protocol v3 gating, namespace gating, cooperating clients.
final class CoordinatorServerTests: XCTestCase {
    var dirs: DaemonDirs!
    var servers: [DaemonServer] = []

    override func setUp() { dirs = DaemonDirs() }

    override func tearDown() {
        for s in servers { s.stop() }
        servers = []
        dirs = nil
    }

    func start(kind: AuthorityNamespaceKind = .test, signals: HostSignals? = nil) throws {
        let policy = PolicyConfiguration(heavyAdmissionCooldownMilliseconds: 0, startupWarmupMilliseconds: 0)
        let config = DaemonConfiguration(stateDirectory: dirs.state, runtimeDirectory: dirs.runtime, namespaceKind: kind,
                                         fixture: kind == .test ? Fixtures.pool(2) : nil, tickIntervalMilliseconds: 20,
                                         policy: policy)
        var sources = SnapshotSources()
        if let signals { sources.hostSignals = { @Sendable in signals } }
        let server = DaemonServer(configuration: config, snapshots: sources)
        try server.start()
        servers.append(server)
    }

    func client() throws -> IPCClient { try IPCClient(socketPath: dirs.socket, timeoutMilliseconds: 5_000) }

    func openSession(_ c: IPCClient, kind: AuthorityNamespaceKind = .test) throws {
        _ = try ok(c.call(.sessionOpen, SessionOpenParams(label: "t", clientKind: "test", bindToConnection: true,
                                                          expectedNamespaceKind: kind), as: SessionOpenResult.self))
    }

    func until(_ timeout: Double = 5, _ condition: () throws -> Bool) rethrows -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if try condition() { return true }
            usleep(20_000)
        }
        return try condition()
    }

    func submit(_ c: IPCClient, project: String, wait: Int64? = nil) throws -> WorkloadSubmitResult {
        try ok(c.call(.workloadSubmit, WorkloadSubmitParams(requestId: UUID().uuidString, category: .build, project: project,
                                                           waitMilliseconds: wait), as: WorkloadSubmitResult.self))
    }

    func testVersionAndNamespaceGatingWithFailSafeDryRun() throws {
        try start(kind: .default)
        let c = try client()
        // A v2 client keeps v2 methods but cannot call v3 methods.
        XCTAssertNoThrow(try ok(c.call(.daemonHello, EmptyParams(), as: HelloResult.self, version: 2)))
        XCTAssertEqual(errorCode(try c.call(.policyStatus, EmptyParams(), as: PolicyStatusResult.self, version: 2)),
                       .methodRequiresNewerProtocol)
        // Default namespace: dry run works; no signal source → fails safe (wait); mutations refused.
        let eval = try ok(c.call(.policyEvaluate, PolicyEvaluateParams(category: .build, project: "proj"),
                                 as: PolicyEvaluateResult.self))
        XCTAssertTrue(eval.dryRun)
        XCTAssertEqual(eval.evaluation.decision, .wait)
        XCTAssertEqual(eval.evaluation.reasons.first?.code, .observationUnavailable)
        try openSession(c, kind: .default)
        XCTAssertEqual(errorCode(try c.call(.workloadSubmit, WorkloadSubmitParams(requestId: "r1", category: .build,
                                                                                  project: "proj"),
                                            as: WorkloadSubmitResult.self)), .productionNotActivated)
        let status = try ok(c.call(.policyStatus, EmptyParams(), as: PolicyStatusResult.self))
        XCTAssertFalse(status.mutationsEnabled)
        XCTAssertEqual(try ok(c.call(.workloadsList, WorkloadsListParams(), as: WorkloadsListResult.self)).workloads.count, 0)
    }

    func testCooperatingClientsShareOneSlotAndBoundSessionReleasesIt() throws {
        try start(signals: HostSignals(pressure: .normal, swapOutBytesPerSecond: 0, cpuBusyPercent: 10,
                                       diskAvailableBytes: 200 * 1_073_741_824))
        let a = try client()
        let b = try client()
        try openSession(a)
        try openSession(b)
        // Wait for the first signal refresh (reads never wait for the collector).
        XCTAssertTrue(try until {
            try ok(a.call(.policyStatus, EmptyParams(), as: PolicyStatusResult.self)).observation.status == .fresh
        })
        // Hysteresis: the unavailable observation before the first refresh counts as constrained briefly.
        var first: WorkloadSubmitResult?
        XCTAssertTrue(try until(3) {
            first = try submit(a, project: "pa")
            return first?.status == .admitted
        })
        let queued = try submit(b, project: "pb", wait: 60_000)
        XCTAssertEqual(queued.status, .queued)
        XCTAssertEqual(queued.evaluation.reasons.first?.code, .heavySlotsFull)
        // Client A disappears without reporting: its bound session ends and the reservation is released.
        a.close()
        let id = queued.workload!.id
        XCTAssertTrue(try until {
            try ok(b.call(.workloadInspect, WorkloadInspectParams(workloadId: id), as: WorkloadResult.self)).workload.state
                == .admitted
        })
        let list = try ok(b.call(.workloadsList, WorkloadsListParams(), as: WorkloadsListResult.self))
        XCTAssertEqual(list.workloads.first { $0.id == first?.workload?.id }?.endReason, .sessionEnded)
        _ = try ok(b.call(.workloadStart, WorkloadMutationParams(requestId: "s1", workloadId: id), as: WorkloadResult.self))
        let done = try ok(b.call(.workloadComplete, WorkloadMutationParams(requestId: "c1", workloadId: id,
                                                                           outcome: .succeeded),
                                 as: WorkloadResult.self))
        XCTAssertEqual(done.workload.state, .completed)
    }
}
