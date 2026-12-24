import Darwin
import Dispatch
import Foundation
import IPCKit
import LeaseKit

/// Why a daemon call could not produce a protocol answer. Language-independent; the app renders it.
public enum DaemonCallFailure: Error, Sendable, Hashable {
    /// No daemon listens on the socket (ENOENT / ECONNREFUSED).
    case notRunning
    /// The daemon answered `daemon.hello` but supports no protocol version this app speaks.
    case incompatible(daemonMinimum: Int, daemonMaximum: Int)
    /// Connect, read or write did not finish in time, or the connection broke mid-request.
    case timeout
    /// Any other transport or decoding problem (invalid response, frame error).
    case transport(String)
    /// The daemon answered with a structured protocol error.
    case protocolError(IPCErrorBody)

    public var isConnectionLoss: Bool {
        switch self {
        case .notRunning, .timeout, .transport: true
        case .incompatible, .protocolError: false
        }
    }
}

/// A negotiated connection: the daemon's hello and the request version this app will use.
public struct NegotiatedProtocol: Sendable, Hashable {
    public var hello: HelloResult
    public var requestVersion: Int

    public init(hello: HelloResult, requestVersion: Int) {
        self.hello = hello
        self.requestVersion = requestVersion
    }

    /// Protocol v3 (Phase 05) adds policy and workload observation.
    public var supportsCoordination: Bool { requestVersion >= 3 }
    /// Protocol v4 (M4-B) adds production activation, approvals and real executions.
    public var supportsProduction: Bool { requestVersion >= 4 }
}

/// Pure protocol negotiation: the highest version both sides support, or nil.
public enum ProtocolNegotiation {
    public static let clientMinimum = IPCProtocol.minimumSupportedVersion
    public static let clientMaximum = IPCProtocol.maximumSupportedVersion

    public static func version(daemonMinimum: Int, daemonMaximum: Int) -> Int? {
        let high = min(clientMaximum, daemonMaximum)
        let low = max(clientMinimum, daemonMinimum)
        return high >= low ? high : nil
    }
}

/// One Unix-socket connection to `loadviand`, used from Swift concurrency without blocking the main actor
/// or the cooperative pool: every blocking socket operation runs on a private serial queue, one
/// request at a time, each bounded by `timeoutMilliseconds`. The connection is opened lazily, the
/// protocol is negotiated with `daemon.hello`, and a broken connection is dropped so the next call
/// reconnects. This is a client only: it never decides anything the daemon decides.
public final class DaemonTransport: @unchecked Sendable {
    public let socketPath: String
    public let timeoutMilliseconds: Int
    private let queue: DispatchQueue
    // Accessed only on `queue`.
    private var client: IPCClient?
    private var negotiated: NegotiatedProtocol?

    public init(socketPath: String, timeoutMilliseconds: Int = 3_000, label: String = "loadvian.app.transport") {
        self.socketPath = socketPath
        self.timeoutMilliseconds = timeoutMilliseconds
        queue = DispatchQueue(label: label, qos: .utility)
    }

    deinit { client?.close() }

    /// Connects (if needed) and returns the negotiated protocol.
    public func connect() async -> Result<NegotiatedProtocol, DaemonCallFailure> {
        await onQueue { self.ensureConnectedLocked() }
    }

    /// Performs one request with the negotiated version. A transport failure closes the connection.
    public func call<P: Encodable & Sendable, R: Decodable & Sendable>(_ method: IPCMethod, _ params: P,
                                                                     as type: R.Type = R.self) async
        -> Result<R, DaemonCallFailure> {
        await onQueue { () -> Result<R, DaemonCallFailure> in
            // The daemon closes idle connections (30 s); a reused connection that turns out closed
            // is retried once on a fresh connection. A fresh connection is never retried.
            let reused = self.client != nil
            let first = self.attemptLocked(method, params, type)
            if reused, case .failure(.transport("connection_closed")) = first {
                return self.attemptLocked(method, params, type)
            }
            return first
        }
    }

    private func attemptLocked<P: Encodable, R: Decodable>(_ method: IPCMethod, _ params: P, _ type: R.Type)
        -> Result<R, DaemonCallFailure> {
        let negotiated: NegotiatedProtocol
        switch ensureConnectedLocked() {
        case .success(let n): negotiated = n
        case .failure(let f): return .failure(f)
        }
        guard method.minimumVersion <= negotiated.requestVersion else {
            return .failure(.protocolError(IPCErrorBody(code: .methodRequiresNewerProtocol)))
        }
        return performLocked(method, params, type, version: negotiated.requestVersion)
    }

    /// Closes the connection. A later call reconnects.
    public func disconnect() async {
        await onQueue { self.dropLocked() }
    }

    // MARK: - Queue-confined

    private func onQueue<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: body()) }
        }
    }

    private func ensureConnectedLocked() -> Result<NegotiatedProtocol, DaemonCallFailure> {
        if let negotiated, client != nil { return .success(negotiated) }
        dropLocked()
        let c: IPCClient
        do {
            c = try IPCClient(socketPath: socketPath, timeoutMilliseconds: timeoutMilliseconds)
        } catch {
            return .failure(Self.map(error))
        }
        client = c
        // `daemon.hello` exists in every supported version; ask with the lowest one we speak.
        let hello: HelloResult
        switch performLocked(.daemonHello, EmptyParams(), HelloResult.self, version: ProtocolNegotiation.clientMinimum) {
        case .success(let h): hello = h
        case .failure(let f):
            dropLocked()
            return .failure(f)
        }
        guard let v = ProtocolNegotiation.version(daemonMinimum: hello.minimumSupportedVersion,
                                                  daemonMaximum: hello.maximumSupportedVersion) else {
            dropLocked()
            return .failure(.incompatible(daemonMinimum: hello.minimumSupportedVersion,
                                          daemonMaximum: hello.maximumSupportedVersion))
        }
        let n = NegotiatedProtocol(hello: hello, requestVersion: v)
        negotiated = n
        return .success(n)
    }

    private func performLocked<P: Encodable, R: Decodable>(_ method: IPCMethod, _ params: P, _: R.Type,
                                                           version: Int) -> Result<R, DaemonCallFailure> {
        guard let client else { return .failure(.notRunning) }
        do {
            switch try client.call(method, params, as: R.self, version: version) {
            case .success(let r): return .success(r)
            case .failure(let body): return .failure(.protocolError(body))
            }
        } catch {
            dropLocked()
            return .failure(Self.map(error))
        }
    }

    private func dropLocked() {
        client?.close()
        client = nil
        negotiated = nil
    }

    static func map(_ error: IPCClientError) -> DaemonCallFailure {
        switch error {
        case .daemonNotRunning: .notRunning
        case .frame(.idleTimeout), .frame(.frameTimeout): .timeout
        // A broken pipe is seen only while sending: the service had closed the idle connection and got no whole request (S-3008).
        case .frame(.closed), .frame(.truncated), .frame(.io(errno: EPIPE)): .transport("connection_closed")
        case .frame(let f): .transport("frame_\(f)")
        case .socket(let s): s.kind == .timeout ? .timeout : .transport("socket_\(s.kind.rawValue)")
        case .invalidResponse: .transport("invalid_response")
        case .encodingFailed: .transport("encoding_failed")
        }
    }
}
