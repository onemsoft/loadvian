import Darwin
import Foundation
import IPCKit
import ResourceKit
@testable import SRMCLI
import SRMCore
import SRMDaemon
import StateStore
@testable import StorageKit
import XCTest

/// M8-F.2A (D-204, D-205): the client path to history through the service, end to end against an isolated
/// test-namespace daemon in a temporary directory; plus the explicit not-running and incompatible states.
final class AIHistoryServicePathTests: XCTestCase {
    private var root = ""

    override func setUpWithError() throws {
        ScanAdmission.isolateForUnitTests()
        // Short base path: Unix socket paths are limited to 104 bytes.
        let r = realpath(NSTemporaryDirectory(), nil)!
        root = String(cString: r) + "/aih-\(UUID().uuidString.prefix(8))"
        free(r)
        try FileManager.default.createDirectory(atPath: root + "/Applications", withIntermediateDirectories: true)
        for (rel, n) in [(".claude/projects/-Users-x-app/a.jsonl", 300), (".claude/settings.json", 20)] {
            let p = root + "/home/" + rel
            try FileManager.default.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: p, contents: Data(repeating: 0x41, count: n))
        }
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: root) }

    private var env: StorageEnvironment {
        StorageEnvironment(
            resolver: StorageRootResolver(homeDirectory: root + "/home"),
            volume: { _ in nil }, runtimeImages: { .success([]) }, pressure: { .normal },
            activity: { t in ActivityObservation(observedAt: t, xcodeRunning: nil, xcodebuildRunning: nil, xctestRunning: nil,
                                                 simulatorAppRunning: nil, bootedDeviceCount: nil, source: "fixture") },
            environmentVariable: { _ in nil },
            applicationDirectories: [root + "/Applications"], standaloneCodexLocations: [])
    }

    private func startDaemon(history: TrustedSurfacePolicy) throws -> (DaemonServer, String) {
        let config = DaemonConfiguration(stateDirectory: root + "/state", runtimeDirectory: root + "/run", namespaceKind: .test,
                                         fixture: nil, tickIntervalMilliseconds: 50)
        let server = DaemonServer(configuration: config, trustedSurface: history)
        try server.start()
        return (server, root + "/run/" + SRMPaths.socketFileName)
    }

    private func state(_ e: DiagnosticError) -> String? { e.context[AIHistoryServiceState.contextKey] }

    func testHistoryAndRegistryThroughTheService() async throws {
        let (server, socket) = try startDaemon(history: TrustedSurfacePolicy(check: { _ in .refused("x") },
                                                                              history: { _ in .trusted(.app) }))
        defer { server.stop() }
        let history = AIWorkspaceHistory(socketPath: socket)
        let project = root + "/projects/app"
        try FileManager.default.createDirectory(atPath: project, withIntermediateDirectories: true)
        let id = try history.register(name: "App", root: project, provider: .claude).get()
        XCTAssertEqual(try history.projects().get().map(\.id), [id])

        let first = try await AIWorkspaceService.scan(env, families: [.claude], thresholdDays: 90,
                                                      projects: try history.projects().get()).get()
        XCTAssertTrue(try history.save(first, scanID: "scan_a").get().saved)
        var s = try history.load().get()
        XCTAssertEqual(s.snapshots[.claude]?.count, 1)
        XCTAssertEqual(s.growth[.claude]?.first?.status, .insufficientHistory, "a first save is not history")

        let second = try await AIWorkspaceService.scan(env, families: [.claude], thresholdDays: 90,
                                                       projects: try history.projects().get()).get()
        XCTAssertTrue(try history.save(second, scanID: "scan_b").get().saved)
        s = try history.load().get()
        XCTAssertEqual(s.snapshots[.claude]?.count, 2)
        XCTAssertEqual(s.growth[.claude]?.first?.status, .comparable, "two comparable complete scans give growth")
        XCTAssertEqual(s.undecodableSnapshots, 0)

        try history.unregister(id: id).get()
        XCTAssertTrue(FileManager.default.fileExists(atPath: project))
        XCTAssertEqual(try history.reset().get(), 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root + "/home/.claude/settings.json"), "provider data untouched")
        XCTAssertEqual(try history.load().get().snapshots.values.reduce(0) { $0 + $1.count }, 0)
    }

    /// TD-M8F2C-03 (D-212): the registry is authoritative in the service, so a registration made by one client
    /// (the CLI) is returned by the next load of another (the app opening Projects). No second state.
    /// TD-M8F2C-04: the service path reports `client_reported_validated`; the daemon never measures.
    func testOutsideRegistrationIsVisibleOnNextLoadAndProvenanceIsReported() throws {
        let (server, socket) = try startDaemon(history: TrustedSurfacePolicy(check: { _ in .refused("x") },
                                                                              history: { _ in .trusted(.app) }))
        defer { server.stop() }
        let app = AIWorkspaceHistory(socketPath: socket)
        XCTAssertEqual(try app.load().get().projects.count, 0)
        let project = root + "/projects/outside"
        try FileManager.default.createDirectory(atPath: project, withIntermediateDirectories: true)
        let id = try AIWorkspaceHistory(socketPath: socket).register(name: "Outside", root: project, provider: nil).get()
        let reloaded = try app.load().get()
        XCTAssertEqual(reloaded.projects.map(\.id), [id])
        XCTAssertTrue(reloaded.snapshots.values.allSatisfy(\.isEmpty), "registration creates no measurement")

        let session = try AIHistoryServiceSession.open(socketPath: socket).get()
        defer { session.close() }
        XCTAssertNil(session.provenance)
        _ = try session.snapshots(family: .claude)
        XCTAssertEqual(session.provenance, .clientReportedValidated)
        let origin = AIHistoryMeasurementOrigin(session.provenance)
        XCTAssertEqual(origin.provenance, "client_reported_validated")
        XCTAssertEqual(origin.measuredBy, "client")
        XCTAssertTrue(origin.serviceStructuralValidation)
        XCTAssertFalse(origin.serviceMeasured)
        try AIWorkspaceHistory(socketPath: socket).unregister(id: id).get()
        XCTAssertTrue(FileManager.default.fileExists(atPath: project))
    }

    func testUntrustedClientIsRefusedExplicitly() throws {
        let (server, socket) = try startDaemon(history: .refuseAll)
        defer { server.stop() }
        guard case .failure(let e) = AIWorkspaceHistory(socketPath: socket).load() else { return XCTFail("must be refused") }
        XCTAssertEqual(state(e), "untrusted")
    }

    func testServiceNotRunningIsExplicit() {
        guard case .failure(let e) = AIWorkspaceHistory(socketPath: root + "/none.sock").load() else { return XCTFail() }
        XCTAssertEqual(state(e), "not_running")
    }

    /// M12: the totals through a real socket; an older service (protocol 7) gets no request it does not know.
    func testSummaryThroughTheServiceAndItsFailureStates() async throws {
        let (server, socket) = try startDaemon(history: TrustedSurfacePolicy(check: { _ in .refused("x") }, history: { _ in .trusted(.app) }))
        defer { server.stop() }
        let history = AIWorkspaceHistory(socketPath: socket)
        let scan = try await AIWorkspaceService.scan(env, families: [.claude], thresholdDays: 90, projects: []).get()
        XCTAssertTrue(try history.save(scan, scanID: "scan_a").get().saved)
        let s = try AIHistoryServiceSession.summary(socketPath: socket).get()
        let loaded = try history.load().get()
        XCTAssertEqual(s.snapshotCount, loaded.savedMeasurements)
        // Dates travel with whole milliseconds; the figures are the same.
        XCTAssertEqual(s.families.map(\.allocatedBytes), loaded.summary.families.map(\.allocatedBytes))
        XCTAssertEqual(s.families.map(\.snapshots), loaded.summary.families.map(\.snapshots))
        guard case .failure(let off) = AIHistoryServiceSession.summary(socketPath: root + "/none.sock") else { return XCTFail() }
        XCTAssertEqual(state(off), "not_running")
    }

    /// S-2220: without --confirm nothing is deleted, and the notice says how much would be, or that this is not known.
    func testResetNoticeNamesTheScope() async throws {
        let (server, socket) = try startDaemon(history: TrustedSurfacePolicy(check: { _ in .refused("x") }, history: { _ in .trusted(.app) }))
        defer { server.stop() }
        let history = AIWorkspaceHistory(socketPath: socket)
        let scan = try await AIWorkspaceService.scan(env, families: [.claude], thresholdDays: 90, projects: []).get()
        XCTAssertTrue(try history.save(scan, scanID: "scan_a").get().saved)
        let out = AIHistoryCLI.run(["storage", "ai", "history", "reset", "--socket", socket], .live())
        XCTAssertEqual(out.exitCode, .usage)
        for part in ["nothing was deleted", "delete 1 saved", "cannot be undone", "Chats, projects", "are not deleted"] {
            XCTAssertTrue(out.stderr.contains(part), out.stderr)
        }
        XCTAssertEqual(try history.load().get().savedMeasurements, 1)
        let unknown = AIHistoryCLI.run(["storage", "ai", "history", "reset", "--socket", root + "/none.sock"], .live())
        XCTAssertEqual(unknown.exitCode, .usage)
        XCTAssertTrue(unknown.stderr.contains("an unknown number of"), unknown.stderr)
    }

    /// A Loadvian 1.1 service (protocol 5): only `daemon.hello` is sent, then the client stops.
    func testOlderServiceIsIncompatibleAndReceivesNoHistoryRequest() throws {
        let path = root + "/v5.sock"
        let listener = try UnixSocket.listen(path: path)
        let methods = LockedBox<[String]>([])
        let thread = Thread {
            guard let fd = try? UnixSocket.accept(listener, timeoutMilliseconds: 5_000) else { return }
            defer { close(fd) }
            while case .success(let data) = FrameIO.readFrame(fd, limit: 1 << 20, idleTimeoutMilliseconds: 2_000,
                                                              frameTimeoutMilliseconds: 2_000) {
                let obj = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
                let id = obj["id"] as? String ?? ""
                methods.mutate { $0.append(obj["method"] as? String ?? "?") }
                let reply = #"{"v":5,"id":"\#(id)","ok":true,"result":{"protocolVersion":5,"minimumSupportedVersion":2,"maximumSupportedVersion":5,"daemonVersion":"1.1.0","namespaceKind":"default","instanceId":"ins_x","maxRequestFrameBytes":262144,"maxResponseFrameBytes":1048576}}"#
                guard let frame = try? FrameCodec.encode(Data(reply.utf8), limit: 1 << 20),
                      case .success = FrameIO.writeAll(fd, frame, timeoutMilliseconds: 2_000) else { return }
            }
        }
        thread.start()
        defer { close(listener) }
        guard case .failure(let e) = AIWorkspaceHistory(socketPath: path).load() else { return XCTFail() }
        XCTAssertEqual(state(e), "incompatible")
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(methods.value, ["daemon.hello"], "nothing but negotiation reaches an older service")
    }
}

final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var v: T
    init(_ v: T) { self.v = v }
    var value: T { lock.withLock { v } }
    func mutate(_ f: (inout T) -> Void) { lock.withLock { f(&v) } }
}
