import Foundation
import HostIntelKit
import IPCKit
import LeaseKit
@testable import SRMCLI
import SRMCore
@testable import StorageKit
import Synchronization
import XCTest

/// M21-E: reset of one simulator and removal of one runtime with a mocked Mac and service. No simulator is touched.
final class SimulatorMaintenanceTests: XCTestCase {
    static let udid = "5F1C0000-0000-4000-8000-00000000000A"
    static let other = "5F1C0000-0000-4000-8000-00000000000B"
    static let image = "AAAA0000-0000-4000-8000-000000000001"
    static let image2 = "AAAA0000-0000-4000-8000-000000000002"
    static let oldRuntime = "com.apple.CoreSimulator.SimRuntime.iOS-18-0"
    static let newRuntime = "com.apple.CoreSimulator.SimRuntime.iOS-27-2"

    /// Everything the mocked Mac shows, and what its commands do to it.
    struct Mac {
        var devices: [SimulatorDevice]
        var images: [RuntimeImage]?
        var partial = false
        var unreadable = false
        var xcode: Bool? = false
        var build: Bool? = false
        var free: UInt64 = 100
        var dryRun = MaintenanceCommandResult.succeeded("Would delete: " + SimulatorMaintenanceTests.image)
        var command = MaintenanceCommandResult.succeeded("")
        var commandRunning: Bool? = false
        var start: SimulatorBootSession?? = .some(nil)
        var reading: SimulatorMemoryReading? = SimulatorMemoryReading(systemBytes: 2_000, appBytes: 100, appProcessCount: 1, processCount: 3, secondsSinceBoot: 9, complete: true)
        /// Processor time that passes with every reading.
        var work: UInt64 = 0
        var effect: @Sendable (inout Mac) -> Void = { _ in }
        /// Runs with every reading.
        var measured: @Sendable (inout Mac) -> Void = { _ in }
        var calls: [String] = []
    }

    final class System: MaintenanceSystem, Sendable {
        let mac: Mutex<Mac>
        let clock: ManualClock
        init(_ m: Mac, _ c: ManualClock) {
            mac = Mutex(m)
            clock = c
        }

        func inventory() async -> SimulatorInventory? {
            mac.withLock { m in
                if m.unreadable { return nil }
                let ids = Set((m.images ?? []).map { [$0.runtimeIdentifier!, $0.build!] })
                return SimulatorInventory(runtimes: ids.map { SimulatorRuntime(identifier: $0[0], name: nil, platform: nil, version: nil, buildVersion: $0[1], availability: .available, isInternal: nil) },
                                          deviceTypes: [], devices: m.devices, issues: [], isPartial: m.partial, source: "t", collectedAt: clock.now())
            }
        }
        func images() async -> [RuntimeImage]? { mac.withLock { $0.images } }
        func activity() -> ActivityObservation {
            mac.withLock { ActivityObservation(observedAt: clock.now(), xcodeRunning: $0.xcode, xcodebuildRunning: $0.build, xctestRunning: $0.build, simulatorAppRunning: false, bootedDeviceCount: 0, source: "t") }
        }
        func now() -> MeasurementTimestamp { clock.now() }
        func freeBytes() -> UInt64? { mac.withLock { $0.free } }
        func erase(_ udid: String) async -> MaintenanceCommandResult { change("erase " + udid) }
        func removeRuntime(_ id: String, dryRun: Bool) async -> MaintenanceCommandResult {
            dryRun ? mac.withLock { $0.calls.append("trial " + id); return $0.dryRun } : change("remove " + id)
        }
        func shutDown(_ udid: String) async -> MaintenanceCommandResult { change("shutdown " + udid) }
        func start(_ udid: String) -> SimulatorBootSession?? { mac.withLock { $0.start } }
        func reading(_ udid: String, booted: Set<String>) -> SimulatorMemoryReading? {
            mac.withLock { m in
                m.reading?.cpuTimes?[ProcessIdentity(pid: 9, startMicroseconds: 5), default: 1] += m.work
                m.measured(&m)
                return m.reading
            }
        }
        func commandRunning(_ target: String) -> Bool? { mac.withLock { $0.commandRunning } }
        func pause() async { clock.advance(seconds: 2) }
        private func change(_ call: String) -> MaintenanceCommandResult {
            mac.withLock { m in
                m.calls.append(call)
                let e = m.effect
                e(&m)
                return m.command
            }
        }
        var changes: [String] { mac.withLock { $0.calls.filter { !$0.hasPrefix("trial") } } }
    }

    final class Service: MaintenanceCoordination, Sendable {
        struct State {
            var facts = CoordinationFacts(leased: false, managed: false, runningWorkloads: 0)
            var refusal: LeaseReasonCode?
            var beginRefusal: LeaseReasonCode?
            /// Answers before the list of simulators of the service is up to date.
            var early: [LeaseReasonCode] = []
            var log: [String] = []
            /// What the record on the disk said when the service was asked: an outcome, `none`, or nil without a record.
            var atBegin: String?
            var atFinish: String?
        }
        let state = Mutex(State())
        let records: MaintenanceJournal?
        /// Runs while the hold exists and before the command: what other programs may do in between.
        let onReserve: @Sendable () -> Void
        let onBegin: @Sendable () -> Void
        init(records: MaintenanceJournal? = nil, onReserve: @escaping @Sendable () -> Void = {}, onBegin: @escaping @Sendable () -> Void = {}) {
            (self.records, self.onReserve, self.onBegin) = (records, onReserve, onBegin)
        }
        private func recorded(_ id: String) -> String? { records?.load(id).map { $0.run.outcome?.rawValue ?? "none" } }

        func reserve(_ o: MaintenanceOperation, planID: String) async -> Result<CleanupReservation, CleanupReservationRefusal> {
            if let r = state.withLock({ $0.early.isEmpty ? $0.refusal : $0.early.removeFirst() }) { return .failure(.init(code: r)) }
            state.withLock { $0.log.append("reserve") }
            onReserve()
            return .success(CleanupReservation(id: "c1", kind: .simulator, target: o.target, planId: planID, operation: o.hold, state: .reserved, generation: "g", appInstanceId: "a", createdAt: Date(), expiresAt: nil))
        }
        func begin(_ r: CleanupReservation, identity: CleanupIdentityRecord?) async -> Result<CleanupReservation, CleanupReservationRefusal> {
            if let c = state.withLock({ $0.beginRefusal }) { return .failure(.init(code: c)) }
            state.withLock { ($0.atBegin) = recorded(r.id); $0.log.append("begin") }
            onBegin()
            return .success(r)
        }
        func finish(_ id: String, outcome: CleanupFinishOutcome, reason: String?) async -> CleanupReportAck {
            state.withLock { $0.atFinish = recorded(id); $0.log.append(outcome.rawValue) }
            return .acknowledged
        }
        func facts(udid: String?) async -> CoordinationFacts { state.withLock { $0.facts } }
        var log: [String] { state.withLock { $0.log } }
    }

    static func device(_ udid: String = udid, name: String = "Loadvian-M21-iPhone", state: DeviceState = .shutdown, runtime: String = newRuntime, size: Int64 = 5_000) -> SimulatorDevice {
        SimulatorDevice(udid: udid, name: name, state: state, availability: .available, runtimeIdentifier: runtime, deviceTypeIdentifier: "phone", lastUsedAt: nil, reportedDataSizeBytes: size)
    }

    static func runtime(_ id: String, _ identifier: String, _ build: String) -> RuntimeImage {
        RuntimeImage(imageID: id, runtimeIdentifier: identifier, version: nil, build: build, platformIdentifier: nil, state: "Ready", kind: nil, reportedBytes: .valid(8_000, unit: "bytes", source: "t"), deletable: true, mounted: false, lastUsedAt: nil)
    }

    let clock = ManualClock()
    let home = NSTemporaryDirectory() + "mnt-" + UUID().uuidString.prefix(8)
    var records: MaintenanceJournal { MaintenanceJournal(home: home) }

    override func tearDown() {
        chmod(records.folder.path, 0o700)
        try? FileManager.default.removeItem(atPath: home)
    }

    let reset = MaintenanceOperation.reset(udid: udid)
    let removal = MaintenanceOperation.removeRuntime(imageID: image)
    var mac = Mac(devices: [device(), device(other, name: "Mine", state: .shutdown)], images: [runtime(image, oldRuntime, "A"), runtime(image2, newRuntime, "B")])

    func service(_ system: System, _ holds: Service = Service(), gate: MaintenanceGate = .init(reset: true, runtimeRemoval: true, shutdown: false), required: Set<String> = []) -> SimulatorMaintenance {
        SimulatorMaintenance(system: system, coordination: holds, gate: gate, journal: records, requiredBuilds: required)
    }

    func run(_ s: SimulatorMaintenance, _ o: MaintenanceOperation, after: (() -> Void)? = nil) async throws -> MaintenanceOutcome {
        let plan = await s.plan(o)
        let book = SingleUseApprovals(clock: clock)
        let a = try XCTUnwrap(book.grant(plan), "\(plan.blockers) \(plan.runtimeBlockers)")
        after?()
        return await s.run(plan, approval: a, in: book)
    }

    // MARK: - Gates

    /// D-438. The open gates belong to the production service: an isolated one knows no lease of this Mac.
    func testTheReleaseGatesCountOnlyBesideTheProductionService() {
        XCTAssertTrue(CleanupReleaseGate.simulatorReset)
        XCTAssertTrue(CleanupReleaseGate.runtimeRemoval)
        let own = MaintenanceGate.current(service: CleanupServiceState(namespace: .default, executionAvailable: true))
        XCTAssertEqual(own, MaintenanceGate(reset: true, runtimeRemoval: true, shutdown: true))
        let isolated = MaintenanceGate.current(service: CleanupServiceState(namespace: .test, executionAvailable: true))
        XCTAssertFalse(isolated.reset)
        XCTAssertFalse(isolated.runtimeRemoval)
        XCTAssertTrue(CleanupReleaseGate.simulatorShutdown, "D-457")
        XCTAssertFalse(isolated.shutdown || MaintenanceGate.closed.shutdown || MaintenanceGate.closed.reset || MaintenanceGate.closed.runtimeRemoval)
        XCTAssertFalse(isolated.offersShutdown(name: "iPhone 17 Pro"))
        XCTAssertFalse(isolated.offersReset(name: "iPhone 17 Pro"))
    }

    func testAClosedGateStartsNothing() async throws {
        for o in [reset, removal] {
            let (system, holds) = (System(mac, clock), Service())
            let r = try await run(service(system, holds, gate: .init(reset: false, runtimeRemoval: false, shutdown: false)), o)
            XCTAssertEqual(r, .refused("not_released"))
            XCTAssertEqual(system.changes, [])
            XCTAssertEqual(holds.log, [])
        }
    }

    func testATrialReachesOnlyDisposableSimulators() async throws {
        let gate = MaintenanceGate(reset: false, runtimeRemoval: false, shutdown: false, trialPrefix: MaintenanceGate.trialName)
        let system = System(mac, clock)
        let mine = try await run(service(system, gate: gate), .reset(udid: Self.other))
        XCTAssertEqual(mine, .refused("not_released"))
        let runtime = try await run(service(system, gate: gate), removal)
        XCTAssertEqual(runtime, .refused("not_released"))
        XCTAssertEqual(system.changes, [])
        let own = try await run(service(system, gate: gate), reset)
        XCTAssertEqual(own, .done(freeBefore: 100, freeAfter: 100))
    }

    // MARK: - Shutdown (D-448)

    func testOnlyAnIdleSimulatorThatNobodyHoldsIsShutDown() async throws {
        let o = MaintenanceOperation.shutDown(udid: Self.udid)
        var open = MaintenanceGate(reset: false, runtimeRemoval: false, shutdown: false)
        open.shutdown = true
        mac.devices[0] = Self.device(state: .booted)
        mac.start = .some(SimulatorBootSession(processID: 9, startMicroseconds: 5))
        mac.effect = { m in
            m.devices[0] = Self.device()
            m.start = .some(nil)
        }
        func blockers(_ change: (inout Mac) -> Void = { _ in }, facts: CoordinationFacts? = nil) async -> [MaintenanceBlocker] {
            var m = mac
            change(&m)
            let holds = Service()
            if let facts { holds.state.withLock { $0.facts = facts } }
            return await service(System(m, clock), holds, gate: open).plan(o).blockers
        }
        var b = await blockers()
        XCTAssertEqual(b, [])
        b = await blockers({ $0.work = 200_000_000 })
        XCTAssertEqual(b, [.simulatorBusy], "10 % of a processor")
        // F-2: a process that worked and ended takes its time with it, and an unreadable time or a hole is not zero.
        let worker = ProcessIdentity(pid: 10, startMicroseconds: 6)
        b = await blockers({ $0.reading?.cpuTimes = [worker: 500]; $0.measured = { m in if m.reading?.cpuTimes?[worker] == 500 { m.reading?.cpuTimes?[worker] = 501 } else { m.reading?.cpuTimes?[worker] = nil } } })
        XCTAssertEqual(b, [.simulatorBusy], "ended in between")
        b = await blockers({ $0.measured = { $0.reading?.cpuTimes = nil } })
        XCTAssertEqual(b, [.simulatorBusy], "unreadable")
        b = await blockers({ $0.reading?.complete = false; $0.measured = { m in if m.reading?.appProcessCount == 1 { m.reading?.appProcessCount = 2 } else { m.reading?.complete = true } } })
        XCTAssertEqual(b, [.simulatorBusy], "a hole in the first reading only")
        b = await blockers({ $0.reading = nil })
        XCTAssertEqual(b, [.simulatorBusy], "not measured is not idle")
        b = await blockers({ $0.start = nil })
        XCTAssertEqual(b, [.notRunning])
        b = await blockers({ $0.devices[0] = Self.device() })
        XCTAssertEqual(b, [.notRunning])
        b = await blockers({ $0.build = true })
        XCTAssertEqual(b, [.buildRunning])
        b = await blockers(facts: CoordinationFacts(leased: true, managed: true, runningWorkloads: 1))
        XCTAssertEqual(b, [.buildRunning, .leased, .managed])
        b = await blockers(facts: CoordinationFacts(leased: nil, managed: nil, runningWorkloads: nil))
        XCTAssertEqual(b, [.serviceUnavailable])

        let closed = System(mac, clock)
        var r = try await run(service(closed, gate: MaintenanceGate(reset: true, runtimeRemoval: true, shutdown: false)), o)
        XCTAssertEqual(r, .refused("not_released"))
        XCTAssertEqual(closed.changes, [])

        // Restarted after the approval: another start, nothing happens.
        let restarted = System(mac, clock)
        r = try await run(service(restarted, gate: open), o) { restarted.mac.withLock { $0.start = .some(SimulatorBootSession(processID: 10, startMicroseconds: 6)) } }
        XCTAssertEqual(r, .refused("state_changed"))
        XCTAssertEqual(restarted.changes, [])

        // F-1: restarted after the last check, while the service looks again.
        let late = System(mac, clock)
        let waiting = Service(records: records, onBegin: { late.mac.withLock { $0.start = .some(SimulatorBootSession(processID: 10, startMicroseconds: 6)) } })
        r = try await run(service(late, waiting, gate: open), o)
        XCTAssertEqual(r, .refused("state_changed"))
        XCTAssertEqual(late.changes, [])
        XCTAssertEqual(waiting.log, ["reserve", "begin", "not_started"])
        XCTAssertEqual(records.load("c1")?.run.code, "state_changed")
        let unreadable = System(mac, clock)
        r = try await run(service(unreadable, Service(onBegin: { unreadable.mac.withLock { $0.start = nil } }), gate: open), o)
        XCTAssertEqual(r, .refused("state_changed"))
        XCTAssertEqual(unreadable.changes, [])

        let (system, holds) = (System(mac, clock), Service(records: records))
        r = try await run(service(system, holds, gate: open), o)
        XCTAssertEqual(r, .done(freeBefore: nil, freeAfter: nil))
        XCTAssertEqual(system.changes, ["shutdown " + Self.udid])
        XCTAssertEqual(holds.log, ["reserve", "begin", "completed"])
        XCTAssertEqual(records.load("c1")?.run.outcome, .deleted)

        // The command failed and the same start still runs.
        mac.effect = { _ in }
        mac.command = .failed("")
        r = try await run(service(System(mac, clock), gate: open), o)
        XCTAssertEqual(r, .notChanged("command_failed"))
        mac.command = .unknown("signaled")
        r = try await run(service(System(mac, clock), gate: open), o)
        XCTAssertEqual(r, .uncertain("still_running"))
    }

    func testTheShutdownCommandNamesOneSimulator() {
        XCTAssertEqual(MaintenanceCommand.shutDown(Self.udid)?.arguments, ["simctl", "shutdown", Self.udid])
        for bad in ["all", "booted", "", Self.udid.lowercased()] { XCTAssertNil(MaintenanceCommand.shutDown(bad), bad) }
    }

    // MARK: - Approval

    func testAnApprovalCountsOnceForOnePlanAndForAShortTime() async throws {
        let system = System(mac, clock)
        let s = service(system)
        let (plan, second) = (await s.plan(reset), await s.plan(.reset(udid: Self.other)))
        let book = SingleUseApprovals(clock: clock)
        let a = try XCTUnwrap(book.grant(plan))
        let wrong = await s.run(second, approval: a, in: book)
        XCTAssertEqual(wrong, .refused("approval_invalid"))
        let used = await s.run(plan, approval: a, in: book)
        XCTAssertEqual(used, .refused("approval_invalid"), "used up by the refused attempt")
        let late = try XCTUnwrap(book.grant(plan))
        clock.advance(seconds: SingleUseApprovals.seconds + 1)
        let r = await s.run(plan, approval: late, in: book)
        XCTAssertEqual(r, .refused("approval_invalid"))
        XCTAssertEqual(system.changes, [])
    }

    /// Review finding F-2: the 120 s run while the question is on the screen.
    func testACodeTypedTooLateStartsNothing() async {
        let gate = MaintenanceGate(reset: true, runtimeRemoval: true, shutdown: false)
        for (wait, code) in [(SingleUseApprovals.seconds + 1, nil), (SingleUseApprovals.seconds - 1, .success)] as [(Double, ExitCode?)] {
            let (system, holds) = (System(mac, clock), Service())
            let out = await MaintenanceCLI.run(["maintenance", "reset", Self.udid, "--execute", "--json"], .live(), system: system, coordination: holds, gate: gate, journal: records,
                                               approvals: SingleUseApprovals(clock: clock)) { _ in
                self.clock.advance(seconds: wait)
                return true
            }
            if let code {
                XCTAssertEqual(out.exitCode, code)
                XCTAssertEqual(system.changes, ["erase " + Self.udid])
            } else {
                XCTAssertTrue((out.stdout + out.stderr).contains("approval_invalid"), out.stdout + out.stderr)
                XCTAssertEqual(system.changes, [])
                XCTAssertEqual(holds.log, [])
            }
        }
    }

    /// N-1 (a): no is no. Also with everything open and a plan that is ready.
    func testADeclinedQuestionStartsNothing() async {
        let gate = MaintenanceGate(reset: true, runtimeRemoval: true, shutdown: false)
        for words in [["reset", Self.udid], ["remove-runtime", Self.image]] {
            let (system, holds) = (System(mac, clock), Service())
            let asked = Mutex(0)
            let out = await MaintenanceCLI.run(["maintenance"] + words + ["--execute", "--json"], .live(), system: system, coordination: holds, gate: gate, journal: records,
                                               approvals: SingleUseApprovals(clock: clock)) { _ in
                asked.withLock { $0 += 1 }
                return false
            }
            XCTAssertEqual(asked.withLock { $0 }, 1, "the plan was ready and the question was asked")
            XCTAssertNotEqual(out.exitCode, .success)
            XCTAssertEqual(system.changes, [])
            XCTAssertEqual(holds.log, [])
        }
    }

    /// The app's question: the same plan, gate and approval as the command.
    func testTheQuestionOfTheAppFollowsTheSameRules() async {
        func desk(_ system: System, _ holds: Service, _ open: Bool) -> ApprovalDesk {
            ApprovalDesk(maintenance: service(system, holds, gate: .init(reset: open, runtimeRemoval: open, shutdown: false)),
                         artifacts: ArtifactCleanup(guardian: ArtifactGuard(busy: { _ in nil }), coordination: ArtifactCleanupTests.Fake(), journal: ArtifactJournal(home: "/nonexistent"), gate: ArtifactGate(released: []), calm: { true }),
                         approvals: SingleUseApprovals(clock: clock))
        }
        for t in [ApprovalTarget.reset(udid: Self.udid), .removeRuntime(imageID: Self.image)] {
            let (system, holds) = (System(mac, clock), Service())
            let closed = await desk(system, holds, false).read(t)
            XCTAssertEqual(closed.blockers, ["not_released"])
            let d = desk(system, holds, true), r = await d.read(t)
            XCTAssertEqual(r.blockers, [])
            system.mac.withLock { $0.build = true }
            let refused = await d.run(r)
            guard case .refused = refused else { return XCTFail("\(refused)") }
            XCTAssertEqual(system.changes, [])
            let busy = await d.read(t)
            XCTAssertFalse(busy.canApprove)
            system.mac.withLock { $0.build = false }
            _ = await d.run(await d.read(t))
            XCTAssertEqual(system.changes.count, 1)
        }
    }

    func testAChangeAfterTheApprovalStopsBeforeTheCommand() async throws {
        let changes: [@Sendable (inout Mac) -> Void] = [
            { $0.devices[0].state = .booted }, { $0.devices[0].name = "Renamed" }, { $0.devices[0].runtimeIdentifier = Self.oldRuntime }, { $0.devices.removeFirst() },
            { $0.devices.append(Self.device("5F1C0000-0000-4000-8000-00000000000C")) }, { $0.partial = true }, { $0.unreadable = true }, { $0.build = true }, { $0.build = nil },
        ]
        for (n, change) in changes.enumerated() {
            let system = System(mac, clock)
            let holds = Service { system.mac.withLock { change(&$0) } }
            let r = try await run(service(system, holds), reset)
            XCTAssertEqual(r, .refused("state_changed"), "\(n)")
            XCTAssertEqual(system.changes, [], "\(n)")
            XCTAssertEqual(holds.log, ["reserve", "not_started"], "\(n): the hold is given back")
        }
    }

    // MARK: - Plan

    func testWhatSpeaksAgainstAReset() async {
        func blockers(_ change: (inout Mac) -> Void, facts: CoordinationFacts? = nil) async -> [MaintenanceBlocker] {
            var m = mac
            change(&m)
            let holds = Service()
            if let facts { holds.state.withLock { $0.facts = facts } }
            return await service(System(m, clock), holds).plan(reset).blockers
        }
        let free = await blockers { _ in }
        XCTAssertEqual(free, [])
        let cases: [(MaintenanceBlocker, (inout Mac) -> Void)] = [
            (.notShutDown, { $0.devices[0].state = .booted }), (.notShutDown, { $0.devices[0].state = .shuttingDown }), (.unavailable, { $0.devices[0].availability = .unavailable(reason: "x") }),
            (.notFound, { $0.devices.removeFirst() }), (.stateIncomplete, { $0.partial = true }), (.stateIncomplete, { $0.unreadable = true }), (.buildRunning, { $0.build = true }), (.activityUnknown, { $0.build = nil }),
        ]
        for (expected, change) in cases {
            let b = await blockers(change)
            XCTAssertEqual(b, [expected])
        }
        let leased = await blockers({ _ in }, facts: .init(leased: true, managed: true, runningWorkloads: 0))
        XCTAssertEqual(leased, [.leased, .managed])
        let silent = await blockers({ _ in }, facts: .init(leased: nil, managed: nil, runningWorkloads: nil))
        XCTAssertEqual(silent, [.serviceUnavailable])
    }

    func testWhatSpeaksAgainstRemovingARuntime() async {
        func plan(required: Set<String> = [], _ change: (inout Mac) -> Void) async -> MaintenancePlan {
            var m = mac
            change(&m)
            return await service(System(m, clock), required: required).plan(removal)
        }
        let ready = await plan { _ in }
        XCTAssertTrue(ready.isReady)
        XCTAssertEqual(ready.runtime, .init(imageID: Self.image, runtimeIdentifier: Self.oldRuntime, build: "A"))
        let cases: [(String, Set<String>, (inout Mac) -> Void)] = [
            ("a device uses it", [], { $0.devices[1].runtimeIdentifier = Self.oldRuntime }), ("another simulator runs", [], { $0.devices[1].state = .booted }),
            ("last of its platform", [], { $0.images = [Self.runtime(Self.image, Self.oldRuntime, "A")] }), ("needed by Loadvian", ["A"], { _ in }),
            ("Xcode is open", [], { $0.xcode = true }), ("a build", [], { $0.build = true }), ("incomplete", [], { $0.partial = true }), ("no image list", [], { $0.images = nil }),
            ("the trial names another image", [], { $0.dryRun = .succeeded(Self.image2) }), ("the trial names two", [], { $0.dryRun = .succeeded(Self.image + " " + Self.image2) }),
            ("the trial names none", [], { $0.dryRun = .succeeded("ok") }), ("the trial failed", [], { $0.dryRun = .failed(Self.image) }),
        ]
        for (name, required, change) in cases {
            let p = await plan(required: required, change)
            XCTAssertFalse(p.isReady, name)
            XCTAssertNil(SingleUseApprovals(clock: clock).grant(p), name)
        }
    }

    func testTheRuntimeOfTheVerifiedOptimizationStays() async {
        var m = mac
        m.images = [Self.runtime(Self.image, "com.apple.CoreSimulator.SimRuntime.iOS-26-5", "23F73"), Self.runtime(Self.image2, Self.newRuntime, "B")]
        let p = await SimulatorMaintenance(system: System(m, clock), coordination: Service(), gate: .init(reset: true, runtimeRemoval: true, shutdown: false), journal: records).plan(removal)
        XCTAssertEqual(p.runtimeBlockers, [.requiredByLoadvian])
    }

    // MARK: - Run

    func testAResetIsReadBack() async throws {
        mac.effect = { $0.devices[0].reportedDataSizeBytes = 100; $0.free = 5_000 }
        let (system, holds) = (System(mac, clock), Service())
        let r = try await run(service(system, holds), reset)
        XCTAssertEqual(r, .done(freeBefore: 100, freeAfter: 5_000))
        XCTAssertEqual(system.changes, ["erase " + Self.udid])
        XCTAssertEqual(holds.log, ["reserve", "begin", "completed"])
    }

    func testAResetThatCannotBeConfirmedKeepsTheHold() async throws {
        let cases: [(String, (inout Mac) -> Void)] = [
            ("command_failed", { $0.command = .failed("x") }), ("command_failed", { $0.command = .unknown("time") }), ("state_incomplete", { $0.effect = { $0.partial = true } }),
            ("other_simulator_missing", { $0.effect = { $0.devices.removeLast() } }), ("simulator_changed", { $0.effect = { $0.devices.removeFirst() } }),
            ("size_grew", { $0.effect = { $0.devices[0].reportedDataSizeBytes = 9_000 } }),
        ]
        for (reason, change) in cases {
            var m = mac
            change(&m)
            let holds = Service()
            let r = try await run(service(System(m, clock), holds), reset)
            XCTAssertEqual(r, .uncertain(reason))
            XCTAssertEqual(holds.log.last, "uncertain", reason)
        }
        mac.command = .notStarted
        let holds = Service()
        let r = try await run(service(System(mac, clock), holds), reset)
        XCTAssertEqual(r, .refused("command_not_started"))
        XCTAssertEqual(holds.log.last, "not_started")
    }

    func testTheServiceHasTheLastWord() async throws {
        for atBegin in [false, true] {
            let (system, holds) = (System(mac, clock), Service())
            holds.state.withLock { if atBegin { $0.beginRefusal = .deviceBusy } else { $0.refusal = .cleanupActiveWork } }
            let r = try await run(service(system, holds), reset)
            XCTAssertEqual(r, .refused((atBegin ? LeaseReasonCode.deviceBusy : .cleanupActiveWork).rawValue))
            XCTAssertEqual(system.changes, [])
        }
    }

    /// V-4008: the service reads its list only when it is asked. The first answer after a pause is not the last one.
    func testAnOldListOfTheServiceIsAskedAgainAndOthersAreNot() async throws {
        let (system, holds) = (System(mac, clock), Service())
        holds.state.withLock { $0.early = [.deviceNotObserved, .deviceStateConflict] }
        let r = try await run(service(system, holds), reset)
        guard case .done = r else { return XCTFail("\(r)") }
        XCTAssertEqual(holds.log, ["reserve", "begin", "completed"])
        // A state that stays wrong, and a refusal for another reason, end without a command.
        for (early, last) in [([], LeaseReasonCode.deviceStateConflict), ([.deviceBusy], .deviceBusy)] as [([LeaseReasonCode], LeaseReasonCode)] {
            let (system, holds) = (System(mac, clock), Service())
            holds.state.withLock { $0.early = early; $0.refusal = early.isEmpty ? last : nil }
            let r = try await run(service(system, holds), reset)
            XCTAssertEqual(r, .refused(last.rawValue))
            XCTAssertEqual(system.changes, [])
        }
    }

    func testARuntimeRemovalIsReadBack() async throws {
        mac.effect = { $0.images?.removeFirst(); $0.free = 9_000 }
        let system = System(mac, clock)
        let done = try await run(service(system), removal)
        XCTAssertEqual(done, .done(freeBefore: 100, freeAfter: 9_000))
        XCTAssertEqual(system.changes, ["remove " + Self.image])

        mac.effect = { _ in }
        let listed = try await run(service(System(mac, clock)), removal)
        XCTAssertEqual(listed, .uncertain("still_listed"))
        mac.command = .failed("no")
        let failed = try await run(service(System(mac, clock)), removal)
        XCTAssertEqual(failed, .notChanged("command_failed"))
        mac.command = .succeeded("")
        mac.effect = { $0.images = [] }
        let both = try await run(service(System(mac, clock)), removal)
        XCTAssertEqual(both, .uncertain("something_else_missing"))
    }

    func testRecoveryReadsAndNeverRepeats() async throws {
        let system = System(mac, clock)
        func reconcile(_ o: MaintenanceOperation) async throws -> (CleanupReconciler.Summary, [CleanupResolution]) {
            let c = CleanupExecutorTests.MockCoordination()
            c.stored = [CleanupReservation(id: "c1", kind: .simulator, target: o.target, planId: "p", operation: o.hold, state: .uncertain, generation: "g", appInstanceId: c.appInstanceID, createdAt: Date(), expiresAt: nil)]
            let (s, _) = await CleanupReconciler.run(system: CleanupExecutorTests.MockSystem(clock: clock), coordination: c, pending: [],
                                                     settlers: CleanupSettlers(maintenance: service(system, gate: .init(reset: false, runtimeRemoval: false, shutdown: false))))
            return (try XCTUnwrap(s), c.reconciled.map(\.1))
        }
        var (s, told) = try await reconcile(removal)
        XCTAssertEqual(told, [.notApplied])
        (s, told) = try await reconcile(reset)
        XCTAssertEqual(s.attention, ["c1": "simulator_operation_unknown"], "nobody can tell whether it was erased: the user decides")
        XCTAssertEqual(told, [])
        for state in ["Deleting", nil] {
            system.mac.withLock { $0.images?[0].state = state }
            (s, told) = try await reconcile(removal)
            XCTAssertEqual(s.attention, ["c1": "operation_running"])
        }
        system.mac.withLock { _ = $0.images?.removeFirst() }
        (s, told) = try await reconcile(removal)
        XCTAssertEqual(told, [.completed])
        // The command of a caller that died may still work.
        for (running, o) in [(true, removal), (nil, removal), (true, reset)] as [(Bool?, MaintenanceOperation)] {
            system.mac.withLock { $0.commandRunning = running }
            (s, told) = try await reconcile(o)
            XCTAssertEqual(s.attention, ["c1": "operation_running"])
            XCTAssertEqual(told, [])
        }
        system.mac.withLock { ($0.commandRunning, $0.images) = (false, nil) }
        (s, told) = try await reconcile(removal)
        XCTAssertEqual(s.attention, ["c1": "simulator_state_unknown"])
        XCTAssertEqual(system.changes, [])
    }

    /// V-4009: one image with one build, never one that is needed, and never beside the installed service.
    func testARuntimeTrialIsExactlyOneImage() async throws {
        let id = "5E0A055B-67F6-4E97-832E-2A9C7AA8C233"
        for bad in ["", id, id + ":", id + ":24B8117", id + ":23F73", "all:23A343", id + ":23A343:x", id + ":x"] { XCTAssertNil(MaintenanceGate.RuntimeTrial(bad), bad) }
        let trial = try XCTUnwrap(MaintenanceGate.RuntimeTrial(Self.image + ":23A343"))
        let gate = MaintenanceGate(reset: false, runtimeRemoval: false, shutdown: false, trialRuntime: trial)
        func permitted(_ image: String, _ build: String) async -> Bool {
            var m = mac
            m.images = [Self.runtime(image, Self.oldRuntime, build), Self.runtime(Self.image2, Self.newRuntime, "B")]
            return gate.permits(await service(System(m, clock)).plan(.removeRuntime(imageID: image)))
        }
        let right = await permitted(Self.image, "23A343"), build = await permitted(Self.image, "23A344"), other = await permitted(id, "23A343")
        XCTAssertEqual([right, build, other], [true, false, false])
        let resetToo = gate.permits(await service(System(mac, clock)).plan(reset))
        XCTAssertFalse(resetToo)
        XCTAssertNil(MaintenanceGate.current(service: .init(namespace: .default, executionAvailable: true), trialRuntime: trial).trialRuntime)
        XCTAssertNil(MaintenanceGate.current(service: nil, trialRuntime: trial).trialRuntime)

        for (words, code) in [([Self.image], ExitCode.usage), ([id, "--socket", "/tmp/x.sock"], .usage), ([Self.image, "--socket", "/tmp/x.sock"], .refused)] {
            let (system, holds) = (System(mac, clock), Service())
            let out = await MaintenanceCLI.run(["maintenance", "remove-runtime"] + words + ["--trial-runtime", Self.image + ":23A343", "--execute"], .live(), system: system, coordination: holds,
                                               standstill: { .failure(.running) }) { _ in XCTFail("asked"); return true }
            XCTAssertEqual(out.exitCode, code)
            XCTAssertEqual(system.changes, [])
            XCTAssertEqual(holds.log, [])
        }
    }

    // MARK: - Records (D-441)

    func testEveryEndIsWrittenBeforeTheHoldEnds() async throws {
        typealias Case = (MaintenanceOperation, MaintenanceCommandResult, @Sendable (inout Mac) -> Void, String, String?, String)
        let cases: [Case] = [
            (reset, .succeeded(""), { $0.free = 9_000 }, "reset", nil, "completed"),
            (reset, .failed("no"), { _ in }, "uncertain", "command_failed", "uncertain"),
            (reset, .notStarted, { _ in }, "refused", "command_not_started", "not_started"),
            (removal, .succeeded(""), { $0.images?.removeFirst() }, "removed", nil, "completed"),
            (removal, .failed("no"), { _ in }, "failed", "command_failed", "not_started"),
            (removal, .succeeded(""), { _ in }, "uncertain", "still_listed", "uncertain"),
        ]
        for (n, (operation, command, effect, result, code, told)) in cases.enumerated() {
            var m = mac
            (m.command, m.effect) = (command, effect)
            let holds = Service(records: records)
            _ = try await run(service(System(m, clock), holds), operation)
            let e = try XCTUnwrap(history().entries.first), record = try XCTUnwrap(records.load("c1"))
            XCTAssertEqual([e.result, e.code, e.kind], [result, code, operation.hold.rawValue], "\(n)")
            XCTAssertEqual(holds.log.last, told, "\(n)")
            XCTAssertEqual(holds.state.withLock { $0.atBegin }, "none", "\(n): recorded, without a result, before the command")
            XCTAssertEqual(holds.state.withLock { $0.atFinish }, record.run.outcome?.rawValue, "\(n): the result was on the disk when the service was told")
            XCTAssertEqual(e.observedFreeDelta, n == 0 ? 8_900 : n == 3 ? 0 : nil, "\(n)")
            XCTAssertNil(e.removal, "\(n): Loadvian counted nothing, so it claims nothing")
        }
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: records.folder.path + "/c1.json")[.posixPermissions] as? Int, 0o600)
    }

    func history() -> OperationHistory { OperationHistory.read(cleanup: FileCleanupJournal(homeDirectory: home), artifacts: ArtifactJournal(home: home), maintenance: records) }

    func testWithoutARecordNothingStarts() async throws {
        try FileManager.default.createDirectory(atPath: records.folder.path, withIntermediateDirectories: true)
        chmod(records.folder.path, 0o500)
        for o in [reset, removal] {
            let (system, holds) = (System(mac, clock), Service())
            let r = try await run(service(system, holds), o)
            XCTAssertEqual(r, .refused("journal_failed"))
            XCTAssertEqual(system.changes, [])
            XCTAssertEqual(holds.log, ["reserve", "not_started"])
        }
    }

    func testAnUnsavedResultKeepsTheHoldAndRecoveryWritesIt() async throws {
        let folder = records.folder.path
        for (operation, command) in [(reset, .succeeded("")), (removal, .succeeded("")), (reset, .notStarted)] as [(MaintenanceOperation, MaintenanceCommandResult)] {
            chmod(folder, 0o700)
            var m = mac
            m.command = command
            m.effect = { m in
                chmod(folder, 0o500)
                if operation != .reset(udid: Self.udid) { m.images?.removeFirst() }
            }
            let (system, holds) = (System(m, clock), Service())
            let r = try await run(service(system, holds), operation)
            XCTAssertEqual(r, .uncertain("journal_failed"))
            XCTAssertEqual(holds.log.last, "uncertain", "the hold stays")
            XCTAssertEqual(history().entries.first?.result, "no_result")
        }
        // The runtime is gone. While the record cannot be written, the operation stays open.
        var m = mac
        m.images?.removeFirst()
        let s = service(System(m, clock)), op = CleanupReservation(id: "c1", kind: .simulator, target: Self.image, planId: "p", operation: .deleteSimulatorRuntime, state: .uncertain,
                                                                   generation: "g", appInstanceId: "a", createdAt: Date(), expiresAt: nil)
        let stuck = await s.settle(op)
        XCTAssertEqual(stuck, .open("journal_failed"))
        chmod(folder, 0o700)
        let settled = await s.settle(op)
        XCTAssertEqual(settled, .settled(.completed, kept: nil))
        let run = try XCTUnwrap(records.load("c1")?.run)
        XCTAssertEqual(run.outcome, .deleted)
        XCTAssertEqual(run.code, "interrupted")
        XCTAssertNotNil(run.settledAt)
        XCTAssertNil(run.finishedAt, "nobody knows when it ended")
        XCTAssertNil(run.freeAfter)
        // A known result is not replaced.
        var back = mac
        back.images?[0].state = "Ready"
        _ = await service(System(back, clock)).settle(op)
        XCTAssertEqual(records.load("c1")?.run, run)
    }

    /// rc.1 left no record of these: its open operations settle as before.
    func testAnOperationWithoutARecordIsStillSettled() async {
        let op = CleanupReservation(id: "c9", kind: .simulator, target: Self.image, planId: "p", operation: .deleteSimulatorRuntime, state: .uncertain, generation: "g", appInstanceId: "a", createdAt: Date(), expiresAt: nil)
        let r = await service(System(mac, clock)).settle(op)
        XCTAssertEqual(r, .settled(.notApplied, kept: nil))
        XCTAssertEqual(history().entries, [])
    }

    func testVerifyComparesWithWhatXcodeLists() async throws {
        mac.effect = { $0.images?.removeFirst() }
        let system = System(mac, clock)
        _ = try await run(service(system), removal)
        let record = try XCTUnwrap(records.load("c1"))
        let gone = await OperationVerification.check(record, system)
        XCTAssertEqual(gone, .init(state: "not_listed", consistent: true))
        let back = await OperationVerification.check(record, System(mac, clock))
        XCTAssertEqual(back.consistent, false)
        system.mac.withLock { $0.unreadable = true }
        let unknown = await OperationVerification.check(record, system)
        XCTAssertEqual(unknown, .init(state: "unknown"))
        mac.effect = { _ in }
        _ = try await run(service(System(mac, clock)), reset)
        let erased = await OperationVerification.check(try XCTUnwrap(records.load("c1")), System(mac, clock))
        XCTAssertEqual(erased, .init(state: "listed"), "nobody can tell from outside")
    }

    func testTheCommandsNameOneExactTarget() {
        XCTAssertEqual(MaintenanceCommand.erase(Self.udid)?.arguments, ["simctl", "erase", Self.udid])
        XCTAssertEqual(MaintenanceCommand.removeRuntime(Self.image, dryRun: true)?.arguments, ["simctl", "runtime", "delete", Self.image, "--dry-run"])
        for bad in ["all", "", "--outdated", "booted", Self.udid + " x", Self.udid.lowercased()] { XCTAssertNil(MaintenanceCommand.erase(bad), bad) }
        for bad in ["all", "", "--unusable", "-d", "iOS-26-5"] { XCTAssertNil(MaintenanceCommand.removeRuntime(bad, dryRun: false), bad) }
    }
}
