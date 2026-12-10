import Darwin
import Foundation

public struct SocketError: Error, Sendable, Hashable, CustomStringConvertible {
    public enum Kind: String, Sendable {
        case pathTooLong = "path_too_long"
        case system
        case timeout
        case closed
    }

    public var kind: Kind
    public var operation: String
    public var errnoValue: Int32

    public init(_ kind: Kind, _ operation: String, errno: Int32 = 0) {
        self.kind = kind
        self.operation = operation
        self.errnoValue = errno
    }

    public var description: String { "\(operation): \(kind.rawValue) errno=\(errnoValue)" }
}

public struct PeerCredentials: Sendable, Hashable, Codable {
    public var uid: UInt32
    public var gid: UInt32
    /// From `LOCAL_PEERPID`; nil if unavailable. Attribution only, except for the M4-B trusted approval
    /// surface, which additionally binds it to the process start time and executable path.
    public var pid: Int32?
    /// Process start time (µs since 1970) for PID-reuse protection; nil if unreadable.
    public var pidStartMicroseconds: Int64?

    public init(uid: UInt32, gid: UInt32, pid: Int32?, pidStartMicroseconds: Int64?) {
        self.uid = uid
        self.gid = gid
        self.pid = pid
        self.pidStartMicroseconds = pidStartMicroseconds
    }
}

extension PeerCredentials {
    /// Process identity used for per-client resource limits (F-09): pid + start time, or the uid
    /// when the pid is unknown. Attribution only; it is never an authentication boundary.
    public var processKey: String {
        if let pid, let start = pidStartMicroseconds { return "p\(pid)@\(start)" }
        return "u\(uid)"
    }
}

/// Thin POSIX wrappers for AF_UNIX stream sockets on Darwin. No TCP, no network.
public enum UnixSocket {
    /// Usable bytes in `sockaddr_un.sun_path` including the terminating NUL (104 on Darwin).
    public static var maxPathBytes: Int { MemoryLayout.size(ofValue: sockaddr_un().sun_path) }

    static func address(_ path: String) throws -> sockaddr_un {
        let bytes = Array(path.utf8)
        guard !bytes.isEmpty, bytes.count < maxPathBytes else { throw SocketError(.pathTooLong, "address") }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, b) in bytes.enumerated() { raw[i] = b }
            raw[bytes.count] = 0
        }
        return addr
    }

    static func configure(_ fd: Int32) {
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        var one: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    }

    /// Serialises the process-wide umask change around `bind` (F-11).
    private static let bindLock = NSLock()

    /// Creates, binds and listens. The node is created under umask 077 (never visible with wider
    /// permissions) and chmod'ed to 0600; the enclosing directory (0700, owner-checked) is the
    /// primary access control.
    public static func listen(path: String, backlog: Int32 = 64) throws -> Int32 {
        var addr = try address(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SocketError(.system, "socket", errno: errno) }
        configure(fd)
        let bound = bindLock.withLock { () -> Int32 in
            let previous = umask(0o077)
            defer { umask(previous) }
            return withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
            }
        }
        guard bound == 0 else {
            let e = errno
            close(fd)
            throw SocketError(.system, "bind", errno: e)
        }
        _ = chmod(path, 0o600)
        guard Darwin.listen(fd, backlog) == 0 else {
            let e = errno
            close(fd)
            throw SocketError(.system, "listen", errno: e)
        }
        return fd
    }

    /// Connects to a Unix socket. A connect to a stale node fails with ECONNREFUSED or ENOENT.
    public static func connect(path: String) throws -> Int32 {
        var addr = try address(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SocketError(.system, "socket", errno: errno) }
        configure(fd)
        let r = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard r == 0 else {
            let e = errno
            close(fd)
            throw SocketError(.system, "connect", errno: e)
        }
        return fd
    }

    /// Waits up to `timeoutMilliseconds` for a connection; returns nil on timeout.
    public static func accept(_ listener: Int32, timeoutMilliseconds: Int32) throws -> Int32? {
        var pfd = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
        let ready = poll(&pfd, 1, timeoutMilliseconds)
        if ready == 0 { return nil }
        if ready < 0 {
            if errno == EINTR { return nil }
            throw SocketError(.system, "poll", errno: errno)
        }
        let fd = Darwin.accept(listener, nil, nil)
        guard fd >= 0 else {
            if errno == EINTR || errno == EAGAIN || errno == ECONNABORTED { return nil }
            throw SocketError(.system, "accept", errno: errno)
        }
        configure(fd)
        return fd
    }

    public static func peerCredentials(_ fd: Int32) -> PeerCredentials? {
        var uid: uid_t = 0
        var gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0 else { return nil }
        var pid: pid_t = 0
        var len = socklen_t(MemoryLayout<pid_t>.size)
        // SOL_LOCAL = 0, LOCAL_PEERPID = 0x002 (<sys/un.h>).
        let gotPID = getsockopt(fd, 0, 0x002, &pid, &len) == 0 && pid > 0
        let start = gotPID ? ProcessInfoReader.startMicroseconds(pid: pid) : nil
        return PeerCredentials(uid: uid, gid: gid, pid: gotPID ? pid : nil, pidStartMicroseconds: start)
    }
}

/// Reads per-process facts with libproc. Used for peer attribution and daemon self-metrics.
public enum ProcessInfoReader {
    public static func startMicroseconds(pid: Int32) -> Int64? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Int64(clamping: info.pbi_start_tvsec) &* 1_000_000 &+ Int64(clamping: info.pbi_start_tvusec)
    }

    /// True if `pid` exists and still has the recorded start time (guards against PID reuse).
    public static func isAlive(pid: Int32, recordedStartMicroseconds: Int64?) -> Bool {
        guard let current = startMicroseconds(pid: pid) else { return false }
        guard let recordedStartMicroseconds else { return true }
        return current == recordedStartMicroseconds
    }

    public static func selfMetrics() -> DaemonProcessMetrics {
        let pid = getpid()
        var usage = rusage_info_v4()
        let rc = withUnsafeMutablePointer(to: &usage) { ptr in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        var taskInfo = proc_taskinfo()
        let tsize = Int32(MemoryLayout<proc_taskinfo>.size)
        let gotTask = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &taskInfo, tsize) == tsize
        var tb = mach_timebase_info_data_t()
        _ = mach_timebase_info(&tb)
        let toSeconds: (UInt64) -> Double = { ticks in
            let ns = tb.denom == 0 ? Double(ticks) : Double(ticks) * Double(tb.numer) / Double(tb.denom)
            return ns / 1e9
        }
        return DaemonProcessMetrics(
            pid: pid,
            physFootprintBytes: rc == 0 ? usage.ri_phys_footprint : nil,
            residentBytes: rc == 0 ? usage.ri_resident_size : (gotTask ? taskInfo.pti_resident_size : nil),
            userCPUSeconds: rc == 0 ? toSeconds(usage.ri_user_time) : nil,
            systemCPUSeconds: rc == 0 ? toSeconds(usage.ri_system_time) : nil,
            threadCount: gotTask ? Int(taskInfo.pti_threadnum) : nil)
    }
}
