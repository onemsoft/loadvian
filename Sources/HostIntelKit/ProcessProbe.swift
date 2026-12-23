import Foundation
import SRMCore

/// A process identity that survives PID reuse: the PID plus the kernel start time.
public struct ProcessIdentity: Sendable, Hashable, Codable, Comparable {
    public var pid: Int32
    /// Process start time in microseconds since the epoch (`pbi_start_tvsec/usec`).
    public var startMicroseconds: Int64

    public init(pid: Int32, startMicroseconds: Int64) {
        self.pid = pid
        self.startMicroseconds = startMicroseconds
    }

    public static func < (a: ProcessIdentity, b: ProcessIdentity) -> Bool {
        (a.pid, a.startMicroseconds) < (b.pid, b.startMicroseconds)
    }
}

/// What a scan learned about one process. Paths stay in memory for classification only;
/// reports carry the executable basename, never the full path or arguments.
public struct ProcessRecord: Sendable, Hashable {
    public var identity: ProcessIdentity
    public var parentPID: Int32
    public var uid: UInt32
    /// Executable path from `proc_pidpath`, nil when unavailable.
    public var executablePath: String?
    /// Executable basename (from the path, or the kernel short name when the path is unavailable).
    public var name: String
    /// `ri_phys_footprint`: the memory macOS charges to the process (Activity Monitor "Memory").
    public var footprintBytes: Measured<UInt64>
    /// `ri_resident_size`: resident pages including shared ones. Not additive across processes.
    public var residentBytes: Measured<UInt64>
    /// Virtual size (`pti_virtual_size`). Reserved address space; not memory use, never summed.
    public var virtualBytes: Measured<UInt64>
    /// User + system CPU time consumed since start, in nanoseconds.
    public var cpuTimeNanoseconds: Measured<UInt64>

    public init(identity: ProcessIdentity, parentPID: Int32, uid: UInt32, executablePath: String?, name: String,
                footprintBytes: Measured<UInt64>, residentBytes: Measured<UInt64>, virtualBytes: Measured<UInt64>,
                cpuTimeNanoseconds: Measured<UInt64>) {
        self.identity = identity
        self.parentPID = parentPID
        self.uid = uid
        self.executablePath = executablePath
        self.name = name
        self.footprintBytes = footprintBytes
        self.residentBytes = residentBytes
        self.virtualBytes = virtualBytes
        self.cpuTimeNanoseconds = cpuTimeNanoseconds
    }
}

public enum ProcessReadResult: Sendable, Hashable {
    case record(ProcessRecord)
    /// The process exited between listing and reading.
    case exited
    /// The kernel refused even the basic BSD info.
    case denied
}

public enum ProcessOwner: Sendable, Hashable {
    case user(UInt32)
    /// Positively established: there is no such process any more, or it is a zombie, which has no memory.
    case gone
    /// Neither the owner nor the end of the process could be established.
    case unknown
}

/// Read-only access to the process table. Implementations never signal, suspend or modify processes.
public protocol ProcessProbe: Sendable {
    var currentUID: UInt32 { get }
    func listPIDs() -> Result<[Int32], ProbeFailure>
    func read(pid: Int32) -> ProcessReadResult
    /// Whose process this is, for one that `read` could not read.
    func owner(pid: Int32) -> ProcessOwner
    /// Device UDIDs found in the arguments of a `launchd_sim` process. Implementations must read
    /// arguments only for processes named `launchd_sim`, must not read the environment block and
    /// must return UUID-shaped substrings only.
    func launchdSimUDIDs(pid: Int32) -> Result<[String], ProbeFailure>
    /// `CFBundleIdentifier` of an `.app` bundle path, nil when unreadable.
    func bundleIdentifier(appPath: String) -> String?
}
