import Darwin
import Foundation
import XCTest
import LeaseKit
import SRMCore
@testable import IPCKit

final class ShortTempDir {
    let path: String

    init() {
        var template = Array("/tmp/srmi.XXXXXX".utf8CString)
        let p = template.withUnsafeMutableBufferPointer { mkdtemp($0.baseAddress!) }
        path = p.map { String(cString: $0) } ?? "/tmp/srmi.fallback.\(getpid())"
    }

    deinit {
        _ = chmod(path, 0o700)
        try? FileManager.default.removeItem(atPath: path)
    }
}

final class FramingTests: XCTestCase {
    func testRoundTripAndBigEndianHeader() throws {
        let payload = Data(#"{"a":1}"#.utf8)
        let frame = try FrameCodec.encode(payload, limit: 1024)
        XCTAssertEqual(Array(frame.prefix(4)), [0, 0, 0, 7])
        let decoded = try XCTUnwrap(try FrameCodec.decode(Array(frame), limit: 1024))
        XCTAssertEqual(Data(decoded.payload), payload)
        XCTAssertEqual(decoded.consumed, frame.count)
    }

    func testPartialBuffersNeedMoreBytes() throws {
        let frame = Array(try FrameCodec.encode(Data("hello".utf8), limit: 64))
        for cut in 0..<frame.count { XCTAssertNil(try FrameCodec.decode(Array(frame.prefix(cut)), limit: 64)) }
    }

    func testOversizedAndEmptyFramesAreRejectedBeforeReadingPayload() {
        XCTAssertThrowsError(try FrameCodec.decode([0x7f, 0xff, 0xff, 0xff], limit: 1024)) { e in
            XCTAssertEqual(e as? FrameError, .tooLarge(declared: 0x7fff_ffff, limit: 1024))
        }
        XCTAssertThrowsError(try FrameCodec.decode([0, 0, 0, 0], limit: 1024)) { e in XCTAssertEqual(e as? FrameError, .empty) }
        XCTAssertThrowsError(try FrameCodec.encode(Data(count: 2_000), limit: 1_024))
        XCTAssertThrowsError(try FrameCodec.encode(Data(), limit: 1_024))
    }

    func testJSONValueRoundTrip() throws {
        let v = JSONValue.object(["a": .array([.number(1), .bool(true), .null, .string("x")])])
        let data = try JSONEncoder().encode(v)
        XCTAssertEqual(try JSONDecoder().decode(JSONValue.self, from: data), v)
        XCTAssertNotNil(JSONValue.from(["k": 1]))
    }

    func testRateLimiterBurstAndRefill() {
        var r = RateLimiter(ratePerSecond: 10, burst: 3, nowNanoseconds: 0)
        XCTAssertTrue(r.allow(nowNanoseconds: 0))
        XCTAssertTrue(r.allow(nowNanoseconds: 0))
        XCTAssertTrue(r.allow(nowNanoseconds: 0))
        XCTAssertFalse(r.allow(nowNanoseconds: 0))
        XCTAssertTrue(r.allow(nowNanoseconds: 100_000_000))
        XCTAssertFalse(r.allow(nowNanoseconds: 100_000_000))
        // Time going backwards never adds tokens.
        XCTAssertFalse(r.allow(nowNanoseconds: 50_000_000))
    }

    func testProtocolMethodSurface() {
        // Phase 05 (v3, D-078): 8 additive policy/workload methods on top of the 18 v2 methods.
        // M4-B (v4): 6 additive production methods. M7-B (v5): 2 cleanup reservation methods;
        // M7-B.1 (v5, D-150): 4 lifecycle methods (begin/finish/reconcile/list), all trusted-app only.
        // M8-F.2A (v6, D-205): 6 AI history and project registry methods, Loadvian app and `storage` CLI only.
        // M9 (v7, D-216): 5 simulator optimization methods, Loadvian app and `optimize` CLI only.
        // M12 (v8, D-269): one read-only method with the totals of the AI history.
        XCTAssertEqual(IPCMethod.allCases.count, 50)
        XCTAssertEqual(IPCMethod.allCases.filter { $0.minimumVersion == 8 }, [.aiHistorySummary])
        XCTAssertTrue(IPCMethod.aiHistorySummary.isExpensiveRead)
        XCTAssertFalse(IPCMethod.aiHistorySummary.isWorkloadMutation || IPCMethod.aiHistorySummary.isLeaseMutation || IPCMethod.aiHistorySummary.requiresSession)
        let optimization: Set<IPCMethod> = [.optimizationReserve, .optimizationBegin, .optimizationFinish, .optimizationReconcile, .optimizationList]
        XCTAssertEqual(Set(IPCMethod.allCases.filter { $0.minimumVersion == 7 }), optimization)
        XCTAssertTrue(optimization.allSatisfy {
            !$0.requiresSession && $0.productionScope == nil && !$0.isLeaseMutation && !$0.isWorkloadMutation
        }, "optimization grants no lease, workload or production authority")
        XCTAssertTrue(IPCMethod.allCases.allSatisfy { !$0.rawValue.contains("exec") && !$0.rawValue.contains("delete") })
        XCTAssertEqual(Set(IPCMethod.allCases.filter(\.isLeaseMutation)),
                       [.leaseAcquire, .leaseRenew, .leaseRelease, .queueCancel, .poolResolveQuarantine])
        XCTAssertEqual(Set(IPCMethod.allCases.filter(\.isWorkloadMutation)),
                       [.workloadSubmit, .workloadStart, .workloadComplete, .workloadCancel, .workloadAttach])
        XCTAssertEqual(Set(IPCMethod.allCases.filter { $0.minimumVersion == 3 }),
                       [.policyStatus, .policyEvaluate, .workloadsList, .workloadInspect, .workloadSubmit, .workloadStart,
                        .workloadComplete, .workloadCancel])
        XCTAssertTrue(IPCMethod.allCases.filter(\.isWorkloadMutation).allSatisfy(\.requiresSession))
        XCTAssertEqual(Set(IPCMethod.allCases.filter { $0.minimumVersion == 4 }),
                       [.productionStatus, .approvalRequest, .approvalList, .approvalDecide, .devicePower, .workloadAttach])
        // Only new-work methods are gated on production activation; give-backs never are.
        XCTAssertEqual(Set(IPCMethod.allCases.filter { $0.productionScope != nil }),
                       [.leaseAcquire, .leaseRenew, .workloadSubmit, .workloadStart])
        XCTAssertEqual(Set(IPCMethod.allCases.filter { $0.minimumVersion == 5 }),
                       [.cleanupReserve, .cleanupRelease, .cleanupBegin, .cleanupFinish, .cleanupReconcile, .cleanupList])
        XCTAssertEqual(Set(IPCMethod.allCases.filter { $0.minimumVersion == 6 }),
                       [.aiHistorySave, .aiHistoryList, .aiHistoryReset, .aiProjectsList, .aiProjectRegister, .aiProjectUnregister])
        XCTAssertTrue(IPCMethod.allCases.filter(\.isAIHistory).allSatisfy {
            !$0.requiresSession && $0.productionScope == nil && !$0.isLeaseMutation && !$0.isWorkloadMutation
        }, "AI history grants no lease, workload or production authority")
        XCTAssertFalse(IPCMethod.cleanupReserve.requiresSession, "reservations are bound to the trusted app peer")
        XCTAssertFalse(IPCMethod.cleanupReserve.isLeaseMutation || IPCMethod.cleanupReserve.isWorkloadMutation)
        XCTAssertFalse(IPCMethod.approvalDecide.requiresSession, "decisions are bound to the peer, not a session")
        // v1 clients are refused, never half-served; v2 clients keep the v2 method set.
        XCTAssertTrue(IPCProtocol.supports(2))
        XCTAssertTrue(IPCProtocol.supports(3))
        XCTAssertTrue(IPCProtocol.supports(4))
        XCTAssertFalse(IPCProtocol.supports(1))
        XCTAssertTrue(IPCProtocol.supports(5))
        XCTAssertTrue(IPCProtocol.supports(6))
        XCTAssertTrue(IPCProtocol.supports(7))
        XCTAssertTrue(IPCProtocol.supports(8))
        XCTAssertFalse(IPCProtocol.supports(9))
        XCTAssertFalse(IPCProtocol.supports(0))
        XCTAssertFalse(IPCMethod.leaseValidate.isLeaseMutation)
        XCTAssertTrue(IPCMethod.leaseValidate.requiresSession)
    }
}

final class SocketIOTests: XCTestCase {
    func pair() -> (Int32, Int32) {
        var fds: [Int32] = [0, 0]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds), 0)
        UnixSocket.configure(fds[0])
        UnixSocket.configure(fds[1])
        return (fds[0], fds[1])
    }

    func testReadFrameOverSocket() throws {
        let (a, b) = pair()
        defer { close(a); close(b) }
        let frame = try FrameCodec.encode(Data("ping".utf8), limit: 64)
        XCTAssertNoThrow(try FrameIO.writeAll(a, frame, timeoutMilliseconds: 500).get())
        let got = FrameIO.readFrame(b, limit: 64, idleTimeoutMilliseconds: 500, frameTimeoutMilliseconds: 500)
        XCTAssertEqual(try got.get(), Data("ping".utf8))
    }

    func testIdleTimeoutPartialFrameTimeoutTruncationAndOversize() throws {
        let (a, b) = pair()
        defer { close(a); close(b) }
        XCTAssertEqual(FrameIO.readFrame(b, limit: 64, idleTimeoutMilliseconds: 100, frameTimeoutMilliseconds: 100)
            .failureValue, .idleTimeout)
        _ = FrameIO.writeAll(a, Data([0, 0]), timeoutMilliseconds: 100)
        let start = Date()
        XCTAssertEqual(FrameIO.readFrame(b, limit: 64, idleTimeoutMilliseconds: 5_000, frameTimeoutMilliseconds: 150)
            .failureValue, .frameTimeout)
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)

        let (c, d) = pair()
        _ = FrameIO.writeAll(c, Data([0, 0, 0, 10, 1, 2]), timeoutMilliseconds: 100)
        close(c)
        XCTAssertEqual(FrameIO.readFrame(d, limit: 64, idleTimeoutMilliseconds: 500, frameTimeoutMilliseconds: 500)
            .failureValue, .truncated)
        close(d)

        let (e, f) = pair()
        defer { close(e); close(f) }
        _ = FrameIO.writeAll(e, Data([0x01, 0, 0, 0]), timeoutMilliseconds: 100)
        XCTAssertEqual(FrameIO.readFrame(f, limit: 1_024, idleTimeoutMilliseconds: 500, frameTimeoutMilliseconds: 500)
            .failureValue, .tooLarge(declared: 0x0100_0000, limit: 1_024))

        let (g, h) = pair()
        close(g)
        XCTAssertEqual(FrameIO.readFrame(h, limit: 64, idleTimeoutMilliseconds: 500, frameTimeoutMilliseconds: 500)
            .failureValue, .closed)
        close(h)
    }

    func testStopFlagInterruptsRead() {
        let (a, b) = pair()
        defer { close(a); close(b) }
        XCTAssertEqual(FrameIO.readFrame(b, limit: 64, idleTimeoutMilliseconds: 10_000, frameTimeoutMilliseconds: 10_000,
                                         shouldStop: { true }).failureValue, .cancelled)
    }

    func testPeerCredentialsAreOwnProcess() throws {
        let (a, b) = pair()
        defer { close(a); close(b) }
        let peer = try XCTUnwrap(UnixSocket.peerCredentials(a))
        XCTAssertEqual(peer.uid, geteuid())
        XCTAssertEqual(peer.pid, getpid())
        XCTAssertNotNil(peer.pidStartMicroseconds)
        XCTAssertTrue(ProcessInfoReader.isAlive(pid: getpid(), recordedStartMicroseconds: peer.pidStartMicroseconds))
        XCTAssertFalse(ProcessInfoReader.isAlive(pid: getpid(), recordedStartMicroseconds: (peer.pidStartMicroseconds ?? 0) + 1))
    }

    func testSelfMetricsReportFootprint() {
        let m = ProcessInfoReader.selfMetrics()
        XCTAssertEqual(m.pid, getpid())
        XCTAssertGreaterThan(m.physFootprintBytes ?? 0, 0)
    }
}

final class RuntimePathTests: XCTestCase {
    func testSecureDirectoryCreatesAndValidates() throws {
        let t = ShortTempDir()
        let p = t.path + "/state"
        try SecureDirectory.ensure(p, create: true)
        var st = stat()
        XCTAssertEqual(lstat(p, &st), 0)
        XCTAssertEqual(st.st_mode & 0o777, 0o700)
        try SecureDirectory.ensure(p, create: false)
        XCTAssertThrowsError(try SecureDirectory.ensure(t.path + "/missing", create: false))
    }

    func testInsecureSymlinkAndFileAreRefusedAndNotChanged() throws {
        let t = ShortTempDir()
        let open = t.path + "/open"
        XCTAssertEqual(mkdir(open, 0o755), 0)
        _ = chmod(open, 0o755)
        XCTAssertThrowsError(try SecureDirectory.ensure(open, create: true)) { e in
            XCTAssertEqual((e as? DirectoryCheckError)?.kind, .insecurePermissions)
        }
        var st = stat()
        _ = lstat(open, &st)
        XCTAssertEqual(st.st_mode & 0o777, 0o755)
        let target = t.path + "/target"
        XCTAssertEqual(mkdir(target, 0o700), 0)
        XCTAssertEqual(symlink(target, t.path + "/link"), 0)
        XCTAssertThrowsError(try SecureDirectory.ensure(t.path + "/link", create: true)) { e in
            XCTAssertEqual((e as? DirectoryCheckError)?.kind, .symlink)
        }
        FileManager.default.createFile(atPath: t.path + "/file", contents: Data())
        XCTAssertThrowsError(try SecureDirectory.ensure(t.path + "/file", create: true)) { e in
            XCTAssertEqual((e as? DirectoryCheckError)?.kind, .notDirectory)
        }
    }

    func testInstanceLockIsExclusive() throws {
        let t = ShortTempDir()
        let path = t.path + "/srmd.lock"
        let first = try InstanceLock.acquire(path: path)
        XCTAssertThrowsError(try InstanceLock.acquire(path: path)) { e in
            XCTAssertEqual(e as? InstanceLockError, .alreadyRunning(holderPID: getpid()))
        }
        XCTAssertEqual(InstanceLock.recordedPID(path: path), getpid())
        first.release()
        let second = try InstanceLock.acquire(path: path)
        second.release()
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
    }

    func testStaleSocketHandling() throws {
        let t = ShortTempDir()
        let path = t.path + "/srmd.sock"
        // Live listener: never removed.
        let live = try UnixSocket.listen(path: path)
        XCTAssertThrowsError(try StaleSocket.clear(path: path)) { e in XCTAssertEqual(e as? StaleSocketError, .inUse) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
        // Listener gone (crash): the node remains and is stale.
        close(live)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
        try StaleSocket.clear(path: path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        // A regular file at the socket path is never removed.
        FileManager.default.createFile(atPath: path, contents: Data("keep".utf8))
        XCTAssertThrowsError(try StaleSocket.clear(path: path)) { e in XCTAssertEqual(e as? StaleSocketError, .unexpectedNode) }
        XCTAssertEqual(FileManager.default.contents(atPath: path), Data("keep".utf8))
        // Missing path is fine.
        try StaleSocket.clear(path: t.path + "/none.sock")
    }

    /// F-11: shutdown cleanup removes only the exact node it created; a replaced node is kept.
    func testStaleSocketExpectedIdentity() throws {
        let t = ShortTempDir()
        let path = t.path + "/srmd.sock"
        let first = try UnixSocket.listen(path: path)
        let identity = try XCTUnwrap(StaleSocket.identity(path: path))
        close(first)
        XCTAssertEqual(unlink(path), 0)
        // A different socket node now sits at the same path (another daemon / another test).
        let second = try UnixSocket.listen(path: path)
        defer { close(second) }
        XCTAssertNotEqual(StaleSocket.identity(path: path), identity)
        XCTAssertThrowsError(try StaleSocket.clear(path: path, expected: identity)) { e in
            XCTAssertEqual(e as? StaleSocketError, .unexpectedNode)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
        // The matching identity is removed even though the listener is still open (own node at shutdown).
        try StaleSocket.clear(path: path, expected: StaleSocket.identity(path: path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
    }

    /// F-11: a socket in a directory that is group/other accessible is never removed.
    func testStaleSocketRefusesSharedDirectory() throws {
        let t = ShortTempDir()
        let path = t.path + "/srmd.sock"
        close(try UnixSocket.listen(path: path))
        XCTAssertEqual(chmod(t.path, 0o755), 0)
        XCTAssertThrowsError(try StaleSocket.clear(path: path)) { e in
            XCTAssertEqual(e as? StaleSocketError, .unexpectedNode)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
    }

    func testSocketNodeIsPrivate() throws {
        let t = ShortTempDir()
        let path = t.path + "/srmd.sock"
        let fd = try UnixSocket.listen(path: path)
        defer { close(fd) }
        var st = stat()
        XCTAssertEqual(lstat(path, &st), 0)
        XCTAssertEqual(st.st_mode & 0o077, 0)
    }

    /// F-11: the instance lock must be our private single-link regular file.
    func testInstanceLockRejectsUnsafeLockFiles() throws {
        let t = ShortTempDir()
        let wide = t.path + "/wide.lock"
        XCTAssertTrue(FileManager.default.createFile(atPath: wide, contents: Data(), attributes: [.posixPermissions: 0o644]))
        XCTAssertThrowsError(try InstanceLock.acquire(path: wide)) { e in
            XCTAssertEqual(e as? InstanceLockError, .unsafeLockFile)
        }
        let linked = t.path + "/linked.lock"
        XCTAssertTrue(FileManager.default.createFile(atPath: linked, contents: Data(), attributes: [.posixPermissions: 0o600]))
        XCTAssertEqual(link(linked, t.path + "/second-name"), 0)
        XCTAssertThrowsError(try InstanceLock.acquire(path: linked)) { e in
            XCTAssertEqual(e as? InstanceLockError, .unsafeLockFile)
        }
        let target = t.path + "/target.lock"
        XCTAssertTrue(FileManager.default.createFile(atPath: target, contents: Data(), attributes: [.posixPermissions: 0o600]))
        XCTAssertEqual(symlink(target, t.path + "/sym.lock"), 0)
        XCTAssertThrowsError(try InstanceLock.acquire(path: t.path + "/sym.lock"))
    }

    func testPeerProcessKey() {
        XCTAssertEqual(PeerCredentials(uid: 501, gid: 20, pid: 42, pidStartMicroseconds: 7).processKey, "p42@7")
        XCTAssertEqual(PeerCredentials(uid: 501, gid: 20, pid: nil, pidStartMicroseconds: nil).processKey, "u501")
    }

    func testSocketPathLimitAndNoDaemon() {
        let long = "/tmp/" + String(repeating: "x", count: 120) + ".sock"
        XCTAssertThrowsError(try UnixSocket.listen(path: long)) { e in XCTAssertEqual((e as? SocketError)?.kind, .pathTooLong) }
        let t = ShortTempDir()
        XCTAssertThrowsError(try IPCClient(socketPath: t.path + "/absent.sock")) { e in
            XCTAssertEqual(e as? IPCClientError, .daemonNotRunning)
        }
    }

    /// D-115: the legacy probe is read-only (never creates the lock file) and fails closed on a held lock.
    func testLegacyAuthorityProbeDetectsHeldLockAndListenerWithoutCreatingState() throws {
        let t = ShortTempDir()
        let state = t.path + "/state", run = t.path + "/run"
        XCTAssertNil(LegacyAuthorityProbe.runningLegacyDaemon(stateDirectory: state, runtimeDirectory: run))
        XCTAssertFalse(LegacyAuthorityProbe.legacyStatePresent(stateDirectory: state))
        XCTAssertFalse(FileManager.default.fileExists(atPath: state), "probe must not create legacy state")

        try SecureDirectory.ensure(state, create: true)
        let lockPath = state + "/" + LegacyPaths.lockFileName
        let held = try InstanceLock.acquire(path: lockPath)
        XCTAssertEqual(LegacyAuthorityProbe.runningLegacyDaemon(stateDirectory: state, runtimeDirectory: run), .lockHeld)
        held.release()
        XCTAssertNil(LegacyAuthorityProbe.runningLegacyDaemon(stateDirectory: state, runtimeDirectory: run))
        XCTAssertTrue(LegacyAuthorityProbe.legacyStatePresent(stateDirectory: state))

        try SecureDirectory.ensure(run, create: true)
        let listener = try UnixSocket.listen(path: run + "/" + LegacyPaths.socketFileName)
        defer { close(listener) }
        XCTAssertEqual(LegacyAuthorityProbe.runningLegacyDaemon(stateDirectory: state, runtimeDirectory: run), .socketListening)
    }

    func testDefaultPathsFitSocketLimit() {
        XCTAssertLessThan(SRMPaths.defaultSocketPath().utf8.count, UnixSocket.maxPathBytes)
        XCTAssertTrue(SRMPaths.defaultStateDirectory().hasSuffix("/Loadvian/authority"))
        XCTAssertTrue(SRMPaths.defaultSocketPath().hasSuffix("/loadvian/loadviand.sock"))
        XCTAssertTrue(LegacyPaths.stateDirectory().hasSuffix("/SimulatorResourceManager/authority"))
    }
}

extension Result {
    var failureValue: Failure? {
        if case .failure(let f) = self { return f }
        return nil
    }
}
