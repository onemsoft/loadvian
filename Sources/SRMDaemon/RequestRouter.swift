import Foundation
import IPCKit
import LeaseKit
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
    let status: @Sendable () -> DaemonStatusResult

    public init(authority: LeaseAuthority, snapshots: SnapshotCache, limits: IPCLimits,
                status: @escaping @Sendable () -> DaemonStatusResult) {
        self.authority = authority
        self.snapshots = snapshots
        self.limits = limits
        self.status = status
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
            ?? Data(#"{"v":1,"ok":false,"error":{"code":"internal_error","args":{},"retryable":false}}"#.utf8)
    }

    private func ok<R: Encodable>(_ id: String, _ result: R) -> Outcome {
        Outcome(payload: encode(IPCResponse(id: id, result: result)), malformed: false)
    }

    private func fail(_ id: String?, _ error: IPCErrorBody, malformed: Bool = false) -> Outcome {
        Outcome(payload: errorPayload(id, error), malformed: malformed)
    }

    private func params<P: Decodable>(_ type: P.Type, _ data: Data) throws -> P {
        do {
            return try SRMJSON.decoder().decode(IPCParamsEnvelope<P>.self, from: data).params
        } catch {
            throw LeaseFailure(.invalidParams)
        }
    }

    private func store() throws -> StateStore {
        guard let s = authority.store else { throw LeaseFailure(.storeUnavailable) }
        return s
    }

    /// Read helper: SQLite failures become structured errors.
    private func read<T>(_ body: () throws -> T) throws -> T {
        do {
            return try body()
        } catch let f as LeaseFailure {
            throw f
        } catch let e as SQLiteError {
            throw LeaseFailure(e.kind == .busy ? .storeBusy : .internalError)
        } catch {
            throw LeaseFailure(.internalError)
        }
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
        if method.requiresSession {
            guard let sid = context.sessionId else { return fail(id, IPCErrorBody(code: .sessionRequired)) }
            guard authority.isSessionActive(sid) else {
                context.sessionId = nil
                return fail(id, IPCErrorBody(code: .sessionNotActive))
            }
        }
        if method.isLeaseMutation, authority.namespaceKind != .test {
            return fail(id, IPCErrorBody(code: .notTestNamespace))
        }
        if let sid = context.sessionId { authority.noteActivity(sessionId: sid) }
        do {
            return try dispatch(method, id: id, data: data, context: &context)
        } catch let f as LeaseFailure {
            return fail(id, IPCErrorBody(f))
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
            let s = try store()
            return ok(id, SessionsListResult(sessions: try read { try s.sessions(state: state, limit: clampedLimit(p.limit)) }))
        case .poolList:
            let (pools, devices) = try authority.poolDevices()
            let mode: AuthorityMode = authority.recovery == nil ? .normal : .recovery
            return ok(id, PoolListResult(namespaceKind: authority.namespaceKind, mode: mode, pools: pools, devices: devices,
                                         observedUnmanaged: snapshots.observedDevicesView()))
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
            let s = try store()
            let leases = try read {
                try s.leases(state: state, sessionId: p.sessionId, deviceId: p.deviceId, limit: clampedLimit(p.limit))
            }
            return ok(id, LeasesListResult(leases: leases))
        case .leasesInspect:
            let p = try params(LeaseInspectParams.self, data)
            guard LeaseIdentifiers.isServerIdentifier(p.leaseId, prefix: LeaseIdentifiers.leasePrefix) else {
                throw LeaseFailure(.invalidIdentifier, ["field": "lease_id"])
            }
            let s = try store()
            guard let lease = try read({ try s.lease(p.leaseId) }) else { throw LeaseFailure(.leaseNotFound) }
            let device = try read { try s.device(lease.deviceId) }
            let session = try read { try s.session(lease.sessionId) }
            let events = try read { try s.auditEvents(subject: lease.id, limit: 50) }
            return ok(id, LeaseInspectResult(lease: lease, device: device, session: session, events: events))
        case .leaseAcquire:
            let p = try params(AcquireParams.self, data)
            return ok(id, try authority.acquire(sessionId: context.sessionId ?? "", p))
        case .leaseRenew:
            let p = try params(LeaseFenceParams.self, data)
            return ok(id, try authority.renew(sessionId: context.sessionId ?? "", p))
        case .leaseRelease:
            let p = try params(LeaseFenceParams.self, data)
            return ok(id, try authority.release(sessionId: context.sessionId ?? "", p))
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
        }
    }
}
