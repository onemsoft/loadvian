import Darwin
import Foundation
import XCTest
import IPCKit
import LeaseKit
import SRMCore
import StateStore
@testable import SRMDaemon

/// In-process daemon over a real Unix socket in an isolated directory.
final class ServerTests: XCTestCase {
    var dirs: DaemonDirs!
    var servers: [DaemonServer] = []

    override func setUp() { dirs = DaemonDirs() }

    override func tearDown() {
        for s in servers { s.stop() }
        servers = []
        dirs = nil
    }

    func config(kind: AuthorityNamespaceKind = .test, fixture: PoolFixture? = Fixtures.pool(2),
                limits: IPCLimits = .standard, timing: LeaseTiming = .standard) -> DaemonConfiguration {
        DaemonConfiguration(stateDirectory: dirs.state, runtimeDirectory: dirs.runtime, namespaceKind: kind,
                            fixture: kind == .test ? fixture : nil, ipcLimits: limits, timing: timing,
                            tickIntervalMilliseconds: 20, shutdownGraceMilliseconds: 2_000)
    }

    @discardableResult
    func start(_ c: DaemonConfiguration? = nil, probe: (any WorkloadProbe)? = nil,
               peerAllowed: (@Sendable (PeerCredentials) -> Bool)? = nil) throws -> DaemonServer {
        let s = DaemonServer(configuration: c ?? config(), probe: probe, peerAllowed: peerAllowed)
        try s.start()
        servers.append(s)
        return s
    }

    func client() throws -> IPCClient { try IPCClient(socketPath: dirs.socket, timeoutMilliseconds: 5_000) }

    func raw(_ c: IPCClient, _ json: String) -> Data? {
        guard let frame = try? FrameCodec.encode(Data(json.utf8), limit: 1 << 20), case .success = c.sendRaw(frame),
              case .success(let d) = c.readRawFrame() else { return nil }
        return d
    }

    func code(of data: Data?) -> String? {
        guard let data, let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let err = obj["error"] as? [String: Any] else { return nil }
        return err["code"] as? String
    }

    // MARK: - Lifecycle

    func testHelloStatusAndDirectoryPermissions() throws {
        try start()
        let c = try client()
        let hello = try ok(c.call(.daemonHello, EmptyParams(), as: HelloResult.self))
        XCTAssertEqual(hello.protocolVersion, IPCProtocol.version)
        XCTAssertEqual(hello.namespaceKind, .test)
        let status = try ok(c.call(.daemonStatus, EmptyParams(), as: DaemonStatusResult.self))
        XCTAssertEqual(status.mode, .normal)
        XCTAssertEqual(status.store?.journalMode, "wal")
        XCTAssertEqual(status.store?.managedDevices, 2)
        XCTAssertEqual(status.epoch, 1)
        XCTAssertGreaterThan(status.process.physFootprintBytes ?? 0, 0)
        for p in [dirs.state, dirs.runtime] {
            var st = stat()
            XCTAssertEqual(lstat(p, &st), 0)
            XCTAssertEqual(st.st_mode & 0o777, 0o700)
        }
        var st = stat()
        XCTAssertEqual(lstat(dirs.socket, &st), 0)
        XCTAssertEqual(st.st_mode & 0o777, 0o600)
        XCTAssertEqual(st.st_mode & S_IFMT, S_IFSOCK)
    }

    func testSecondInstanceIsRefusedAndFirstKeepsServing() throws {
        try start()
        let second = DaemonServer(configuration: config())
        XCTAssertThrowsError(try second.start()) { e in
            guard case .alreadyRunning(let pid) = e as? DaemonStartError else { return XCTFail("\(e)") }
            XCTAssertEqual(pid, getpid())
        }
        XCTAssertNoThrow(try ok(client().call(.daemonHello, EmptyParams(), as: HelloResult.self)))
    }

    func testGracefulStopRemovesSocketAndReleasesLock() throws {
        let s = try start()
        XCTAssertTrue(FileManager.default.fileExists(atPath: dirs.socket))
        s.stop()
        XCTAssertFalse(FileManager.default.fileExists(atPath: dirs.socket))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dirs.state + "/" + SRMPaths.lockFileName))
        let again = try start()
        XCTAssertEqual(again.authority?.restart?.previousShutdownClean, true)
    }

    func testStaleSocketFromCrashedDaemonIsReplacedButForeignFileIsNot() throws {
        try SecureDirectory.ensure(dirs.root + "/run", create: true)
        let fd = try UnixSocket.listen(path: dirs.socket)
        close(fd) // leaves a stale socket node, like a crashed daemon
        try start()
        XCTAssertNoThrow(try ok(client().call(.daemonHello, EmptyParams(), as: HelloResult.self)))
        servers.forEach { $0.stop() }
        servers = []
        FileManager.default.createFile(atPath: dirs.socket, contents: Data("not a socket".utf8))
        XCTAssertThrowsError(try DaemonServer(configuration: config()).start()) { e in
            guard case .staleSocket(.unexpectedNode) = e as? DaemonStartError else { return XCTFail("\(e)") }
        }
        XCTAssertEqual(FileManager.default.contents(atPath: dirs.socket), Data("not a socket".utf8))
    }

    func testInsecureRuntimeDirectoryIsRefused() throws {
        XCTAssertEqual(mkdir(dirs.runtime, 0o755), 0)
        _ = chmod(dirs.runtime, 0o755)
        XCTAssertThrowsError(try DaemonServer(configuration: config()).start()) { e in
            guard case .runtimeDirectory(let d) = e as? DaemonStartError else { return XCTFail("\(e)") }
            XCTAssertEqual(d.kind, .insecurePermissions)
        }
    }

    func testFixtureRequiresTestNamespaceAndSyntheticIds() throws {
        var c = config(kind: .default)
        c.fixture = Fixtures.pool(1)
        XCTAssertThrowsError(try DaemonServer(configuration: c).start()) { e in
            guard case .fixtureNotAllowed = e as? DaemonStartError else { return XCTFail("\(e)") }
        }
        let real = PoolFixture(devices: [.init(id: "1F0A6A2E-7E3B-4A43-9D0B-2E5B0F9F0C11", name: "x", pool: "p")])
        XCTAssertThrowsError(try real.validate())
    }

    // MARK: - Protocol robustness

    func testVersionMethodMalformedAndSessionChecks() throws {
        try start()
        let c = try client()
        XCTAssertEqual(errorCode(try c.call(.daemonHello, EmptyParams(), as: HelloResult.self, version: 1)),
                       .unsupportedProtocolVersion)
        XCTAssertEqual(code(of: raw(c, #"{"v":2,"id":"a","method":"system.exec","params":{}}"#)), "unknown_method")
        XCTAssertEqual(code(of: raw(c, #"{"v":2,"id":"a","method":"#)), "malformed_request")
        XCTAssertEqual(code(of: raw(c, #"[1,2,3]"#)), "malformed_request")
        XCTAssertEqual(code(of: raw(c, #"{"v":2,"id":"a b","method":"daemon.hello"}"#)), "malformed_request")
        XCTAssertEqual(code(of: raw(c, #"{"v":2,"id":"a","method":"lease.acquire","params":{}}"#)), "session_required")
        XCTAssertEqual(code(of: raw(c, #"{"v":2,"id":"a","method":"session.open","params":{"bindToConnection":"yes"}}"#)),
                       "invalid_params")
        // The connection survives all of the above.
        XCTAssertNoThrow(try ok(c.call(.daemonHello, EmptyParams(), as: HelloResult.self)))
    }

    func testOversizedFrameIsRejectedAndConnectionClosed() throws {
        var limits = IPCLimits.standard
        limits.maxRequestFrameBytes = 1_024
        try start(config(limits: limits))
        let c = try client()
        _ = c.sendRaw(Data([0, 0, 0x10, 0]))
        guard case .success(let d) = c.readRawFrame() else { return XCTFail("expected error frame") }
        XCTAssertEqual(code(of: d), "frame_too_large")
        XCTAssertNotNil(c.readRawFrame().failureValue)
        XCTAssertEqual(servers[0].connectionStatistics.oversizedFrames, 1)
    }

    func testPartialFrameTimesOut() throws {
        var limits = IPCLimits.standard
        limits.frameTimeoutMilliseconds = 200
        try start(config(limits: limits))
        let c = try client()
        _ = c.sendRaw(Data([0, 0, 0, 50, 0x7b]))
        guard case .success(let d) = c.readRawFrame() else { return XCTFail("expected timeout frame") }
        XCTAssertEqual(code(of: d), "request_timeout")
    }

    func testIdleConnectionIsClosed() throws {
        var limits = IPCLimits.standard
        limits.idleTimeoutMilliseconds = 200
        let s = try start(config(limits: limits))
        let c = try client()
        usleep(600_000)
        XCTAssertNotNil(c.readRawFrame().failureValue)
        XCTAssertTrue(waitUntil { s.connectionStatistics.active == 0 })
    }

    func testConnectionLimit() throws {
        var limits = IPCLimits.standard
        limits.maxConnections = 2
        let s = try start(config(limits: limits))
        let a = try client(), b = try client()
        XCTAssertNoThrow(try ok(a.call(.daemonHello, EmptyParams(), as: HelloResult.self)))
        XCTAssertNoThrow(try ok(b.call(.daemonHello, EmptyParams(), as: HelloResult.self)))
        let c = try client()
        guard case .success(let d) = c.readRawFrame() else { return XCTFail("expected limit frame") }
        XCTAssertEqual(code(of: d), "connection_limit")
        XCTAssertEqual(s.connectionStatistics.rejectedLimit, 1)
        a.close()
        XCTAssertTrue(waitUntil { s.connectionStatistics.active == 1 })
        XCTAssertNoThrow(try ok(client().call(.daemonHello, EmptyParams(), as: HelloResult.self)))
    }

    func testPeerPolicyRejection() throws {
        let s = try start(peerAllowed: { _ in false })
        let c = try client()
        guard case .success(let d) = c.readRawFrame() else { return XCTFail("expected rejection frame") }
        XCTAssertEqual(code(of: d), "peer_rejected")
        XCTAssertEqual(s.connectionStatistics.rejectedPeer, 1)
    }

    func testRateLimit() throws {
        var limits = IPCLimits.standard
        limits.rateLimitBurst = 3
        limits.rateLimitPerSecond = 0.01
        try start(config(limits: limits))
        let c = try client()
        var codes: [LeaseReasonCode?] = []
        for _ in 0..<5 { codes.append(errorCode(try c.call(.daemonHello, EmptyParams(), as: HelloResult.self))) }
        XCTAssertEqual(codes.prefix(3).compactMap { $0 }, [])
        XCTAssertEqual(codes.suffix(2), [.rateLimited, .rateLimited])
    }

    // MARK: - Leasing over IPC

    func testConcurrentClientsGetExactlyOneLease() throws {
        var limits = IPCLimits.standard
        limits.maxConnectionsPerPeer = 16 // all clients are this test process
        try start(config(limits: limits))
        let granted = LockedBox(0)
        let refused = LockedBox<[LeaseReasonCode]>([])
        let socket = dirs.socket
        DispatchQueue.concurrentPerform(iterations: 12) { i in
            guard let c = try? IPCClient(socketPath: socket) else { return }
            guard case .success? = try? c.call(.sessionOpen, SessionOpenParams(label: "c\(i)", bindToConnection: true, expectedNamespaceKind: .test),
                                               as: SessionOpenResult.self) else { return }
            let r = try? c.call(.leaseAcquire, AcquireParams(requestId: "r\(i)", sequence: 1, deviceId: "synthetic-0", project: "race"),
                                as: LeaseGrantResult.self)
            switch r {
            case .success?: granted.mutate { $0 += 1 }
            case .failure(let e)?: refused.mutate { $0.append(e.code) }
            case nil: refused.mutate { $0.append(.internalError) }
            }
            _ = try? c.call(.daemonHello, EmptyParams(), as: HelloResult.self)
        }
        XCTAssertEqual(granted.current, 1)
        XCTAssertEqual(refused.current.count, 11)
        XCTAssertEqual(Set(refused.current), [.deviceNotAvailable])
    }

    func testClientDisconnectEndsBoundSessionAndPoolShowsReconciliation() throws {
        let probe = FixtureWorkloadProbe(["synthetic-0": .unknown, "synthetic-1": .idle])
        try start(probe: probe)
        let holder = try client()
        _ = try ok(holder.call(.sessionOpen, SessionOpenParams(label: "holder", bindToConnection: true, expectedNamespaceKind: .test),
                               as: SessionOpenResult.self))
        let g = try ok(holder.call(.leaseAcquire, AcquireParams(requestId: "a", sequence: 1, deviceId: "synthetic-0", project: "p"),
                                   as: LeaseGrantResult.self))
        holder.close() // simulated client crash: no session.close
        let observer = try client()
        XCTAssertTrue(waitUntil {
            guard case .success(let r)? = try? observer.call(.leasesInspect, LeaseInspectParams(leaseId: g.lease!.id),
                                                             as: LeaseInspectResult.self) else { return false }
            return r.lease.endReason == .holderLost
        })
        XCTAssertTrue(waitUntil {
            guard case .success(let p)? = try? observer.call(.poolList, EmptyParams(), as: PoolListResult.self) else {
                return false
            }
            return p.devices.first { $0.device.id == "synthetic-0" }?.effectiveAvailability == .quarantined
        })
        let pool = try ok(observer.call(.poolList, EmptyParams(), as: PoolListResult.self))
        XCTAssertEqual(pool.observedUnmanaged.status, .disabled)
        XCTAssertEqual(pool.mode, .normal)
    }

    func testUnboundSessionResumeRenewReleaseOverIPC() throws {
        try start(probe: FixtureWorkloadProbe(["synthetic-0": .idle, "synthetic-1": .idle]))
        let a = try client()
        let opened = try ok(a.call(.sessionOpen, SessionOpenParams(label: "cli", bindToConnection: false, expectedNamespaceKind: .test),
                                   as: SessionOpenResult.self))
        let g = try ok(a.call(.leaseAcquire, AcquireParams(requestId: "acq", sequence: 1, pool: "p", project: "p"),
                              as: LeaseGrantResult.self))
        a.close()
        let b = try client()
        XCTAssertEqual(errorCode(try b.call(.leaseRenew, LeaseFenceParams(requestId: "x", sequence: 2, leaseId: g.lease!.id,
                                                                          fence: g.fence!), as: LeaseResult.self)),
                       .sessionRequired)
        _ = try ok(b.call(.sessionResume, SessionResumeParams(sessionId: opened.session.id, token: opened.token, expectedNamespaceKind: .test),
                          as: SessionResult.self))
        _ = try ok(b.call(.leaseRenew, LeaseFenceParams(requestId: "ren", sequence: 2, leaseId: g.lease!.id, fence: g.fence!),
                          as: LeaseResult.self))
        let rel = try ok(b.call(.leaseRelease, LeaseFenceParams(requestId: "rel", sequence: 3, leaseId: g.lease!.id, fence: g.fence!),
                                as: LeaseResult.self))
        XCTAssertEqual(rel.lease.endReason, .leaseReleased)
        let list = try ok(b.call(.leasesList, ListParams(state: "ended"), as: LeasesListResult.self))
        XCTAssertEqual(list.leases.map(\.id), [g.lease!.id])
        let sessions = try ok(b.call(.sessionsList, ListParams(), as: SessionsListResult.self))
        XCTAssertEqual(sessions.sessions.count, 1)
        let snap = try ok(b.call(.resourcesSnapshot, EmptyParams(), as: ResourcesSnapshotResult.self))
        XCTAssertEqual(snap.resources.status, .disabled)
        _ = try ok(b.call(.sessionClose, EmptyParams(), as: SessionResult.self))
        XCTAssertEqual(errorCode(try b.call(.sessionResume, SessionResumeParams(sessionId: opened.session.id,
                                                                                token: opened.token,
                                                                                expectedNamespaceKind: .test), as: SessionResult.self)),
                       .sessionNotActive)
    }

    func testDefaultNamespaceDaemonIsObservationOnly() throws {
        try start(config(kind: .default))
        let c = try client()
        _ = try ok(c.call(.sessionOpen, SessionOpenParams(bindToConnection: true, expectedNamespaceKind: .default),
                          as: SessionOpenResult.self))
        XCTAssertEqual(errorCode(try c.call(.leaseAcquire, AcquireParams(requestId: "a", sequence: 1, pool: "p", project: "p"),
                                            as: LeaseGrantResult.self)), .productionNotActivated)
        let pool = try ok(c.call(.poolList, EmptyParams(), as: PoolListResult.self))
        XCTAssertEqual(pool.devices, [])
        XCTAssertEqual(pool.namespaceKind, .default)
    }

    // MARK: - Recovery

    func testCorruptStoreStartsInRecoveryAndIsLeftUntouched() throws {
        try SecureDirectory.ensure(dirs.root + "/state", create: true)
        let garbage = Data(repeating: 0x42, count: 4_096)
        FileManager.default.createFile(atPath: dirs.database, contents: garbage)
        let s = try start()
        XCTAssertEqual(s.startup.mode, .recovery)
        XCTAssertEqual(s.startup.reason, .storeCorrupt)
        let c = try client()
        let status = try ok(c.call(.daemonStatus, EmptyParams(), as: DaemonStatusResult.self))
        XCTAssertEqual(status.mode, .recovery)
        XCTAssertEqual(status.recoveryReason, .storeCorrupt)
        XCTAssertEqual(errorCode(try c.call(.sessionOpen, SessionOpenParams(bindToConnection: true, expectedNamespaceKind: .test),
                                            as: SessionOpenResult.self)), .storeUnavailable)
        XCTAssertEqual(errorCode(try c.call(.poolList, EmptyParams(), as: PoolListResult.self)), .storeUnavailable)
        s.stop()
        servers = []
        XCTAssertEqual(FileManager.default.contents(atPath: dirs.database), garbage)
    }

    func testRestartEndsAuthorityAndQuarantinesUnknownWorkload() throws {
        let s = try start()
        let c = try client()
        _ = try ok(c.call(.sessionOpen, SessionOpenParams(bindToConnection: false, expectedNamespaceKind: .test),
                          as: SessionOpenResult.self))
        let g = try ok(c.call(.leaseAcquire, AcquireParams(requestId: "a", sequence: 1, deviceId: "synthetic-1", project: "p"),
                              as: LeaseGrantResult.self))
        c.close()
        s.stop()
        servers = []
        let s2 = try start()
        XCTAssertEqual(s2.authority?.restart?.leasesEnded, 1)
        let c2 = try client()
        let inspect = try ok(c2.call(.leasesInspect, LeaseInspectParams(leaseId: g.lease!.id), as: LeaseInspectResult.self))
        XCTAssertEqual(inspect.lease.endReason, .authorityLostRestart)
        XCTAssertTrue(waitUntil {
            (try? s2.authority?.store?.device("synthetic-1")?.availability) == .quarantined
        })
    }

    // MARK: - Phase 04-A (F-05, F-08, F-09)

    /// F-05: a test daemon never runs on production locations (including aliases).
    func testTestNamespaceRefusesProductionPaths() throws {
        var c = config()
        c.productionPaths = .init(stateDirectory: dirs.state, runtimeDirectory: "/nonexistent-srm-prod/run")
        XCTAssertThrowsError(try DaemonServer(configuration: c).start()) { e in
            guard case .namespacePaths(.overlapsProduction(let which)) = e as? DaemonStartError else { return XCTFail("\(e)") }
            XCTAssertEqual(which, "state")
        }
        // Alias: the production runtime path spelled through /private (the test dirs live under /tmp).
        var alias = config()
        alias.productionPaths = .init(stateDirectory: "/nonexistent-srm-prod/state",
                                      runtimeDirectory: "/private" + dirs.runtime)
        XCTAssertThrowsError(try DaemonServer(configuration: alias).start()) { e in
            guard case .namespacePaths(.overlapsProduction(let which)) = e as? DaemonStartError else { return XCTFail("\(e)") }
            XCTAssertEqual(which, "runtime")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: dirs.state), "nothing was created")
    }

    /// C-002: a case variant of a nonexistent production path is refused before any directory is created.
    func testTestNamespaceRefusesCaseVariantProductionPathBeforeCreatingIt() throws {
        guard !NamespaceIsolation.isCaseSensitive(dirs.root) else { throw XCTSkip("case-sensitive volume") }
        var c = config()
        c.productionPaths = .init(stateDirectory: dirs.root + "/Prod/State", runtimeDirectory: "/nonexistent-srm-prod/run")
        c.stateDirectory = dirs.root + "/prod/state"
        XCTAssertThrowsError(try DaemonServer(configuration: c).start()) { e in
            guard case .namespacePaths(.overlapsProduction(let which)) = e as? DaemonStartError else { return XCTFail("\(e)") }
            XCTAssertEqual(which, "state")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: dirs.root + "/Prod"), "nothing was created")
        XCTAssertFalse(FileManager.default.fileExists(atPath: dirs.runtime), "nothing was created")
    }

    func testHandshakeNamespaceMismatchOverIPC() throws {
        try start()
        let c = try client()
        XCTAssertEqual(errorCode(try c.call(.sessionOpen, SessionOpenParams(bindToConnection: true,
                                                                            expectedNamespaceKind: .default),
                                            as: SessionOpenResult.self)), .namespaceMismatch)
    }

    /// F-08: stop drains, closes the store behind the authority, removes only its own socket node
    /// and leaves a restartable state.
    func testStopDrainsClosesStoreAndRestarts() throws {
        let s = try start()
        let idle = try client() // connected, never sends: the server is blocked reading it
        _ = try ok(idle.call(.sessionOpen, SessionOpenParams(bindToConnection: true, expectedNamespaceKind: .test),
                             as: SessionOpenResult.self))
        let started = Date()
        s.stop()
        XCTAssertLessThan(Date().timeIntervalSince(started), 3, "bounded by the shutdown grace")
        XCTAssertEqual(s.state, .stopped)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dirs.socket))
        XCTAssertThrowsError(try s.authority?.read { try $0.authority() }) { e in
            XCTAssertEqual((e as? LeaseFailure)?.code, .storeUnavailable)
        }
        XCTAssertNotNil(idle.readRawFrame().failureValue, "the client connection was closed")
        s.stop() // idempotent
        servers = []
        let again = try start()
        XCTAssertEqual(again.authority?.restart?.previousShutdownClean, true)
    }

    /// F-09: one client process cannot take all connections.
    func testPerPeerConnectionLimit() throws {
        var limits = IPCLimits.standard
        limits.maxConnectionsPerPeer = 2
        let s = try start(config(limits: limits))
        let a = try client(), b = try client()
        XCTAssertNoThrow(try ok(a.call(.daemonHello, EmptyParams(), as: HelloResult.self)))
        XCTAssertNoThrow(try ok(b.call(.daemonHello, EmptyParams(), as: HelloResult.self)))
        let c = try client()
        guard case .success(let d) = c.readRawFrame() else { return XCTFail("expected limit frame") }
        XCTAssertEqual(code(of: d), "peer_connection_limit")
        XCTAssertEqual(s.connectionStatistics.rejectedPeerConnections, 1)
        a.close()
        XCTAssertTrue(waitUntil { s.connectionStatistics.active == 1 })
        XCTAssertNoThrow(try ok(client().call(.daemonHello, EmptyParams(), as: HelloResult.self)))
    }

    /// F-09: the global request budget applies across connections.
    func testGlobalRateLimitAcrossConnections() throws {
        var limits = IPCLimits.standard
        limits.globalRateLimitBurst = 3
        limits.globalRateLimitPerSecond = 0.01
        let s = try start(config(limits: limits))
        let a = try client(), b = try client()
        var codes: [LeaseReasonCode?] = []
        for i in 0..<5 {
            let c = i % 2 == 0 ? a : b
            codes.append(errorCode(try c.call(.daemonHello, EmptyParams(), as: HelloResult.self)))
        }
        XCTAssertEqual(codes.prefix(3).compactMap { $0 }, [])
        XCTAssertEqual(codes.suffix(2), [.rateLimited, .rateLimited])
        XCTAssertEqual(s.connectionStatistics.globalRateLimited, 2)
    }

    /// F-09: reconnect loops are bounded per client process.
    func testReconnectLoopIsRateLimited() throws {
        var limits = IPCLimits.standard
        limits.peerConnectBurst = 3
        limits.peerConnectRatePerSecond = 0.01
        let s = try start(config(limits: limits))
        for _ in 0..<3 {
            let c = try client()
            XCTAssertNoThrow(try ok(c.call(.daemonHello, EmptyParams(), as: HelloResult.self)))
            c.close()
        }
        let c = try client()
        guard case .success(let d) = c.readRawFrame() else { return XCTFail("expected rate frame") }
        XCTAssertEqual(code(of: d), "rate_limited")
        XCTAssertEqual(s.connectionStatistics.rejectedReconnectRate, 1)
    }

    /// F-09: expensive reads are bounded daemon-wide and never wait.
    func testExpensiveReadsAreBoundedWithServerBusy() throws {
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let authority = LeaseAuthority(store: nil, recovery: nil, clock: ManualClock(), timing: .standard,
                                       namespaceKind: .test, probe: FixtureWorkloadProbe(), instanceId: "ins_t",
                                       restart: nil)
        var limits = IPCLimits.standard
        limits.maxConcurrentExpensiveReads = 1
        let router = RequestRouter(authority: authority, snapshots: SnapshotCache(sources: .none, clock: ManualClock()),
                                   limits: limits, status: {
                                       entered.signal()
                                       release.wait()
                                       return DaemonServer.placeholderStatus()
                                   })
        let request = Data(#"{"v":2,"id":"s1","method":"daemon.status","params":{}}"#.utf8)
        let peer = PeerCredentials(uid: getuid(), gid: getgid(), pid: getpid(), pidStartMicroseconds: nil)
        let first = LockedBox<Data?>(nil)
        DispatchQueue.global().async {
            var ctx = ConnectionContext(id: 1, peer: peer)
            let out = router.handle(request, context: &ctx)
            first.mutate { $0 = out.payload }
        }
        XCTAssertEqual(entered.wait(timeout: .now() + 5), .success)
        var ctx = ConnectionContext(id: 2, peer: peer)
        XCTAssertEqual(code(of: router.handle(request, context: &ctx).payload), "server_busy")
        XCTAssertEqual(router.serverBusyCount, 1)
        release.signal()
        XCTAssertTrue(waitUntil { first.current != nil })
        XCTAssertNil(code(of: first.current))
        // The slot is free again.
        DispatchQueue.global().async { entered.wait(); release.signal() }
        XCTAssertNil(code(of: router.handle(request, context: &ctx).payload))
    }
}
