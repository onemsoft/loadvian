import Foundation
import IPCKit
import LeaseKit
import SRMCore

/// M9 (D-216): `optimization.*`. The daemon authorizes and holds; the client runs the optimization tool.
extension RequestRouter {
    func optimization(_ method: IPCMethod, id: String, data: Data, peer: PeerCredentials) throws -> Outcome {
        let book = try requireCleanup()
        switch method {
        case .optimizationReserve:
            let p = try params(OptimizationReserveParams.self, data)
            try requireOptimizationSurface(peer, claimed: p.surface)
            let hold = try authority.reserveOptimization(p, owner: Self.owner(peer, p.clientInstanceId),
                                                         observation: observe(p.udid, peer: peer), book: book)
            return ok(id, OptimizationHoldResult(hold: hold))
        case .optimizationBegin:
            let p = try params(OptimizationBeginParams.self, data)
            try requireOptimizationSurface(peer, claimed: p.surface)
            try book.requireClass(p.holdId, optimization: true)
            // Work that does not use Loadvian may have started since the reservation.
            let now = observe(p.udid, peer: peer)
            try now.requireIdle(p.udid)
            // The hold was granted for one start of the simulator; it may have been restarted since.
            guard let approved = book.optimization(p.holdId)?.session, p.session == approved else {
                throw LeaseFailure(.deviceStateConflict, ["reason": "session_changed"])
            }
            try now.requireSession(approved)
            let r = try book.begin(CleanupBeginParams(reservationId: p.holdId, appInstanceId: p.clientInstanceId,
                                                      generation: p.generation, kind: .simulator, target: p.udid,
                                                      operation: CleanupReservationBook.operation(p.operation), surface: p.surface),
                                   owner: Self.owner(peer, p.clientInstanceId))
            guard let hold = CleanupReservationBook.hold(r.reservation) else { throw LeaseFailure(.cleanupReservationNotFound) }
            if !r.replayed { authority.auditOptimization("started", hold, detail: "hold=\(hold.id)") }
            return ok(id, OptimizationHoldResult(hold: hold, replayed: r.replayed))
        case .optimizationFinish:
            let p = try params(OptimizationFinishParams.self, data)
            try requireOptimizationSurface(peer, claimed: p.surface)
            try book.requireClass(p.holdId, optimization: true)
            let before = book.optimization(p.holdId).flatMap(CleanupReservationBook.hold)
            let r = try book.finish(CleanupFinishParams(reservationId: p.holdId, appInstanceId: p.clientInstanceId,
                                                        outcome: p.outcome, reason: p.reason, surface: p.surface),
                                    owner: Self.owner(peer, p.clientInstanceId))
            if !r.replayed, let before { authority.auditOptimization("finished", before, detail: "outcome=\(p.outcome.rawValue)") }
            let hold = r.reservation.flatMap(CleanupReservationBook.hold)
            return ok(id, OptimizationReleaseResult(released: hold == nil, hold: hold))
        case .optimizationReconcile:
            let p = try params(OptimizationReconcileParams.self, data)
            try requireOptimizationSurface(peer, claimed: p.surface)
            guard let current = book.optimization(p.holdId).flatMap(CleanupReservationBook.hold), current.udid == p.udid else {
                throw LeaseFailure(.cleanupReservationNotFound)
            }
            // An interrupted tool (or a command it started) may still be running: the hold stays until it ended.
            try observe(p.udid, peer: peer).requireNoWork()
            if p.step == .takeOver {
                let taken = try book.takeOver(p.holdId, caller: Self.owner(peer, p.clientInstanceId))
                authority.auditOptimization("recovery_started", current, detail: "hold=\(current.id)")
                return ok(id, OptimizationReleaseResult(released: false, hold: CleanupReservationBook.hold(taken)))
            }
            try book.reconcile(CleanupReconcileParams(reservationId: p.holdId, appInstanceId: p.clientInstanceId,
                                                      resolution: .acknowledged, surface: p.surface),
                               caller: Self.owner(peer, p.clientInstanceId))
            authority.auditOptimization("reconciled", current, detail: "hold=\(current.id)")
            return ok(id, OptimizationReleaseResult(released: true))
        default:
            let p = try params(OptimizationListParams.self, data)
            try requireOptimizationSurface(peer, claimed: p.surface)
            var list = book.optimizationList()
            list.optimizeAvailable = authority.optimizeAvailable
            return ok(id, list)
        }
    }

    private func requireOptimizationSurface(_ peer: PeerCredentials, claimed: ApprovalSurface) throws {
        guard case .trusted(let surface) = trustedSurface.verifyOptimization(peer), surface == claimed else {
            throw LeaseFailure(.untrustedApprovalSurface)
        }
    }

    /// Observed outside every lock.
    private func observe(_ udid: String, peer: PeerCredentials) -> LeaseAuthority.OptimizationObservation {
        let inventory = snapshots.deviceInventory()
        let scan = processes?.evidenceScan()
        return LeaseAuthority.OptimizationObservation(
            bootState: inventory?.fresh == true ? inventory?.states[udid] : nil,
            hostWork: scan.map {
                DeviceEvidenceRules.optimizationHostWork(udid: udid, processes: $0, excludingPID: peer.pid)
            },
            trackedExecution: coordinator?.isDeviceBusy(udid) ?? false,
            session: scan.flatMap { DeviceEvidenceRules.session(udid: udid, processes: $0) })
    }

    /// M21: what must be true on this Mac before one simulator is erased or a runtime removed. Observed outside every lock.
    func requireQuiet(_ operation: CleanupReservationOperation, target: String, peer: PeerCredentials) throws {
        let inventory = snapshots.deviceInventory()
        try DeviceEvidenceRules.requireQuiet(operation, target: target, states: inventory?.fresh == true ? inventory?.states : nil,
                                             processes: processes?.evidenceScan(), excludingPID: peer.pid)
    }
}

extension DeviceEvidenceRules {
    /// Unknown evidence never authorizes anything. For a reset: the simulator is shut down and no program refers to it. For a
    /// shutdown: it runs and no program refers to it. For a runtime: every simulator is shut down and nothing builds, tests or
    /// drives a simulator.
    static func requireQuiet(_ operation: CleanupReservationOperation, target: String, states: [String: String]?,
                             processes: [ObservedProcess]?, excludingPID: Int32?) throws {
        guard let states else { throw LeaseFailure(.deviceNotObserved, ["device_id": target]) }
        guard let processes else { throw LeaseFailure(.deviceBusy, ["reason": "process_scan_unavailable"]) }
        let every = operation.coversAllSimulators
        if !every, states[target] == nil { throw LeaseFailure(.deviceNotObserved, ["device_id": target]) }
        for (udid, state) in every ? states : states.filter({ $0.key == target }) where state != (operation == .shutDownSimulator ? "Booted" : "Shutdown") {
            throw LeaseFailure(.deviceStateConflict, ["boot_state": state, "device_id": udid])
        }
        let work = every
            ? processes.filter { p in
                let name = ((p.executablePath ?? p.arguments.first ?? "") as NSString).lastPathComponent
                return p.pid != excludingPID && (states.keys.contains { p.references(udid: $0) } || name == "launchd_sim" || name == "xctest" || simulatorTools.contains(name) || isUnattributedWork(p, executable: p.executablePath ?? p.arguments.first ?? ""))
            }.count
            : optimizationHostWork(udid: target, processes: processes, excludingPID: excludingPID)
        guard work == 0 else { throw LeaseFailure(.deviceBusy, ["reason": "host_process", "count": String(work)]) }
    }
}
