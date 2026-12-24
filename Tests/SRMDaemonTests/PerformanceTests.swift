import Darwin
import Foundation
import XCTest
import IPCKit
import LeaseKit
import SRMCore
import SRMDaemon
import StateStore

/// Opt-in Phase 04 measurements (`SRM_DAEMON_PERF=1`). Light by design: the reference host runs at
/// memory pressure WARN, so there is no stress load. Results are printed as `PERF {json}` lines and
/// written to `$SRM_PERF_OUT` when set. `SRM_PERF_PRODUCTS` points at another build's products
/// directory (e.g. `.build/release`) to compare debug and release binaries.
final class PerformanceTests: XCTestCase {
    var dirs: DaemonDirs!
    var daemons: [Process] = []
    var results: [String: JSONValue] = [:]

    var products: URL {
        if let p = ProcessInfo.processInfo.environment["SRM_PERF_PRODUCTS"], p.hasPrefix("/") {
            return URL(fileURLWithPath: p)
        }
        return Bundle(for: PerformanceTests.self).bundleURL.deletingLastPathComponent()
    }

    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SRM_DAEMON_PERF"] == "1", "set SRM_DAEMON_PERF=1")
        dirs = DaemonDirs()
    }

    override func tearDown() {
        for p in daemons where p.isRunning {
            p.terminate() // our own child only
            p.waitUntilExit()
        }
        daemons = []
        dirs = nil
    }

    // MARK: - Helpers

    /// 60 ms between calls on one connection keeps clients under the 20 req/s limit.
    let pace: useconds_t = 60_000

    static func nowNanos() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }

    func record(_ name: String, _ value: JSONValue) {
        results[name] = value
        let line = (try? String(decoding: JSONEncoder().encode([name: value]), as: UTF8.self)) ?? name
        print("PERF \(line)")
        if let out = ProcessInfo.processInfo.environment["SRM_PERF_OUT"], out.hasPrefix("/") {
            if let h = FileHandle(forWritingAtPath: out) {
                h.seekToEndOfFile()
                h.write(Data((line + "\n").utf8))
                h.closeFile()
            } else {
                FileManager.default.createFile(atPath: out, contents: Data((line + "\n").utf8))
            }
        }
    }

    func stats(_ samplesNs: [UInt64]) -> JSONValue {
        let ms = samplesNs.map { Double($0) / 1e6 }.sorted()
        func pct(_ p: Double) -> Double { ms.isEmpty ? 0 : ms[min(ms.count - 1, Int((Double(ms.count - 1) * p).rounded()))] }
        return .object(["n": .number(Double(ms.count)), "p50_ms": .number(pct(0.5)), "p95_ms": .number(pct(0.95)),
                        "p99_ms": .number(pct(0.99)), "max_ms": .number(ms.last ?? 0)])
    }

    func writeFixture(_ fixture: PoolFixture) throws -> String {
        let path = dirs.root + "/fixture.json"
        try JSONEncoder().encode(fixture).write(to: URL(fileURLWithPath: path))
        return path
    }

    /// Launches `srmd` and returns the process plus nanoseconds until the first successful hello.
    func launch(_ args: [String]) throws -> (Process, UInt64) {
        let p = Process()
        p.executableURL = products.appendingPathComponent("loadviand")
        p.arguments = ["run", "--state-dir", dirs.state, "--runtime-dir", dirs.runtime] + args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        let start = Self.nowNanos()
        try p.run()
        daemons.append(p)
        let deadline = start + 15_000_000_000
        while Self.nowNanos() < deadline {
            if let c = try? IPCClient(socketPath: dirs.socket),
               case .success? = try? c.call(.daemonHello, EmptyParams(), as: HelloResult.self) {
                return (p, Self.nowNanos() - start)
            }
            usleep(2_000)
        }
        XCTFail("daemon did not come up")
        throw LeaseFailure(.internalError)
    }

    func status(_ c: IPCClient) throws -> DaemonStatusResult {
        try ok(c.call(.daemonStatus, EmptyParams(), as: DaemonStatusResult.self))
    }

    func stop(_ p: Process) {
        p.terminate()
        p.waitUntilExit()
    }

    func processJSON(_ m: DaemonProcessMetrics) -> JSONValue {
        .object(["phys_footprint_bytes": .number(Double(m.physFootprintBytes ?? 0)),
                 "resident_bytes": .number(Double(m.residentBytes ?? 0)),
                 "user_cpu_s": .number(m.userCPUSeconds ?? 0), "system_cpu_s": .number(m.systemCPUSeconds ?? 0),
                 "threads": .number(Double(m.threadCount ?? 0))])
    }

    // MARK: - Measurements

    func testDaemonStartupIdleAndRoundTrip() throws {
        let fixture = try writeFixture(Fixtures.pool(64, workload: .idle))
        let args = ["--test-namespace", "--no-observation", "--fixture", fixture]
        // Fresh store (creates schema) then existing store.
        let (first, freshNs) = try launch(args)
        stop(first)
        let (daemon, existingNs) = try launch(args)
        record("startup_ms", .object(["fresh_store": .number(Double(freshNs) / 1e6),
                                      "existing_store": .number(Double(existingNs) / 1e6)]))

        // The daemon closes connections idle for 30 s, so each idle sample uses a fresh connection.
        sleep(5)
        let s1 = try status(IPCClient(socketPath: dirs.socket))
        sleep(30)
        let s2 = try status(IPCClient(socketPath: dirs.socket))
        let c = try IPCClient(socketPath: dirs.socket)
        let cpu1 = (s1.process.userCPUSeconds ?? 0) + (s1.process.systemCPUSeconds ?? 0)
        let cpu2 = (s2.process.userCPUSeconds ?? 0) + (s2.process.systemCPUSeconds ?? 0)
        let wall = s2.uptimeSeconds - s1.uptimeSeconds
        record("idle_test_namespace", .object(["process": processJSON(s2.process),
                                                "cpu_percent_over_window": .number(wall > 0 ? (cpu2 - cpu1) / wall * 100 : 0),
                                                "window_s": .number(wall)]))

        // The per-connection rate limit is 20 req/s (burst 50): calls on one connection are paced.
        var hello: [UInt64] = []
        for _ in 0..<200 {
            usleep(pace)
            let t = Self.nowNanos()
            _ = try ok(c.call(.daemonHello, EmptyParams(), as: HelloResult.self))
            hello.append(Self.nowNanos() - t)
        }
        record("roundtrip_hello", stats(hello))
        var statusSamples: [UInt64] = []
        for _ in 0..<60 {
            usleep(pace)
            let t = Self.nowNanos()
            _ = try status(c)
            statusSamples.append(Self.nowNanos() - t)
        }
        record("roundtrip_status", stats(statusSamples))

        // Connect + hello on a fresh connection each time (CLI-like).
        var connect: [UInt64] = []
        // New connections of one process have their own limit (10/s, burst 20): paced as well.
        for _ in 0..<100 {
            usleep(110_000)
            let t = Self.nowNanos()
            let fresh = try IPCClient(socketPath: dirs.socket)
            _ = try ok(fresh.call(.daemonHello, EmptyParams(), as: HelloResult.self))
            fresh.close()
            connect.append(Self.nowNanos() - t)
        }
        record("connect_and_hello", stats(connect))

        // Lease latency over IPC: 64 devices, acquire + release each once.
        let lc = try IPCClient(socketPath: dirs.socket)
        _ = try ok(lc.call(.sessionOpen, SessionOpenParams(label: "perf", bindToConnection: true, expectedNamespaceKind: .test), as: SessionOpenResult.self))
        var acquire: [UInt64] = []
        var release: [UInt64] = []
        for i in 0..<64 {
            usleep(pace)
            var t = Self.nowNanos()
            let g = try ok(lc.call(.leaseAcquire, AcquireParams(requestId: "a\(i)", sequence: Int64(2 * i + 1), deviceId: "synthetic-\(i)",
                                                                project: "perf"),
                                   as: LeaseGrantResult.self))
            acquire.append(Self.nowNanos() - t)
            let lease = try XCTUnwrap(g.lease)
            let fence = try XCTUnwrap(g.fence)
            usleep(pace)
            t = Self.nowNanos()
            _ = try ok(lc.call(.leaseRelease, LeaseFenceParams(requestId: "r\(i)", sequence: Int64(2 * i + 2), leaseId: lease.id, fence: fence),
                               as: LeaseResult.self))
            release.append(Self.nowNanos() - t)
        }
        record("lease_acquire_ipc", stats(acquire))
        record("lease_release_ipc", stats(release))

        let s3 = try status(IPCClient(socketPath: dirs.socket))
        if let store = s3.store {
            record("state_size_after_64_leases", .object(["database_bytes": .number(Double(store.databaseBytes)),
                                                          "wal_bytes": .number(Double(store.walBytes ?? 0)),
                                                          "audit_events": .number(Double(store.auditEvents)),
                                                          "total_leases": .number(Double(store.totalLeases))]))
        }
        record("after_lease_loop_process", processJSON(s3.process))
        _ = daemon
    }

    func testRestartAndRecoveryTimes() throws {
        let fixture = try writeFixture(Fixtures.pool(32, workload: .idle))
        let args = ["--test-namespace", "--no-observation", "--fixture", fixture]
        let (daemon, _) = try launch(args)
        // 4 unbound sessions × 8 leases (the per-session limit is 8).
        for sessionIndex in 0..<4 {
            let c = try IPCClient(socketPath: dirs.socket)
            _ = try ok(c.call(.sessionOpen, SessionOpenParams(label: "perf\(sessionIndex)", bindToConnection: false,
                                                                expectedNamespaceKind: .test),
                              as: SessionOpenResult.self))
            for j in 0..<8 {
                let i = sessionIndex * 8 + j
                usleep(pace)
                _ = try ok(c.call(.leaseAcquire, AcquireParams(requestId: "a\(i)", sequence: Int64(j + 1), deviceId: "synthetic-\(i)",
                                                               project: "perf"),
                                  as: LeaseGrantResult.self))
            }
            c.close()
        }
        kill(daemon.processIdentifier, SIGKILL) // our own child
        daemon.waitUntilExit()
        let (_, restartNs) = try launch(args)
        let s = try status(IPCClient(socketPath: dirs.socket))
        record("restart_after_crash_with_32_leases", .object([
            "startup_ms": .number(Double(restartNs) / 1e6),
            "leases_ended": .number(Double(s.restart?.leasesEnded ?? -1)),
            "sessions_ended": .number(Double(s.restart?.sessionsEnded ?? -1))]))
        for p in daemons where p.isRunning { stop(p) }

        // `srmd recover` (diagnose) on a normal store, daemon stopped.
        let p = Process()
        p.executableURL = products.appendingPathComponent("loadviand")
        p.arguments = ["recover", "--state-dir", dirs.state, "--test-namespace"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        let t = Self.nowNanos()
        try p.run()
        p.waitUntilExit()
        record("recover_diagnose_ms", .object(["ms": .number(Double(Self.nowNanos() - t) / 1e6),
                                               "exit": .number(Double(p.terminationStatus))]))
    }

    func testStoreTransactionTimes() throws {
        let path = dirs.root + "/direct.sqlite"
        let now = Date()
        guard case .ready(let store) = StateStore.open(path: path, namespaceKind: .test, now: now) else {
            return XCTFail("store did not open")
        }
        _ = try store.registerInstance(id: "ins_perf", pid: getpid(), bootSession: nil, now: now)
        let specs = (0..<128).map { FixtureDeviceSpec(id: "synthetic-\($0)", name: "S\($0)", pool: "p") }
        var t = Self.nowNanos()
        _ = try store.enrollFixture(specs, now: now)
        record("store_enroll_128_ms", .number(Double(Self.nowNanos() - t) / 1e6))
        let session = try store.openSession(instanceId: "ins_perf", clientKind: "perf", label: nil, bound: false,
                                            peer: .init(uid: getuid(), pid: nil, pidStartMicroseconds: nil),
                                            tokenHash: "h", idleTimeoutMilliseconds: 60_000, now: now).id
        var grant: [UInt64] = []
        var rel: [UInt64] = []
        for i in 0..<128 {
            t = Self.nowNanos()
            let o = try store.acquire(AcquireRequest(sessionId: session, deviceId: "synthetic-\(i)", pool: nil, project: "perf",
                                                     ttlMilliseconds: 60_000, wait: false, waitMilliseconds: 1), now: now)
            grant.append(Self.nowNanos() - t)
            guard case .granted(let lease, let fence) = o else { return XCTFail("not granted") }
            t = Self.nowNanos()
            _ = try store.release(sessionId: session, leaseId: lease.id, token: fence, now: now)
            rel.append(Self.nowNanos() - t)
        }
        record("store_grant_tx", stats(grant))
        record("store_release_tx", stats(rel))
        t = Self.nowNanos()
        let violations = try store.invariantViolations()
        record("store_invariant_check_ms", .object(["ms": .number(Double(Self.nowNanos() - t) / 1e6),
                                                    "violations": .number(Double(violations.count))]))
        t = Self.nowNanos()
        _ = try store.integrityCheck()
        record("store_integrity_check_ms", .number(Double(Self.nowNanos() - t) / 1e6))
        store.close()
    }

    /// Default namespace with observation enabled: the snapshot cache runs the read-only collectors
    /// (host metrics, volume capacity, `simctl list -j`). No device is managed or mutated.
    func testObservationCacheOverhead() throws {
        let (_, startNs) = try launch([])
        sleep(20)
        let s1 = try status(IPCClient(socketPath: dirs.socket))
        sleep(30)
        let s2 = try status(IPCClient(socketPath: dirs.socket))
        let c = try IPCClient(socketPath: dirs.socket)
        let cpu1 = (s1.process.userCPUSeconds ?? 0) + (s1.process.systemCPUSeconds ?? 0)
        let cpu2 = (s2.process.userCPUSeconds ?? 0) + (s2.process.systemCPUSeconds ?? 0)
        let wall = s2.uptimeSeconds - s1.uptimeSeconds
        var snap: [UInt64] = []
        for _ in 0..<40 {
            usleep(pace)
            let t = Self.nowNanos()
            _ = try ok(c.call(.resourcesSnapshot, EmptyParams(), as: ResourcesSnapshotResult.self))
            snap.append(Self.nowNanos() - t)
        }
        record("idle_default_namespace_with_observation", .object([
            "startup_ms": .number(Double(startNs) / 1e6),
            "process": processJSON(s2.process),
            "cpu_percent_over_window": .number(wall > 0 ? (cpu2 - cpu1) / wall * 100 : 0),
            "window_s": .number(wall)]))
        record("roundtrip_resources_snapshot", stats(snap))
    }
}
