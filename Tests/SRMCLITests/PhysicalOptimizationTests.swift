import Darwin
import Foundation
import HostIntelKit
import IPCKit
@testable import ProviderKit
import SRMCore
import SRMDaemon
@testable import SRMCLI
import XCTest

/// V-2501: the real service, commands, host readings and an isolated daemon against one disposable simulator. Skipped
/// unless both variables are set, and refused for any simulator that was not created for this test.
///
///     LOADVIAN_PHYSICAL_UDID=<UDID> LOADVIAN_PHYSICAL_DIR=<absolute private folder> \
///         swift test --filter PhysicalOptimizationTests/testA…
///
/// The simulator must run iOS 26.5, be booted and have a name that starts with "Loadvian V-". `testB` ends its own process in the
/// middle of the change (the run fails by design); `testC` is the next process on the same folder.
final class PhysicalOptimizationTests: XCTestCase {
    /// Runs every command for real and ends this process before the n-th stop.
    private struct EndingRunner: CommandRunner {
        final class Count: @unchecked Sendable {
            private let lock = NSLock()
            private var n = 0
            func next() -> Int { lock.withLock { n += 1; return n } }
        }
        let inner = ProcessCommandRunner()
        let end: Int
        let count = Count()
        func run(_ spec: CommandSpec) async throws -> CommandResult {
            if spec.arguments.contains("bootout"), count.next() == end { kill(getpid(), SIGKILL) }
            return try await inner.run(spec)
        }
    }

    private var udid = "", base = ""
    private var server: DaemonServer?

    override func setUp() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let u = env["LOADVIAN_PHYSICAL_UDID"], let b = env["LOADVIAN_PHYSICAL_DIR"], b.hasPrefix("/") else {
            throw XCTSkip("needs an approved disposable simulator")
        }
        (udid, base) = (u, b)
        let found = try await CLIDependencies.live().inventory()
        let d = try XCTUnwrap(found.devices.first { $0.udid == u })
        guard d.name.hasPrefix("Loadvian V-"), found.runtimes.first(where: { $0.identifier == d.runtimeIdentifier })?.version == "26.5" else {
            throw XCTSkip("not a disposable test simulator")
        }
        let s = DaemonServer(
            configuration: DaemonConfiguration(stateDirectory: b + "/state", runtimeDirectory: b + "/run", namespaceKind: .test, fixture: nil),
            snapshots: SnapshotSources(observedDevices: {
                guard let inv = try? await CLIDependencies.live().inventory() else { return .success([]) }
                return .success(inv.devices.map { ObservedDevice(udid: $0.udid, name: $0.name, bootState: $0.state.rawValue, runtime: nil) })
            }),
            trustedSurface: TrustedSurfacePolicy(check: { _ in .refused("test") }, optimization: { _ in .trusted(.cli) }))
        try s.start()
        server = s
    }

    override func tearDown() { server?.stop() }

    private func service(_ runner: any CommandRunner = ProcessCommandRunner()) -> SimulatorOptimizationService {
        let live = SimulatorOptimizationService.live(.live(), surface: .cli)
        let trust = SimSlimTrust(directory: base + "/tools")
        return SimulatorOptimizationService(
            tool: SessionOptimizer(runner: runner, provider: SimSlimProvider(runner: runner, trust: trust), sessions: { u in
                SimulatorFootprintReader.roots(udid: u)?.map { SimulatorBootSession(processID: $0.pid, startMicroseconds: $0.startMicroseconds) }
            }),
            coordination: DaemonOptimizationCoordination(socketPath: base + "/run/" + SRMPaths.socketFileName, surface: .cli),
            journal: FileOptimizationJournal(directory: URL(fileURLWithPath: base + "/journal")),
            inventory: live.inventory, pressure: live.pressure, measure: live.measure)
    }

    private func show(_ s: String) { print("PHYSICAL \(ISO8601DateFormatter().string(from: Date())) \(s)") }

    private func settings() throws -> ServiceOverrides { try XCTUnwrap(SessionOptimizer.readStore(root: "/private/var/tmp", udid: udid)) }

    private func simctl(_ arguments: [String]) async throws {
        let r = try await ProcessCommandRunner().run(CommandSpec(executablePath: "/usr/bin/xcrun", arguments: ["simctl"] + arguments,
                                                                 label: "simctl " + arguments[0], timeout: .seconds(120), maxStdoutBytes: 4096))
        XCTAssertTrue(r.succeeded, arguments.joined(separator: " "))
    }

    private func restore(_ s: SimulatorOptimizationService) async throws {
        let p = try await s.restorePreview(udid: udid).get()
        show(OptimizationCLI.Text.preview(p))
        let r = try await s.execute(p).get()
        show(OptimizationCLI.Text.report(r))
        XCTAssertEqual(r.outcome, .verified)
        XCTAssertEqual(r.unrestoredServices, 0)
        XCTAssertFalse(r.recoveryRequired)
    }

    func testAOptimizeMeasureAndRestore() async throws {
        let s = service(), before = try settings()
        let p = try await s.preview(udid: udid, profile: .balanced).get()
        show(OptimizationCLI.Text.preview(p))
        let r = try await s.execute(p).get()
        show(OptimizationCLI.Text.report(r) + " before \(r.before?.systemBytes ?? []) after \(r.after?.systemBytes ?? [])")
        XCTAssertEqual(r.outcome, .verified)
        XCTAssertEqual(r.comparisonObstacles, [])
        XCTAssertGreaterThan(r.comparison?.differenceBytes ?? 0, Int64(r.comparison?.uncertaintyBytes ?? 0))
        var st = try await s.status(udid: udid).get()
        show(OptimizationCLI.Text.status(st))
        XCTAssertEqual(st.state, .optimized)
        // Ordinary use of system apps brings none of the services back.
        for app in ["com.apple.Preferences", "com.apple.MobileAddressBook", "com.apple.mobileslideshow", "com.apple.Maps", "com.apple.mobilesafari"] {
            try await simctl(["launch", udid, app])
            try await Task.sleep(for: .seconds(4))
        }
        st = try await s.status(udid: udid).get()
        XCTAssertEqual(st.state, .optimized, "after using apps")
        XCTAssertEqual(st.disabledServices, p.target.count)
        XCTAssertEqual(try settings(), before)
        try await restore(s)
        st = try await s.status(udid: udid).get()
        XCTAssertEqual(st.state, .standard)
        XCTAssertEqual(try settings(), before)
    }

    func testBEndsInTheMiddle() async throws {
        let s = service(EndingRunner(end: 40))
        _ = try await s.execute(try await s.preview(udid: udid, profile: .balanced).get())
        XCTFail("the process should have ended")
    }

    func testCTheNextProcessRecoversAndRestores() async throws {
        let s = service(), before = try settings()
        var st = try await s.status(udid: udid).get()
        show(OptimizationCLI.Text.status(st))
        XCTAssertEqual(st.state, .needsRecovery)
        guard case .failure(let e) = await s.preview(udid: udid, profile: .balanced) else { return XCTFail("not protected") }
        XCTAssertEqual(e.code, .recoveryNeeded)
        st = try await s.recover(udid: udid).get()
        show(OptimizationCLI.Text.status(st))
        XCTAssertEqual(st.state, .partial)
        try await restore(s)
        XCTAssertEqual(try settings(), before)
    }

    /// The simulator is restarted by something else while it is optimized: nothing is left, and nothing has to be done.
    func testDARestartFromOutsideEndsIt() async throws {
        let s = service(), before = try settings()
        let r = try await s.execute(try await s.preview(udid: udid, profile: .maximum).get()).get()
        show(OptimizationCLI.Text.report(r) + " before \(r.before?.systemBytes ?? []) after \(r.after?.systemBytes ?? [])")
        XCTAssertEqual(r.outcome, .verified)
        try await simctl(["shutdown", udid])
        try await simctl(["boot", udid])
        try await Task.sleep(for: .seconds(10))
        let st = try await s.status(udid: udid).get()
        show(OptimizationCLI.Text.status(st))
        XCTAssertEqual(st.state, .reverted)
        let check = try await s.downgradeCheck().get()
        XCTAssertTrue(check.isSafe)
        XCTAssertEqual(try settings(), before)
    }
}
