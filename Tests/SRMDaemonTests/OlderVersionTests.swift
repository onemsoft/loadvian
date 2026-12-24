import CryptoKit
import Darwin
import Foundation
import XCTest
import IPCKit
import LeaseKit
import PolicyKit
import SRMCore
@testable import SRMDaemon
@testable import StateStore

/// M9-R2 (H-05): the real v1.2.0 rc2 service on a store that this version left with an unresolved optimization. Not the
/// start-up message counts, but what its socket answers to a lease, a power operation and a workload.
///
/// Needs that binary, so it runs only when asked to:
/// `LOADVIAN_RC2_DAEMON=/path/to/loadviand swift test --filter OlderVersionTests`. The binary is copied and identified by its
/// digest; it is started only in the test namespace with its own temporary folders, a synthetic device and fixed admission
/// signals. In that namespace it reads no simulator list.
final class OlderVersionTests: XCTestCase {
    static let rc2 = "5bf2bb3b9aa96d1f2bfb3d33b57a18e01b550ac978e735554615db564a3f3fc0"
    let udid = "0F4E2A1C-1111-4222-8333-944455556666"
    var dirs: DaemonDirs!
    var older = ""
    var child: Process?

    override func setUpWithError() throws {
        guard let path = ProcessInfo.processInfo.environment["LOADVIAN_RC2_DAEMON"] else { throw XCTSkip("LOADVIAN_RC2_DAEMON is not set") }
        dirs = DaemonDirs()
        older = dirs.root + "/loadviand-rc2"
        try FileManager.default.copyItem(atPath: path, toPath: older)
        let digest = SHA256.hash(data: try Data(contentsOf: URL(fileURLWithPath: older))).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(digest, Self.rc2, "not the rc2 build")
    }

    override func tearDown() {
        stopOlder()
        dirs = nil
    }

    private func stopOlder() {
        if let child, child.isRunning {
            child.terminate() // our own child only
            child.waitUntilExit()
        }
        child = nil
    }

    private func current() throws -> (DaemonServer, IPCClient) {
        let state = dirs.state, udid = udid
        let s = DaemonServer(
            configuration: DaemonConfiguration(stateDirectory: state, runtimeDirectory: dirs.runtime, namespaceKind: .test,
                                               fixture: Fixtures.pool(1, workload: .idle), tickIntervalMilliseconds: 20),
            snapshots: SnapshotSources(observedDevices: { .success([ObservedDevice(udid: udid, name: "iPhone", bootState: "Shutdown",
                                                                                  runtime: "iOS 26.5")]) }),
            processes: FixtureProcessObserver([ObservedProcess(pid: 500, startMicroseconds: 1, arguments: ["launchd_sim", "/x/Devices/\(udid)/data"],
                                                               executablePath: "/x/RuntimeRoot/sbin/launchd_sim")]),
            trustedSurface: TrustedSurfacePolicy { _ in .trusted(.cli) })
        try s.start()
        let c = try IPCClient(socketPath: dirs.socket, timeoutMilliseconds: 5_000)
        XCTAssertTrue(waitUntil {
            guard case .success(let p) = try? c.call(.poolList, EmptyParams(), as: PoolListResult.self) else { return false }
            return p.observedUnmanaged.status == .fresh
        })
        return (s, c)
    }

    /// What rc2 answers. nil: accepted.
    private struct Answers: Equatable {
        var mode: String?
        var reason: LeaseReasonCode?
        var session, lease, power, workload: LeaseReasonCode?
    }

    private func askOlder(state: String) throws -> Answers {
        let fixture = dirs.root + "/fixture.json", signals = dirs.root + "/signals.json"
        try JSONEncoder().encode(Fixtures.pool(1, workload: .idle)).write(to: URL(fileURLWithPath: fixture))
        try JSONEncoder().encode(HostSignals(pressure: .normal, swapOutBytesPerSecond: 0, cpuBusyPercent: 10, diskAvailableBytes: 500 << 30,
                                             swapUsedBytes: 0)).write(to: URL(fileURLWithPath: signals))
        let runtime = dirs.root + "/rc2run"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: older)
        p.arguments = ["run", "--test-namespace", "--state-dir", state, "--runtime-dir", runtime, "--tick-ms", "20",
                       "--fixture", fixture, "--policy-fixture", signals]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        child = p
        defer { stopOlder() }
        let socket = runtime + "/" + SRMPaths.socketFileName
        var client: IPCClient?
        XCTAssertTrue(waitUntil(timeout: 10) { client = try? IPCClient(socketPath: socket, timeoutMilliseconds: 5_000); return client != nil })
        let c = try XCTUnwrap(client)
        // rc2 speaks protocol 6. Every request goes over one connection, like a real client's.
        func call<P: Encodable, R: Decodable>(_ m: IPCMethod, _ params: P, _: R.Type) throws -> Result<R, IPCErrorBody> {
            try c.call(m, params, as: R.self, version: 6)
        }
        var a = Answers()
        let status = try ok(call(.daemonStatus, EmptyParams(), DaemonStatusResult.self))
        a.mode = status.mode.rawValue
        a.reason = status.recoveryReason
        a.session = errorCode(try call(.sessionOpen, SessionOpenParams(bindToConnection: true, expectedNamespaceKind: .test), SessionOpenResult.self))
        if a.mode == "normal" {
            XCTAssertTrue(waitUntil {
                guard case .success(let p) = try? call(.poolList, EmptyParams(), PoolListResult.self) else { return false }
                return p.devices.first?.effectiveAvailability == .available
            })
        }
        let lease = try call(.leaseAcquire, AcquireParams(requestId: "a", sequence: 1, deviceId: "synthetic-0", project: "p"), LeaseGrantResult.self)
        a.lease = errorCode(lease)
        if case .success(let g) = lease { XCTAssertNotNil(g.lease, "granted, not queued") }
        a.power = errorCode(try call(.devicePower, DevicePowerParams(requestId: "p", deviceId: "synthetic-0", action: .boot, phase: .authorize),
                                     DevicePowerResult.self))
        let work = try call(.workloadSubmit, WorkloadSubmitParams(requestId: "w", category: .build, project: "p", waitMilliseconds: 60_000),
                            WorkloadSubmitResult.self)
        a.workload = errorCode(work)
        if case .success(let w) = work { XCTAssertEqual(w.workload?.state, .queued, "accepted; it is admitted after the 30 s warm-up of a new service") }
        return a
    }

    func testRC2RefusesLeasePowerAndWorkloadWhileAnOptimizationIsUnresolved() throws {
        // A real unresolved operation, through the real service of this version: begun, then the service ends.
        var (server, c) = try current()
        let hold = try ok(c.call(.optimizationReserve, OptimizationReserveParams(
            udid: udid, operation: .optimize, planId: "plan-1", clientInstanceId: "opt-1", ttlSeconds: 120, surface: .cli,
            session: SimulatorBootSession(processID: 500, startMicroseconds: 1)),
                                 as: OptimizationHoldResult.self)).hold
        _ = try ok(c.call(.optimizationBegin, OptimizationBeginParams(hold: hold, surface: .cli), as: OptimizationHoldResult.self))
        c.close()
        server.stop()

        // Control: the same store without the fence. rc2 would lease and admit; so the refusals below come from the fence.
        let open = dirs.root + "/unfenced"
        try FileManager.default.copyItem(atPath: dirs.state, toPath: open)
        do {
            let db = try SQLiteConnection(path: open + "/" + SRMPaths.databaseFileName, create: false)
            defer { db.close() }
            XCTAssertEqual(try db.scalarInt("PRAGMA user_version"), StoreSchema.fencedVersion)
            XCTAssertEqual(try db.scalarInt("SELECT COUNT(*) FROM cleanup_operations"), 1)
            try db.execute("DELETE FROM schema_meta WHERE key = '\(StoreSchema.fenceKey)'")
            try db.execute("PRAGMA user_version = \(StoreSchema.currentVersion)")
        }
        let unprotected = try askOlder(state: open)
        XCTAssertEqual(unprotected.mode, "normal")
        XCTAssertNil(unprotected.session)
        XCTAssertNil(unprotected.lease, "without the fence rc2 grants a lease")

        let before = try Data(contentsOf: URL(fileURLWithPath: dirs.database))
        let refused = try askOlder(state: dirs.state)
        // Not one of the three is accepted, and no session can be opened that a later request could use.
        XCTAssertEqual(refused, Answers(mode: "recovery", reason: .unsupportedSchema, session: .storeUnavailable, lease: .sessionRequired,
                                        power: .sessionRequired, workload: .sessionRequired))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: dirs.database)), before, "rc2 changed nothing")

        // Resolved by this version: rc2 works on the same store again.
        (server, c) = try current()
        for step in [OptimizationReconcileStep.takeOver, .release] {
            _ = try ok(c.call(.optimizationReconcile, OptimizationReconcileParams(holdId: hold.id, udid: udid, clientInstanceId: "opt-1",
                                                                                  step: step, surface: .cli), as: OptimizationReleaseResult.self))
        }
        c.close()
        server.stop()
        let resolved = try askOlder(state: dirs.state)
        // The same requests are accepted now; the power operation gets as far as the user's approval.
        XCTAssertEqual(resolved, Answers(mode: "normal", power: .approvalNotGranted))
    }
}
