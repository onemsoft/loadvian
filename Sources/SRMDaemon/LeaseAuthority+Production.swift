import Foundation
import IPCKit
import LeaseKit
import SRMCore
import StateStore

/// M4-B production activation, enrolled real devices and client-executed power operations.
/// Everything here runs under `LeaseAuthority.lock` and calls no other component (lock order
/// coordinator → authority → store; the approval book is a separate leaf lock never held here).
extension LeaseAuthority {
    // MARK: - Activation

    /// Test namespaces are always active for their synthetic fixtures.
    public func activation() -> ProductionActivation {
        lock.withLock {
            namespaceKind == .test ? ProductionActivation(enabled: true, scopes: ProductionScope.allCases) : activationState
        }
    }

    /// Refuses a default-namespace mutation whose production scope is not activated.
    public func requireScope(_ scope: ProductionScope) throws {
        try lock.withLock {
            if namespaceKind == .default, !activationState.allows(scope) {
                throw LeaseFailure(.productionNotActivated, ["scope": scope.rawValue])
            }
            if namespaceKind == .default { try requireNoLegacyAuthority() }
        }
    }

    /// Applies an approved activation change (trusted surface only; the router verifies the peer).
    public func setActivation(enabled: Bool, scopes: [ProductionScope], approvalId: String) throws -> ProductionActivation {
        try lock.withLock {
            guard namespaceKind == .default else { throw LeaseFailure(.namespaceMismatch, ["actual": "test"]) }
            if shuttingDown { throw LeaseFailure(.shuttingDown) }
            try requireNormalMode()
            if enabled { try requireNoLegacyAuthority() }
            let store = try requireStore()
            let a = try guarded {
                try store.setActivation(enabled: enabled, scopes: scopes, approvalId: approvalId, now: clock.now().wallClock)
            }
            activationState = a
            if !a.allows(.simulators) { verifiedIdle.removeAll() }
            return a
        }
    }

    // MARK: - Enrolled real devices

    public func enrollDevice(udid: String, name: String, pool: String, deviceType: String?, runtime: String?,
                             approvalId: String) throws -> ManagedDevice {
        try lock.withLock {
            guard namespaceKind == .default else { throw LeaseFailure(.namespaceMismatch, ["actual": "test"]) }
            if let held = cleanup?.deviceFailure(udid) { throw held }
            let store = try requireMutable(scope: .simulators)
            let d = try guarded {
                try store.enrollUserDevice(udid: udid, name: name, pool: pool, deviceType: deviceType, runtime: runtime,
                                           approvalId: approvalId, now: clock.now().wallClock)
            }
            clearReconcile(udid)
            verifiedIdle[udid] = nil
            return d
        }
    }

    public func unenrollDevice(udid: String, approvalId: String) throws -> ManagedDevice {
        try lock.withLock {
            guard namespaceKind == .default else { throw LeaseFailure(.namespaceMismatch, ["actual": "test"]) }
            if let held = cleanup?.deviceFailure(udid) { throw held }
            let store = try requireMutable(scope: nil)
            let d = try guarded { try store.unenrollUserDevice(udid: udid, approvalId: approvalId, now: clock.now().wallClock) }
            clearReconcile(udid)
            verifiedIdle[udid] = nil
            lastVerifyCheck[udid] = nil
            return d
        }
    }

    public func resolveQuarantineUser(udid: String, approvalId: String) throws -> ManagedDevice {
        try lock.withLock {
            guard namespaceKind == .default else { throw LeaseFailure(.namespaceMismatch, ["actual": "test"]) }
            if let held = cleanup?.deviceFailure(udid) { throw held }
            let store = try requireMutable(scope: .simulators)
            let d = try guarded { try store.resolveQuarantineUser(udid: udid, approvalId: approvalId, now: clock.now().wallClock) }
            clearReconcile(udid)
            return d
        }
    }

    /// Devices no grant may select: unverified ones and those under a simulator cleanup (M7-B.1, H3).
    func excludedLocked(_ store: StateStore, _ mono: UInt64) -> Set<String> {
        if cleanup?.blocksEveryDevice() == true, let all = try? store.devices() { return Set(all.map(\.id)) }
        let blocked = cleanup?.blockedDevices() ?? []
        guard !blocked.isEmpty else { return unverifiedLocked(store, mono) }
        let ids = Set(((try? store.devices()) ?? []).map(\.id).filter { blocked.contains($0.uppercased()) })
        return unverifiedLocked(store, mono).union(ids)
    }

    /// M7-B.1 (H3): creates a simulator cleanup reservation atomically with the managed, leased and power
    /// facts. `deviceBusy` (a tracked execution) was read by the caller before: such work needs an active
    /// lease on a managed device, which is re-checked here under the lock.
    public func reserveCleanup(_ p: CleanupReserveParams, owner: CleanupReservationBook.Owner, deviceBusy: Bool, activeWorkloads: Int = 0,
                               book: CleanupReservationBook) throws -> CleanupReservation {
        try lock.withLock {
            let store = try requireMutable(scope: nil)
            let managed = Set(((try? store.devices()) ?? []).map { $0.id.uppercased() })
            let every = p.operation.coversAllSimulators
            let leased = try !guarded { try store.leases(state: .active, deviceId: every ? nil : p.target, limit: 1) }.isEmpty
            let busy = deviceBusy || (every ? !powerInFlight.isEmpty : powerInFlight[p.target] != nil)
            let r = try book.reserve(p, owner: owner, facts: CleanupReservationBook.WorkFacts(
                managedDevices: managed, leasedDevice: leased, deviceBusy: busy, activeWorkloads: activeWorkloads))
            if p.operation.needsQuietSimulators { every ? verifiedIdle.removeAll() : (verifiedIdle[p.target] = nil) }
            return r
        }
    }

    // MARK: - Optimization holds (M9, D-216)

    /// What the router observed just before the call (outside every lock).
    public struct OptimizationObservation: Sendable {
        /// simctl state; nil when the device is not in a fresh inventory.
        public var bootState: String?
        /// Host-side work that uses or may use the simulator; nil = the process scan failed.
        public var hostWork: Int?
        public var trackedExecution: Bool
        /// The running start of the simulator: `.some(nil)` when there is none, nil when it is not known.
        public var session: SimulatorBootSession??

        public init(bootState: String?, hostWork: Int?, trackedExecution: Bool, session: SimulatorBootSession??) {
            self.bootState = bootState
            self.hostWork = hostWork
            self.trackedExecution = trackedExecution
            self.session = session
        }

        /// The approval covers one start of the simulator only (D-235).
        func requireSession(_ approved: SimulatorBootSession) throws {
            guard let session else { throw LeaseFailure(.deviceBusy, ["reason": "process_scan_unavailable"]) }
            guard session == approved else { throw LeaseFailure(.deviceStateConflict, ["reason": "session_changed"]) }
        }

        /// Unknown evidence never authorizes anything.
        func requireIdle(_ udid: String) throws {
            guard let bootState else { throw LeaseFailure(.deviceNotObserved, ["device_id": udid]) }
            guard bootState == "Shutdown" || bootState == "Booted" else {
                throw LeaseFailure(.deviceStateConflict, ["boot_state": bootState])
            }
            try requireNoWork()
        }

        func requireNoWork() throws {
            guard !trackedExecution else { throw LeaseFailure(.deviceBusy, ["reason": "srm_execution"]) }
            guard let hostWork else { throw LeaseFailure(.deviceBusy, ["reason": "process_scan_unavailable"]) }
            guard hostWork == 0 else { throw LeaseFailure(.deviceBusy, ["reason": "host_process", "count": String(hostWork)]) }
        }
    }

    /// Creates an optimization hold atomically with the lease, availability and power facts of the device.
    /// Works for unmanaged simulators and for available managed ones, without production activation: each
    /// operation is approved individually by the user on a trusted surface. In the default namespace a hold that
    /// could begin an `optimize` operation also needs the release gate (D-278); a hold without a session only
    /// reads (recovery), and restoring gives the simulator back, so neither is gated.
    public func reserveOptimization(_ p: OptimizationReserveParams, owner: CleanupReservationBook.Owner,
                                    observation: OptimizationObservation, book: CleanupReservationBook) throws -> OptimizationHold {
        let params = CleanupReserveParams(kind: .simulator, target: p.udid, planId: p.planId,
                                          operation: CleanupReservationBook.operation(p.operation),
                                          appInstanceId: p.clientInstanceId, ttlSeconds: p.ttlSeconds, surface: p.surface)
        try CleanupReservationBook.validate(params)
        return try lock.withLock {
            let store = try requireMutable(scope: nil)
            if p.operation == .optimize, p.session != nil, !optimizeAvailable {
                throw LeaseFailure(.optimizationNotReleased)
            }
            let mono = clock.now().monotonicNanoseconds
            if try !guarded({ try store.leases(state: .active, deviceId: p.udid, limit: 1) }).isEmpty {
                throw LeaseFailure(.deviceBusy, ["reason": "active_lease"])
            }
            if let device = try guarded({ try store.device(p.udid) }), device.availability != .available {
                throw LeaseFailure(.deviceStateConflict, ["availability": device.availability.rawValue])
            }
            if let inflight = powerInFlight[p.udid], mono < inflight.deadline {
                throw LeaseFailure(.deviceBusy, ["reason": "power_operation_in_flight"])
            }
            try observation.requireIdle(p.udid)
            if let approved = p.session { try observation.requireSession(approved) }
            let r = try book.reserve(params, owner: owner, facts: CleanupReservationBook.WorkFacts(
                managedDevices: [], leasedDevice: false, deviceBusy: false, activeWorkloads: 0), session: p.session)
            // Earlier idle evidence does not survive an operation that restarts the simulator.
            verifiedIdle[p.udid] = nil
            guard let hold = CleanupReservationBook.hold(r) else { throw LeaseFailure(.internalError, ["component": "optimization"]) }
            return hold
        }
    }

    /// Whether this service grants holds that optimize (D-278).
    public var optimizeAvailable: Bool { namespaceKind == .test || optimizeInDefaultNamespace }

    /// Audit trail of started and ended operations (best effort, like power operations).
    func auditOptimization(_ kind: String, _ hold: OptimizationHold, detail: String) {
        lock.withLock {
            try? store?.appendAudit(kind: "optimization." + kind, subject: hold.udid, reason: nil,
                                    detail: "operation=\(hold.operation.rawValue) \(detail)", now: clock.now().wallClock)
        }
    }

    /// Available real devices without idle evidence younger than `verificationMaxAge`: excluded
    /// from every grant (`device_unverified`). Synthetic fixtures need no re-verification.
    func unverifiedLocked(_ store: StateStore, _ mono: UInt64) -> Set<String> {
        guard namespaceKind == .default, let available = try? store.devices(in: .available) else { return [] }
        return Set(available.filter { d in
            guard d.ownership == .userEnrolled else { return false }
            guard let at = verifiedIdle[d.id] else { return true }
            return mono &- at > Self.verificationMaxAgeNanoseconds
        }.map(\.id))
    }

    // MARK: - Power operations (executed by the client, D-081)

    /// What the router observed just before the call (outside every lock, F-10 style).
    public struct PowerObservation: Sendable {
        /// simctl state of the device; nil when not observed or the inventory is not fresh.
        public var bootState: String?
        /// Same-user processes other than the caller that reference the UDID; nil = scan failed.
        public var hostReferences: Int?
        /// A Loadvian execution is attributed to the device.
        public var trackedExecution: Bool

        public init(bootState: String?, hostReferences: Int?, trackedExecution: Bool) {
            self.bootState = bootState
            self.hostReferences = hostReferences
            self.trackedExecution = trackedExecution
        }
    }

    /// `device.power` authorize/report. Authorization consumes the exact single-use approval only
    /// after every other check passed, and marks the device busy until the client reports (or the
    /// deadline passes). The daemon itself never runs `simctl`.
    public func power(sessionId: String, _ p: DevicePowerParams, trusted: Bool, observation: PowerObservation,
                      consume: (String) throws -> Void) throws -> DevicePowerResult {
        guard LeaseIdentifiers.isSafeToken(p.requestId) else { throw LeaseFailure(.invalidIdentifier, ["field": "request_id"]) }
        guard LeaseIdentifiers.isSafeToken(p.deviceId) else { throw LeaseFailure(.invalidIdentifier, ["field": "device_id"]) }
        return try lock.withLock {
            let store = try requireMutable(scope: p.phase == .authorize ? .simulators : nil)
            let mono = clock.now().monotonicNanoseconds
            try requireLiveSessionLocked(sessionId, mono)
            let replayKey = sessionId + "|" + p.requestId
            if var replay = powerReplies[replayKey] {
                replay.authorized = false
                return replay
            }
            if p.phase == .report {
                guard let inflight = powerInFlight[p.deviceId], inflight.sessionId == sessionId,
                      inflight.action == p.action else {
                    throw LeaseFailure(.deviceStateConflict, ["reason": "no_power_operation"])
                }
                powerInFlight[p.deviceId] = nil
                try? store.appendAudit(kind: "device.power_reported", subject: p.deviceId, reason: nil,
                                       detail: "action=\(p.action.rawValue) ok=\(p.succeeded == true)", now: clock.now().wallClock)
                let r = DevicePowerResult(deviceId: p.deviceId, action: p.action, phase: .report, authorized: false,
                                          approvalId: p.approvalId)
                rememberPowerReply(replayKey, r)
                return r
            }
            // M7-B.1 (H3): authorization (not the report) is refused under a simulator cleanup.
            if let held = cleanup?.deviceFailure(p.deviceId) { throw held }
            guard let approvalId = p.approvalId, LeaseIdentifiers.isServerIdentifier(approvalId, prefix: ApprovalBook.prefix)
            else { throw LeaseFailure(.approvalNotGranted, ["reason": "approval_required"]) }
            guard let device = try guarded({ try store.device(p.deviceId) }) else {
                throw LeaseFailure(.deviceNotManaged, ["device_id": p.deviceId])
            }
            if namespaceKind == .default, device.ownership != .userEnrolled {
                throw LeaseFailure(.deviceNotManaged, ["device_id": p.deviceId])
            }
            if let inflight = powerInFlight[p.deviceId], mono < inflight.deadline {
                throw LeaseFailure(.deviceBusy, ["reason": "power_operation_in_flight"])
            }
            if let leaseId = p.leaseId {
                guard let fence = p.fence else { throw LeaseFailure(.invalidParams, ["reason": "lease_id_and_fence_together"]) }
                let lease = try guarded { try store.validateLease(sessionId: sessionId, leaseId: leaseId, token: fence) }
                guard lease.deviceId == p.deviceId else { throw LeaseFailure(.leaseSessionMismatch, ["lease_id": leaseId]) }
                guard viewLocked(lease, mono).phase == .active else {
                    throw LeaseFailure(.leaseNotActive, ["phase": viewLocked(lease, mono).phase.rawValue])
                }
            } else {
                // Without a lease only the user (trusted surface) may power a managed device, and
                // never one that another session holds.
                guard trusted else { throw LeaseFailure(.leaseNotActive, ["reason": "lease_required"]) }
                guard [.available, .reconciling, .quarantined].contains(device.availability) else {
                    throw LeaseFailure(.deviceStateConflict, ["availability": device.availability.rawValue])
                }
            }
            // Observed state must match the operation; unknown state never authorizes anything.
            guard let state = observation.bootState else { throw LeaseFailure(.deviceNotObserved, ["device_id": p.deviceId]) }
            switch p.action {
            case .boot:
                guard state == "Shutdown" else { throw LeaseFailure(.deviceStateConflict, ["boot_state": state]) }
            case .shutdown:
                guard state == "Booted" else { throw LeaseFailure(.deviceStateConflict, ["boot_state": state]) }
                guard !observation.trackedExecution else { throw LeaseFailure(.deviceBusy, ["reason": "srm_execution"]) }
                guard let refs = observation.hostReferences else {
                    throw LeaseFailure(.deviceBusy, ["reason": "process_scan_unavailable"])
                }
                guard refs == 0 else { throw LeaseFailure(.deviceBusy, ["reason": "host_process", "count": String(refs)]) }
            }
            try consume(approvalId)
            powerInFlight[p.deviceId] = (mono &+ Self.powerDeadlineNanoseconds, sessionId, p.action)
            verifiedIdle[p.deviceId] = nil
            try? store.appendAudit(kind: "device.power_authorized", subject: p.deviceId, reason: .devicePowerAuthorized,
                                   detail: "action=\(p.action.rawValue) approval=\(approvalId)", now: clock.now().wallClock)
            try touchLocked(sessionId, force: false)
            let r = DevicePowerResult(deviceId: p.deviceId, action: p.action, phase: .authorize, authorized: true,
                                      approvalId: approvalId)
            rememberPowerReply(replayKey, r)
            return r
        }
    }

    private func rememberPowerReply(_ key: String, _ r: DevicePowerResult) {
        if powerReplies.count > 256 { powerReplies.removeAll() }
        powerReplies[key] = r
    }

    /// True while a power operation is in flight for the device (probe activity source).
    public func isPowerInFlight(_ deviceId: String) -> Bool {
        lock.withLock {
            guard let inflight = powerInFlight[deviceId] else { return false }
            if clock.now().monotonicNanoseconds >= inflight.deadline {
                powerInFlight[deviceId] = nil
                return false
            }
            return true
        }
    }

    /// Ids of every managed device (used to separate managed from unmanaged observed devices).
    public func managedDeviceIds() -> Set<String> {
        lock.withLock { Set(((try? store?.devices()) ?? []).map(\.id)) }
    }
}
