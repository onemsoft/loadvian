import Darwin
import Foundation

public struct DirectoryCheckError: Error, Sendable, Hashable, CustomStringConvertible {
    public enum Kind: String, Sendable {
        case missing
        case notDirectory = "not_directory"
        case symlink
        case ownerMismatch = "owner_mismatch"
        case insecurePermissions = "insecure_permissions"
        case createFailed = "create_failed"
        case statFailed = "stat_failed"
    }

    public var kind: Kind
    public var errnoValue: Int32

    public init(_ kind: Kind, errno: Int32 = 0) {
        self.kind = kind
        self.errnoValue = errno
    }

    public var description: String { "directory \(kind.rawValue) errno=\(errnoValue)" }
}

/// Private per-user directories (state, runtime). Existing directories are validated, never
/// re-permissioned: a directory with group/other access or a foreign owner is refused.
public enum SecureDirectory {
    public static func ensure(_ path: String, create: Bool) throws {
        var st = stat()
        if lstat(path, &st) != 0 {
            let e = errno
            guard e == ENOENT else { throw DirectoryCheckError(.statFailed, errno: e) }
            guard create else { throw DirectoryCheckError(.missing) }
            guard mkdir(path, 0o700) == 0 else { throw DirectoryCheckError(.createFailed, errno: errno) }
            guard lstat(path, &st) == 0 else { throw DirectoryCheckError(.statFailed, errno: errno) }
        }
        try validate(st)
    }

    static func validate(_ st: stat) throws {
        let type = st.st_mode & S_IFMT
        if type == S_IFLNK { throw DirectoryCheckError(.symlink) }
        guard type == S_IFDIR else { throw DirectoryCheckError(.notDirectory) }
        guard st.st_uid == geteuid() else { throw DirectoryCheckError(.ownerMismatch) }
        guard st.st_mode & 0o077 == 0 else { throw DirectoryCheckError(.insecurePermissions) }
    }
}

public enum InstanceLockError: Error, Sendable, Hashable {
    /// Another process holds the lock: a daemon is already running for this state directory.
    case alreadyRunning(holderPID: Int32?)
    case openFailed(errno: Int32)
    case lockFailed(errno: Int32)
    /// The lock path is not a private, single-link regular file owned by this user.
    case unsafeLockFile
}

/// Single-instance guard: an exclusive, non-blocking `flock` on `<state>/loadviand.lock`. The kernel
/// releases it when the holder exits for any reason, so a crashed daemon never blocks a restart.
/// The lock file is never deleted.
public final class InstanceLock: @unchecked Sendable {
    private var fd: Int32
    public let path: String

    private init(fd: Int32, path: String) {
        self.fd = fd
        self.path = path
    }

    public static func acquire(path: String) throws -> InstanceLock {
        let fd = open(path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw InstanceLockError.openFailed(errno: errno) }
        // F-11: the lock must be our own private regular file with a single link (no hard-link
        // substitution, no foreign or shared file). It is never re-permissioned or replaced.
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_uid == geteuid(), st.st_mode & 0o077 == 0,
              st.st_nlink == 1 else {
            close(fd)
            throw InstanceLockError.unsafeLockFile
        }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            let e = errno
            let holder = readPID(fd)
            close(fd)
            if e == EWOULDBLOCK { throw InstanceLockError.alreadyRunning(holderPID: holder) }
            throw InstanceLockError.lockFailed(errno: e)
        }
        // Diagnostic only: the PID is informational and is never used to signal anything.
        let text = Array("\(getpid())\n".utf8)
        _ = ftruncate(fd, 0)
        _ = text.withUnsafeBytes { pwrite(fd, $0.baseAddress, text.count, 0) }
        return InstanceLock(fd: fd, path: path)
    }

    static func readPID(_ fd: Int32) -> Int32? {
        var buffer = [UInt8](repeating: 0, count: 16)
        let n = buffer.withUnsafeMutableBytes { pread(fd, $0.baseAddress, 16, 0) }
        guard n > 0 else { return nil }
        return Int32(String(decoding: buffer.prefix(n), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Reads the PID recorded by the current holder without taking the lock (status display only).
    public static func recordedPID(path: String) -> Int32? {
        let fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        return readPID(fd)
    }

    public func release() {
        guard fd >= 0 else { return }
        _ = flock(fd, LOCK_UN)
        close(fd)
        fd = -1
    }

    deinit { release() }
}

public enum StaleSocketError: Error, Sendable, Hashable {
    /// Something answers on the socket although we hold the instance lock: never touched.
    case inUse
    /// The path exists but is not a socket owned by this user: never touched.
    case unexpectedNode
    case removeFailed(errno: Int32)
}

/// Device and inode of a socket node, recorded at creation so that cleanup removes only that node.
public struct NodeIdentity: Sendable, Hashable {
    public var device: UInt64
    public var inode: UInt64

    init(_ st: stat) {
        device = UInt64(bitPattern: Int64(st.st_dev))
        inode = UInt64(st.st_ino)
    }
}

public enum StaleSocket {
    /// Removes a leftover socket node from a previous daemon. Called only while holding the
    /// instance lock, only inside the validated private runtime directory, only for a socket node
    /// owned by this user that refuses connections. Any other file is left alone.
    ///
    /// F-11: the parent directory is opened once (`O_DIRECTORY|O_NOFOLLOW`) and validated; the node
    /// is examined and removed relative to that descriptor (`fstatat`/`unlinkat`), and its device and
    /// inode are re-checked immediately before removal. If `expected` is given (shutdown cleanup),
    /// only that exact node is removed. A same-user process can still race between the last check
    /// and `unlinkat`; the private 0700 directory is the actual boundary (same user = same trust).
    public static func clear(path: String, expected: NodeIdentity? = nil) throws {
        let dir = (path as NSString).deletingLastPathComponent
        let name = (path as NSString).lastPathComponent
        guard !dir.isEmpty, !name.isEmpty, name != ".", name != ".." else { throw StaleSocketError.unexpectedNode }
        let dfd = open(dir, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dfd >= 0 else {
            if errno == ENOENT { return }
            throw StaleSocketError.unexpectedNode
        }
        defer { close(dfd) }
        var dst = stat()
        guard fstat(dfd, &dst) == 0, dst.st_uid == geteuid(), dst.st_mode & 0o077 == 0 else {
            throw StaleSocketError.unexpectedNode
        }
        var st = stat()
        guard fstatat(dfd, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno == ENOENT { return }
            throw StaleSocketError.unexpectedNode
        }
        guard st.st_mode & S_IFMT == S_IFSOCK, st.st_uid == geteuid() else { throw StaleSocketError.unexpectedNode }
        let identity = NodeIdentity(st)
        if let expected, expected != identity { throw StaleSocketError.unexpectedNode }
        if expected == nil, let fd = try? UnixSocket.connect(path: path) {
            close(fd)
            throw StaleSocketError.inUse
        }
        var again = stat()
        guard fstatat(dfd, name, &again, AT_SYMLINK_NOFOLLOW) == 0, NodeIdentity(again) == identity,
              again.st_mode & S_IFMT == S_IFSOCK, again.st_uid == geteuid() else {
            throw StaleSocketError.unexpectedNode
        }
        guard unlinkat(dfd, name, 0) == 0 else { throw StaleSocketError.removeFailed(errno: errno) }
    }

    /// Identity of an existing socket node (no symlink following).
    public static func identity(path: String) -> NodeIdentity? {
        var st = stat()
        guard lstat(path, &st) == 0, st.st_mode & S_IFMT == S_IFSOCK else { return nil }
        return NodeIdentity(st)
    }
}

/// Default locations. Every path can be overridden; tests always use isolated temporary directories.
public enum SRMPaths {
    public static let socketFileName = "loadviand.sock"
    public static let lockFileName = "loadviand.lock"
    public static let databaseFileName = "authority.sqlite3"

    /// `~/Library/Application Support/Loadvian/authority` (D-115).
    public static func defaultStateDirectory() -> String {
        applicationSupport() + "/Loadvian/authority"
    }

    static func applicationSupport() -> String {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?.path
            ?? (NSHomeDirectory() + "/Library/Application Support")
    }

    /// Per-user temporary directory (`confstr(_CS_DARWIN_USER_TEMP_DIR)`) + `loadvian`, short enough for
    /// the 104-byte `sun_path` limit.
    public static func defaultRuntimeDirectory() -> String {
        var tmp = NSTemporaryDirectory()
        while tmp.hasSuffix("/") { tmp.removeLast() }
        return tmp + "/loadvian"
    }

    public static func defaultSocketPath() -> String { defaultRuntimeDirectory() + "/" + socketFileName }
}

/// Locations of the pre-rename product (working title "Simulator Resource Manager", `srmd`), D-115.
/// Read-only knowledge: nothing here ever creates, moves, copies, rewrites or deletes legacy state.
/// They are production territory for test-namespace isolation and are probed so that a renamed daemon
/// never coordinates the same host while a legacy daemon is running.
public enum LegacyPaths {
    public static let socketFileName = "srmd.sock"
    public static let lockFileName = "srmd.lock"

    /// `~/Library/Application Support/SimulatorResourceManager/authority`.
    public static func stateDirectory() -> String { SRMPaths.applicationSupport() + "/SimulatorResourceManager/authority" }

    /// `$TMPDIR/srm`.
    public static func runtimeDirectory() -> String {
        var tmp = NSTemporaryDirectory()
        while tmp.hasSuffix("/") { tmp.removeLast() }
        return tmp + "/srm"
    }
}

/// Read-only detection of a running legacy authority (`srmd`) and of legacy state (D-115).
public enum LegacyAuthorityProbe {
    public enum Evidence: String, Sendable, Hashable {
        /// The legacy instance lock is held by a live process.
        case lockHeld = "legacy_lock_held"
        /// A process accepts connections on the legacy socket.
        case socketListening = "legacy_socket_listening"
    }

    /// Evidence that a legacy daemon is running, or nil. Fails closed: a lock that exists but cannot be
    /// probed counts as held. Opens the lock file read-only (never creates it) and only tests a shared
    /// lock, released immediately; connects to the legacy socket and closes without sending anything.
    public static func runningLegacyDaemon(stateDirectory: String = LegacyPaths.stateDirectory(),
                                           runtimeDirectory: String = LegacyPaths.runtimeDirectory()) -> Evidence? {
        let lockPath = stateDirectory + "/" + LegacyPaths.lockFileName
        var st = stat()
        if lstat(lockPath, &st) == 0 {
            let fd = open(lockPath, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
            guard fd >= 0 else { return .lockHeld }
            defer { close(fd) }
            if flock(fd, LOCK_SH | LOCK_NB) != 0 { return .lockHeld }
            _ = flock(fd, LOCK_UN)
        }
        let socketPath = runtimeDirectory + "/" + LegacyPaths.socketFileName
        if StaleSocket.identity(path: socketPath) != nil, let fd = try? UnixSocket.connect(path: socketPath) {
            close(fd)
            return .socketListening
        }
        return nil
    }

    /// Whether legacy authority state exists (reported only; never read, migrated or deleted).
    public static func legacyStatePresent(stateDirectory: String = LegacyPaths.stateDirectory()) -> Bool {
        var st = stat()
        return lstat(stateDirectory, &st) == 0
    }
}

/// Token bucket per connection (monotonic clock).
public struct RateLimiter: Sendable {
    public let ratePerSecond: Double
    public let burst: Double
    private var tokens: Double
    private var lastNanoseconds: UInt64

    public init(ratePerSecond: Double, burst: Double, nowNanoseconds: UInt64) {
        self.ratePerSecond = ratePerSecond
        self.burst = max(burst, 1)
        tokens = max(burst, 1)
        lastNanoseconds = nowNanoseconds
    }

    public mutating func allow(nowNanoseconds: UInt64) -> Bool {
        let elapsed = nowNanoseconds > lastNanoseconds ? Double(nowNanoseconds - lastNanoseconds) / 1e9 : 0
        lastNanoseconds = max(lastNanoseconds, nowNanoseconds)
        tokens = min(burst, tokens + elapsed * ratePerSecond)
        guard tokens >= 1 else { return false }
        tokens -= 1
        return true
    }
}
