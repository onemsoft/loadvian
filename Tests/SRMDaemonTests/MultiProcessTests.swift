import Darwin
import Foundation
import XCTest
import IPCKit
import LeaseKit
import SRMCore
import SRMDaemon

/// Spawns the built `loadviand` and `loadvian` executables as test-owned subprocesses in an isolated test
/// namespace. Only processes started here are ever signalled.
final class MultiProcessTests: XCTestCase {
    var dirs: DaemonDirs!
    var daemons: [Process] = []

    static var productsDirectory: URL {
        Bundle(for: MultiProcessTests.self).bundleURL.deletingLastPathComponent()
    }

    override func setUpWithError() throws {
        dirs = DaemonDirs()
        let srmd = Self.productsDirectory.appendingPathComponent("loadviand").path
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: srmd), "loadviand not built at \(srmd)")
    }

    override func tearDown() {
        for p in daemons where p.isRunning {
            p.terminate() // SIGTERM to our own child only
            p.waitUntilExit()
        }
        daemons = []
        dirs = nil
    }

    func writeFixture(_ fixture: PoolFixture) throws -> String {
        let path = dirs.root + "/fixture.json"
        try JSONEncoder().encode(fixture).write(to: URL(fileURLWithPath: path))
        return path
    }

    @discardableResult
    func launchDaemon(fixture: String?, extra: [String] = []) throws -> Process {
        let p = Process()
        p.executableURL = Self.productsDirectory.appendingPathComponent("loadviand")
        var args = ["run", "--state-dir", dirs.state, "--runtime-dir", dirs.runtime, "--test-namespace", "--no-observation",
                    "--tick-ms", "20"]
        if let fixture { args += ["--fixture", fixture] }
        p.arguments = args + extra
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        daemons.append(p)
        XCTAssertTrue(waitUntil(timeout: 10) {
            (try? IPCClient(socketPath: self.dirs.socket)).map { c in
                if case .success? = try? c.call(.daemonHello, EmptyParams(), as: HelloResult.self) { return true }
                return false
            } ?? false
        }, "daemon did not come up")
        return p
    }

    func runSRM(_ args: [String], env: [String: String] = [:]) throws -> (Int32, String) {
        try Self.runSRM(args, env: env)
    }

    static func runSRM(_ args: [String], env: [String: String] = [:]) throws -> (Int32, String) {
        let p = Process()
        p.executableURL = Self.productsDirectory.appendingPathComponent("loadvian")
        p.arguments = args
        var environment = ProcessInfo.processInfo.environment
        for (k, v) in env { environment[k] = v }
        p.environment = environment
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    func testSeparateClientProcessesNeverDoubleGrant() throws {
        try launchDaemon(fixture: writeFixture(Fixtures.pool(1)))
        let collected = LockedBox<[Int32]>([])
        let socket = dirs.socket
        let root = dirs.root
        DispatchQueue.concurrentPerform(iterations: 8) { i in
            let r = try? Self.runSRM(["leases", "acquire", "--device", "synthetic-0", "--project", "mp", "--json",
                                      "--socket", socket, "--session-file", root + "/session-\(i).json"])
            collected.mutate { $0.append(r?.0 ?? -1) }
        }
        let statuses = collected.current
        XCTAssertEqual(statuses.filter { $0 == 0 }.count, 1, "\(statuses)")
        XCTAssertEqual(statuses.filter { $0 == 2 }.count, 7, "\(statuses)")
        let c = try IPCClient(socketPath: socket)
        let active = try ok(c.call(.leasesList, ListParams(state: "active"), as: LeasesListResult.self))
        XCTAssertEqual(active.leases.count, 1)
    }

    /// F-07: the CLI keeps the session token in a private credential file; it never prints it and
    /// never takes it from argv or the environment.
    func testCLIAcquireRenewReleaseAcrossProcesses() throws {
        try launchDaemon(fixture: writeFixture(Fixtures.pool(2, workload: .idle)))
        let file = dirs.root + "/cli-session.json"
        let (code, out) = try runSRM(["leases", "acquire", "--pool", "p", "--project", "cli", "--json", "--socket", dirs.socket,
                                      "--session-file", file])
        XCTAssertEqual(code, 0, out)
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(out.utf8)) as? [String: Any])
        let data = try XCTUnwrap(obj["data"] as? [String: Any])
        XCTAssertNotNil(data["sessionId"] as? String)
        XCTAssertNil(data["sessionToken"], "no token in JSON output")
        let fence = try XCTUnwrap(data["fenceToken"] as? String)
        let leaseId = try XCTUnwrap(((data["result"] as? [String: Any])?["lease"] as? [String: Any])?["id"] as? String)
        // The credential file is private and the token appears in no output.
        var st = stat()
        XCTAssertEqual(lstat(file, &st), 0)
        XCTAssertEqual(st.st_mode & 0o777, 0o600)
        let creds = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: file)))
                                  as? [String: Any])
        let token = try XCTUnwrap(creds["token"] as? String)
        XCTAssertFalse(out.contains(token))
        let sf = ["--session-file", file, "--socket", dirs.socket]
        let renew = try runSRM(["leases", "renew", leaseId, "--fence", fence] + sf)
        XCTAssertEqual(renew.0, 0)
        XCTAssertFalse(renew.1.contains(token))
        XCTAssertEqual(try runSRM(["leases", "validate", leaseId, "--fence", fence] + sf).0, 0)
        // A forged fence (older generation) is refused.
        var parts = fence.split(separator: ":", maxSplits: 4, omittingEmptySubsequences: false).map(String.init)
        parts[3] = "0"
        XCTAssertEqual(try runSRM(["leases", "release", leaseId, "--fence", parts.joined(separator: ":")] + sf).0, 2)
        XCTAssertEqual(try runSRM(["leases", "release", leaseId, "--fence", fence] + sf).0, 0)
        XCTAssertEqual(try runSRM(["leases", "release", leaseId, "--fence", fence] + sf).0, 2)
        XCTAssertEqual(try runSRM(["leases", "validate", leaseId, "--fence", fence] + sf).0, 2)
        // Environment variables are ignored, and a token never comes from argv.
        XCTAssertEqual(try runSRM(["leases", "renew", leaseId, "--fence", fence, "--socket", dirs.socket],
                                  env: ["SRM_SESSION_ID": "x", "SRM_SESSION_TOKEN": token]).0, 64)
        // A world-readable or symlinked credential file is refused.
        XCTAssertEqual(chmod(file, 0o644), 0)
        XCTAssertEqual(try runSRM(["leases", "renew", leaseId, "--fence", fence] + sf).0, 64)
        XCTAssertEqual(symlink(file, dirs.root + "/link.json"), 0)
        XCTAssertEqual(try runSRM(["leases", "renew", leaseId, "--fence", fence, "--session-file", dirs.root + "/link.json",
                                   "--socket", dirs.socket]).0, 64)
        XCTAssertEqual(try runSRM(["daemon", "status", "--socket", dirs.socket]).0, 0)
        XCTAssertEqual(try runSRM(["pool", "list", "--json", "--socket", dirs.socket]).0, 0)
        XCTAssertEqual(try runSRM(["leases", "inspect", leaseId, "--socket", dirs.socket]).0, 0)
        XCTAssertEqual(try runSRM(["sessions", "list", "--socket", dirs.socket]).0, 0)
    }

    func testDaemonCrashAndRestartEndsAuthorityAndPreservesEvidence() throws {
        let fixture = try writeFixture(Fixtures.pool(1))
        let d = try launchDaemon(fixture: fixture)
        let c = try IPCClient(socketPath: dirs.socket)
        _ = try ok(c.call(.sessionOpen, SessionOpenParams(bindToConnection: false, expectedNamespaceKind: .test),
                          as: SessionOpenResult.self))
        let g = try ok(c.call(.leaseAcquire, AcquireParams(requestId: "a", sequence: 1, pool: "p", project: "p"), as: LeaseGrantResult.self))
        c.close()
        kill(d.processIdentifier, SIGKILL) // our own child only
        d.waitUntilExit()
        XCTAssertTrue(FileManager.default.fileExists(atPath: dirs.socket), "a crash leaves the socket node behind")
        try launchDaemon(fixture: fixture)
        let c2 = try IPCClient(socketPath: dirs.socket)
        let status = try ok(c2.call(.daemonStatus, EmptyParams(), as: DaemonStatusResult.self))
        XCTAssertEqual(status.restart?.previousShutdownClean, false)
        XCTAssertEqual(status.restart?.leasesEnded, 1)
        XCTAssertEqual(status.epoch, 1)
        let inspect = try ok(c2.call(.leasesInspect, LeaseInspectParams(leaseId: g.lease!.id), as: LeaseInspectResult.self))
        XCTAssertEqual(inspect.lease.endReason, .authorityLostRestart)
        XCTAssertFalse(inspect.events.isEmpty)
        // Unknown workload after restart: quarantined, never silently available.
        XCTAssertTrue(waitUntil {
            guard case .success(let p)? = try? c2.call(.poolList, EmptyParams(), as: PoolListResult.self) else { return false }
            return p.devices.first?.effectiveAvailability == .quarantined
        })
        // The old fence cannot be used by a new session.
        _ = try ok(c2.call(.sessionOpen, SessionOpenParams(bindToConnection: true, expectedNamespaceKind: .test),
                           as: SessionOpenResult.self))
        XCTAssertEqual(errorCode(try c2.call(.leaseRelease, LeaseFenceParams(requestId: "x", sequence: 1, leaseId: g.lease!.id,
                                                                              fence: g.fence!), as: LeaseResult.self)),
                       .leaseSessionMismatch)
    }

    func testSecondDaemonProcessExitsWithoutTouchingTheFirst() throws {
        let first = try launchDaemon(fixture: nil)
        let p = Process()
        p.executableURL = Self.productsDirectory.appendingPathComponent("loadviand")
        p.arguments = ["run", "--state-dir", dirs.state, "--runtime-dir", dirs.runtime, "--test-namespace", "--no-observation"]
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 75)
        XCTAssertTrue(first.isRunning)
        XCTAssertNoThrow(try ok(IPCClient(socketPath: dirs.socket).call(.daemonHello, EmptyParams(), as: HelloResult.self)))
    }

    /// F-05: a test daemon needs explicit isolated directories; it never defaults to production paths.
    func testTestNamespaceRequiresExplicitDirectories() throws {
        for args in [["run", "--test-namespace", "--no-observation"],
                     ["run", "--test-namespace", "--state-dir", dirs.state, "--no-observation"]] {
            let p = Process()
            p.executableURL = Self.productsDirectory.appendingPathComponent("loadviand")
            p.arguments = args
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try p.run()
            p.waitUntilExit()
            XCTAssertEqual(p.terminationStatus, 64, "\(args)")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: dirs.state))
    }

    func testSIGTERMIsGracefulAndRecoverCommandIsSafe() throws {
        let d = try launchDaemon(fixture: nil)
        d.terminate()
        d.waitUntilExit()
        XCTAssertEqual(d.terminationStatus, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dirs.socket))
        let p = Process()
        p.executableURL = Self.productsDirectory.appendingPathComponent("loadviand")
        p.arguments = ["recover", "--state-dir", dirs.state, "--test-namespace"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0, "normal store: nothing to recover")
    }
}
