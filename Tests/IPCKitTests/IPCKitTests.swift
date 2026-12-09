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
        XCTAssertEqual(IPCMethod.allCases.count, 17)
        XCTAssertTrue(IPCMethod.allCases.allSatisfy { !$0.rawValue.contains("exec") && !$0.rawValue.contains("delete") })
        XCTAssertEqual(Set(IPCMethod.allCases.filter(\.isLeaseMutation)),
                       [.leaseAcquire, .leaseRenew, .leaseRelease, .queueCancel, .poolResolveQuarantine])
        XCTAssertTrue(IPCProtocol.supports(1))
        XCTAssertFalse(IPCProtocol.supports(2))
        XCTAssertFalse(IPCProtocol.supports(0))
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

    func testSocketPathLimitAndNoDaemon() {
        let long = "/tmp/" + String(repeating: "x", count: 120) + ".sock"
        XCTAssertThrowsError(try UnixSocket.listen(path: long)) { e in XCTAssertEqual((e as? SocketError)?.kind, .pathTooLong) }
        let t = ShortTempDir()
        XCTAssertThrowsError(try IPCClient(socketPath: t.path + "/absent.sock")) { e in
            XCTAssertEqual(e as? IPCClientError, .daemonNotRunning)
        }
    }

    func testDefaultPathsFitSocketLimit() {
        XCTAssertLessThan(SRMPaths.defaultSocketPath().utf8.count, UnixSocket.maxPathBytes)
        XCTAssertTrue(SRMPaths.defaultStateDirectory().hasSuffix("/SimulatorResourceManager/authority"))
    }
}

extension Result {
    var failureValue: Failure? {
        if case .failure(let f) = self { return f }
        return nil
    }
}
