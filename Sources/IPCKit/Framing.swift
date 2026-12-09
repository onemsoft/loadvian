import Darwin
import Foundation

public enum FrameError: Error, Sendable, Hashable {
    /// Peer closed the connection cleanly between frames.
    case closed
    /// Peer closed in the middle of a frame.
    case truncated
    /// Declared length exceeds the limit (the payload is never read or allocated).
    case tooLarge(declared: UInt32, limit: Int)
    /// Zero-length frame.
    case empty
    /// No new frame started within the idle timeout.
    case idleTimeout
    /// A started frame did not complete within the frame timeout.
    case frameTimeout
    case io(errno: Int32)
    /// The caller asked to stop (daemon shutdown).
    case cancelled
}

/// Length-prefixed framing: 4-byte big-endian payload length, then the payload.
public enum FrameCodec {
    public static func encode(_ payload: Data, limit: Int) throws -> Data {
        guard !payload.isEmpty else { throw FrameError.empty }
        guard payload.count <= limit, payload.count <= Int(UInt32.max) else {
            throw FrameError.tooLarge(declared: UInt32(clamping: payload.count), limit: limit)
        }
        var out = Data(capacity: payload.count + IPCProtocol.headerBytes)
        let n = UInt32(payload.count)
        out.append(UInt8((n >> 24) & 0xff))
        out.append(UInt8((n >> 16) & 0xff))
        out.append(UInt8((n >> 8) & 0xff))
        out.append(UInt8(n & 0xff))
        out.append(payload)
        return out
    }

    public static func decodeLength(_ header: [UInt8]) -> UInt32 {
        precondition(header.count == IPCProtocol.headerBytes)
        return UInt32(header[0]) << 24 | UInt32(header[1]) << 16 | UInt32(header[2]) << 8 | UInt32(header[3])
    }

    /// Pure decoder for an in-memory buffer (tests, fuzzing). Returns the payload and bytes consumed,
    /// or nil if more bytes are needed.
    public static func decode(_ buffer: [UInt8], limit: Int) throws -> (payload: [UInt8], consumed: Int)? {
        guard buffer.count >= IPCProtocol.headerBytes else { return nil }
        let length = decodeLength(Array(buffer[0..<IPCProtocol.headerBytes]))
        guard length > 0 else { throw FrameError.empty }
        guard Int(length) <= limit else { throw FrameError.tooLarge(declared: length, limit: limit) }
        let total = IPCProtocol.headerBytes + Int(length)
        guard buffer.count >= total else { return nil }
        return (Array(buffer[IPCProtocol.headerBytes..<total]), total)
    }
}

/// Blocking frame I/O on a socket with poll()-based timeouts. One reader per connection.
public enum FrameIO {
    static func monotonicMilliseconds() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1_000_000 }

    /// Reads exactly `count` bytes before `deadline` (monotonic ms). `waitSlice` bounds each poll so
    /// `shouldStop` is re-checked regularly.
    static func readExactly(_ fd: Int32, count: Int, deadline: UInt64, startedFrame: Bool,
                            shouldStop: () -> Bool) -> Result<[UInt8], FrameError> {
        var buffer = [UInt8](repeating: 0, count: count)
        var got = 0
        while got < count {
            if shouldStop() { return .failure(.cancelled) }
            let now = monotonicMilliseconds()
            guard now < deadline else { return .failure(startedFrame || got > 0 ? .frameTimeout : .idleTimeout) }
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let slice = Int32(min(deadline - now, 250))
            let ready = poll(&pfd, 1, slice)
            if ready < 0 {
                if errno == EINTR { continue }
                return .failure(.io(errno: errno))
            }
            if ready == 0 { continue }
            let n = buffer.withUnsafeMutableBytes { raw in
                Darwin.read(fd, raw.baseAddress!.advanced(by: got), count - got)
            }
            if n == 0 { return .failure(startedFrame || got > 0 ? .truncated : .closed) }
            if n < 0 {
                if errno == EINTR || errno == EAGAIN { continue }
                return .failure(.io(errno: errno))
            }
            got += n
        }
        return .success(buffer)
    }

    /// Reads one frame. The idle timeout applies until the first header byte arrives; after that the
    /// whole frame must complete within the frame timeout (slow-loris protection).
    public static func readFrame(_ fd: Int32, limit: Int, idleTimeoutMilliseconds: Int, frameTimeoutMilliseconds: Int,
                                 shouldStop: () -> Bool = { false }) -> Result<Data, FrameError> {
        let start = monotonicMilliseconds()
        // Wait for the first byte with the idle timeout.
        let first = readExactly(fd, count: 1, deadline: start + UInt64(max(idleTimeoutMilliseconds, 1)),
                                startedFrame: false, shouldStop: shouldStop)
        guard case .success(let b0) = first else { return first.map { Data($0) } }
        let frameDeadline = monotonicMilliseconds() + UInt64(max(frameTimeoutMilliseconds, 1))
        let rest = readExactly(fd, count: IPCProtocol.headerBytes - 1, deadline: frameDeadline, startedFrame: true,
                               shouldStop: shouldStop)
        guard case .success(let b123) = rest else { return rest.map { Data($0) } }
        let length = FrameCodec.decodeLength(b0 + b123)
        guard length > 0 else { return .failure(.empty) }
        guard Int(length) <= limit else { return .failure(.tooLarge(declared: length, limit: limit)) }
        let body = readExactly(fd, count: Int(length), deadline: frameDeadline, startedFrame: true, shouldStop: shouldStop)
        return body.map { Data($0) }
    }

    /// One non-blocking write attempt (rejection paths, F-09): never waits; returns false if the
    /// whole frame could not be written at once.
    public static func writeOnce(_ fd: Int32, _ data: Data) -> Bool {
        let flags = fcntl(fd, F_GETFL)
        if flags >= 0 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }
        let n = data.withUnsafeBytes { raw in Darwin.write(fd, raw.baseAddress!, data.count) }
        return n == data.count
    }

    /// Writes all bytes before the timeout; never raises SIGPIPE (SO_NOSIGPIPE is set on every socket).
    public static func writeAll(_ fd: Int32, _ data: Data, timeoutMilliseconds: Int) -> Result<Void, FrameError> {
        let deadline = monotonicMilliseconds() + UInt64(max(timeoutMilliseconds, 1))
        var sent = 0
        let total = data.count
        while sent < total {
            let now = monotonicMilliseconds()
            guard now < deadline else { return .failure(.frameTimeout) }
            var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            let ready = poll(&pfd, 1, Int32(min(deadline - now, 250)))
            if ready < 0 {
                if errno == EINTR { continue }
                return .failure(.io(errno: errno))
            }
            if ready == 0 { continue }
            let n = data.withUnsafeBytes { raw in Darwin.write(fd, raw.baseAddress!.advanced(by: sent), total - sent) }
            if n < 0 {
                if errno == EINTR || errno == EAGAIN { continue }
                return .failure(.io(errno: errno))
            }
            sent += n
        }
        return .success(())
    }
}
