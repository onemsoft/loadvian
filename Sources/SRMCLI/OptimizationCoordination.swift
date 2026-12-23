import Dispatch
import Foundation
import IPCKit
import LeaseKit
import SRMCore
import Synchronization

/// The service side of an optimization: every change of a simulator happens under a hold of the running
/// `loadviand`. Without the service nothing is changed.
public protocol OptimizationCoordinating: Sendable {
    var instanceId: String { get }
    /// `session`: the approved start of the simulator. Nil only for a recovery, which changes nothing and never begins.
    func reserve(udid: String, operation: SimulatorOptimizationOperation, planId: String, session: SimulatorBootSession?) async
        -> Result<OptimizationHold, OptimizationRefusal>
    func begin(_ hold: OptimizationHold) async -> Result<Void, OptimizationRefusal>
    func finish(_ holdId: String, outcome: CleanupFinishOutcome, reason: String?) async -> Bool
    /// Makes this process the owner of an interrupted hold, which keeps blocking the simulator.
    func takeOver(_ hold: OptimizationHold) async -> Result<OptimizationHold, OptimizationRefusal>
    /// Ends a hold taken over by this process. Call only after the simulator's state is verified and recorded.
    func release(_ hold: OptimizationHold) async -> Result<Void, OptimizationRefusal>
    func holds() async -> Result<[OptimizationHold], OptimizationRefusal>
    /// Whether the service optimizes simulators at all (D-278), as its last answer to `holds()` said.
    var optimizeAvailable: Bool { get }
}

extension OptimizationCoordinating {
    public var optimizeAvailable: Bool { true }
}

/// One short connection per call. Ownership is the verified process plus `instanceId`, not the connection.
public final class DaemonOptimizationCoordination: OptimizationCoordinating {
    public let instanceId: String
    private let socketPath: String
    private let surface: ApprovalSurface
    /// Holds whose operation ended in this process, whether or not the service heard about it.
    private let ended = Mutex<Set<String>>([])
    /// A service before M14 does not say; it optimized.
    private let available = Mutex(true)
    public var optimizeAvailable: Bool { available.withLock { $0 } }

    public init(socketPath: String, surface: ApprovalSurface, instanceId: String = "opt-" + UUID().uuidString.lowercased()) {
        self.socketPath = socketPath
        self.surface = surface
        self.instanceId = instanceId
    }

    private func call<P: Encodable & Sendable, R: Codable & Sendable>(_ method: IPCMethod, _ params: P, _: R.Type) async
        -> Result<R, OptimizationRefusal> {
        let path = socketPath
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: Self.perform(path, method, params))
            }
        }
    }

    private static func perform<P: Encodable, R: Codable>(_ path: String, _ method: IPCMethod, _ params: P)
        -> Result<R, OptimizationRefusal> {
        do {
            let client = try IPCClient(socketPath: path)
            defer { client.close() }
            switch try client.call(method, params, as: R.self) {
            case .success(let r): return .success(r)
            case .failure(let e): return .failure(refusal(e))
            }
        } catch {
            return .failure(OptimizationRefusal(.serviceUnavailable))
        }
    }

    static func refusal(_ e: IPCErrorBody) -> OptimizationRefusal {
        let code: OptimizationRefusal.Code = switch e.code {
        case .unsupportedProtocolVersion, .unknownMethod, .methodRequiresNewerProtocol: .serviceOutdated
        case .untrustedApprovalSurface: .untrustedSurface
        case .optimizationNotReleased: .notReleased
        case .deviceNotObserved: .inventoryNotReady
        case .deviceStateConflict where e.args["reason"] == "session_changed": .planChanged
        case .deviceStateConflict: e.args["boot_state"] != nil ? .deviceChanging : .deviceNotAvailable
        case .cleanupReservationConflict: .anotherOperation
        case .cleanupOwnerActive: .operationStillRunning
        case .deviceBusy:
            switch e.args["reason"] {
            case "active_lease": .activeLease
            case "optimization_in_progress": .anotherOperation
            case "process_scan_unavailable": .activityUnknown
            case "ledger_unavailable": .serviceRefused
            default: .deviceInUse
            }
        default: .serviceRefused
        }
        return OptimizationRefusal(code, detail: e.args["reason"] ?? e.code.rawValue)
    }

    public func reserve(udid: String, operation: SimulatorOptimizationOperation, planId: String, session: SimulatorBootSession?) async
        -> Result<OptimizationHold, OptimizationRefusal> {
        await call(.optimizationReserve, OptimizationReserveParams(udid: udid, operation: operation, planId: planId,
                                                                   clientInstanceId: instanceId, ttlSeconds: 120, surface: surface,
                                                                   session: session),
                   OptimizationHoldResult.self).map(\.hold)
    }

    public func begin(_ hold: OptimizationHold) async -> Result<Void, OptimizationRefusal> {
        await call(.optimizationBegin, OptimizationBeginParams(hold: hold, surface: surface), OptimizationHoldResult.self).map { _ in () }
    }

    /// Retried: `finish` is idempotent in the service.
    public func finish(_ holdId: String, outcome: CleanupFinishOutcome, reason: String?) async -> Bool {
        ended.withLock { _ = $0.insert(holdId) }
        let p = OptimizationFinishParams(holdId: holdId, clientInstanceId: instanceId, outcome: outcome, reason: reason, surface: surface)
        for attempt in 0..<3 {
            if attempt > 0 { try? await Task.sleep(for: .milliseconds(500)) }
            if case .success = await call(.optimizationFinish, p, OptimizationReleaseResult.self) { return true }
        }
        return false
    }

    public func takeOver(_ hold: OptimizationHold) async -> Result<OptimizationHold, OptimizationRefusal> {
        // Our own operation is either still running, or ended without the service hearing about it: then it is
        // reported as uncertain first, so that the service applies the same checks as to any other hold.
        if hold.clientInstanceId == instanceId, hold.state == .executing {
            guard ended.withLock({ $0.contains(hold.id) }) else { return .failure(OptimizationRefusal(.operationStillRunning)) }
            guard await finish(hold.id, outcome: .uncertain, reason: "finish_not_confirmed") else {
                return .failure(OptimizationRefusal(.serviceUnavailable))
            }
        }
        return await reconcile(hold, .takeOver).flatMap { r in
            r.hold.map { .success($0) } ?? .failure(OptimizationRefusal(.serviceRefused, detail: "no_hold"))
        }
    }

    public func release(_ hold: OptimizationHold) async -> Result<Void, OptimizationRefusal> {
        await reconcile(hold, .release).flatMap { $0.released ? .success(()) : .failure(OptimizationRefusal(.serviceRefused, detail: "not_released")) }
    }

    private func reconcile(_ hold: OptimizationHold, _ step: OptimizationReconcileStep) async
        -> Result<OptimizationReleaseResult, OptimizationRefusal> {
        await call(.optimizationReconcile, OptimizationReconcileParams(holdId: hold.id, udid: hold.udid, clientInstanceId: instanceId,
                                                                       step: step, surface: surface), OptimizationReleaseResult.self)
    }

    public func holds() async -> Result<[OptimizationHold], OptimizationRefusal> {
        switch await call(.optimizationList, OptimizationListParams(surface: surface), OptimizationListResult.self) {
        case .success(let r):
            available.withLock { $0 = r.optimizeAvailable ?? true }
            // An unreadable ledger may hide a hold of this simulator.
            return r.ledger == .ok ? .success(r.holds) : .failure(OptimizationRefusal(.serviceRefused, detail: "ledger_unavailable"))
        case .failure(let e): return .failure(e)
        }
    }
}
