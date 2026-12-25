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
/// The simulator must run iOS 26.5, or iOS 27.2 for V-2505 (M21), be booted and have a name that starts with "Loadvian V-" or
/// "Loadvian-M21-". `testB` ends its own process in the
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
        let version = found.runtimes.first { $0.identifier == d.runtimeIdentifier }?.version
        guard d.name.hasPrefix("Loadvian V-") && version == "26.5" || d.name.hasPrefix("Loadvian-M21-") && version == "27.2" else {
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

    private func service(_ runner: any CommandRunner = ProcessCommandRunner(), restartWait: Duration = .seconds(180)) -> SimulatorOptimizationService {
        let live = SimulatorOptimizationService.live(.live(), surface: .cli)
        let s = SimulatorOptimizationService(
            tool: SessionOptimizer(runner: runner, sessions: { u in
                SimulatorFootprintReader.roots(udid: u)?.map { SimulatorBootSession(processID: $0.pid, startMicroseconds: $0.startMicroseconds) }
            }, restartWait: restartWait),
            coordination: DaemonOptimizationCoordination(socketPath: base + "/run/" + SRMPaths.socketFileName, surface: .cli),
            journal: FileOptimizationJournal(directory: URL(fileURLWithPath: base + "/journal")),
            inventory: live.inventory, pressure: live.pressure, measure: live.measure)
        return s
    }

    private func show(_ s: String) { print("PHYSICAL \(ISO8601DateFormatter().string(from: Date())) \(s)") }

    private func settings() throws -> ServiceOverrides { try XCTUnwrap(SessionOptimizer.readStore(root: "/private/var/tmp", udid: udid)) }

    private func simctl(_ arguments: [String]) async throws {
        let r = try await ProcessCommandRunner().run(CommandSpec(executablePath: "/usr/bin/xcrun", arguments: ["simctl"] + arguments,
                                                                 label: "simctl " + arguments[0], timeout: .seconds(120), maxStdoutBytes: 4096))
        XCTAssertTrue(r.succeeded, arguments.joined(separator: " "))
    }

    /// Another app of the Mac may look at the simulator for a moment; Loadvian refuses meanwhile, so the test asks again.
    private static func whenFree<T: Sendable>(_ body: @Sendable () async -> Result<T, OptimizationRefusal>) async -> Result<T, OptimizationRefusal> {
        var r = await body()
        for _ in 0..<60 {
            guard case .failure(let e) = r, e.code == .deviceInUse || e.code == .activityUnknown else { break }
            try? await Task.sleep(for: .seconds(2))
            r = await body()
        }
        return r
    }

    /// The test takes the part of the user: it restarts the simulator while Loadvian waits.
    private func restore(_ s: SimulatorOptimizationService) async throws {
        let p = try await s.restorePreview(udid: udid).get()
        show(OptimizationCLI.Text.preview(p))
        async let result = Self.whenFree { await s.execute(p) }
        var waiting = try await s.status(udid: udid).get()
        for _ in 0..<60 where waiting.state != .inProgress {
            try await Task.sleep(for: .seconds(2))
            waiting = try await s.status(udid: udid).get()
        }
        // The hold is there before the last checks; a restart belongs after "waiting for your restart".
        try await Task.sleep(for: .seconds(8))
        waiting = try await s.status(udid: udid).get()
        XCTAssertEqual(waiting.state, .inProgress, "protected while it waits")
        XCTAssertEqual(try s.tool.session(udid: udid).get(), p.session, "Loadvian did not restart it")
        try await simctl(["shutdown", udid])
        try await simctl(["boot", udid])
        let r = try await result.get()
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
        let left = try await s.tool.observe(udid: udid, booted: true, services: Set(p.target)).get()
        show("still loaded: \(left.loaded.intersection(p.target).sorted())")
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
        st = try await Self.whenFree { [udid] in await s.recover(udid: udid) }.get()
        show(OptimizationCLI.Text.status(st))
        XCTAssertEqual(st.state, .partial)
        try await restore(s)
        XCTAssertEqual(try settings(), before)
    }

    /// V-2505 (M21): since D-284 the stop commands of a process that ended wait on, and the service refuses the recovery while
    /// they do (TD-4025). The way out for the user is a restart of the simulator. Run after `testB` and such a restart.
    func testHRecoveryAfterTheUserRestarted() async throws {
        let s = service()
        var st = try await s.status(udid: udid).get()
        XCTAssertEqual(st.state, .needsRecovery)
        st = try await Self.whenFree { [udid] in await s.recover(udid: udid) }.get()
        show("H recovered: " + OptimizationCLI.Text.status(st))
        XCTAssertEqual(st.state, .standard)
        let end = try await s.downgradeCheck().get()
        XCTAssertTrue(end.isSafe)
    }

    /// V-2505 (M21): optimizing 20 seconds after a start, while iOS still starts services. What stays, and does a second
    /// `apply` finish it?
    func testIRightAfterTheStart() async throws {
        let s = service()
        for round in 1...2 {
            try await simctl(["shutdown", udid])
            try await simctl(["boot", udid])
            try await Task.sleep(for: .seconds(20))
            var outcomes: [String] = []
            for _ in 1...3 {
                let p = try await s.preview(udid: udid, profile: .balanced).get()
                let r = try await Self.whenFree { await s.execute(p) }.get()
                let left = try await s.tool.observe(udid: udid, booted: true, services: Set(p.target)).get().loaded.intersection(p.target).sorted()
                outcomes.append(r.outcome.rawValue)
                show("I \(round) \(r.outcome.rawValue), still loaded: \(left)")
                if r.outcome == .verified { break }
                try await Task.sleep(for: .seconds(15))
            }
            XCTAssertEqual(outcomes.last, "verified")
            try await restore(s)
        }
    }

    /// V-2506: the mechanisms of M9-R3 and D-238 only. Another command restarts the simulator at each critical point.
    func testEOneStartOfTheSimulator() async throws {
        let before = try settings(), s = service()
        func restart() async throws {
            try await simctl(["shutdown", udid])
            try await simctl(["boot", udid])
            try await Task.sleep(for: .seconds(20))
        }
        // 1. After the approval: refused, nothing stopped, nothing held.
        let old = try await s.preview(udid: udid, profile: .balanced).get()
        try await restart()
        guard case .failure(let e) = await Self.whenFree({ await s.execute(old) }) else { return XCTFail("an old approval was used") }
        XCTAssertEqual(e.code, .planChanged)
        var st = try await s.status(udid: udid).get()
        XCTAssertEqual(st.state, .standard)
        show("1 restarted after the approval: \(e.code.rawValue), \(st.state.rawValue)")

        // 2. In the middle of stopping: uncertain and protected until the new start was read.
        struct Restarting: CommandRunner {
            let count = EndingRunner.Count(), inner = ProcessCommandRunner(), udid: String
            func run(_ spec: CommandSpec) async throws -> CommandResult {
                if spec.arguments.contains("bootout"), count.next() == 40 {
                    for verb in ["shutdown", "boot"] {
                        _ = try await inner.run(CommandSpec(executablePath: "/usr/bin/xcrun", arguments: ["simctl", verb, udid], label: verb,
                                                            timeout: .seconds(120), maxStdoutBytes: 4096))
                    }
                }
                return try await inner.run(spec)
            }
        }
        let cut = service(Restarting(udid: udid))
        let r = try await cut.execute(try await cut.preview(udid: udid, profile: .balanced).get()).get()
        show("2 " + OptimizationCLI.Text.report(r))
        XCTAssertEqual(r.outcome, .uncertain)
        XCTAssertTrue(r.recoveryRequired)
        let open = try await cut.downgradeCheck().get()
        XCTAssertEqual(open.unresolved, [udid])
        try await Task.sleep(for: .seconds(20))
        st = try await Self.whenFree { [udid] in await cut.recover(udid: udid) }.get()
        show("2 recovered: " + OptimizationCLI.Text.status(st))
        XCTAssertTrue([.partial, .standard].contains(st.state))
        if st.state == .partial { try await restore(cut) }

        // 3. The unchanged path, and a restore by the user's own restart.
        let ps = try await s.preview(udid: udid, profile: .balanced).get()
        let done = try await Self.whenFree { await s.execute(ps) }.get()
        show("3 " + OptimizationCLI.Text.report(done))
        XCTAssertEqual(done.outcome, .verified)
        try await restore(s)

        // 4. Only shut down: nothing is verified, so the protection stays until the next start was read.
        let short = service(restartWait: .seconds(20))
        let pshort = try await short.preview(udid: udid, profile: .balanced).get()
        _ = try await Self.whenFree { await short.execute(pshort) }.get()
        let approved = try await short.restorePreview(udid: udid).get()
        async let waiting = short.execute(approved)
        try await Task.sleep(for: .seconds(8))
        try await simctl(["shutdown", udid])
        let down = try await waiting.get()
        show("4 " + OptimizationCLI.Text.report(down))
        XCTAssertEqual(down.problem, .restartNotFinished)
        guard case .failure(let off) = await short.recover(udid: udid) else { return XCTFail("released without a verification") }
        XCTAssertEqual(off.code, .notRunning)
        try await simctl(["boot", udid])
        try await Task.sleep(for: .seconds(20))
        st = try await Self.whenFree { [udid] in await short.recover(udid: udid) }.get()
        show("4 recovered: " + OptimizationCLI.Text.status(st))
        XCTAssertEqual(st.state, .standard)
        let end = try await short.downgradeCheck().get()
        XCTAssertTrue(end.isSafe)
        XCTAssertEqual(try settings(), before)
    }

    /// V-2507 (D-284): a stop command is bound to the approved start. The simulator is restarted directly before the 40th
    /// stop command is created; that command and the later ones must not stop anything in the new start.
    func testFStopCommandsAreBoundToOneStart() async throws {
        let before = try settings()
        struct Restarting: CommandRunner {
            let count = EndingRunner.Count(), inner = ProcessCommandRunner(), udid: String
            func run(_ spec: CommandSpec) async throws -> CommandResult {
                if spec.arguments.contains("bootout"), count.next() == 40 {
                    for verb in ["shutdown", "boot"] {
                        _ = try await inner.run(CommandSpec(executablePath: "/usr/bin/xcrun", arguments: ["simctl", verb, udid], label: verb,
                                                            timeout: .seconds(120), maxStdoutBytes: 4096))
                    }
                }
                return try await inner.run(spec)
            }
        }
        func suspended() throws -> [SessionChild] {
            let now = try XCTUnwrap(try service().tool.session(udid: udid).get())
            return try XCTUnwrap(SessionProcesses.live.children(now.processID)).filter { $0.arguments.contains("bootout") }
        }
        let cut = service(Restarting(udid: udid))
        let plan = try await cut.preview(udid: udid, profile: .balanced).get()
        let r = try await cut.execute(plan).get()
        show("F1 " + OptimizationCLI.Text.report(r))
        XCTAssertEqual(r.outcome, .uncertain)
        XCTAssertNotEqual(try cut.tool.session(udid: udid).get(), plan.session, "the simulator runs in another start")
        try await Task.sleep(for: .seconds(25))
        // Nothing reached the new start: every service of the plan is loaded there, and no command waits in it.
        let seen = try await cut.tool.observe(udid: udid, booted: true, services: Set(plan.target)).get()
        show("F1 new start: \(seen.loaded.count) of \(plan.target.count) loaded, \(try suspended().count) suspended commands")
        XCTAssertEqual(seen.loaded, Set(plan.target).subtracting(plan.current))
        XCTAssertEqual(try suspended(), [])
        let st = try await Self.whenFree { [udid] in await cut.recover(udid: udid) }.get()
        show("F1 recovered: " + OptimizationCLI.Text.status(st))
        XCTAssertEqual(st.state, .standard)

        // The undisturbed path with bound commands, and the restore by the user's own restart.
        let s = service(), clock = ContinuousClock()
        // Another app may watch a simulator that was just started; Loadvian refuses meanwhile, so the preview waits for it.
        var free = await s.preview(udid: udid, profile: .balanced)
        for _ in 0..<60 {
            guard case .failure(let e) = free, e.code == .deviceInUse else { break }
            try await Task.sleep(for: .seconds(2))
            free = await s.preview(udid: udid, profile: .balanced)
        }
        let again = try free.get()
        var done: OptimizationReport?
        let took = try await clock.measure { done = try await s.execute(again).get() }
        show("F2 " + OptimizationCLI.Text.report(try XCTUnwrap(done)) + " in \(took)")
        XCTAssertEqual(done?.outcome, .verified)
        XCTAssertEqual(try suspended(), [])
        try await restore(s)
        let end = try await s.downgradeCheck().get()
        XCTAssertTrue(end.isSafe)
        XCTAssertEqual(try settings(), before)
    }

    /// V-2507 (D-284), the refused case itself: the simulator is restarted between the comparison of the start and the
    /// creation of the second stop command. The test proves that this command was created suspended under the NEW start,
    /// that it was never resumed and is gone afterwards, and that its service is still loaded. It is ended by Loadvian or
    /// by `simctl`, which Loadvian cancels first; whichever is faster.
    func testGACommandCreatedUnderAnotherStartIsEndedNotResumed() async throws {
        final class Log: @unchecked Sendable {
            private let lock = NSLock()
            private var _signals: [(child: SessionChild, signal: Int32, underApproved: Bool)] = []
            var approved: Int32 = 0
            private var _seen: [SessionChild] = []
            func saw(_ c: [SessionChild]) { lock.withLock { for x in c where !_seen.contains(x) { _seen.append(x) } } }
            var seen: [SessionChild] { lock.withLock { _seen } }
            func add(_ c: SessionChild, _ s: Int32, _ under: Bool) { lock.withLock { _signals.append((c, s, under)) } }
            var signals: [(child: SessionChild, signal: Int32, underApproved: Bool)] { lock.withLock { _signals } }
        }
        struct Restarting: CommandRunner {
            let count = EndingRunner.Count(), inner = ProcessCommandRunner(), udid: String
            func run(_ spec: CommandSpec) async throws -> CommandResult {
                if spec.arguments.contains("bootout"), count.next() == 2 {
                    // Not cancellable: the restart must be complete before the command is created.
                    let inner = inner, udid = udid
                    await Task.detached {
                        for verb in ["shutdown", "boot"] {
                            _ = try? await inner.run(CommandSpec(executablePath: "/usr/bin/xcrun", arguments: ["simctl", verb, udid], label: verb,
                                                                 timeout: .seconds(120), maxStdoutBytes: 4096))
                        }
                    }.value
                }
                return try await inner.run(spec)
            }
        }
        let s = service()
        let plan = try await s.preview(udid: udid, profile: .balanced).get()
        let services = Array(plan.target.sorted().prefix(2)), log = Log()
        log.approved = plan.session.processID
        let live = SessionProcesses.live
        let watched = SessionProcesses(children: live.children, signal: { child, signal in
            log.add(child, signal, live.children(log.approved)?.contains { $0.pid == child.pid } == true)
            return live.signal(child, signal)
        })
        let runner = Restarting(udid: udid)
        let tool = SessionOptimizer(runner: runner, sessions: { u in
            SimulatorFootprintReader.roots(udid: u)?.map { SimulatorBootSession(processID: $0.pid, startMicroseconds: $0.startMicroseconds) }
        }, processes: watched, bindWait: .seconds(30))
        // An observer of its own: what exists under any other start of this simulator with the arguments of the second command.
        let second = SessionOptimizer.stopArguments(services[1]), id = udid, approved = plan.session.processID
        let observer = Task.detached {
            while !Task.isCancelled {
                for root in SimulatorFootprintReader.roots(udid: id) ?? [] where root.pid != approved {
                    log.saw((live.children(root.pid) ?? []).filter { $0.arguments == second })
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        let result = await tool.stop(udid: udid, services: Set(services), in: plan.session)
        observer.cancel()
        let now = try XCTUnwrap(try tool.session(udid: udid).get())
        XCTAssertNotEqual(now, plan.session, "the simulator runs in another start")
        for e in log.signals {
            show("G signal \(e.signal == SIGCONT ? "resume" : "end") pid \(e.child.pid) \(e.child.arguments.joined(separator: " ")) under approved start: \(e.underApproved)")
        }
        show("G result \(result)")
        // The first command was resumed under the approved start; the second was created under the new start and ended there.
        XCTAssertEqual(log.signals.filter { $0.signal == SIGCONT }.map(\.child.arguments), [SessionOptimizer.stopArguments(services[0])])
        XCTAssertTrue(log.signals.filter { $0.signal == SIGCONT }.allSatisfy(\.underApproved))
        // The refused case happened: the second command existed, suspended, under the new start, and was never resumed.
        show("G seen under the new start: \(log.seen.map { "pid \($0.pid) stopped \($0.stopped)" })")
        XCTAssertFalse(log.seen.isEmpty, "the command was created under the new start")
        XCTAssertTrue(log.seen.allSatisfy(\.stopped), "and never ran there")
        XCTAssertTrue(log.signals.filter { $0.signal == SIGKILL }.allSatisfy { !$0.underApproved && $0.child.stopped && $0.child.arguments == second })
        XCTAssertEqual(result, .sessionChanged)
        try await Task.sleep(for: .seconds(25))
        let seen = try await tool.observe(udid: udid, booted: true, services: Set(services)).get()
        show("G new start: \(seen.loaded.sorted()) loaded")
        XCTAssertEqual(seen.loaded, Set(services), "nothing was stopped in the new start")
        XCTAssertEqual(try XCTUnwrap(live.children(now.processID)).filter { $0.arguments.contains("bootout") }, [])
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
