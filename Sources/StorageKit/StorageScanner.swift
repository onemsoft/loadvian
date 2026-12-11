import Foundation
import SRMCore

/// Which observation level host conditions allow (storage-intelligence.md §4).
public enum ObservationLevel: String, Sendable, Hashable, Codable {
    /// Detailed bounded traversal is allowed (pressure is known and normal).
    case detailed
    /// Lightweight inventory only: root metadata, one-level entry counts, simulator and runtime inventory.
    case lightweight
    /// Only existence checks and volume capacity; no directory listing at all.
    case minimal
}

public enum ScanPolicy {
    /// Detailed scans need known, normal pressure. Warning, critical and unknown pressure refuse them;
    /// there is deliberately no force option.
    public static func detailedScanRefusal(_ pressure: MemoryPressureState) -> DiagnosticError? {
        switch pressure {
        case .normal: return nil
        case .warning, .critical:
            return DiagnosticError(code: .unsafeConditions,
                                   message: "detailed storage scan refused: memory pressure is \(pressure.label); retry when it is normal",
                                   context: ["pressure": pressure.label])
        case .unknown:
            return DiagnosticError(code: .unsafeConditions,
                                   message: "detailed storage scan refused: memory pressure is unknown (never treated as normal)",
                                   context: ["pressure": pressure.label])
        }
    }

    /// The richest observation level allowed for a pressure state.
    public static func level(for pressure: MemoryPressureState) -> ObservationLevel {
        switch pressure {
        case .normal: .detailed
        case .warning: .lightweight
        case .critical, .unknown: .minimal
        }
    }
}

/// Detailed-scan admission (M8-B D-175, extended in M8-E D-190 to close TD-M8B-01).
///
/// Two layers, both required:
/// 1. In-process flag: one detailed traversal per process (developer storage and AI inventory share it).
/// 2. Cross-process OS lock: an exclusive, non-blocking `flock` on a fixed per-user file
///    `<DARWIN_USER_TEMP_DIR>/loadvian-admission/scan-admission.lock`. Every Loadvian process (app, CLI,
///    MCP-invoked CLI) takes it before traversing, so separate processes cannot overlap. The kernel releases
///    it when the holder closes the descriptor or exits for any reason (crash, kill, cancellation), so a dead
///    owner never leaves a stale lock. The file is never deleted and holds only the holder PID (diagnostic,
///    never used to signal). The directory comes from `confstr`, not from `TMPDIR` or any argument, so the
///    path is not user-controlled. No IPC message and no daemon involvement: protocol 5 is unchanged.
///
/// The lock is host-scoped, not namespace-scoped, on purpose: it protects host I/O and memory, which a
/// test-namespace process consumes as much as a production one. It stores no namespace state.
/// Any failure to validate or lock the file fails closed (the scan is refused, never run unguarded).
public final class ScanAdmission: @unchecked Sendable {
    /// Fails closed: without a per-user temp directory the lock directory is empty and every scan is refused.
    /// Settable only inside this module and by `@testable` unit tests, which replace it with an in-process
    /// admission so that parallel test workers do not contend for the real per-user lock. Never configurable
    /// from arguments, environment or files.
    nonisolated(unsafe) public internal(set) static var shared = ScanAdmission(lockDirectory: ScanAdmission.defaultLockDirectory() ?? "")
    public static let lockFileName = "scan-admission.lock"

    private let lock = NSLock()
    private var held = false
    private var fd: Int32 = -1
    /// nil: in-process admission only (isolated unit tests).
    public let lockDirectory: String?

    public init(lockDirectory: String?) {
        self.lockDirectory = lockDirectory
    }

    /// Stable reason codes in `DiagnosticError.context["reason"]`.
    public enum Reason: String, Sendable {
        case busyInProcess = "scan_busy_in_process"
        case busyOtherProcess = "scan_busy_other_process"
        case lockUnavailable = "scan_admission_unavailable"
    }

    public static let busy = DiagnosticError(code: .unsafeConditions,
                                             message: "another detailed storage scan is already running in this process",
                                             context: ["reason": Reason.busyInProcess.rawValue])

    public static func busyElsewhere(holderPID: Int32?) -> DiagnosticError {
        var context = ["reason": Reason.busyOtherProcess.rawValue]
        if let holderPID { context["holder_pid"] = String(holderPID) }
        return DiagnosticError(code: .unsafeConditions,
                               message: "another Loadvian process is already running a detailed storage scan; retry when it finishes",
                               context: context)
    }

    static func unavailable(_ detail: String) -> DiagnosticError {
        DiagnosticError(code: .unsafeConditions,
                        message: "detailed storage scan refused: the cross-process scan admission lock is unavailable (\(detail))",
                        context: ["reason": Reason.lockUnavailable.rawValue])
    }

    /// `<per-user temp>/loadvian-admission`, from `confstr(_CS_DARWIN_USER_TEMP_DIR)` (not `TMPDIR`).
    public static func defaultLockDirectory() -> String? {
        let size = confstr(_CS_DARWIN_USER_TEMP_DIR, nil, 0)
        guard size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, size) > 0 else { return nil }
        var dir = String(cString: buffer)
        while dir.hasSuffix("/") { dir.removeLast() }
        guard dir.hasPrefix("/") else { return nil }
        return dir + "/loadvian-admission"
    }

    /// Takes both layers or throws a busy / unavailable error. Atomic: either both are held or neither.
    public func acquire() throws(DiagnosticError) {
        lock.lock()
        defer { lock.unlock() }
        if held { throw Self.busy }
        if let lockDirectory {
            fd = try Self.lockFile(directory: lockDirectory)
        }
        held = true
    }

    /// Compatibility wrapper (M8-B callers and tests).
    public func tryAcquire() -> Bool {
        do { try acquire(); return true } catch { return false }
    }

    public func release() {
        lock.withLock {
            if fd >= 0 {
                _ = flock(fd, LOCK_UN)
                close(fd)
                fd = -1
            }
            held = false
        }
    }

    public var isHeld: Bool { lock.withLock { held } }

    /// Read-only probe for presentation (never takes the lock): whether another process currently holds it.
    /// Fails open to "not busy" only for display; the real admission is always `acquire()`.
    public func otherProcessHolds() -> Bool {
        guard let lockDirectory, !isHeld else { return false }
        let path = lockDirectory + "/" + Self.lockFileName
        let fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        if flock(fd, LOCK_SH | LOCK_NB) != 0 { return errno == EWOULDBLOCK }
        _ = flock(fd, LOCK_UN)
        return false
    }

    /// Opens and locks `<directory>/scan-admission.lock` (M8-F.1 hardening, D-198).
    ///
    /// The directory is opened once with `O_DIRECTORY | O_NOFOLLOW` and validated through that descriptor
    /// (`fstat`); the lock file is then opened relative to it (`openat`, `O_NOFOLLOW`), so replacing the
    /// directory with a symlink or another directory between the check and the open cannot redirect the lock.
    /// Ancestors are the system `/var` link and the per-user temp directory (owned by this user, `0700`);
    /// a process of the same user that can replace them could equally kill the scanner, so they are outside
    /// the threat model. Nothing here unlinks, renames or re-permissions the file: an active lock file is
    /// never removed or replaced by Loadvian. The descriptor is `O_CLOEXEC`, so child processes never inherit
    /// the lock, and it lives until `release()` (or process exit, when the kernel drops it).
    static func lockFile(directory: String) throws(DiagnosticError) -> Int32 {
        guard directory.hasPrefix("/") else { throw unavailable("no_user_temp_directory") }
        if mkdir(directory, 0o700) != 0, errno != EEXIST { throw unavailable("directory") }
        let dfd = open(directory, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dfd >= 0 else { throw unavailable("unsafe_directory") }
        defer { close(dfd) }
        var st = stat()
        // Private directory of this user, never re-permissioned.
        guard fstat(dfd, &st) == 0, st.st_mode & S_IFMT == S_IFDIR, st.st_uid == geteuid(), st.st_mode & 0o077 == 0 else {
            throw unavailable("unsafe_directory")
        }
        let fd = openat(dfd, lockFileName, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw unavailable("open") }
        var fst = stat()
        guard fstat(fd, &fst) == 0, fst.st_mode & S_IFMT == S_IFREG, fst.st_uid == geteuid(),
              fst.st_mode & 0o077 == 0, fst.st_nlink == 1 else {
            close(fd)
            throw unavailable("unsafe_lock_file")
        }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            let e = errno
            let holder = readPID(fd)
            close(fd)
            if e == EWOULDBLOCK { throw busyElsewhere(holderPID: holder) }
            throw unavailable("flock")
        }
        // Still the file named in the directory (not unlinked meanwhile by an outside actor): a lock on an
        // unlinked inode would not exclude a process that creates a fresh file.
        var named = stat()
        guard fstatat(dfd, lockFileName, &named, AT_SYMLINK_NOFOLLOW) == 0,
              named.st_dev == fst.st_dev, named.st_ino == fst.st_ino else {
            _ = flock(fd, LOCK_UN)
            close(fd)
            throw unavailable("lock_file_replaced")
        }
        let text = Array("\(getpid())\n".utf8)
        _ = ftruncate(fd, 0)
        _ = text.withUnsafeBytes { pwrite(fd, $0.baseAddress, text.count, 0) }
        return fd
    }

    static func readPID(_ fd: Int32) -> Int32? {
        var buffer = [UInt8](repeating: 0, count: 16)
        let n = buffer.withUnsafeMutableBytes { pread(fd, $0.baseAddress, 16, 0) }
        guard n > 0 else { return nil }
        return Int32(String(decoding: buffer.prefix(n), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    deinit {
        if fd >= 0 {
            _ = flock(fd, LOCK_UN)
            close(fd)
        }
    }
}

/// One allowed root to scan in detail.
public struct ScanRequest: Sendable, Hashable {
    public var root: StorageRoot
    /// Absolute canonical path of the root (resolved by `StorageRootResolver`).
    public var path: String

    public init(root: StorageRoot, path: String) {
        self.root = root
        self.path = path
    }
}

/// Runs detailed scans one at a time with a shared budget, cooperative cancellation and periodic
/// pressure checks. A second concurrent scan on the same scanner is refused.
public actor StorageScanner {
    private let pressure: @Sendable () -> MemoryPressureState
    private let monotonicNanoseconds: @Sendable () -> UInt64
    private let walker = FileTreeScanner()
    private var running = false
    private let admission: ScanAdmission
    /// Pressure readings taken during the last scan (for tests and reports).
    public private(set) var pressureChecks = 0

    public init(pressure: @escaping @Sendable () -> MemoryPressureState,
                monotonicNanoseconds: @escaping @Sendable () -> UInt64 = { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) },
                admission: ScanAdmission = .shared) {
        self.pressure = pressure
        self.monotonicNanoseconds = monotonicNanoseconds
        self.admission = admission
    }

    /// Scans the requests sequentially. Throws `unsafe_conditions` before starting when pressure is not
    /// normal; once started, a pressure change stops the scan and returns partial results.
    public func scan(_ requests: [ScanRequest], budget: ScanBudget,
                     progress: (@Sendable (ScanProgress) -> Void)? = nil) throws(DiagnosticError) -> [TreeScanResult] {
        guard !running else {
            throw DiagnosticError(code: .unsafeConditions, message: "another detailed storage scan is already running")
        }
        pressureChecks = 1
        if let refusal = ScanPolicy.detailedScanRefusal(pressure()) { throw refusal }
        try admission.acquire()
        // Re-checked after admission (D-198): pressure may have changed while the lock was being taken.
        if let refusal = ScanPolicy.detailedScanRefusal(pressure()) {
            admission.release()
            throw refusal
        }
        pressureChecks = 2
        running = true
        defer {
            running = false
            admission.release()
        }

        let start = monotonicNanoseconds()
        var results: [TreeScanResult] = []
        var used = 0
        var stopped: ScanStopReason?
        for request in requests {
            if let stop = stopped {
                results.append(TreeScanResult(rootID: request.root.id, groups: [:], total: GroupTally(), stopReason: stop,
                                              incompleteReasons: ["not_started"], rootError: nil, durationSeconds: 0,
                                              peakOpenDirectories: 0, hardLinkIdentitiesRetained: 0))
                continue
            }
            var checks = 0
            let r = walker.scan(
                rootID: request.root.id, rootPath: request.path, groupDepth: request.root.groupDepth, budget: budget,
                entriesAlreadyUsed: used, startNanoseconds: start, monotonicNanoseconds: monotonicNanoseconds,
                shouldStop: {
                    if Task.isCancelled { return .cancelled }
                    checks += 1
                    return self.pressureIsSafe() ? nil : .pressureUnsafe
                },
                progress: progress)
            pressureChecks += checks
            used += r.total.stats.entries
            stopped = r.stopReason
            results.append(r)
        }
        return results
    }

    private nonisolated func pressureIsSafe() -> Bool {
        ScanPolicy.detailedScanRefusal(pressure()) == nil
    }
}
