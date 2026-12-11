import Foundation
import HostIntelKit
import IPCKit
import LeaseKit
import SRMCLI
import SRMCore
import SimulatorKit
import StorageKit

// M7-B limited cleanup execution. Two operations only (DerivedData project directory → Trash, unavailable
// simulator → `simctl delete`), behind a development gate that is compiled out of release builds and off
// by default in debug builds. Nothing here is reachable from the CLI or MCP.

/// Development feature gate. Release builds: always off (the flag is defined for debug builds only).
/// Debug builds: on only when the app was launched with `LOADVIAN_DEV_CLEANUP_EXECUTION=1`.
public enum CleanupFeatureGate {
    public static let environmentKey = "LOADVIAN_DEV_CLEANUP_EXECUTION"

    public static var compiledIn: Bool {
        #if LOADVIAN_CLEANUP_EXECUTION
        true
        #else
        false
        #endif
    }

    /// Development builds only, with the development variable, and **never in demo mode**: the demo
    /// environment shows a synthetic inventory and must not reach a real cleanup path through any flag.
    public static func isEnabled(environment: [String: String] = ProcessInfo.processInfo.environment, demo: Bool) -> Bool {
        compiledIn && !demo && environment[environmentKey] == "1"
    }
}

/// `xcrun simctl delete <UDID>`: one exact canonical UDID, argv only, never `unavailable`/`all`.
public enum SimctlDeleteCommand {
    public static func spec(udid: String) -> CommandSpec? {
        guard UUID(uuidString: udid)?.uuidString == udid else { return nil }
        return CommandSpec(executablePath: "/usr/bin/xcrun", arguments: ["simctl", "delete", udid],
                           label: "simctl.delete", timeout: .seconds(120), maxStdoutBytes: 16_384, maxStderrBytes: 16_384)
    }
}

public enum DeviceLookup: Sendable, Hashable {
    case found(state: String, availability: String, name: String, runtimeIdentifier: String)
    case absent
    case unknown
}

public enum CleanupCommandStatus: Sendable, Hashable {
    case succeeded
    case failed(String)
}

/// Host-side effects and observations, injected so tests use temporary directories and mocked commands.
public protocol CleanupSystem: Sendable {
    func observeDerivedData(_ directory: String) -> Result<CleanupIdentity, CleanupPathProblem>
    func moveToTrash(_ canonicalPath: String) -> CleanupCommandStatus
    func lookupSimulator(_ udid: String) async -> DeviceLookup
    func deleteSimulator(_ udid: String) async -> CleanupCommandStatus
    func availableBytes() -> UInt64?
    func activity(at: MeasurementTimestamp) -> ActivityObservation
    func pressure() -> MemoryPressureState
    func now() -> MeasurementTimestamp
}

public struct CoordinationFacts: Sendable, Hashable {
    public var leased: Bool?
    public var managed: Bool?
    public var runningWorkloads: Int?

    public init(leased: Bool?, managed: Bool?, runningWorkloads: Int?) {
        self.leased = leased
        self.managed = managed
        self.runningWorkloads = runningWorkloads
    }
}

/// The authoritative coordination service (loadviand), seen from the app.
public protocol CleanupCoordination: Sendable {
    /// Reservation id, or the refusal code (`nil` code = service unreachable).
    func reserve(_ kind: CleanupReservationKind, target: String, planID: String) async -> Result<String, CleanupReservationRefusal>
    func release(_ reservationID: String) async
    func facts(udid: String?) async -> CoordinationFacts
}

public struct CleanupReservationRefusal: Error, Sendable, Hashable {
    public var code: LeaseReasonCode?
    public init(code: LeaseReasonCode?) { self.code = code }
}

/// One approved item to execute.
public struct CleanupWorkItem: Sendable, Hashable {
    public var candidate: CleanupCandidate
    public var approval: CleanupApproval

    public init(candidate: CleanupCandidate, approval: CleanupApproval) {
        self.candidate = candidate
        self.approval = approval
    }
}

public struct CleanupExecutor: Sendable {
    public let system: any CleanupSystem
    public let coordination: any CleanupCoordination
    public let approvals: CleanupApprovalBook

    public init(system: any CleanupSystem, coordination: any CleanupCoordination, approvals: CleanupApprovalBook) {
        self.system = system
        self.coordination = coordination
        self.approvals = approvals
    }

    /// Runs items one at a time. Every item is revalidated immediately before its operation; a failure
    /// refuses that item only. Cancellation stops before the next item (an operation in progress finishes).
    public func run(_ items: [CleanupWorkItem], planID: String, pinned: Set<String>,
                    gateEnabled: Bool) async -> [CleanupItemResult] {
        var out: [CleanupItemResult] = []
        for item in items {
            let started = system.now().wallClock
            if !gateEnabled {
                out.append(result(item, .refused, errorCode: "feature_disabled", started: started))
                continue
            }
            if DemoStorageFixture.isSynthetic(item.approval.target) {
                out.append(result(item, .refused, errorCode: "demo_target", started: started))
                continue
            }
            if Task.isCancelled {
                out.append(result(item, .cancelled, started: started))
                continue
            }
            out.append(await runOne(item, planID: planID, pinned: pinned, started: started))
        }
        return out
    }

    private func runOne(_ item: CleanupWorkItem, planID: String, pinned: Set<String>, started: Date) async -> CleanupItemResult {
        let a = item.approval
        let kind: CleanupReservationKind
        let targetName: String
        switch a.target {
        case .derivedData(let d): (kind, targetName) = (.derivedData, d)
        case .simulator(let u): (kind, targetName) = (.simulator, u.uppercased())
        case .item: return result(item, .refused, errorCode: "not_executable", started: started)
        }
        guard a.operation == item.candidate.operation else {
            return result(item, .refused, errorCode: CleanupApprovalError.operationMismatch.rawValue, started: started)
        }
        let before = system.availableBytes()
        let reservation: String
        switch await coordination.reserve(kind, target: targetName, planID: planID) {
        case .success(let id): reservation = id
        case .failure(let r):
            return result(item, .refused, failures: [.noReservation], errorCode: r.code?.rawValue ?? "coordination_unreachable",
                          before: before, started: started)
        }
        // Everything below runs with the reservation held and releases it on every path.
        let outcome = await execute(item, planID: planID, pinned: pinned, targetName: targetName, before: before,
                                    started: started)
        await coordination.release(reservation)
        return outcome
    }

    private func execute(_ item: CleanupWorkItem, planID: String, pinned: Set<String>, targetName: String,
                         before: UInt64?, started: Date) async -> CleanupItemResult {
        let a = item.approval
        let now = system.now()
        var observation: CleanupObservation
        switch a.operation {
        case .trashDerivedData:
            let facts = await coordination.facts(udid: nil)
            observation = CleanupObservation(identity: system.observeDerivedData(targetName), leased: false, managed: false,
                                             runningWorkloads: facts.runningWorkloads, activity: system.activity(at: now),
                                             now: now, pressure: system.pressure(), pinned: false, reservationHeld: true)
        case .deleteUnavailableSimulator:
            let facts = await coordination.facts(udid: targetName)
            var identity: Result<CleanupIdentity, CleanupPathProblem>?
            var state: String?
            var availability: String?
            switch await system.lookupSimulator(targetName) {
            case .found(let s, let av, let name, let runtime):
                identity = .success(.simulator(udid: targetName, name: name, runtimeIdentifier: runtime))
                state = s
                availability = av
            case .absent: identity = .failure(.missing)
            case .unknown: identity = nil
            }
            observation = CleanupObservation(identity: identity, deviceState: state, deviceAvailability: availability,
                                             leased: facts.leased, managed: facts.managed, runningWorkloads: facts.runningWorkloads,
                                             activity: system.activity(at: now), now: now, pressure: system.pressure(),
                                             pinned: pinned.contains(targetName), reservationHeld: true)
        }
        let failures = CleanupPreflight.check(a, observation)
        if !failures.isEmpty {
            return result(item, .refused, failures: failures, before: before, started: started)
        }
        // Single use: a replayed, expired or mismatched approval is refused here.
        guard case .success(let identity)? = observation.identity else {
            return result(item, .refused, failures: [.targetMissing], before: before, started: started)
        }
        do throws(CleanupApprovalError) {
            _ = try approvals.consume(a.id, planID: planID, operation: a.operation, target: a.target, identity: identity,
                                      now: now.wallClock)
        } catch {
            return result(item, .refused, failures: [.approvalInvalid], errorCode: error.rawValue, before: before, started: started)
        }
        switch a.operation {
        case .trashDerivedData:
            guard case .directory(let path, _) = identity else {
                return result(item, .refused, failures: [.pathUnsafe], before: before, started: started)
            }
            switch system.moveToTrash(path) {
            case .failed(let code): return result(item, .failed, errorCode: code, before: before, started: started)
            case .succeeded:
                let gone: Bool
                if case .failure(.missing) = system.observeDerivedData(targetName) { gone = true } else { gone = false }
                return result(item, gone ? .movedToTrash : .uncertain, errorCode: gone ? nil : "still_present",
                              before: before, after: system.availableBytes(), started: started)
            }
        case .deleteUnavailableSimulator:
            switch await system.deleteSimulator(targetName) {
            case .failed(let code): return result(item, .failed, errorCode: code, before: before, started: started)
            case .succeeded:
                let outcome: CleanupOutcome
                switch await system.lookupSimulator(targetName) {
                case .absent: outcome = .deleted
                case .found: outcome = .failed
                case .unknown: outcome = .uncertain
                }
                return result(item, outcome, errorCode: outcome == .failed ? "still_listed" : nil, before: before,
                              after: system.availableBytes(), started: started)
            }
        }
    }

    private func result(_ item: CleanupWorkItem, _ outcome: CleanupOutcome, failures: [CleanupPreflightFailure] = [],
                        errorCode: String? = nil, before: UInt64? = nil, after: UInt64? = nil,
                        started: Date) -> CleanupItemResult {
        CleanupItemResult(approvalID: item.approval.id, operation: item.approval.operation, target: item.approval.target,
                          label: item.candidate.label, location: item.candidate.location, outcome: outcome,
                          failures: failures, errorCode: errorCode, estimatedBytes: item.candidate.reclaimableUpperBytes,
                          freeBytesBefore: before, freeBytesAfter: after, startedAt: started, finishedAt: system.now().wallClock)
    }
}

// MARK: - Live adapters

/// Real host adapter. Reads metadata, moves one directory to the Trash, runs one `simctl delete`.
public struct LiveCleanupSystem: CleanupSystem {
    let resolver = StorageRootResolver()
    let runner: any CommandRunner
    let clock: any SRMClock = SystemClock()

    public init(runner: any CommandRunner = ProcessCommandRunner()) { self.runner = runner }

    public func observeDerivedData(_ directory: String) -> Result<CleanupIdentity, CleanupPathProblem> {
        DerivedDataPathGuard.observe(directory, resolver: resolver)
    }

    public func moveToTrash(_ canonicalPath: String) -> CleanupCommandStatus {
        do {
            try FileManager.default.trashItem(at: URL(fileURLWithPath: canonicalPath, isDirectory: true), resultingItemURL: nil)
            return .succeeded
        } catch let e as NSError {
            return .failed("trash_error_\(e.code)")
        }
    }

    public func lookupSimulator(_ udid: String) async -> DeviceLookup {
        let discovery = SimulatorDiscovery(runner: runner, clock: clock)
        guard let inv = try? await discovery.inventory(), !inv.isPartial else { return .unknown }
        guard let d = inv.devices.first(where: { $0.udid.uppercased() == udid.uppercased() }) else { return .absent }
        return .found(state: d.state.rawValue, availability: d.availability.statusString, name: d.name,
                      runtimeIdentifier: d.runtimeIdentifier)
    }

    public func deleteSimulator(_ udid: String) async -> CleanupCommandStatus {
        guard let spec = SimctlDeleteCommand.spec(udid: udid) else { return .failed("invalid_udid") }
        do {
            let r = try await runner.run(spec)
            return r.succeeded ? .succeeded : .failed("simctl_failed")
        } catch {
            return .failed("simctl_not_run")
        }
    }

    public func availableBytes() -> UInt64? {
        let v = DarwinVolumeCapacityProbe().volume(path: resolver.homeDirectory, label: "~", at: clock.now())
        return v.availableBytes.value.flatMap { $0 >= 0 ? UInt64($0) : nil }
    }

    public func activity(at: MeasurementTimestamp) -> ActivityObservation {
        ActivitySampler.observe(probe: DarwinProcessProbe(), at: at)
    }

    public func pressure() -> MemoryPressureState {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else {
            return .unknown(rawLevel: nil)
        }
        return MemoryPressureState(rawLevel: Int(level))
    }

    public func now() -> MeasurementTimestamp { clock.now() }
}

/// The daemon as the coordination service. Unreachable or refusing means "no reservation" (blocks).
public struct DaemonCleanupCoordination: CleanupCoordination {
    let transport: DaemonTransport

    public init(transport: DaemonTransport) { self.transport = transport }

    public func reserve(_ kind: CleanupReservationKind, target: String, planID: String) async
        -> Result<String, CleanupReservationRefusal> {
        let p = CleanupReserveParams(kind: kind, target: target, planId: planID, ttlSeconds: 120)
        switch await transport.call(.cleanupReserve, p, as: CleanupReservationResult.self) {
        case .success(let r): return .success(r.reservation.id)
        case .failure(.protocolError(let body)): return .failure(CleanupReservationRefusal(code: body.code))
        case .failure: return .failure(CleanupReservationRefusal(code: nil))
        }
    }

    public func release(_ reservationID: String) async {
        _ = await transport.call(.cleanupRelease, CleanupReleaseParams(reservationId: reservationID), as: CleanupReleaseResult.self)
    }

    public func facts(udid: String?) async -> CoordinationFacts {
        var leased: Bool?
        var managed: Bool?
        if let udid {
            if case .success(let r) = await transport.call(.leasesList, ListParams(state: "active", deviceId: udid, limit: 1),
                                                           as: LeasesListResult.self) {
                leased = !r.leases.isEmpty
            }
            if case .success(let r) = await transport.call(.poolList, EmptyParams(), as: PoolListResult.self) {
                managed = r.devices.contains { $0.device.id.uppercased() == udid.uppercased() }
            }
        }
        var running: Int?
        var total = 0
        var known = true
        for state in ["admitted", "running"] {
            if case .success(let r) = await transport.call(.workloadsList, WorkloadsListParams(state: state, limit: 500),
                                                           as: WorkloadsListResult.self) {
                total += r.workloads.count
            } else {
                known = false
            }
        }
        if known { running = total }
        return CoordinationFacts(leased: leased, managed: managed, runningWorkloads: running)
    }
}
