import Foundation
import XCTest
import IPCKit
import LeaseKit
import PolicyKit
import SRMCore
import StateStore
@testable import SRMDaemon

/// M4-B production activation, trusted approvals, enrollment and power operations against a real
/// default-namespace daemon (temporary directories, fixture inventory and process observation; no
/// real simulator is touched).
final class ProductionServerTests: XCTestCase {
    var dirs: DaemonDirs!
    var servers: [DaemonServer] = []
    let udid = "0F4E2A1C-1111-4222-8333-944455556666"
    let processes = FixtureProcessObserver()
    var inventory: LockedBox<[ObservedDevice]>!

    override func setUp() {
        dirs = DaemonDirs()
        inventory = LockedBox([ObservedDevice(udid: udid, name: "iPhone 17 Pro", bootState: "Shutdown", runtime: "iOS 26.5")])
    }

    override func tearDown() {
        for s in servers { s.stop() }
        servers = []
        dirs = nil
    }

    static let alwaysCLI = TrustedSurfacePolicy { _ in .trusted(.cli) }

    @discardableResult
    func start(trusted: TrustedSurfacePolicy, legacy: (@Sendable () -> String?)? = nil, optimize: Bool = true) throws -> DaemonServer {
        var timing = LeaseTiming.standard
        timing.reconcileIntervalMilliseconds = 0
        var cfg = DaemonConfiguration(stateDirectory: dirs.state, runtimeDirectory: dirs.runtime, namespaceKind: .default,
                                      timing: timing, tickIntervalMilliseconds: 20)
        cfg.legacyAuthorityCheck = legacy
        cfg.optimizeInDefaultNamespace = optimize
        let box = inventory!
        let sources = SnapshotSources(observedDevices: { .success(box.current) })
        let s = DaemonServer(configuration: cfg, snapshots: sources, processes: processes, trustedSurface: trusted)
        try s.start()
        servers.append(s)
        return s
    }

    func client() throws -> IPCClient { try IPCClient(socketPath: dirs.socket, timeoutMilliseconds: 5_000) }

    func openSession(_ c: IPCClient) throws {
        _ = try ok(c.call(.sessionOpen, SessionOpenParams(bindToConnection: true, expectedNamespaceKind: .default),
                          as: SessionOpenResult.self))
    }

    func decide(_ c: IPCClient, _ op: ApprovalOperation, target: String, scope: ApprovalScope = ApprovalScope(),
                surface: ApprovalSurface = .cli) throws -> Result<ApprovalResult, IPCErrorBody> {
        try c.call(.approvalDecide, ApprovalDecideParams(request: ApprovalRequestParams(
            requestId: UUID().uuidString, operation: op, target: target, scope: scope), decision: .approve, surface: surface),
                   as: ApprovalResult.self)
    }

    func waitForInventory(_ c: IPCClient) {
        XCTAssertTrue(waitUntil {
            guard case .success(let p) = try? c.call(.poolList, EmptyParams(), as: PoolListResult.self) else { return false }
            return p.observedUnmanaged.status == .fresh || p.devices.contains { $0.device.id == self.udid }
        })
    }

    /// Production is disabled by default; an agent session can ask for approval but never decide it.
    func testProductionDisabledByDefaultAndAgentsCannotDecide() throws {
        try start(trusted: .refuseAll)
        let c = try client()
        let status = try ok(c.call(.productionStatus, EmptyParams(), as: ProductionStatusResult.self))
        XCTAssertFalse(status.activation.enabled)
        XCTAssertFalse(status.bootedDeviceIdleAttribution)
        try openSession(c)
        XCTAssertEqual(errorCode(try c.call(.leaseAcquire, AcquireParams(requestId: "a", sequence: 1, pool: "p", project: "p"),
                                            as: LeaseGrantResult.self)), .productionNotActivated)
        XCTAssertEqual(errorCode(try c.call(.workloadSubmit, WorkloadSubmitParams(requestId: "w", category: .build, project: "p"),
                                            as: WorkloadSubmitResult.self)), .productionNotActivated)
        XCTAssertEqual(errorCode(try c.call(.devicePower, DevicePowerParams(requestId: "p1", deviceId: udid, action: .boot,
                                                                            phase: .authorize, approvalId: "apr_x"),
                                            as: DevicePowerResult.self)), .productionNotActivated)
        let pending = try ok(c.call(.approvalRequest, ApprovalRequestParams(
            requestId: "r1", operation: .activateProduction, target: "production",
            scope: ApprovalScope(scopes: [.simulators])), as: ApprovalResult.self)).approval
        XCTAssertEqual(pending.state, .pending)
        // Neither deciding the pending request nor creating-and-deciding is accepted from this peer.
        XCTAssertEqual(errorCode(try c.call(.approvalDecide, ApprovalDecideParams(approvalId: pending.id, decision: .approve,
                                                                                  surface: .app), as: ApprovalResult.self)),
                       .untrustedApprovalSurface)
        XCTAssertEqual(errorCode(try decide(c, .activateProduction, target: "production",
                                            scope: ApprovalScope(scopes: [.simulators]))), .untrustedApprovalSurface)
        XCTAssertFalse(try ok(c.call(.productionStatus, EmptyParams(), as: ProductionStatusResult.self)).activation.enabled)
        let list = try ok(c.call(.approvalList, ApprovalListParams(), as: ApprovalListResult.self))
        XCTAssertEqual(list.approvals.map(\.state), [.pending])
    }

    // MARK: - M9 simulator optimization holds (D-216)

    /// The simulator's own process: one start of it.
    private func start(_ pid: Int32) -> ObservedProcess {
        process(pid, "/x/RuntimeRoot/sbin/launchd_sim", ["launchd_sim", "/Users/x/Library/Developer/CoreSimulator/Devices/\(udid)/data/var/run/launchd_bootstrap.plist"])
    }

    private func reserveOptimization(_ c: IPCClient, surface: ApprovalSurface = .cli, client: String = "opt-1", session: Int32? = 500)
        throws -> Result<OptimizationHoldResult, IPCErrorBody> {
        try c.call(.optimizationReserve, OptimizationReserveParams(udid: udid, operation: .optimize, planId: "plan-1",
                                                                   clientInstanceId: client, ttlSeconds: 120, surface: surface,
                                                                   session: session.map { SimulatorBootSession(processID: $0, startMicroseconds: 1) }),
                   as: OptimizationHoldResult.self)
    }

    private func process(_ pid: Int32, _ exe: String, _ args: [String]) -> ObservedProcess {
        ObservedProcess(pid: pid, startMicroseconds: 1, arguments: args, executablePath: exe)
    }

    func testOptimizationHoldsComeOnlyFromLoadvianItself() throws {
        try start(trusted: .refuseAll)
        let c = try client()
        waitForInventory(c)
        XCTAssertEqual(errorCode(try reserveOptimization(c)), .untrustedApprovalSurface)
        XCTAssertEqual(errorCode(try c.call(.optimizationList, OptimizationListParams(surface: .cli), as: OptimizationListResult.self)),
                       .untrustedApprovalSurface)
        servers.removeLast().stop()
        try start(trusted: Self.alwaysCLI)
        let d = try client()
        waitForInventory(d)
        XCTAssertEqual(errorCode(try reserveOptimization(d, surface: .app)), .untrustedApprovalSurface, "claimed surface must match")
    }

    /// D-278: with the release gate closed, the default namespace grants no hold that could begin an optimization;
    /// reading (recovery) and restoring stay possible, and the service says so before anything is approved.
    func testClosedReleaseGateRefusesOptimizingInTheDefaultNamespace() throws {
        XCTAssertTrue(OptimizationReleaseGate.defaultNamespaceExecution, "open since D-285; closing or opening it is a recorded Product Owner decision")
        XCTAssertEqual(DaemonConfiguration(stateDirectory: dirs.state, runtimeDirectory: dirs.runtime, namespaceKind: .default)
            .optimizeInDefaultNamespace, OptimizationReleaseGate.defaultNamespaceExecution, "a service follows the gate unless a caller sets it")
        try start(trusted: Self.alwaysCLI, optimize: false)
        let c = try client()
        waitForInventory(c)
        processes.set([start(500)])
        let list = try ok(c.call(.optimizationList, OptimizationListParams(surface: .cli), as: OptimizationListResult.self))
        XCTAssertEqual(list.optimizeAvailable, false)
        XCTAssertEqual(errorCode(try reserveOptimization(c)), .optimizationNotReleased)
        XCTAssertTrue(try ok(c.call(.optimizationList, OptimizationListParams(surface: .cli), as: OptimizationListResult.self)).holds.isEmpty)
        // An untrusted caller learns nothing about the gate.
        servers.removeLast().stop()
        try start(trusted: .refuseAll, optimize: false)
        let u = try client()
        waitForInventory(u)
        XCTAssertEqual(errorCode(try reserveOptimization(u)), .untrustedApprovalSurface)
        servers.removeLast().stop()
        try start(trusted: Self.alwaysCLI, optimize: false)
        let d = try client()
        waitForInventory(d)
        func reserve(_ operation: SimulatorOptimizationOperation, session: Int32?) throws -> Result<OptimizationHoldResult, IPCErrorBody> {
            try d.call(.optimizationReserve, OptimizationReserveParams(
                udid: udid, operation: operation, planId: "plan-1", clientInstanceId: "opt-1", ttlSeconds: 120, surface: .cli,
                session: session.map { SimulatorBootSession(processID: $0, startMicroseconds: 1) }), as: OptimizationHoldResult.self)
        }
        func end(_ hold: OptimizationHold) throws {
            _ = try ok(d.call(.optimizationFinish, OptimizationFinishParams(holdId: hold.id, clientInstanceId: "opt-1", outcome: .notStarted,
                                                                            reason: nil, surface: .cli), as: OptimizationReleaseResult.self))
        }
        try end(try ok(reserve(.restore, session: 500)).hold)
        // A hold without a session can never begin: it only reads the simulator.
        try end(try ok(reserve(.optimize, session: nil)).hold)
        XCTAssertEqual(errorCode(try reserve(.optimize, session: 500)), .optimizationNotReleased)
    }

    /// Lease, running tests and other work exclude an optimization, and an optimization excludes a lease.
    func testOptimizationAndCoordinatedWorkExcludeEachOther() throws {
        try start(trusted: Self.alwaysCLI)
        let c = try client()
        waitForInventory(c)
        // Works without production activation: it is the user's own direct action.
        for args in [["xcodebuild", "test", "-destination", "id=\(udid)"], ["xcodebuild", "test", "-destination", "name=iPhone 17 Pro"]] {
            processes.set([start(500), process(4242, "/usr/bin/xcodebuild", args)])
            XCTAssertEqual(errorCode(try reserveOptimization(c)), .deviceBusy, "\(args)")
        }
        processes.set([start(500), process(4242, "/usr/bin/xcodebuild", ["xcodebuild", "test", "-destination", "platform=iOS Simulator,id=0F4E2A1C-1111-4222-8333-94445555FFFF"])])
        // H-04: a process that exists but cannot be read is unknown, not idle.
        processes.hideProcess(true)
        XCTAssertEqual(errorCode(try reserveOptimization(c)), .deviceBusy)
        processes.hideProcess(false)
        let hold = try ok(reserveOptimization(c)).hold
        processes.hideProcess(true)
        XCTAssertEqual(errorCode(try c.call(.optimizationBegin, OptimizationBeginParams(hold: hold, surface: .cli),
                                            as: OptimizationHoldResult.self)), .deviceBusy)
        processes.hideProcess(false)
        // Work that started after the reservation stops `begin`.
        processes.set([start(500), process(4243, "/usr/bin/xcodebuild", ["xcodebuild", "test", "-destination", "id=\(udid)"])])
        XCTAssertEqual(errorCode(try c.call(.optimizationBegin, OptimizationBeginParams(hold: hold, surface: .cli),
                                            as: OptimizationHoldResult.self)), .deviceBusy)
        processes.set([start(500)])
        _ = try ok(c.call(.optimizationBegin, OptimizationBeginParams(hold: hold, surface: .cli), as: OptimizationHoldResult.self))
        XCTAssertEqual(errorCode(try reserveOptimization(c, client: "opt-2")), .cleanupReservationConflict)

        _ = try ok(decide(c, .activateProduction, target: "production", scope: ApprovalScope(scopes: [.simulators])))
        XCTAssertEqual(errorCode(try decide(c, .enrollDevice, target: udid, scope: ApprovalScope(pool: "p"))), .deviceBusy)
        let finish = OptimizationFinishParams(holdId: hold.id, clientInstanceId: "opt-1", outcome: .completed, reason: nil, surface: .cli)
        XCTAssertTrue(try ok(c.call(.optimizationFinish, finish, as: OptimizationReleaseResult.self)).released)
        XCTAssertTrue(try ok(c.call(.optimizationFinish, finish, as: OptimizationReleaseResult.self)).released, "a repeated finish is answered")

        // A pool device is shut down while it is idle, so it has no `launchd_sim`.
        processes.set([])
        _ = try ok(decide(c, .enrollDevice, target: udid, scope: ApprovalScope(pool: "p")))
        try openSession(c)
        XCTAssertTrue(waitUntil {
            guard case .success(let p) = try? c.call(.poolList, EmptyParams(), as: PoolListResult.self) else { return false }
            return p.devices.first?.effectiveAvailability == .available
        })
        processes.set([start(500)])
        let held = try ok(reserveOptimization(c)).hold
        XCTAssertEqual(errorCode(try c.call(.leaseAcquire, AcquireParams(requestId: "a0", sequence: 1, deviceId: udid, project: "proj"),
                                            as: LeaseGrantResult.self)), .deviceBusy)
        _ = try ok(c.call(.optimizationFinish, OptimizationFinishParams(holdId: held.id, clientInstanceId: "opt-1", outcome: .notStarted,
                                                                        reason: nil, surface: .cli), as: OptimizationReleaseResult.self))
        processes.set([])
        // The optimization restarted the simulator: it needs new idle evidence before the next lease. The service
        // verifies an available device at most once per `verifyIntervalNanoseconds` (10 s), so the lease may be
        // refused for that long (TD-M12-03); the wait has to be longer than the interval.
        var sequence: Int64 = 1
        XCTAssertTrue(waitUntil(timeout: 15) {
            sequence += 1
            usleep(150_000) // stay below the connection rate limit
            let r = try? c.call(.leaseAcquire, AcquireParams(requestId: "a\(sequence)", sequence: sequence, deviceId: self.udid, project: "proj"),
                                as: LeaseGrantResult.self)
            if case .success = r { return true } else { return false }
        })
        XCTAssertEqual(errorCode(try reserveOptimization(c)), .deviceBusy, "an active lease always wins")
    }

    func testInterruptedOptimizationSurvivesARestartUntilReconciled() throws {
        try start(trusted: Self.alwaysCLI)
        var c = try client()
        waitForInventory(c)
        processes.set([start(500)])
        let hold = try ok(reserveOptimization(c)).hold
        _ = try ok(c.call(.optimizationBegin, OptimizationBeginParams(hold: hold, surface: .cli), as: OptimizationHoldResult.self))
        servers.removeLast().stop()
        try start(trusted: Self.alwaysCLI)
        c = try client()
        waitForInventory(c)
        let list = try ok(c.call(.optimizationList, OptimizationListParams(surface: .cli), as: OptimizationListResult.self))
        XCTAssertEqual(list.holds.map(\.state), [.uncertain])
        // The cleanup surface neither sees nor releases it.
        XCTAssertEqual(errorCode(try reserveOptimization(c, client: "opt-2")), .cleanupReservationConflict)
        func p(_ step: OptimizationReconcileStep, _ client: String = "opt-1") -> OptimizationReconcileParams {
            OptimizationReconcileParams(holdId: hold.id, udid: udid, clientInstanceId: client, step: step, surface: .cli)
        }
        processes.set([start(500), process(77, "/opt/homebrew/bin/simslim", ["simslim", "on", udid])])
        for step in [OptimizationReconcileStep.takeOver, .release] {
            XCTAssertEqual(errorCode(try c.call(.optimizationReconcile, p(step), as: OptimizationReleaseResult.self)), .deviceBusy,
                           "the tool may still be running")
        }
        processes.set([start(500)])
        XCTAssertEqual(errorCode(try c.call(.optimizationReconcile, p(.release, "opt-2"), as: OptimizationReleaseResult.self)),
                       .cleanupOwnerMismatch, "only the process that took it over may release it")
        let taken = try ok(c.call(.optimizationReconcile, p(.takeOver), as: OptimizationReleaseResult.self))
        XCTAssertFalse(taken.released)
        XCTAssertEqual(taken.hold?.state, .uncertain)
        XCTAssertEqual(errorCode(try reserveOptimization(c, client: "opt-2")), .cleanupReservationConflict, "taking over releases nothing")
        XCTAssertTrue(try ok(c.call(.optimizationReconcile, p(.release), as: OptimizationReleaseResult.self)).released)
        _ = try ok(reserveOptimization(c, client: "opt-2"))
    }

    /// D-235: the hold is for the approved start of the simulator, at `reserve` and again at `begin`.
    func testAHoldIsBoundToOneStartOfTheSimulator() throws {
        try start(trusted: Self.alwaysCLI)
        let c = try client()
        waitForInventory(c)
        func begin(_ h: OptimizationHold) throws -> Result<OptimizationHoldResult, IPCErrorBody> {
            try c.call(.optimizationBegin, OptimizationBeginParams(hold: h, surface: .cli), as: OptimizationHoldResult.self)
        }
        for other in [[], [start(501)]] {
            processes.set(other)
            XCTAssertEqual(errorCode(try reserveOptimization(c)), .deviceStateConflict)
        }
        // More than one, or one that names no simulator: unknown.
        for unknown in [[start(500), start(501)], [start(500), process(502, "/x/RuntimeRoot/sbin/launchd_sim", ["launchd_sim"])]] {
            processes.set(unknown)
            XCTAssertEqual(errorCode(try reserveOptimization(c)), .deviceBusy)
        }
        processes.set([start(500)])
        let hold = try ok(reserveOptimization(c)).hold
        XCTAssertEqual(hold.session, SimulatorBootSession(processID: 500, startMicroseconds: 1))
        // Restarted between the hold and `begin`; naming the new start does not help either.
        processes.set([start(501)])
        XCTAssertEqual(errorCode(try begin(hold)), .deviceStateConflict)
        var renamed = hold
        renamed.session = SimulatorBootSession(processID: 501, startMicroseconds: 1)
        XCTAssertEqual(errorCode(try begin(renamed)), .deviceStateConflict)
        processes.set([start(500)])
        XCTAssertEqual(try ok(begin(hold)).hold.state, .executing)
        _ = try ok(c.call(.optimizationFinish, OptimizationFinishParams(holdId: hold.id, clientInstanceId: "opt-1", outcome: .completed,
                                                                        reason: nil, surface: .cli), as: OptimizationReleaseResult.self))
        // A hold without an approved start is for reading only.
        let reading = try ok(reserveOptimization(c, session: nil)).hold
        XCTAssertEqual(errorCode(try begin(reading)), .deviceStateConflict)
    }

    /// H-04: which processes count as work on a simulator.
    func testAmbiguousSimulatorSelectorsCountAsWork() {
        let other = "0F4E2A1C-1111-4222-8333-94445555FFFF"
        func work(_ line: String, exe: String? = nil) -> Bool {
            let args = line.components(separatedBy: " ").map { $0.replacingOccurrences(of: "~", with: " ") }
            return DeviceEvidenceRules.optimizationHostWork(udid: udid, processes: [process(9, exe ?? "/x/" + args[0], args)], excludingPID: 1) > 0
        }
        for line in ["xcodebuild test", "xcodebuild test -destination name=iPhone~17", "xcodebuild test -destination id=OTHER",
                     "xcodebuild test -destination id=\(other) -destination name=iPhone",
                     "xcodebuild test-without-building -xctestrun a.xctestrun", "xcodebuild build -destination id=\(udid)",
                     "simctl boot booted", "simctl spawn booted log stream", "simctl shutdown all", "simctl boot iPhone~17",
                     "simctl --set testing boot iPhone", "xcrun simctl install booted a.app", "simctl boot \(udid.lowercased())",
                     "simslim on", "simslim off --all", "idb launch com.x", "appium", "node /x/bin/appium", "maestro test flow.yaml",
                     // An unrelated UUID is not a selector (M9-R2): app arguments, names, files, pairs, option values.
                     "simctl launch booted com.x \(other)", "simctl spawn booted log \(other)", "simctl rename iPhone~17 \(other)",
                     "simctl clone iPhone \(other)", "simctl install booted \(other)", "simctl openurl booted \(other)",
                     "simctl --set \(other) boot iPhone", "simctl getenv iPhone \(other)",
                     "simctl launch --stdout=\(other) booted com.x", "simctl launch -a \(other) booted com.x",
                     "simctl privacy booted grant photos \(other)", "simctl push booted \(other) a.json",
                     "simctl pair_activate \(other)", "simctl unpair \(other)", "simctl pair \(other) iPhone",
                     "simctl erase \(other) booted", "simctl delete \(other) unavailable", "simctl delete unavailable",
                     "simctl pbsync \(other) booted", "simctl pbsync host host", "simctl diagnose --udid=\(other)",
                     "simctl logverbose enable", "simctl runtime delete \(other)",
                     // Unknown commands and options.
                     "simctl teleport \(other)", "simctl boot --new \(other)", "simctl launch --new \(other) com.x",
                     "simctl --new boot \(other)", "simctl --set=x boot \(other)", "simctl boot", "simctl launch --console",
                     "simctl boot \(other)0", "simctl boot {\(other)}",
                     "xcrun --sdk iphonesimulator simctl boot booted", "xcrun -sdk iphonesimulator -v simctl launch booted com.x \(other)",
                     "simslim on --keep \(other)", "simslim on iPhone --profile \(other)", "simslim rename iPhone \(other)",
                     "simslim enable iPhone \(other)", "simslim erase \(other) iPhone", "simslim watch --json", "simslim on --new \(other)",
                     "simslim --set \(other) on iPhone",
                     "idb launch com.x --udid \(other)", "idb launch com.x \(other)", "idb --udid \(other) launch com.x",
                     "idb_companion --grpc-port 1 \(other)", "idb_companion --udid all", "maestro test \(other).yaml",
                     "maestro test --env ID=\(other) flow.yaml", "maestro test flow.yaml \(other)", "maestro --device \(other),booted test f",
                     "appium --default-capabilities \(other)", "detox test --device-name \(other)"] {
            XCTAssertTrue(work(line), line)
        }
        for line in ["xcodebuild build -scheme A", "xcodebuild test -destination platform=iOS~Simulator,id=\(other)",
                     "xcodebuild test -destination id=00008150-000A1B2C3D4E401C", "simctl list devices", "simctl boot \(other)",
                     "simslim profiles --json", "simslim on \(other)", "idb launch --udid \(other) com.x", "vim simctl.md",
                     "simctl --set testing boot \(other)", "simctl boot \(other) --arch=arm64", "simctl erase \(other) \(other)",
                     "simctl launch -w --console-pty --arch=arm64 --stdout=/x \(other) com.x booted all",
                     "simctl spawn -s -a arm64 \(other) /bin/x booted", "simctl rename \(other) booted", "simctl clone \(other) all",
                     "simctl pbcopy -v \(other)", "simctl pbsync -v host \(other)", "simctl create X type runtime", "simctl runtime list",
                     "simctl help boot", "simctl --version", "simctl", "xcrun --sdk iphonesimulator simctl boot \(other)",
                     "simslim on --preserve-boot-state --keep com.a,com.b \(other)", "simslim on \(other) --boot-timeout 15m",
                     "simslim rename \(other) booted", "simslim list --booted", "idb ui tap --udid \(other) 1 2",
                     "idb_companion --udid \(other) --grpc-port 1", "maestro --device \(other) test flow.yaml",
                     "maestro --udid=\(other) test flow.yaml"] {
            XCTAssertFalse(work(line), line)
        }
        XCTAssertFalse(work("Simulator", exe: "/Applications/Xcode.app/Contents/Developer/Applications/Simulator.app/Contents/MacOS/Simulator"))
    }

    /// H-04: one unreadable process makes the whole evidence unknown.
    func testUnreadableProcessesMakeTheEvidenceUnknown() {
        let p = process(1, "/x/a", ["a"])
        XCTAssertEqual(DarwinProcessObserver.evidence([1, 2]) { $0 == 1 ? .process(p) : .irrelevant }, [p])
        XCTAssertNil(DarwinProcessObserver.evidence([1, 2]) { $0 == 1 ? .process(p) : .unreadable })
        if case .process(let me) = DarwinProcessObserver.read(getpid(), uid: getuid()) { XCTAssertFalse(me.arguments.isEmpty) } else { XCTFail("self") }
        guard case .irrelevant = DarwinProcessObserver.read(1, uid: getuid()) else { return XCTFail("launchd is not ours") }
    }

    /// M5-C (C-2): a legacy `srmd` detected after start makes activation and activated-scope
    /// mutations fail closed; once it is gone, the same operations work again. Observation continues.
    func testLegacyAuthorityBlocksActivationAndActivatedMutations() throws {
        let legacy = LockedBox<String?>("legacy_lock_held")
        try start(trusted: Self.alwaysCLI, legacy: { legacy.current })
        let c = try client()
        waitForInventory(c)
        XCTAssertEqual(errorCode(try decide(c, .activateProduction, target: "production",
                                            scope: ApprovalScope(scopes: [.simulators]))), .legacyAuthorityRunning)
        XCTAssertFalse(try ok(c.call(.productionStatus, EmptyParams(), as: ProductionStatusResult.self)).activation.enabled)
        legacy.mutate { $0 = nil }
        _ = try ok(decide(c, .activateProduction, target: "production", scope: ApprovalScope(scopes: [.simulators])))
        legacy.mutate { $0 = "legacy_socket_listening" }
        XCTAssertEqual(errorCode(try decide(c, .enrollDevice, target: udid, scope: ApprovalScope(pool: "p"))),
                       .legacyAuthorityRunning)
        try openSession(c)
        XCTAssertEqual(errorCode(try c.call(.leaseAcquire, AcquireParams(requestId: "a", sequence: 1, pool: "p", project: "p"),
                                            as: LeaseGrantResult.self)), .legacyAuthorityRunning)
        // Observation is unaffected and deactivation (giving authority back) is still possible.
        _ = try ok(c.call(.poolList, EmptyParams(), as: PoolListResult.self))
        _ = try ok(decide(c, .deactivateProduction, target: "production"))
    }

    /// M5-C release gate: a legacy authority that appears *after* activation (with a lease already held)
    /// fails closed: renewals are refused (the lease runs out by its TTL), releasing it still works, the
    /// status reports the legacy authority, and nothing is terminated.
    func testLegacyAuthorityAppearingLaterFailsClosedForExistingLeases() throws {
        let legacy = LockedBox<String?>(nil)
        try start(trusted: Self.alwaysCLI, legacy: { legacy.current })
        let c = try client()
        waitForInventory(c)
        _ = try ok(decide(c, .activateProduction, target: "production", scope: ApprovalScope(scopes: [.simulators])))
        _ = try ok(decide(c, .enrollDevice, target: udid, scope: ApprovalScope(pool: "p")))
        try openSession(c)
        XCTAssertTrue(waitUntil {
            guard case .success(let p) = try? c.call(.poolList, EmptyParams(), as: PoolListResult.self) else { return false }
            return p.devices.first?.effectiveAvailability == .available
        })
        let grant = try ok(c.call(.leaseAcquire, AcquireParams(requestId: "a1", sequence: 1, pool: "p", project: "proj"),
                                  as: LeaseGrantResult.self))
        let lease = try XCTUnwrap(grant.lease), fence = try XCTUnwrap(grant.fence)
        XCTAssertNil(try ok(c.call(.productionStatus, EmptyParams(), as: ProductionStatusResult.self)).legacyAuthority)

        legacy.mutate { $0 = "legacy_lock_held" }
        let status = try ok(c.call(.productionStatus, EmptyParams(), as: ProductionStatusResult.self))
        XCTAssertEqual(status.legacyAuthority, "legacy_lock_held")
        XCTAssertTrue(status.activation.enabled, "activation is not silently changed; mutations are refused instead")
        XCTAssertEqual(errorCode(try c.call(.leaseRenew, LeaseFenceParams(requestId: "r1", sequence: 2, leaseId: lease.id,
                                                                          fence: fence), as: LeaseResult.self)),
                       .legacyAuthorityRunning)
        XCTAssertEqual(errorCode(try c.call(.leaseAcquire, AcquireParams(requestId: "a2", sequence: 3, pool: "p", project: "proj"),
                                            as: LeaseGrantResult.self)), .legacyAuthorityRunning)
        _ = try ok(c.call(.leaseRelease, LeaseFenceParams(requestId: "x1", sequence: 4, leaseId: lease.id, fence: fence),
                          as: LeaseResult.self))
        _ = try ok(decide(c, .deactivateProduction, target: "production"))
    }

    /// The user activates one scope, enrolls exactly one observed device (never inferred), and an
    /// agent can lease it only after idle evidence; activation survives a restart, approvals do not.
    func testUserActivationEnrollmentAndVerifiedLease() throws {
        try start(trusted: Self.alwaysCLI)
        let c = try client()
        waitForInventory(c)
        XCTAssertEqual(errorCode(try decide(c, .activateProduction, target: "production",
                                            scope: ApprovalScope(scopes: [.simulators]), surface: .app)),
                       .untrustedApprovalSurface, "the claimed surface must match the verified one")
        let activated = try ok(decide(c, .activateProduction, target: "production", scope: ApprovalScope(scopes: [.simulators])))
        XCTAssertEqual(activated.approval.state, .applied)
        XCTAssertEqual(activated.activation?.scopes, [.simulators])
        let unknown = "0F4E2A1C-1111-4222-8333-000000000000"
        XCTAssertEqual(errorCode(try decide(c, .enrollDevice, target: unknown, scope: ApprovalScope(pool: "p"))),
                       .deviceNotObserved)
        let enrolled = try ok(decide(c, .enrollDevice, target: udid, scope: ApprovalScope(pool: "p")))
        XCTAssertEqual(enrolled.device?.ownership, .userEnrolled)
        XCTAssertEqual(enrolled.device?.name, "iPhone 17 Pro", "name comes from the inventory, not the request")
        let pool = try ok(c.call(.poolList, EmptyParams(), as: PoolListResult.self))
        XCTAssertFalse(pool.observedUnmanaged.devices.contains { $0.udid == udid }, "managed devices are not listed as unmanaged")

        try openSession(c)
        XCTAssertEqual(errorCode(try c.call(.workloadSubmit, WorkloadSubmitParams(requestId: "w", category: .build, project: "p"),
                                            as: WorkloadSubmitResult.self)), .productionNotActivated,
                       "the workloads scope is separate")
        XCTAssertTrue(waitUntil {
            guard case .success(let p) = try? c.call(.poolList, EmptyParams(), as: PoolListResult.self) else { return false }
            return p.devices.first?.effectiveAvailability == .available
        }, "Shutdown + no referencing process → idle → available")
        let grant = try ok(c.call(.leaseAcquire, AcquireParams(requestId: "a1", sequence: 1, pool: "p", project: "proj"),
                                  as: LeaseGrantResult.self))
        XCTAssertEqual(grant.lease?.deviceId, udid)

        c.close()
        servers.removeLast().stop()
        try start(trusted: .refuseAll)
        let d = try client()
        let status = try ok(d.call(.productionStatus, EmptyParams(), as: ProductionStatusResult.self))
        XCTAssertTrue(status.activation.enabled, "activation is persisted")
        XCTAssertEqual(status.grantedApprovals + status.pendingApprovals, 0, "approvals never survive a restart")
    }

    /// Shutdown of an enrolled device needs a single-use user approval, the observed Booted state and
    /// no host process referencing the device (the device's own processes do not count).
    func testShutdownNeedsApprovalStateAndNoHostReferences() throws {
        inventory.mutate { $0 = [ObservedDevice(udid: udid, name: "iPhone 17 Pro", bootState: "Booted", runtime: "iOS 26.5")] }
        try start(trusted: Self.alwaysCLI)
        let c = try client()
        waitForInventory(c)
        _ = try ok(decide(c, .activateProduction, target: "production", scope: ApprovalScope(scopes: [.simulators])))
        _ = try ok(decide(c, .enrollDevice, target: udid, scope: ApprovalScope(pool: "p")))
        try openSession(c)
        func authorize(_ id: String, approval: String?) throws -> Result<DevicePowerResult, IPCErrorBody> {
            try c.call(.devicePower, DevicePowerParams(requestId: id, deviceId: udid, action: .shutdown, phase: .authorize,
                                                       approvalId: approval), as: DevicePowerResult.self)
        }
        XCTAssertEqual(errorCode(try authorize("p0", approval: nil)), .approvalNotGranted)
        let approval = try ok(decide(c, .shutdownDevice, target: udid)).approval
        XCTAssertEqual(approval.state, .granted)
        XCTAssertEqual(errorCode(try c.call(.devicePower, DevicePowerParams(
            requestId: "px", deviceId: udid, action: .boot, phase: .authorize, approvalId: approval.id), as: DevicePowerResult.self)),
                       .deviceStateConflict, "boot of a booted device is refused before the approval is checked")
        processes.set([
            ObservedProcess(pid: 9001, startMicroseconds: 1, arguments: [
                "/Library/Developer/CoreSimulator/Volumes/iOS_23F77/RuntimeRoot/sbin/launchd_sim",
                "/Users/x/Library/Developer/CoreSimulator/Devices/\(udid)/data/var/run/launchd_bootstrap.plist"]),
            ObservedProcess(pid: 9002, startMicroseconds: 1, arguments: [
                "/Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild", "test", "-destination", "id=\(udid)"]),
        ])
        XCTAssertEqual(errorCode(try authorize("p1", approval: approval.id)), .deviceBusy)
        processes.failScans(true)
        XCTAssertEqual(errorCode(try authorize("p2", approval: approval.id)), .deviceBusy, "unknown process state never authorizes")
        processes.failScans(false)
        processes.remove(pid: 9002)
        let ok1 = try ok(authorize("p3", approval: approval.id))
        XCTAssertTrue(ok1.authorized)
        XCTAssertFalse(try ok(authorize("p3", approval: approval.id)).authorized, "a replay never authorizes again")
        XCTAssertEqual(errorCode(try authorize("p4", approval: approval.id)), .deviceBusy, "power operation in flight")
        _ = try ok(c.call(.devicePower, DevicePowerParams(requestId: "r1", deviceId: udid, action: .shutdown, phase: .report,
                                                          succeeded: true), as: DevicePowerResult.self))
        XCTAssertEqual(errorCode(try authorize("p5", approval: approval.id)), .approvalNotGranted, "single use")
        let other = "0F4E2A1C-1111-4222-8333-000000000001"
        XCTAssertEqual(errorCode(try c.call(.devicePower, DevicePowerParams(
            requestId: "p6", deviceId: other, action: .shutdown, phase: .authorize, approvalId: approval.id),
                                            as: DevicePowerResult.self)), .deviceNotManaged)
    }
}

/// M4-B real execution ownership in the coordinator (test namespace, fixture processes, a temporary
/// project with a shared scheme; nothing is executed).
final class ExecutionCoordinatorTests: XCTestCase {
    var dirs: DaemonDirs!
    var clock: ManualClock!
    var authority: LeaseAuthority!
    var coordinator: WorkloadCoordinator!
    var approvals: ApprovalBook!
    let processes = FixtureProcessObserver()
    var project: String!
    let peer = PeerCredentials(uid: getuid(), gid: getgid(), pid: getpid(), pidStartMicroseconds: nil)
    var policy = PolicyConfiguration(heavyAdmissionCooldownMilliseconds: 0, constrainedExitHoldMilliseconds: 1_000,
                                     startupWarmupMilliseconds: 0)

    override func setUp() {
        dirs = DaemonDirs()
        clock = ManualClock()
    }

    override func tearDown() {
        authority?.close(recordStop: true)
        dirs = nil
    }

    func make() throws {
        try FileManager.default.createDirectory(atPath: dirs.state, withIntermediateDirectories: true)
        let schemes = dirs.state + "/App/App.xcodeproj/xcshareddata/xcschemes"
        try FileManager.default.createDirectory(atPath: schemes, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: schemes + "/App.xcscheme", contents: Data())
        project = try XCTUnwrap(ExecutionValidation.canonicalContainer(dirs.state + "/App/App.xcodeproj", kind: .project))
        guard case .ready(let store) = StateStore.open(path: dirs.database, namespaceKind: .test, now: clock.now().wallClock) else {
            throw LeaseFailure(.internalError)
        }
        let restart = try store.registerInstance(id: "ins_test", pid: getpid(), bootSession: nil, now: clock.now().wallClock)
        _ = try store.enrollFixture(Fixtures.pool(2).specs, now: clock.now().wallClock)
        authority = LeaseAuthority(store: store, recovery: nil, clock: clock, timing: .standard, namespaceKind: .test,
                                   probe: FixtureWorkloadProbe(), instanceId: "ins_test", restart: restart)
        approvals = ApprovalBook(clock: clock)
        coordinator = makeCoordinator()
    }

    func makeCoordinator() -> WorkloadCoordinator {
        WorkloadCoordinator(authority: authority, clock: clock, configuration: policy,
                            observe: { ObservationBox.signals() }, approvals: approvals, processes: processes,
                            inventory: { DeviceInventoryView(fresh: true, states: [:]) },
                            derivedDataRoot: dirs.state + "/derived-data")
    }

    func session() throws -> String {
        try authority.openSession(SessionOpenParams(label: "t", clientKind: "test", bindToConnection: false,
                                                    expectedNamespaceKind: .test), peer: peer).session.id
    }

    func authorizeProject(actions: [BuildAction] = [.build]) throws {
        let r = try approvals.beginDecision(ApprovalDecideParams(request: ApprovalRequestParams(
            requestId: "auth", operation: .authorizeProject, target: project,
            scope: ApprovalScope(schemes: ["App"], configurations: ["Debug"], actions: actions)), decision: .approve, surface: .cli))
        approvals.finish(r.id, state: .granted, surface: .cli)
    }

    func submit(_ s: String, request: String = UUID().uuidString) throws -> WorkloadSubmitResult {
        try coordinator.submit(sessionId: s, WorkloadSubmitParams(
            requestId: request, category: .build, project: "app",
            execution: ExecutionRequest(containerPath: project, containerKind: .project, scheme: "App", configuration: "Debug",
                                        action: .build, destination: .genericSimulator)))
    }

    func start(_ s: String, _ id: String, request: String = UUID().uuidString) throws -> WorkloadResult {
        try coordinator.start(sessionId: s, WorkloadMutationParams(requestId: request, workloadId: id))
    }

    /// The real launch as the daemon observes it: `xcrun` exec'd into `xcodebuild`, with the managed
    /// `-derivedDataPath`, and no readable environment (verified in the M4-B pilot).
    func primary(_ w: WorkloadRecord, pid: Int32 = 7001, parent: Int32? = nil) -> ObservedProcess {
        ObservedProcess(pid: pid, startMicroseconds: 42,
                        arguments: ["/Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild", "-project", project,
                                    "-scheme", "App", "-derivedDataPath", w.execution?.derivedDataPath ?? "", "build"],
                        executablePath: "/Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild", parentPid: parent)
    }

    /// An Xcode helper (like `ibtoold`) that inherited and exposes the SRM markers.
    func helper(_ w: WorkloadRecord, pid: Int32, parent: Int32) -> ObservedProcess {
        ObservedProcess(pid: pid, startMicroseconds: 50,
                        arguments: ["/Applications/Xcode.app/Contents/Developer/usr/bin/ibtoold", "--compile"],
                        markers: [ExecutionMarker.workloadId: w.id],
                        executablePath: "/Applications/Xcode.app/Contents/Developer/usr/bin/ibtoold", parentPid: parent)
    }

    func code(_ body: () throws -> Void) -> LeaseReasonCode? {
        do { try body(); return nil } catch let f as LeaseFailure { return f.code } catch { return .internalError }
    }

    func reservedBuilds() -> Int { coordinator.status().reserved[WorkloadCategory.build.rawValue] ?? 0 }

    /// No build without the user's project authorization; the request is validated and bound to a
    /// managed DerivedData directory of its build identity.
    func testExecutionNeedsProjectAuthorizationAndValidFields() throws {
        try make()
        let s = try session()
        XCTAssertEqual(code { _ = try self.submit(s) }, .projectNotAuthorized)
        try authorizeProject()
        XCTAssertEqual(code { _ = try self.coordinator.submit(sessionId: s, WorkloadSubmitParams(
            requestId: "bad", category: .build, project: "app",
            execution: ExecutionRequest(containerPath: self.project, containerKind: .project, scheme: "-showBuildSettings",
                                        configuration: "Debug", action: .build, destination: .genericSimulator))) },
                       .executionInvalid, "option-like scheme names never reach argv")
        XCTAssertEqual(code { _ = try self.coordinator.submit(sessionId: s, WorkloadSubmitParams(
            requestId: "noscheme", category: .build, project: "app",
            execution: ExecutionRequest(containerPath: self.project, containerKind: .project, scheme: "Other",
                                        configuration: "Debug", action: .build, destination: .genericSimulator))) },
                       .executionInvalid, "the scheme must exist as a scheme file")
        let r = try submit(s)
        XCTAssertEqual(r.status, .admitted)
        let e = try XCTUnwrap(r.workload?.execution)
        XCTAssertTrue(e.derivedDataPath.hasPrefix(dirs.state + "/derived-data/bid-"))
        XCTAssertEqual(r.workload?.buildIdentity, (e.derivedDataPath as NSString).lastPathComponent)
        // Two concurrent requests for the same build identity: the second is not admitted.
        let s2 = try session()
        XCTAssertNotEqual(try submit(s2).status, .admitted)
    }

    /// Start authorizes exactly one launch; replays and duplicates never authorize another.
    func testStartIsOneTimeAuthorization() throws {
        try make()
        try authorizeProject()
        let s = try session()
        let w = try XCTUnwrap(submit(s).workload)
        let first = try start(s, w.id, request: "start-1")
        XCTAssertEqual(first.launchAuthorized, true)
        XCTAssertEqual(first.workload.execution?.phase, .launching)
        let replay = try start(s, w.id, request: "start-1")
        XCTAssertTrue(replay.replayed)
        XCTAssertEqual(replay.launchAuthorized, false)
        XCTAssertEqual(code { _ = try self.start(s, w.id, request: "start-2") }, .workloadStateConflict)
    }

    /// Completion releases the reservation only once the attached process is observed gone.
    func testCompletionNeedsPositiveEvidenceTheProcessIsGone() throws {
        try make()
        try authorizeProject()
        let s = try session()
        let w = try XCTUnwrap(submit(s).workload)
        let started = try start(s, w.id).workload
        let wrong = ObservedProcess(pid: 7002, startMicroseconds: 1, arguments: ["/bin/sleep"], executablePath: "/bin/sleep")
        processes.add(wrong)
        XCTAssertEqual(code { _ = try self.coordinator.attach(sessionId: s, WorkloadAttachParams(
            requestId: "a0", workloadId: w.id, pid: 7002, pidStartMicroseconds: 1)) }, .executionProcessMismatch)
        processes.add(primary(started))
        let attached = try coordinator.attach(sessionId: s, WorkloadAttachParams(requestId: "a1", workloadId: w.id, pid: 7001,
                                                                                 pidStartMicroseconds: 42))
        XCTAssertEqual(attached.workload.execution?.phase, .running)
        XCTAssertEqual(code { _ = try self.coordinator.complete(sessionId: s, WorkloadMutationParams(
            requestId: "c1", workloadId: w.id, outcome: .succeeded, exitStatus: 0)) }, .executionStillRunning)
        XCTAssertEqual(code { _ = try self.coordinator.cancel(sessionId: s, WorkloadMutationParams(
            requestId: "x1", workloadId: w.id)) }, .executionStillRunning, "cancel never assumes the build stopped")
        XCTAssertEqual(reservedBuilds(), 1)
        processes.remove(pid: 7001)
        let done = try coordinator.complete(sessionId: s, WorkloadMutationParams(requestId: "c2", workloadId: w.id,
                                                                                 outcome: .succeeded, exitStatus: 0))
        XCTAssertEqual(done.workload.state, .completed)
        XCTAssertEqual(done.workload.execution?.exitStatus, 0)
        XCTAssertEqual(reservedBuilds(), 0)
    }

    /// A lost session (disconnected agent) or a passed run deadline never ends a running build: it is
    /// kept accounted as orphaned until the process is observed gone.
    func testSessionLossOrphansARunningBuildUntilItExits() throws {
        try make()
        try authorizeProject()
        let s = try session()
        let w = try XCTUnwrap(submit(s).workload)
        processes.add(primary(try start(s, w.id).workload))
        _ = try coordinator.attach(sessionId: s, WorkloadAttachParams(requestId: "a", workloadId: w.id, pid: 7001,
                                                                      pidStartMicroseconds: 42))
        _ = try authority.closeSession(sessionId: s)
        clock.advance(seconds: 1)
        coordinator.tick()
        var now = try coordinator.inspect(w.id)
        XCTAssertEqual(now.state, .running)
        XCTAssertEqual(now.execution?.phase, .orphaned)
        XCTAssertEqual(now.execution?.orphanReason, .sessionEnded)
        XCTAssertEqual(reservedBuilds(), 1, "still accounted")
        processes.failScans(true)
        clock.advance(seconds: 100_000)
        coordinator.tick()
        XCTAssertEqual(try coordinator.inspect(w.id).state, .running, "unknown evidence keeps it accounted")
        processes.failScans(false)
        processes.remove(pid: 7001)
        coordinator.tick()
        now = try coordinator.inspect(w.id)
        XCTAssertEqual(now.state, .ended)
        XCTAssertEqual(now.endReason, .processExited)
        XCTAssertEqual(reservedBuilds(), 0)
    }

    /// The authorization-to-launch race: a started build that is never attached is found by its marker
    /// (adopted), or released after the attach deadline only when a scan positively finds nothing.
    func testUnattachedLaunchIsAdoptedOrReleasedAfterTheDeadline() throws {
        try make()
        try authorizeProject()
        let s = try session()
        let w1 = try XCTUnwrap(submit(s).workload)
        _ = try start(s, w1.id)
        clock.advance(seconds: 30)
        coordinator.tick()
        XCTAssertEqual(try coordinator.inspect(w1.id).state, .running, "inside the attach deadline")
        processes.failScans(true)
        clock.advance(seconds: 61)
        coordinator.tick()
        XCTAssertEqual(try coordinator.inspect(w1.id).state, .running, "a failed scan is not evidence")
        processes.failScans(false)
        clock.advance(seconds: 6)
        coordinator.tick()
        let released = try coordinator.inspect(w1.id)
        XCTAssertEqual(released.state, .ended)
        XCTAssertEqual(released.endReason, .launchUnconfirmed)

        let w2 = try XCTUnwrap(submit(s).workload)
        let started = try start(s, w2.id).workload
        processes.add(primary(started, pid: 7005))
        clock.advance(seconds: 61)
        coordinator.tick()
        let adopted = try coordinator.inspect(w2.id)
        XCTAssertEqual(adopted.state, .running)
        XCTAssertEqual(adopted.execution?.pid, 7005)
        XCTAssertEqual(adopted.execution?.phase, .running)
    }

    /// After a daemon restart, a still-running SRM build of this namespace is recognized by its
    /// executable and managed DerivedData path (markers are not readable for xcodebuild) and kept
    /// accounted (no session) until it exits; builds of other state directories are ignored.
    func testRestartRecoversSurvivingBuilds() throws {
        try make()
        let exe = "/Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild"
        func build(_ pid: Int32, _ derived: String) -> ObservedProcess {
            ObservedProcess(pid: pid, startMicroseconds: 5,
                            arguments: [exe, "-project", project, "-scheme", "App", "-configuration", "Debug",
                                        "-destination", "generic/platform=iOS Simulator", "-derivedDataPath", derived, "build"],
                            executablePath: exe, parentPid: 1)
        }
        processes.set([build(8001, dirs.state + "/derived-data/bid-0123456789abcdef0123"),
                       build(8002, "/tmp/other-state/derived-data/bid-0123456789abcdef0123")])
        coordinator = makeCoordinator()
        let all = coordinator.list(state: nil, limit: 10).workloads
        XCTAssertEqual(all.count, 1, "only this namespace's managed DerivedData root")
        let w = try XCTUnwrap(all.first)
        XCTAssertEqual(w.state, .running)
        XCTAssertEqual(w.buildIdentity, "bid-0123456789abcdef0123")
        XCTAssertEqual(w.execution?.recovered, true)
        XCTAssertEqual(w.execution?.phase, .orphaned)
        XCTAssertEqual(w.execution?.pid, 8001)
        XCTAssertEqual(w.execution?.request.scheme, "App")
        XCTAssertEqual(reservedBuilds(), 1)
        coordinator.tick()
        XCTAssertEqual(try coordinator.inspect(w.id).state, .running)
        processes.remove(pid: 8001)
        coordinator.tick()
        XCTAssertEqual(try coordinator.inspect(w.id).endReason, .processExited)
        XCTAssertEqual(reservedBuilds(), 0)
    }

    // MARK: - M4-B pilot findings

    /// Finding 1: attach registers the actual build by verified identity (pid, start, executable,
    /// managed DerivedData argument, parent); an unreadable identity is "pending", never success.
    func testAttachVerifiesTheActualBuildProcess() throws {
        try make()
        try authorizeProject()
        let s = try session()
        let w = try start(s, try XCTUnwrap(submit(s).workload).id).workload
        func attach(_ pid: Int32, start: Int64 = 42, caller: Int32? = nil) throws -> WorkloadResult {
            try coordinator.attach(sessionId: s, WorkloadAttachParams(requestId: UUID().uuidString, workloadId: w.id,
                                                                      pid: pid, pidStartMicroseconds: start), callerPid: caller)
        }
        // Mid-exec: the process exists but its arguments are not readable yet.
        processes.add(ObservedProcess(pid: 7001, startMicroseconds: 42, arguments: [], executablePath: nil, parentPid: 600))
        XCTAssertEqual(code { _ = try attach(7001) }, .executionIdentityPending)
        XCTAssertNil(try coordinator.inspect(w.id).execution?.pid, "nothing is assumed registered")
        processes.remove(pid: 7001)
        // A helper carrying the inherited marker is not the build.
        processes.add(helper(w, pid: 7002, parent: 600))
        XCTAssertEqual(code { _ = try attach(7002, start: 50) }, .executionProcessMismatch)
        // The right build, but not the caller's child.
        processes.add(primary(w, pid: 7001, parent: 999))
        XCTAssertEqual(code { _ = try attach(7001, caller: 600) }, .executionProcessMismatch)
        XCTAssertEqual(code { _ = try attach(7001, start: 43, caller: 999) }, .executionProcessMismatch, "start identity")
        let ok = try attach(7001, caller: 999)
        XCTAssertEqual(ok.workload.execution?.pid, 7001)
        XCTAssertEqual(ok.workload.execution?.phase, .running)
    }

    /// Finding 2 (the pilot scenario): an `ibtoold` helper inherits the marker and outlives the build.
    /// It is tracked as a descendant, never adopted as the primary; it holds the reservation only for
    /// the bounded grace, is then reported as a detached helper and is never signalled.
    func testHelperDescendantNeverBecomesThePrimaryAndHoldsOnlyForTheGrace() throws {
        try make()
        try authorizeProject()
        let s = try session()
        let w = try start(s, try XCTUnwrap(submit(s).workload).id).workload
        // Unattached adoption ignores the helper and finds the real build by its arguments.
        processes.set([helper(w, pid: 7002, parent: 1)])
        clock.advance(seconds: 61)
        coordinator.tick()
        XCTAssertEqual(try coordinator.inspect(w.id).endReason, .launchUnconfirmed,
                       "a marker-carrying helper is not evidence of the build")

        let w2 = try start(s, try XCTUnwrap(submit(s).workload).id).workload
        processes.set([primary(w2, pid: 7101, parent: 600), helper(w2, pid: 7102, parent: 7101)])
        _ = try coordinator.attach(sessionId: s, WorkloadAttachParams(requestId: "a", workloadId: w2.id, pid: 7101,
                                                                      pidStartMicroseconds: 42), callerPid: 600)
        clock.advance(seconds: 6)
        coordinator.tick()
        XCTAssertEqual(try coordinator.inspect(w2.id).execution?.relatedProcessCount, 1)
        // The build exits; the helper is reparented to launchd and keeps living.
        processes.set([helper(w2, pid: 7102, parent: 1)])
        coordinator.tick()
        var now = try coordinator.inspect(w2.id)
        XCTAssertEqual(now.state, .running, "related activity still running: reservation kept")
        XCTAssertEqual(now.execution?.pid, 7101, "the helper never replaces the primary")
        XCTAssertEqual(code { _ = try self.coordinator.complete(sessionId: s, WorkloadMutationParams(
            requestId: "c1", workloadId: w2.id, outcome: .succeeded, exitStatus: 0)) }, .executionStillRunning)
        XCTAssertEqual(reservedBuilds(), 1)
        clock.advance(seconds: 31)
        let done = try coordinator.complete(sessionId: s, WorkloadMutationParams(requestId: "c2", workloadId: w2.id,
                                                                                 outcome: .succeeded, exitStatus: 0))
        XCTAssertEqual(done.workload.state, .completed)
        XCTAssertEqual(done.workload.execution?.detachedHelperCount, 1)
        XCTAssertEqual(done.workload.execution?.exitStatus, 0)
        XCTAssertEqual(reservedBuilds(), 0, "not retained indefinitely by the helper")
        now = done.workload
        XCTAssertNotNil(processes.inspect(pid: 7102), "the helper was not touched")

        // Without the helper, completion is immediate once the primary is gone.
        let w3 = try start(s, try XCTUnwrap(submit(s).workload).id).workload
        processes.set([primary(w3, pid: 7201)])
        _ = try coordinator.attach(sessionId: s, WorkloadAttachParams(requestId: "b", workloadId: w3.id, pid: 7201,
                                                                      pidStartMicroseconds: 42))
        processes.set([])
        XCTAssertEqual(try coordinator.complete(sessionId: s, WorkloadMutationParams(
            requestId: "c3", workloadId: w3.id, outcome: .failed, exitStatus: 65)).workload.state, .failed)
    }
}

/// Pure M4-B evidence and parsing rules.
final class ProductionRulesTests: XCTestCase {
    let udid = "0F4E2A1C-1111-4222-8333-944455556666"

    func testDeviceEvidenceRules() {
        let none: [ObservedProcess] = []
        let host = [ObservedProcess(pid: 1, startMicroseconds: 1, arguments: ["xcodebuild", "-destination", "id=\(udid)"])]
        func d(_ state: String?, fresh: Bool = true, _ p: [ObservedProcess]? = []) -> DeviceEvidence {
            DeviceEvidenceRules.decide(udid: udid, bootState: state, inventoryFresh: fresh, processes: p, trackedActivity: false)
        }
        XCTAssertEqual(d("Shutdown", none), .idle)
        XCTAssertEqual(d("Booted", none), .unknown, "booted idle attribution is disabled")
        XCTAssertEqual(d("Booting", none), .busy)
        XCTAssertEqual(d("Shutdown", host), .busy)
        XCTAssertEqual(d("Shutdown", nil), .unknown, "failed process scan")
        XCTAssertEqual(d(nil, none), .unknown, "device missing from inventory")
        XCTAssertEqual(d("Shutdown", fresh: false, none), .pending)
        XCTAssertEqual(DeviceEvidenceRules.decide(udid: udid, bootState: "Shutdown", inventoryFresh: true, processes: none,
                                                  trackedActivity: true), .busy)
        XCTAssertEqual(DeviceEvidence.unknown.observation, .unknown)
        XCTAssertEqual(DeviceEvidence.pending.observation, .busy)
    }

    func testProcArgs2KeepsOnlySRMMarkers() {
        var buf = [UInt8]()
        var argc = Int32(2)
        withUnsafeBytes(of: &argc) { buf += $0 }
        for s in ["/usr/bin/xcrun", "", "xcrun", "xcodebuild", "HOME=/Users/x", "SECRET_TOKEN=abc",
                  "SRM_WORKLOAD_ID=wkl_1", "SRM_DEVICE_UDID=\(udid)"] {
            buf += Array(s.utf8) + [0]
        }
        let parsed = ProcArgs2.parse(buf)
        XCTAssertEqual(parsed?.arguments, ["xcrun", "xcodebuild"])
        XCTAssertEqual(parsed?.markers, ["SRM_WORKLOAD_ID": "wkl_1", "SRM_DEVICE_UDID": udid], "no other environment is kept")
        XCTAssertEqual(parsed?.executablePath, "/usr/bin/xcrun")
    }

    func testDeviceOwnLaunchdSimIsNotAHostReference() {
        let udid = "10137D42-E435-4FE1-AA97-5BF5ED7775C5"
        // Observed in the simulator pilot: argv[0] is the bare name, the executable is in RuntimeRoot.
        let launchd = ObservedProcess(pid: 10, startMicroseconds: 1, arguments: [
            "launchd_sim", "/Users/u/Library/Developer/CoreSimulator/Devices/\(udid)/data/var/run/launchd_bootstrap.plist"],
            executablePath: "/Library/Developer/CoreSimulator/Volumes/iOS_23F77/Library/Developer/CoreSimulator/Profiles/"
                + "Runtimes/iOS 26.5.simruntime/Contents/Resources/RuntimeRoot/sbin/launchd_sim", parentPid: 1)
        let host = ObservedProcess(pid: 11, startMicroseconds: 1, arguments: ["xcrun", "simctl", "launch", udid, "x"],
                                   executablePath: "/usr/bin/xcrun", parentPid: 1)
        XCTAssertTrue(launchd.isInDevice(udid: udid))
        XCTAssertFalse(host.isInDevice(udid: udid))
        XCTAssertEqual(DeviceEvidenceRules.hostReferences(udid: udid, processes: [launchd, host], excludingPID: nil), 1)
    }

    func testExecutionIdentityRules() {
        let dd = "/s/derived-data/bid-1"
        func p(_ exe: String?, _ args: [String], pid: Int32 = 1, parent: Int32? = nil) -> ObservedProcess {
            ObservedProcess(pid: pid, startMicroseconds: 1, arguments: args, executablePath: exe, parentPid: parent)
        }
        XCTAssertTrue(ExecutionIdentity.isPrimary(p("/usr/bin/xcrun", ["/usr/bin/xcrun", "xcodebuild", "-derivedDataPath", dd]),
                                                  derivedDataPath: dd))
        XCTAssertTrue(ExecutionIdentity.isPrimary(p("/Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild",
                                                    ["xcodebuild", "-derivedDataPath", dd]), derivedDataPath: dd))
        XCTAssertFalse(ExecutionIdentity.isPrimary(p("/usr/bin/xcrun", ["xcrun", "-derivedDataPath", dd + "x"]), derivedDataPath: dd))
        XCTAssertFalse(ExecutionIdentity.isPrimary(p("/tmp/xcodebuild-fake", ["-derivedDataPath", dd]), derivedDataPath: dd))
        XCTAssertFalse(ExecutionIdentity.isPrimary(p(nil, ["xcodebuild", "-derivedDataPath", dd]), derivedDataPath: dd),
                       "unknown executable is never primary")
        let tree = [p("/a", [], pid: 10, parent: 1), p("/b", [], pid: 11, parent: 10), p("/c", [], pid: 12, parent: 11),
                    p("/d", [], pid: 13, parent: 1)]
        XCTAssertEqual(Set(ExecutionIdentity.descendants(of: 10, in: tree).map(\.pid)), [11, 12])
    }
}
