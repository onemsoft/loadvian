import Darwin
import Foundation
import IPCKit

/// One same-user process as the daemon observes it (M4-B). Observation only: the daemon never
/// signals, suspends or terminates any process.
public struct ObservedProcess: Sendable, Hashable {
    public var pid: Int32
    public var startMicroseconds: Int64
    public var arguments: [String]
    /// Only `SRM_*` variables (execution markers); every other environment value is discarded
    /// during parsing and never stored. macOS does not expose the environment of every process
    /// (verified in the M4-B pilot: none for `xcrun`/`xcodebuild`), and children inherit it, so a
    /// marker is only *related-process* evidence, never the identity of a build.
    public var markers: [String: String]
    /// Executable path from `KERN_PROCARGS2` (nil when unreadable).
    public var executablePath: String?
    /// Parent pid (`pbi_ppid`), for process-tree relationship evidence.
    public var parentPid: Int32?

    public init(pid: Int32, startMicroseconds: Int64, arguments: [String], markers: [String: String] = [:],
                executablePath: String? = nil, parentPid: Int32? = nil) {
        self.pid = pid
        self.startMicroseconds = startMicroseconds
        self.arguments = arguments
        self.markers = markers
        self.executablePath = executablePath
        self.parentPid = parentPid
    }

    /// Whether any argument mentions the device UDID (case-insensitive), or the process carries it as
    /// its execution marker.
    public func references(udid: String) -> Bool {
        if markers[ExecutionMarker.deviceId]?.caseInsensitiveCompare(udid) == .orderedSame { return true }
        let needle = udid.uppercased()
        return arguments.contains { $0.uppercased().contains(needle) }
    }

    /// A process of the simulated device itself (its `launchd_sim` tree from the runtime root, or an
    /// app installed in the device's data container). These are the device, not host-side work.
    /// The real executable path is checked as well as `argv[0]`: the device's `launchd_sim` runs with
    /// `argv[0] == "launchd_sim"` (M4-B simulator pilot), so `argv[0]` alone counted the device itself
    /// as a host reference and refused every shutdown.
    public func isInDevice(udid: String) -> Bool {
        let device = "/CORESIMULATOR/DEVICES/" + udid.uppercased() + "/"
        return [executablePath, arguments.first].contains { exe in
            guard let exe else { return false }
            return exe.contains("/RuntimeRoot/") || exe.uppercased().contains(device)
        }
    }
}

public enum ProcessLiveness: Sendable, Hashable {
    /// The pid exists with the expected start time.
    case alive
    /// Positive evidence: no process with this pid and start time exists.
    case gone
    /// Could not be determined (treated as alive by every caller).
    case unknown
}

public protocol ProcessObserving: Sendable {
    /// Liveness of one exact process identity (pid + start time guards against pid reuse).
    func liveness(pid: Int32, startMicroseconds: Int64) -> ProcessLiveness
    /// Same-user processes with their arguments and `SRM_*` markers. Nil when enumeration failed:
    /// callers must then treat workload state as unknown, never as idle.
    func scan() -> [ObservedProcess]?
    /// The same, for decisions that need the absence of work (M9-R1, D-223): nil as well when a process that may be
    /// work exists but could not be read. A gap in the evidence is unknown, never idle.
    func evidenceScan() -> [ObservedProcess]?
    /// The uid owning `pid`, when readable.
    func owner(pid: Int32) -> UInt32?
    /// One same-user process with executable, arguments and parent; nil when it does not exist or its
    /// arguments are momentarily unreadable (e.g. during `exec`): callers treat nil as unknown.
    func inspect(pid: Int32) -> ObservedProcess?
}

public extension ProcessObserving {
    func evidenceScan() -> [ObservedProcess]? { scan() }
}

/// libproc / sysctl implementation. Reads `KERN_PROCARGS2` of same-user processes only.
public struct DarwinProcessObserver: ProcessObserving {
    public let uid: UInt32
    private let selfPID: Int32

    public init() {
        uid = getuid()
        selfPID = getpid()
    }

    static func bsdInfo(_ pid: Int32) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info
    }

    static func start(_ info: proc_bsdinfo) -> Int64 {
        Int64(clamping: info.pbi_start_tvsec) &* 1_000_000 &+ Int64(clamping: info.pbi_start_tvusec)
    }

    /// Start time of a pid in microseconds (for clients attaching their own child process).
    public static func startMicroseconds(pid: Int32) -> Int64? { bsdInfo(pid).map(start) }

    public func liveness(pid: Int32, startMicroseconds: Int64) -> ProcessLiveness {
        guard pid > 0 else { return .gone }
        guard let info = Self.bsdInfo(pid) else {
            if kill(pid, 0) == -1, errno == ESRCH { return .gone }
            return .unknown
        }
        return Self.start(info) == startMicroseconds ? .alive : .gone
    }

    public func owner(pid: Int32) -> UInt32? { Self.bsdInfo(pid)?.pbi_uid }

    /// One process that was listed, as far as it could be read.
    enum Reading {
        case process(ObservedProcess)
        /// Exited, a zombie, or a process of another user that is not a known simulator tool.
        case irrelevant
        case unreadable
    }

    /// Reads one listed process. A process that is just starting or ending is often unreadable for a moment, so a
    /// failure is tried again before it counts.
    static func read(_ pid: Int32, uid: UInt32, attempts: Int = 4) -> Reading {
        for attempt in 0..<attempts {
            if attempt > 0 { usleep(15_000) }
            var short = proc_bsdshortinfo()
            let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &short, size) == size else {
                // Zombies and ended processes answer ESRCH; anything else says nothing.
                if errno == ESRCH || (kill(pid, 0) != 0 && errno == ESRCH) { return .irrelevant }
                continue
            }
            if short.pbsi_status == UInt32(SZOMB) { return .irrelevant }
            guard short.pbsi_uid == uid else {
                // The arguments of another user's process are private: a simulator tool there may use any device.
                let name = withUnsafeBytes(of: &short.pbsi_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
                return DeviceEvidenceRules.simulatorTools.contains(name) ? .unreadable : .irrelevant
            }
            if let info = bsdInfo(pid), let parsed = procArgs(pid), !parsed.truncated {
                return .process(ObservedProcess(pid: pid, startMicroseconds: start(info), arguments: parsed.arguments,
                                                markers: parsed.markers, executablePath: parsed.executablePath,
                                                parentPid: Int32(bitPattern: info.pbi_ppid)))
            }
        }
        return .unreadable
    }

    public func evidenceScan() -> [ObservedProcess]? {
        guard let pids = Self.listPIDs() else { return nil }
        return Self.evidence(pids.filter { $0 != selfPID }) { Self.read($0, uid: uid) }
    }

    static func evidence(_ pids: [Int32], read: (Int32) -> Reading) -> [ObservedProcess]? {
        var out: [ObservedProcess] = []
        for pid in pids {
            switch read(pid) {
            case .process(let p): out.append(p)
            case .irrelevant: break
            case .unreadable: return nil
            }
        }
        return out
    }

    private static func listPIDs() -> [Int32]? {
        let n = proc_listallpids(nil, 0)
        guard n > 0 else { return nil }
        var pids = [pid_t](repeating: 0, count: Int(n) + 64)
        let got = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        guard got > 0 else { return nil }
        return pids.prefix(Int(got)).filter { $0 > 0 }
    }

    public func scan() -> [ObservedProcess]? {
        guard let pids = Self.listPIDs() else { return nil }
        var out: [ObservedProcess] = []
        for pid in pids where pid != selfPID {
            guard let info = Self.bsdInfo(pid), info.pbi_uid == uid else { continue }
            guard let parsed = Self.procArgs(pid) else { continue }
            out.append(ObservedProcess(pid: pid, startMicroseconds: Self.start(info), arguments: parsed.arguments,
                                       markers: parsed.markers, executablePath: parsed.executablePath,
                                       parentPid: Int32(bitPattern: info.pbi_ppid)))
        }
        return out
    }

    public func inspect(pid: Int32) -> ObservedProcess? {
        guard pid > 0, let info = Self.bsdInfo(pid), info.pbi_uid == uid, let parsed = Self.procArgs(pid) else { return nil }
        return ObservedProcess(pid: pid, startMicroseconds: Self.start(info), arguments: parsed.arguments,
                               markers: parsed.markers, executablePath: parsed.executablePath,
                               parentPid: Int32(bitPattern: info.pbi_ppid))
    }

    static func procArgs(_ pid: Int32) -> ProcArgs2.Parsed? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size, size <= 1 << 20 else { return nil }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0 else { return nil }
        return ProcArgs2.parse(Array(buf.prefix(size)))
    }
}

/// `KERN_PROCARGS2` layout: `argc` (Int32), exec path, NUL padding, `argc` NUL-terminated arguments,
/// then NUL-terminated `KEY=value` environment strings. Only `SRM_*` environment entries are kept.
public enum ProcArgs2 {
    public struct Parsed: Sendable, Hashable {
        public var arguments: [String]
        public var markers: [String: String]
        public var executablePath: String? = nil
        /// Fewer arguments than the process has.
        public var truncated = false
    }

    public static func parse(_ buffer: [UInt8]) -> Parsed? {
        guard buffer.count > 4 else { return nil }
        let argc = Int(buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        guard argc >= 0, argc < 65_536 else { return nil }
        var i = 4
        while i < buffer.count, buffer[i] != 0 { i += 1 } // exec path
        let exec = String(decoding: buffer[4..<i], as: UTF8.self)
        while i < buffer.count, buffer[i] == 0 { i += 1 } // padding
        func next() -> String? {
            guard i < buffer.count else { return nil }
            let start = i
            while i < buffer.count, buffer[i] != 0 { i += 1 }
            let s = String(decoding: buffer[start..<i], as: UTF8.self)
            i += 1
            return s
        }
        var arguments: [String] = []
        for _ in 0..<argc {
            guard let a = next() else { break }
            arguments.append(a)
        }
        var markers: [String: String] = [:]
        while let entry = next(), !entry.isEmpty {
            guard entry.hasPrefix(ExecutionMarker.prefix), let eq = entry.firstIndex(of: "=") else { continue }
            let key = String(entry[..<eq])
            if markers.count < 16 { markers[key] = String(entry[entry.index(after: eq)...].prefix(256)) }
        }
        return Parsed(arguments: arguments, markers: markers, executablePath: exec.isEmpty ? nil : exec,
                      truncated: arguments.count < argc)
    }
}

/// Deterministic observer for tests and test-namespace fixtures.
public final class FixtureProcessObserver: ProcessObserving, @unchecked Sendable {
    private let lock = NSLock()
    private var processes: [ObservedProcess]
    private var scanFails = false
    private var evidenceIncomplete = false
    public let uid: UInt32

    public init(_ processes: [ObservedProcess] = [], uid: UInt32 = getuid()) {
        self.processes = processes
        self.uid = uid
    }

    public func set(_ list: [ObservedProcess]) { lock.withLock { processes = list } }
    public func add(_ p: ObservedProcess) { lock.withLock { processes.append(p) } }
    public func remove(pid: Int32) { lock.withLock { processes.removeAll { $0.pid == pid } } }
    public func failScans(_ fail: Bool) { lock.withLock { scanFails = fail } }
    /// A process exists that cannot be read.
    public func hideProcess(_ hidden: Bool) { lock.withLock { evidenceIncomplete = hidden } }

    public func liveness(pid: Int32, startMicroseconds: Int64) -> ProcessLiveness {
        lock.withLock {
            processes.contains { $0.pid == pid && $0.startMicroseconds == startMicroseconds } ? .alive : .gone
        }
    }

    public func scan() -> [ObservedProcess]? { lock.withLock { scanFails ? nil : processes } }
    public func evidenceScan() -> [ObservedProcess]? { lock.withLock { scanFails || evidenceIncomplete ? nil : processes } }

    public func owner(pid: Int32) -> UInt32? {
        lock.withLock { processes.contains { $0.pid == pid } ? uid : nil }
    }

    public func inspect(pid: Int32) -> ObservedProcess? {
        lock.withLock { scanFails ? nil : processes.first { $0.pid == pid } }
    }
}
