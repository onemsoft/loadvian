import Foundation
import IPCKit
import LeaseKit
import PolicyKit
import SRMCore
import StateStore

/// Per-connection state. A connection carries at most one session at a time.
public struct ConnectionContext: Sendable {
    public var id: Int
    public var peer: PeerCredentials
    public var sessionId: String?

    public init(id: Int, peer: PeerCredentials, sessionId: String? = nil) {
        self.id = id
        self.peer = peer
        self.sessionId = sessionId
    }
}

/// Decodes one request, dispatches it to a fixed set of handlers and encodes the response.
/// There is no dynamic dispatch on client-provided names beyond the `IPCMethod` enum.
public final class RequestRouter: @unchecked Sendable {
    let authority: LeaseAuthority
    let snapshots: SnapshotCache
    let limits: IPCLimits
    let coordinator: WorkloadCoordinator?
    let approvals: ApprovalBook?
    let trustedSurface: TrustedSurfacePolicy
    let processes: (any ProcessObserving)?
    let cleanup: CleanupReservationBook?
    let status: @Sendable () -> DaemonStatusResult
    /// Admitted and running workloads. Tests replace it to let one start in the middle of a reservation.
    var activeWork: @Sendable () -> Int
    private let expensiveLock = NSLock()
    private var expensiveInFlight = 0
    private var expensiveRejected = 0

    public var serverBusyCount: Int { expensiveLock.withLock { expensiveRejected } }

    public init(authority: LeaseAuthority, snapshots: SnapshotCache, limits: IPCLimits,
                coordinator: WorkloadCoordinator? = nil, approvals: ApprovalBook? = nil,
                trustedSurface: TrustedSurfacePolicy = .refuseAll, processes: (any ProcessObserving)? = nil,
                cleanup: CleanupReservationBook? = nil,
                status: @escaping @Sendable () -> DaemonStatusResult) {
        self.cleanup = cleanup
        self.authority = authority
        self.snapshots = snapshots
        self.limits = limits
        self.coordinator = coordinator
        self.approvals = approvals
        self.trustedSurface = trustedSurface
        self.processes = processes
        self.status = status
        activeWork = { coordinator?.activeWorkCount() ?? 0 }
    }

    public struct Outcome: Sendable {
        public var payload: Data
        public var malformed: Bool
    }

    // MARK: - Encoding

    func encode<R: Encodable>(_ response: IPCResponse<R>) -> Data {
        if let data = try? SRMJSON.encoder(pretty: false).encode(response) {
            if data.count <= limits.maxResponseFrameBytes { return data }
            return errorPayload(response.id, IPCErrorBody(code: .responseTooLarge,
                                                          args: ["limit": String(limits.maxResponseFrameBytes)]))
        }
        return errorPayload(response.id, IPCErrorBody(code: .internalError))
    }

    public func errorPayload(_ id: String?, _ error: IPCErrorBody) -> Data {
        let response = IPCResponse<EmptyParams>(id: id, error: error)
        return (try? SRMJSON.encoder(pretty: false).encode(response))
            ?? Data(#"{"v":2,"ok":false,"error":{"code":"internal_error","args":{},"retryable":false}}"#.utf8)
    }

    func ok<R: Encodable>(_ id: String, _ result: R) -> Outcome {
        Outcome(payload: encode(IPCResponse(id: id, result: result)), malformed: false)
    }

    private func fail(_ id: String?, _ error: IPCErrorBody, malformed: Bool = false) -> Outcome {
        Outcome(payload: errorPayload(id, error), malformed: malformed)
    }

    func params<P: Decodable>(_ type: P.Type, _ data: Data) throws -> P {
        do {
            return try SRMJSON.decoder().decode(IPCParamsEnvelope<P>.self, from: data).params
        } catch {
            throw LeaseFailure(.invalidParams)
        }
    }

    /// Store reads always go through the authority, which refuses a closed store (F-08).
    private func read<T>(_ body: (StateStore) throws -> T) throws -> T { try authority.read(body) }

    /// Daemon-wide bound on concurrent expensive reads (F-09). Never waits: excess gets `server_busy`.
    private func withExpensiveSlot<T>(_ body: () throws -> T) throws -> T {
        let admitted = expensiveLock.withLock { () -> Bool in
            guard expensiveInFlight < max(limits.maxConcurrentExpensiveReads, 1) else {
                expensiveRejected += 1
                return false
            }
            expensiveInFlight += 1
            return true
        }
        guard admitted else { throw LeaseFailure(.serverBusy) }
        defer { expensiveLock.withLock { expensiveInFlight -= 1 } }
        return try body()
    }

    private func clampedLimit(_ requested: Int?) -> Int {
        min(max(requested ?? 50, 1), LeaseLimits.standard.maxListLimit)
    }

    // MARK: - Dispatch

    public func handle(_ data: Data, context: inout ConnectionContext) -> Outcome {
        guard let header = try? SRMJSON.decoder().decode(IPCRequestHeader.self, from: data) else {
            return fail(nil, IPCErrorBody(code: .malformedRequest), malformed: true)
        }
        guard LeaseIdentifiers.isSafeToken(header.id) else {
            return fail(nil, IPCErrorBody(code: .malformedRequest, args: ["field": "id"]), malformed: true)
        }
        let id = header.id
        guard IPCProtocol.supports(header.v) else {
            return fail(id, IPCErrorBody(code: .unsupportedProtocolVersion,
                                         args: ["min": String(IPCProtocol.minimumSupportedVersion),
                                                "max": String(IPCProtocol.maximumSupportedVersion)]))
        }
        guard let method = IPCMethod(rawValue: header.method) else {
            return fail(id, IPCErrorBody(code: .unknownMethod))
        }
        guard header.v >= method.minimumVersion else {
            return fail(id, IPCErrorBody(code: .methodRequiresNewerProtocol, args: ["min_version": String(method.minimumVersion)]))
        }
        // M7-B: early refusal while a DerivedData cleanup is held. The authoritative check is inside the
        // coordinator (M7-B.1, H2); this one only answers sooner.
        if method == .workloadSubmit || method == .workloadStart, let cause = cleanup?.workloadBlockReason() {
            return fail(id, IPCErrorBody(code: .cleanupReserved, args: ["cause": cause], retryable: true)
                .compatible(withProtocol: header.v))
        }
        if method.requiresSession {
            guard let sid = context.sessionId else { return fail(id, IPCErrorBody(code: .sessionRequired)) }
            guard authority.isSessionActive(sid) else {
                context.sessionId = nil
                return fail(id, IPCErrorBody(code: .sessionNotActive))
            }
        }
        // Synthetic quarantine resolution stays test-only; production uses an approval (M4-B).
        if method == .poolResolveQuarantine, authority.namespaceKind != .test {
            return fail(id, IPCErrorBody(code: .notTestNamespace))
        }
        // Default namespace: mutations need the activated production scope (disabled by default).
        if let scope = method.productionScope {
            do { try authority.requireScope(scope) } catch let f as LeaseFailure { return fail(id, IPCErrorBody(f)) } catch {
                return fail(id, IPCErrorBody(code: .internalError))
            }
        }
        if let sid = context.sessionId { authority.noteActivity(sessionId: sid) }
        do {
            if method.isExpensiveRead {
                var ctx = context
                let out = try withExpensiveSlot { try dispatch(method, id: id, data: data, context: &ctx) }
                context = ctx
                return out
            }
            return try dispatch(method, id: id, data: data, context: &context)
        } catch let f as LeaseFailure {
            // M7-B.1: a v2–v4 client gets a code it can decode (v5-only codes become retryable `server_busy`).
            return fail(id, IPCErrorBody(f).compatible(withProtocol: header.v))
        } catch {
            return fail(id, IPCErrorBody(code: .internalError))
        }
    }

    private func dispatch(_ method: IPCMethod, id: String, data: Data, context: inout ConnectionContext) throws -> Outcome {
        switch method {
        case .daemonHello:
            return ok(id, HelloResult(protocolVersion: IPCProtocol.version,
                                      minimumSupportedVersion: IPCProtocol.minimumSupportedVersion,
                                      maximumSupportedVersion: IPCProtocol.maximumSupportedVersion,
                                      daemonVersion: SRMIdentity.version, namespaceKind: authority.namespaceKind,
                                      instanceId: authority.instanceId, maxRequestFrameBytes: limits.maxRequestFrameBytes,
                                      maxResponseFrameBytes: limits.maxResponseFrameBytes))
        case .daemonStatus:
            return ok(id, status())
        case .sessionOpen:
            guard context.sessionId == nil else { throw LeaseFailure(.invalidParams, ["reason": "session_attached"]) }
            let p = try params(SessionOpenParams.self, data)
            let result = try authority.openSession(p, peer: context.peer)
            context.sessionId = result.session.id
            return ok(id, result)
        case .sessionResume:
            guard context.sessionId == nil else { throw LeaseFailure(.invalidParams, ["reason": "session_attached"]) }
            let p = try params(SessionResumeParams.self, data)
            let session = try authority.resumeSession(p)
            context.sessionId = session.id
            return ok(id, SessionResult(session: session))
        case .sessionHeartbeat:
            return ok(id, SessionResult(session: try authority.heartbeat(sessionId: context.sessionId ?? "")))
        case .sessionClose:
            let session = try authority.closeSession(sessionId: context.sessionId ?? "")
            context.sessionId = nil
            return ok(id, SessionResult(session: session))
        case .sessionsList:
            let p = try params(ListParams.self, data)
            var state: SessionState?
            if let raw = p.state {
                guard let s = SessionState(rawValue: raw) else { throw LeaseFailure(.invalidParams, ["field": "state"]) }
                state = s
            }
            let limit = clampedLimit(p.limit)
            return ok(id, SessionsListResult(sessions: try read { try $0.sessions(state: state, limit: limit) }))
        case .poolList:
            let (pools, devices) = try authority.poolDevices()
            let mode: AuthorityMode = authority.recovery == nil ? .normal : .recovery
            // Enrolled real devices are managed: they are never also listed as unmanaged.
            var observed = snapshots.observedDevicesView(forDisplay: true)
            let managed = Set(devices.map(\.device.id))
            observed.devices.removeAll { managed.contains($0.udid) }
            return ok(id, PoolListResult(namespaceKind: authority.namespaceKind, mode: mode, pools: pools, devices: devices,
                                         observedUnmanaged: observed))
        case .leasesList:
            let p = try params(ListParams.self, data)
            var state: LeaseState?
            if let raw = p.state {
                guard let s = LeaseState(rawValue: raw) else { throw LeaseFailure(.invalidParams, ["field": "state"]) }
                state = s
            }
            if let sid = p.sessionId, !LeaseIdentifiers.isServerIdentifier(sid, prefix: LeaseIdentifiers.sessionPrefix) {
                throw LeaseFailure(.invalidIdentifier, ["field": "session_id"])
            }
            if let d = p.deviceId, !LeaseIdentifiers.isSafeToken(d) {
                throw LeaseFailure(.invalidIdentifier, ["field": "device_id"])
            }
            let limit = clampedLimit(p.limit)
            let leases = try read {
                try $0.leases(state: state, sessionId: p.sessionId, deviceId: p.deviceId, limit: limit)
            }
            return ok(id, LeasesListResult(leases: leases))
        case .leasesInspect:
            let p = try params(LeaseInspectParams.self, data)
            guard LeaseIdentifiers.isServerIdentifier(p.leaseId, prefix: LeaseIdentifiers.leasePrefix) else {
                throw LeaseFailure(.invalidIdentifier, ["field": "lease_id"])
            }
            let result = try read { s -> LeaseInspectResult? in
                guard let lease = try s.lease(p.leaseId) else { return nil }
                return LeaseInspectResult(lease: lease, device: try s.device(lease.deviceId),
                                          session: try s.session(lease.sessionId),
                                          events: try s.auditEvents(subject: lease.id, limit: 50))
            }
            guard let result else { throw LeaseFailure(.leaseNotFound) }
            return ok(id, result)
        case .leaseAcquire:
            let p = try params(AcquireParams.self, data)
            return ok(id, try authority.acquire(sessionId: context.sessionId ?? "", p))
        case .leaseRenew:
            let p = try params(LeaseFenceParams.self, data)
            return ok(id, try authority.renew(sessionId: context.sessionId ?? "", p))
        case .leaseRelease:
            let p = try params(LeaseFenceParams.self, data)
            return ok(id, try authority.release(sessionId: context.sessionId ?? "", p))
        case .leaseValidate:
            let p = try params(LeaseValidateParams.self, data)
            return ok(id, try authority.validate(sessionId: context.sessionId ?? "", p))
        case .queueStatus:
            let p = try params(QueueParams.self, data)
            return ok(id, try authority.queueStatus(sessionId: context.sessionId ?? "", queueId: p.queueId))
        case .queueCancel:
            let p = try params(QueueParams.self, data)
            return ok(id, try authority.queueCancel(sessionId: context.sessionId ?? "", queueId: p.queueId))
        case .resourcesSnapshot:
            return ok(id, ResourcesSnapshotResult(resources: snapshots.snapshotView(.resources),
                                                  storageVolume: snapshots.snapshotView(.storageVolume)))
        case .poolResolveQuarantine:
            let p = try params(DeviceParams.self, data)
            return ok(id, DeviceResult(device: try authority.resolveQuarantine(deviceId: p.deviceId)))
        case .policyStatus:
            return ok(id, try requireCoordinator().status())
        case .policyEvaluate:
            return ok(id, try requireCoordinator().evaluate(try params(PolicyEvaluateParams.self, data)))
        case .workloadsList:
            let p = try params(WorkloadsListParams.self, data)
            var state: WorkloadState?
            if let raw = p.state {
                guard let s = WorkloadState(rawValue: raw) else { throw LeaseFailure(.invalidParams, ["field": "state"]) }
                state = s
            }
            return ok(id, try requireCoordinator().list(state: state, limit: clampedLimit(p.limit)))
        case .workloadInspect:
            let p = try params(WorkloadInspectParams.self, data)
            return ok(id, WorkloadResult(workload: try requireCoordinator().inspect(p.workloadId), replayed: false))
        case .workloadSubmit:
            let p = try params(WorkloadSubmitParams.self, data)
            return ok(id, try requireCoordinator().submit(sessionId: context.sessionId ?? "", p))
        case .workloadStart:
            let p = try params(WorkloadMutationParams.self, data)
            return ok(id, try requireCoordinator().start(sessionId: context.sessionId ?? "", p))
        case .workloadComplete:
            let p = try params(WorkloadMutationParams.self, data)
            return ok(id, try requireCoordinator().complete(sessionId: context.sessionId ?? "", p))
        case .workloadCancel:
            let p = try params(WorkloadMutationParams.self, data)
            return ok(id, try requireCoordinator().cancel(sessionId: context.sessionId ?? "", p))
        case .workloadAttach:
            let p = try params(WorkloadAttachParams.self, data)
            return ok(id, try requireCoordinator().attach(sessionId: context.sessionId ?? "", p, callerPid: context.peer.pid))
        case .productionStatus:
            let counts = approvals?.counts() ?? (pending: 0, granted: 0)
            let executions = coordinator?.executionCounts() ?? (running: 0, orphaned: 0)
            return ok(id, ProductionStatusResult(
                namespaceKind: authority.namespaceKind, activation: authority.activation(), pendingApprovals: counts.pending,
                grantedApprovals: counts.granted, bootedDeviceIdleAttribution: DeviceEvidenceRules.bootedIdleAttributionEnabled,
                managedDevices: authority.managedDeviceIds().count, runningExecutions: executions.running,
                orphanedExecutions: executions.orphaned, legacyAuthority: authority.legacyAuthorityEvidence()))
        case .approvalRequest:
            let sid = context.sessionId ?? ""
            var p = try params(ApprovalRequestParams.self, data)
            try canonicalizeTarget(&p)
            if p.operation == .admitWorkload {
                guard try requireCoordinator().inspect(p.target).sessionId == sid else {
                    throw LeaseFailure(.approvalMismatch, ["field": "workload_session"])
                }
            }
            let kind = try? read { try $0.session(sid)?.clientKind }
            return ok(id, ApprovalResult(approval: try requireApprovals().request(p, sessionId: sid, requesterKind: kind ?? nil)))
        case .approvalList:
            let p = try params(ApprovalListParams.self, data)
            var state: ApprovalState?
            if let raw = p.state {
                guard let s = ApprovalState(rawValue: raw) else { throw LeaseFailure(.invalidParams, ["field": "state"]) }
                state = s
            }
            return ok(id, ApprovalListResult(approvals: try requireApprovals().list(state: state, limit: clampedLimit(p.limit))))
        case .approvalDecide:
            return ok(id, try decide(try params(ApprovalDecideParams.self, data), peer: context.peer))
        case .devicePower:
            let p = try params(DevicePowerParams.self, data)
            // M7-B.1 (H3): checked inside the authority (authorization only; reports stay allowed).
            let sid = context.sessionId ?? ""
            let book = try requireApprovals()
            var trusted = false
            if case .trusted = trustedSurface.verify(context.peer) { trusted = true }
            var observation = LeaseAuthority.PowerObservation(bootState: nil, hostReferences: nil, trackedExecution: false)
            if p.phase == .authorize {
                // Observed outside every lock; unknown values never authorize anything.
                if let inv = snapshots.deviceInventory(), inv.fresh { observation.bootState = inv.states[p.deviceId] }
                observation.hostReferences = processes?.evidenceScan().map {
                    DeviceEvidenceRules.hostReferences(udid: p.deviceId, processes: $0, excludingPID: context.peer.pid)
                }
                observation.trackedExecution = coordinator?.isDeviceBusy(p.deviceId) ?? false
            }
            return ok(id, try authority.power(sessionId: sid, p, trusted: trusted, observation: observation) { approvalId in
                _ = try book.consume(approvalId, operation: p.action.approvalOperation, target: p.deviceId, sessionId: sid)
            })
        case .cleanupReserve:
            let p = try params(CleanupReserveParams.self, data)
            try requireCleanupSurface(context.peer, claimed: p.surface)
            guard !p.operation.isOptimization else { throw LeaseFailure(.invalidParams, ["field": "operation"]) }
            let book = try requireCleanup()
            // D-158, D-290: the default (production) namespace follows the release gate. A development build cannot hold
            // production work even when it is open: the surface above belongs to the installation of this service.
            guard CleanupReleaseGate.grants(p.operation, target: p.target, in: authority.namespaceKind, released: authority.cleanupInDefaultNamespace,
                                            packageCaches: authority.packageCachesInDefaultNamespace) else {
                throw LeaseFailure(.cleanupNamespaceRefused)
            }
            try CleanupReservationBook.validate(p)
            let owner = Self.owner(context.peer, p.appInstanceId)
            // M7-B.1 (H2/H3): created under the authoritative lock of the conflicting transitions.
            let r: CleanupReservation
            switch p.kind {
            case .derivedData:
                r = try requireCoordinator().reserveCleanup(p, owner: owner, book: book)
            case .simulator:
                if p.operation.needsQuietSimulators { try requireQuiet(p.operation, target: p.target, peer: context.peer) }
                r = try authority.reserveCleanup(p, owner: owner, deviceBusy: coordinator?.isDeviceBusy(p.target) ?? false,
                                                 activeWorkloads: p.operation.coversAllSimulators ? activeWork() : 0, book: book)
                // The hold is visible now and stops new builds. One admitted between the count and the hold still counts.
                if p.operation.coversAllSimulators, case let n = activeWork(), n > 0 {
                    try? book.release(r.id, owner: owner, appInstanceId: p.appInstanceId)
                    throw LeaseFailure(.cleanupActiveWork, ["kind": "workload", "count": String(n)])
                }
            }
            return ok(id, CleanupReservationResult(reservation: r))
        case .cleanupBegin:
            let p = try params(CleanupBeginParams.self, data)
            try requireCleanupSurface(context.peer, claimed: p.surface)
            try requireCleanup().requireClass(p.reservationId, optimization: false)
            if p.operation.needsQuietSimulators, try requireCleanup().operation(p.reservationId) == p.operation {
                // Work that does not use Loadvian may have started since the hold was granted.
                try requireQuiet(p.operation, target: p.target, peer: context.peer)
            }
            let r = try requireCleanup().begin(p, owner: Self.owner(context.peer, p.appInstanceId))
            return ok(id, CleanupReservationResult(reservation: r.reservation, replayed: r.replayed))
        case .cleanupFinish:
            let p = try params(CleanupFinishParams.self, data)
            try requireCleanupSurface(context.peer, claimed: p.surface)
            try requireCleanup().requireClass(p.reservationId, optimization: false)
            let r = try requireCleanup().finish(p, owner: Self.owner(context.peer, p.appInstanceId))
            return ok(id, CleanupFinishResult(reservation: r.reservation, replayed: r.replayed))
        case .cleanupReconcile:
            let p = try params(CleanupReconcileParams.self, data)
            try requireCleanupSurface(context.peer, claimed: p.surface)
            try requireCleanup().requireClass(p.reservationId, optimization: false)
            try requireCleanup().reconcile(p, caller: Self.owner(context.peer, p.appInstanceId))
            return ok(id, CleanupReleaseResult(released: true))
        case .cleanupRelease:
            let p = try params(CleanupReleaseParams.self, data)
            try requireCleanupSurface(context.peer, claimed: p.surface)
            try requireCleanup().requireClass(p.reservationId, optimization: false)
            try requireCleanup().release(p.reservationId, owner: Self.owner(context.peer, p.appInstanceId),
                                         appInstanceId: p.appInstanceId)
            return ok(id, CleanupReleaseResult(released: true))
        case .cleanupList:
            try requireCleanupSurface(context.peer, claimed: nil)
            var list = try requireCleanup().listResult()
            list.executionAvailable = CleanupReleaseGate.grants(.deleteBuildProducts, target: nil, in: authority.namespaceKind,
                                                                released: authority.cleanupInDefaultNamespace)
            return ok(id, list)
        case .aiHistorySave, .aiHistoryList, .aiHistoryReset, .aiProjectsList, .aiProjectRegister, .aiProjectUnregister:
            return try aiHistory(method, id: id, data: data, peer: context.peer)
        case .aiHistorySummary:
            guard case .trusted = trustedSurface.verifyHistorySummary(context.peer) else { throw LeaseFailure(.untrustedApprovalSurface) }
            return ok(id, try historySummary())
        case .optimizationReserve, .optimizationBegin, .optimizationFinish, .optimizationReconcile, .optimizationList:
            return try optimization(method, id: id, data: data, peer: context.peer)
        }
    }

    static func owner(_ peer: PeerCredentials, _ appInstanceId: String) -> CleanupReservationBook.Owner {
        CleanupReservationBook.Owner(appInstanceId: appInstanceId, pid: peer.pid, startMicroseconds: peer.pidStartMicroseconds)
    }

    /// Cleanup reservations come only from the Loadvian app or `loadvian cleanup` (verified peer executable), and the
    /// caller must be what it says it is. MCP has no cleanup surface.
    private func requireCleanupSurface(_ peer: PeerCredentials, claimed: ApprovalSurface?) throws {
        guard case .trusted(let surface) = trustedSurface.verifyCleanup(peer), claimed == nil || claimed == surface else {
            throw LeaseFailure(.untrustedApprovalSurface)
        }
    }

    func requireCleanup() throws -> CleanupReservationBook {
        guard let cleanup else { throw LeaseFailure(.internalError, ["component": "cleanup"]) }
        return cleanup
    }

    // MARK: - Approvals (M4-B)

    /// Project authorizations name the canonical container path (symlinks resolved, must exist).
    private func canonicalizeTarget(_ p: inout ApprovalRequestParams) throws {
        guard p.operation == .authorizeProject else { return }
        let kind: BuildContainerKind = p.target.hasSuffix(".xcworkspace") ? .workspace : .project
        guard let canonical = ExecutionValidation.canonicalContainer(p.target, kind: kind) else {
            throw LeaseFailure(.executionInvalid, ["field": "target"])
        }
        p.target = canonical
    }

    /// A decision is accepted only from the trusted local surface (the Loadvian CLI's approval commands or
    /// SRMApp, verified by executable path and process identity). An MCP or agent connection is never
    /// trusted, whatever it claims. Activation, enrollment and quarantine resolution are applied here;
    /// the other operations are granted for a later, exactly matching use.
    private func decide(_ p0: ApprovalDecideParams, peer: PeerCredentials) throws -> ApprovalResult {
        guard case .trusted(let surface) = trustedSurface.verify(peer), surface == p0.surface else {
            throw LeaseFailure(.untrustedApprovalSurface)
        }
        let book = try requireApprovals()
        var p = p0
        if var r = p.request {
            try canonicalizeTarget(&r)
            p.request = r
        }
        let record = try book.beginDecision(p)
        if p.decision == .deny {
            return ApprovalResult(approval: book.finish(record.id, state: .denied, surface: surface) ?? record)
        }
        guard record.operation.appliesOnDecision else {
            return ApprovalResult(approval: book.finish(record.id, state: .granted, surface: surface) ?? record)
        }
        var device: ManagedDevice?
        var activation: ProductionActivation?
        do {
            switch record.operation {
            case .activateProduction:
                activation = try authority.setActivation(enabled: true, scopes: record.scope.scopes ?? [], approvalId: record.id)
            case .deactivateProduction:
                activation = try authority.setActivation(enabled: false, scopes: [], approvalId: record.id)
            case .enrollDevice:
                // Name and runtime come from the fresh inventory by exact UDID, never from the request.
                let view = snapshots.observedDevicesView()
                guard view.status == .fresh, let observed = view.devices.first(where: { $0.udid == record.target }) else {
                    throw LeaseFailure(.deviceNotObserved, ["device_id": record.target])
                }
                device = try authority.enrollDevice(udid: observed.udid, name: observed.name, pool: record.scope.pool ?? "",
                                                    deviceType: nil, runtime: observed.runtime, approvalId: record.id)
            case .unenrollDevice:
                device = try authority.unenrollDevice(udid: record.target, approvalId: record.id)
            case .resolveQuarantine:
                device = try authority.resolveQuarantineUser(udid: record.target, approvalId: record.id)
            default:
                throw LeaseFailure(.internalError, ["component": "approval"])
            }
        } catch let f as LeaseFailure {
            book.finish(record.id, state: .revoked, surface: surface, reason: f.code)
            throw f
        }
        let applied = book.finish(record.id, state: .applied, surface: surface) ?? record
        if record.operation == .deactivateProduction { book.revokeAll(reason: .productionDeactivated) }
        return ApprovalResult(approval: applied, device: device, activation: activation)
    }

    private func requireApprovals() throws -> ApprovalBook {
        guard let approvals else { throw LeaseFailure(.internalError, ["component": "approvals"]) }
        return approvals
    }

    private func requireCoordinator() throws -> WorkloadCoordinator {
        guard let coordinator else { throw LeaseFailure(.internalError, ["component": "coordinator"]) }
        return coordinator
    }
}
