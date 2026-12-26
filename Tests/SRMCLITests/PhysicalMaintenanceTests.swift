import Foundation
import HostIntelKit
import IPCKit
import SRMCore
import SRMDaemon
@testable import SRMCLI
import SimulatorKit
import StorageKit
import XCTest

/// V-4008: the real `simctl erase` with an isolated service on one disposable simulator. Skipped unless both variables of
/// `PhysicalOptimizationTests` are set, and refused for any simulator whose name does not start with "Loadvian-M21-".
///
/// One thing is not real: this test is itself a test run, which a reset refuses. The refusal is checked first; then the reading of
/// running builds is replaced by "none". The typed code of the terminal is not part of this check either.
final class PhysicalMaintenanceTests: XCTestCase {
    private struct Quiet: MaintenanceSystem {
        let live: LiveMaintenanceSystem
        func inventory() async -> SimulatorInventory? { await live.inventory() }
        func images() async -> [RuntimeImage]? { await live.images() }
        func activity() -> ActivityObservation {
            var a = live.activity()
            (a.xcodeRunning, a.xcodebuildRunning, a.xctestRunning) = (false, false, false)
            return a
        }
        func now() -> MeasurementTimestamp { live.now() }
        func freeBytes() -> UInt64? { live.freeBytes() }
        func erase(_ udid: String) async -> MaintenanceCommandResult { await live.erase(udid) }
        func removeRuntime(_ imageID: String, dryRun: Bool) async -> MaintenanceCommandResult { .notStarted }
        func shutDown(_ udid: String) async -> MaintenanceCommandResult { .notStarted }
        func start(_ udid: String) -> SimulatorBootSession?? { nil }
        func reading(_ udid: String, booted: Set<String>) -> SimulatorMemoryReading? { nil }
        func commandRunning(_ target: String) -> Bool? { live.commandRunning(target) }
        func pause() async { await live.pause() }
    }

    private func simctl(_ arguments: [String]) async throws -> CommandResult {
        try await ProcessCommandRunner().run(CommandSpec(executablePath: "/usr/bin/xcrun", arguments: ["simctl"] + arguments, label: "simctl " + arguments[0],
                                                         timeout: .seconds(120), maxStdoutBytes: 65_536))
    }

    private func show(_ s: String) { print("PHYSICAL \(ISO8601DateFormatter().string(from: Date())) \(s)") }

    func testResetOfOneSimulator() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let udid = env["LOADVIAN_PHYSICAL_UDID"], let base = env["LOADVIAN_PHYSICAL_DIR"], base.hasPrefix("/") else { throw XCTSkip("needs an approved disposable simulator") }
        let deps = CLIDependencies.live()
        let start = try await deps.inventory()
        guard start.devices.first(where: { $0.udid == udid })?.name.hasPrefix(MaintenanceGate.trialName) == true else { throw XCTSkip("not a disposable test simulator") }
        let server = DaemonServer(
            configuration: DaemonConfiguration(stateDirectory: base + "/state", runtimeDirectory: base + "/run", namespaceKind: .test, fixture: nil),
            snapshots: SnapshotSources(observedDevices: {
                guard let inv = try? await CLIDependencies.live().inventory() else { return .success([]) }
                return .success(inv.devices.map { ObservedDevice(udid: $0.udid, name: $0.name, bootState: $0.state.rawValue, runtime: nil) })
            }),
            trustedSurface: TrustedSurfacePolicy(check: { _ in .refused("test") }, cleanup: { _ in .trusted(.cli) }))
        try server.start()
        defer { server.stop() }
        let live = LiveMaintenanceSystem(storage: try XCTUnwrap(deps.storage))
        let hold = DaemonCleanupCoordination(socketPath: base + "/run/" + SRMPaths.socketFileName, surface: .cli, appInstanceID: "cli-" + UUID().uuidString.lowercased())
        let gate = MaintenanceGate.current(service: await hold.service())
        XCTAssertEqual(gate.trialPrefix, MaintenanceGate.trialName)
        let real = SimulatorMaintenance(system: live, coordination: hold, gate: gate, journal: MaintenanceJournal(home: base)), s = SimulatorMaintenance(system: Quiet(live: live), coordination: hold, gate: gate, journal: MaintenanceJournal(home: base))

        // Something that only a reset removes.
        if start.devices.first(where: { $0.udid == udid })?.state != .booted { _ = try await simctl(["boot", udid]) }
        try await Task.sleep(for: .seconds(15))
        let marker = ["spawn", udid, "defaults", "read", "com.loadvian.m21.marker", "value"]
        _ = try await simctl(["spawn", udid, "defaults", "write", "com.loadvian.m21.marker", "value", "before"])
        let written = try await simctl(marker)
        XCTAssertTrue(String(decoding: written.stdout, as: UTF8.self).contains("before"))

        // Refusals: booted; a test runs.
        let booted = await s.plan(.reset(udid: udid))
        show("booted: \(booted.blockers.map(\.rawValue))")
        XCTAssertTrue(booted.blockers.contains(.notShutDown))
        XCTAssertNil(SingleUseApprovals().grant(booted))
        _ = try await simctl(["shutdown", udid])
        try await Task.sleep(for: .seconds(5))
        let testing = await real.plan(.reset(udid: udid))
        show("during a test run: \(testing.blockers.map(\.rawValue))")
        XCTAssertTrue(testing.blockers.contains(.buildRunning))

        // Another simulator of this Mac is only read: the gate does not permit it, whatever its state.
        for d in start.devices where !d.name.hasPrefix(MaintenanceGate.trialName) {
            let p = await s.plan(.reset(udid: d.udid))
            XCTAssertFalse(gate.permits(p), d.name)
        }

        let plan = await s.plan(.reset(udid: udid))
        show("plan: \(plan.blockers.map(\.rawValue)), Xcode reports \(plan.reportedBytes ?? 0) bytes")
        XCTAssertTrue(plan.isReady)
        let approvals = SingleUseApprovals(), approval = try XCTUnwrap(approvals.grant(plan))
        let result = await s.run(plan, approval: approval, in: approvals)
        guard case .done(let before, let after) = result else { return XCTFail("\(result)") }
        show("reset done, free space \(before ?? 0) -> \(after ?? 0)")
        let again = await s.run(plan, approval: approval, in: approvals)
        show("the same approval again: \(again)")
        guard case .refused = again else { return XCTFail("an approval was used twice") }

        let end = try await deps.inventory()
        XCTAssertEqual(end.devices.map(\.udid).sorted(), start.devices.map(\.udid).sorted())
        XCTAssertEqual(end.devices.first { $0.udid == udid }?.state, .shutdown)
        _ = try await simctl(["boot", udid])
        try await Task.sleep(for: .seconds(15))
        let gone = try await simctl(marker)
        XCTAssertFalse(gone.succeeded, "the marker survived the reset")
        show("marker after the reset: \(gone.succeeded ? "still there" : "gone")")
        _ = try await simctl(["shutdown", udid])
    }
}
