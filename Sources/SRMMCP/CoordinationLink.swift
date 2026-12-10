import Foundation
import IPCKit
import LeaseKit

/// Failure of a coordination call, mapped to a stable machine-readable code for tool results.
enum LinkError: Error, Sendable {
    case noSession
    case sessionAlreadyOpen
    /// The daemon is a default-namespace daemon whose production coordination the user has not
    /// activated (M4-B; disabled by default).
    case productionMutationsDisabled
    case daemonNotRunning
    /// The connection carrying the bound session broke; the daemon ended the session and released
    /// everything it held (`holder_lost`).
    case sessionLost
    case transport(String)
    case daemon(IPCErrorBody)
}

/// Snapshot of this MCP server's own coordination session (never contains the token).
struct LinkStatus: Sendable {
    var sessionId: String?
    var namespaceKind: String?
    var lastLoss: String?
}

/// Owns the one persistent daemon connection that carries this MCP server's coordination session.
///
/// The session is opened with `bindToConnection: true`: it lives exactly as long as this connection,
/// so if the agent or this process disappears, the daemon ends the session and releases every
/// reservation and lease it held. The session token returned by `session.open` is discarded at once;
/// it is never stored, logged or returned to a tool (a bound session needs no resume).
/// All calls are serialized by the actor; a heartbeat keeps the connection inside the daemon's idle limit.
actor CoordinationLink {
    let socketPath: String
    private var client: IPCClient?
    private var sessionId: String?
    private var namespaceKind: String?
    private var sequence: Int64 = 0
    private var heartbeat: Task<Void, Never>?
    private var lastLoss: String?

    init(socketPath: String) { self.socketPath = socketPath }

    var status: LinkStatus { LinkStatus(sessionId: sessionId, namespaceKind: namespaceKind, lastLoss: lastLoss) }

    func open(label: String?) -> Result<(sessionId: String, namespaceKind: String, heartbeatMs: Int64), LinkError> {
        if sessionId != nil { return .failure(.sessionAlreadyOpen) }
        let c: IPCClient
        do { c = try IPCClient(socketPath: socketPath) } catch {
            return .failure(error == .daemonNotRunning ? .daemonNotRunning : .transport("\(error)"))
        }
        do {
            let hello: HelloResult
            switch try c.call(.daemonHello, EmptyParams(), as: HelloResult.self) {
            case .success(let h): hello = h
            case .failure(let e): c.close(); return .failure(.daemon(e))
            }
            let kind = hello.namespaceKind ?? .default
            if kind != .test {
                // M4-B: a default-namespace daemon accepts coordination only after the user activated
                // production on a trusted surface. The MCP server can never activate it.
                guard case .success(let s) = try c.call(.productionStatus, EmptyParams(), as: ProductionStatusResult.self),
                      s.activation.enabled else {
                    c.close()
                    return .failure(.productionMutationsDisabled)
                }
            }
            let params = SessionOpenParams(label: label ?? "loadvian-mcp", clientKind: "mcp", bindToConnection: true,
                                           expectedNamespaceKind: kind)
            switch try c.call(.sessionOpen, params, as: SessionOpenResult.self) {
            case .success(let r):
                // The token is intentionally dropped here (bound session, F-07).
                client = c
                sessionId = r.session.id
                namespaceKind = kind.rawValue
                sequence = r.session.lastRequestSequence
                lastLoss = nil
                startHeartbeat(intervalMs: r.heartbeatIntervalMilliseconds)
                return .success((r.session.id, kind.rawValue, r.heartbeatIntervalMilliseconds))
            case .failure(let e):
                c.close()
                return .failure(.daemon(e))
            }
        } catch {
            c.close()
            return .failure(error == .daemonNotRunning ? .daemonNotRunning : .transport("\(error)"))
        }
    }

    /// Closes the session (its reservations and leases end `session_closed`) and the connection.
    func close() -> Result<String, LinkError> {
        guard let c = client, let id = sessionId else { return .failure(.noSession) }
        let result: Result<String, LinkError>
        do {
            switch try c.call(.sessionClose, EmptyParams(), as: SessionResult.self) {
            case .success: result = .success(id)
            case .failure(let e): result = .failure(.daemon(e))
            }
        } catch {
            result = .success(id) // the connection is gone: the daemon ends the bound session anyway
        }
        reset(loss: nil)
        return result
    }

    /// Next per-session sequence for lease mutations (protocol v2 idempotency).
    func nextSequence() -> Int64 {
        sequence += 1
        return sequence
    }

    func call<P: Encodable & Sendable, R: Decodable & Sendable>(_ method: IPCMethod, _ params: P, as _: R.Type)
        -> Result<R, LinkError> {
        guard let c = client, sessionId != nil else {
            return .failure(lastLoss != nil ? .sessionLost : .noSession)
        }
        do {
            switch try c.call(method, params, as: R.self) {
            case .success(let r): return .success(r)
            case .failure(let e):
                if [.sessionNotFound, .sessionNotActive, .sessionExpired, .sessionLifetimeExceeded].contains(e.code) { reset(loss: e.code.rawValue) }
                return .failure(.daemon(e))
            }
        } catch {
            reset(loss: "daemon_disconnected")
            return .failure(.sessionLost)
        }
    }

    private func beat() {
        guard let c = client, sessionId != nil else { return }
        do {
            if case .failure(let e) = try c.call(.sessionHeartbeat, EmptyParams(), as: SessionResult.self) {
                reset(loss: e.code.rawValue)
            }
        } catch {
            reset(loss: "daemon_disconnected")
        }
    }

    private func startHeartbeat(intervalMs: Int64) {
        heartbeat?.cancel()
        // Stay well inside the daemon's 30 s connection idle limit as well as the session idle deadline.
        let ms = max(1_000, min(intervalMs, 10_000))
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(ms))
                if Task.isCancelled { return }
                await self?.beat()
            }
        }
    }

    private func reset(loss: String?) {
        heartbeat?.cancel()
        heartbeat = nil
        client?.close()
        client = nil
        if sessionId != nil, let loss { lastLoss = loss }
        sessionId = nil
        namespaceKind = nil
        sequence = 0
    }
}
