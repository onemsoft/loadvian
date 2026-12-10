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
    func start(trusted: TrustedSurfacePolicy) throws -> DaemonServer {
        var timing = LeaseTiming.standard
        timing.reconcileIntervalMilliseconds = 0
        let cfg = DaemonConfiguration(stateDirectory: dirs.state, runtimeDirectory: dirs.runtime, namespaceKind: .default,
                                      timing: timing, tickIntervalMilliseconds: 20)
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

    func marker(_ w: WorkloadRecord, pid: Int32 = 7001) -> ObservedProcess {
        ObservedProcess(pid: pid, startMicroseconds: 42, arguments: ["/usr/bin/xcrun", "xcodebuild"],
                        markers: [ExecutionMarker.workloadId: w.id, ExecutionMarker.namespaceId: w.execution?.namespaceId ?? "",
                                  ExecutionMarker.category: w.category.rawValue, ExecutionMarker.project: w.projectId])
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
        let wrong = ObservedProcess(pid: 7002, startMicroseconds: 1, arguments: ["/bin/sleep"], markers: [:])
        processes.add(wrong)
        XCTAssertEqual(code { _ = try self.coordinator.attach(sessionId: s, WorkloadAttachParams(
            requestId: "a0", workloadId: w.id, pid: 7002, pidStartMicroseconds: 1)) }, .executionProcessMismatch)
        processes.add(marker(started))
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
        processes.add(marker(try start(s, w.id).workload))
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
        processes.add(marker(started, pid: 7005))
        clock.advance(seconds: 61)
        coordinator.tick()
        let adopted = try coordinator.inspect(w2.id)
        XCTAssertEqual(adopted.state, .running)
        XCTAssertEqual(adopted.execution?.pid, 7005)
        XCTAssertEqual(adopted.execution?.phase, .running)
    }

    /// After a daemon restart, a still-running SRM build of this namespace is found by its markers and
    /// kept accounted (no session) until it exits; other namespaces' builds are ignored.
    func testRestartRecoversSurvivingBuilds() throws {
        try make()
        let namespace = try authority.read { try $0.authority().namespaceId }
        let survivor = LeaseIdentifiers.generate(prefix: WorkloadCoordinator.workloadPrefix)
        let foreign = LeaseIdentifiers.generate(prefix: WorkloadCoordinator.workloadPrefix)
        processes.set([
            ObservedProcess(pid: 8001, startMicroseconds: 5, arguments: ["xcodebuild"], markers: [
                ExecutionMarker.workloadId: survivor, ExecutionMarker.namespaceId: namespace,
                ExecutionMarker.category: "build", ExecutionMarker.project: "app"]),
            ObservedProcess(pid: 8002, startMicroseconds: 5, arguments: ["xcodebuild"], markers: [
                ExecutionMarker.workloadId: foreign, ExecutionMarker.namespaceId: "ns_other",
                ExecutionMarker.category: "build", ExecutionMarker.project: "app"]),
        ])
        coordinator = makeCoordinator()
        let w = try coordinator.inspect(survivor)
        XCTAssertEqual(w.state, .running)
        XCTAssertEqual(w.execution?.recovered, true)
        XCTAssertEqual(w.execution?.phase, .orphaned)
        XCTAssertEqual(reservedBuilds(), 1)
        XCTAssertEqual(code { _ = try self.coordinator.inspect(foreign) }, .workloadNotFound)
        coordinator.tick()
        XCTAssertEqual(try coordinator.inspect(survivor).state, .running)
        processes.remove(pid: 8001)
        coordinator.tick()
        XCTAssertEqual(try coordinator.inspect(survivor).endReason, .processExited)
        XCTAssertEqual(reservedBuilds(), 0)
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
    }
}
