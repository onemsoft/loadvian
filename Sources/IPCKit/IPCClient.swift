import Darwin
import Foundation
import SRMCore

public enum IPCClientError: Error, Sendable, Hashable {
    /// No daemon listens on the socket (ENOENT / ECONNREFUSED).
    case daemonNotRunning
    case socket(SocketError)
    case frame(FrameError)
    /// The response was not valid protocol JSON or did not match the request.
    case invalidResponse
    case encodingFailed
}

/// Synchronous client for one connection. Not thread-safe; one request at a time.
public final class IPCClient {
    private var fd: Int32
    private var counter = 0
    public let limits: IPCLimits
    public let timeoutMilliseconds: Int

    public init(socketPath: String, timeoutMilliseconds: Int = 10_000, limits: IPCLimits = .standard) throws(IPCClientError) {
        do {
            fd = try UnixSocket.connect(path: socketPath)
        } catch let e as SocketError {
            if e.errnoValue == ENOENT || e.errnoValue == ECONNREFUSED { throw .daemonNotRunning }
            throw .socket(e)
        } catch {
            throw .daemonNotRunning
        }
        self.limits = limits
        self.timeoutMilliseconds = timeoutMilliseconds
    }

    deinit { close() }

    public func close() {
        if fd >= 0 {
            Darwin.close(fd)
            fd = -1
        }
    }

    /// Sends raw bytes (tests: partial, oversized and malformed frames).
    public func sendRaw(_ data: Data) -> Result<Void, FrameError> {
        FrameIO.writeAll(fd, data, timeoutMilliseconds: timeoutMilliseconds)
    }

    public func readRawFrame() -> Result<Data, FrameError> {
        FrameIO.readFrame(fd, limit: limits.maxResponseFrameBytes, idleTimeoutMilliseconds: timeoutMilliseconds,
                          frameTimeoutMilliseconds: timeoutMilliseconds)
    }

    /// Performs one request. Transport failures throw; protocol errors return `.failure`.
    public func call<P: Encodable, R: Decodable>(_ method: IPCMethod, _ params: P, as _: R.Type = R.self,
                                                 version: Int = IPCProtocol.version) throws(IPCClientError)
        -> Result<R, IPCErrorBody> {
        counter += 1
        let correlation = "c\(getpid())-\(counter)"
        let request = IPCRequest(v: version, id: correlation, method: method, params: params)
        let payload: Data
        do { payload = try SRMJSON.encoder(pretty: false).encode(request) } catch { throw .encodingFailed }
        let frame: Data
        do { frame = try FrameCodec.encode(payload, limit: limits.maxRequestFrameBytes) } catch {
            throw .frame((error as? FrameError) ?? .empty)
        }
        if case .failure(let e) = sendRaw(frame) { throw .frame(e) }
        let data: Data
        switch readRawFrame() {
        case .success(let d): data = d
        case .failure(let e): throw .frame(e)
        }
        let response: IPCDecodedResponse<R>
        do { response = try SRMJSON.decoder().decode(IPCDecodedResponse<R>.self, from: data) } catch {
            throw .invalidResponse
        }
        if response.id != nil, response.id != correlation { throw .invalidResponse }
        if response.ok, let result = response.result { return .success(result) }
        if let error = response.error { return .failure(error) }
        throw .invalidResponse
    }
}
