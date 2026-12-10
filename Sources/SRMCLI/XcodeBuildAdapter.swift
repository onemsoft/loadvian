import Darwin
import Foundation
import IPCKit
import LeaseKit
import SRMCore

/// M4-B controlled `xcodebuild` adapter (S-1503). The argv is built only from the daemon-validated
/// `ExecutionInfo` (typed fields, never free-form arguments); there is no shell and no way to pass
/// an executable path or extra `xcodebuild` options. Execution belongs to this client process
/// (D-081): the daemon authorizes once, this process launches, attaches and reports.
public enum XcodeBuildPlan {
    public static let executable = "/usr/bin/xcrun"

    /// `xcrun xcodebuild …`. Nil when any field fails validation again on the client side.
    public static func arguments(_ e: ExecutionInfo) -> [String]? {
        let r = e.request
        guard r.containerPath.hasPrefix("/"), ExecutionValidation.isSafeName(r.scheme),
              ExecutionValidation.isSafeName(r.configuration), e.derivedDataPath.hasPrefix("/"),
              !e.derivedDataPath.contains("/../") else { return nil }
        let destination: String
        switch r.destination {
        case .genericSimulator:
            destination = "generic/platform=iOS Simulator"
        case .leasedDevice:
            guard let udid = e.destinationDeviceId, UUID(uuidString: udid)?.uuidString == udid else { return nil }
            destination = "id=" + udid
        }
        var argv = ["xcodebuild", r.containerKind == .project ? "-project" : "-workspace", r.containerPath,
                    "-scheme", r.scheme, "-configuration", r.configuration, "-destination", destination,
                    "-derivedDataPath", e.derivedDataPath, "-jobs", "2",
                    // Never rewrite the project's Package.resolved (no source modification).
                    "-onlyUsePackageVersionsFromResolvedFile", "-hideShellScriptEnvironment"]
        if r.action == .test { argv += ["-parallel-testing-enabled", "NO"] }
        argv.append(r.action.rawValue)
        return argv
    }

    /// Minimal environment plus the execution markers the daemon uses to recognize the process
    /// (attach verification, launch confirmation, recovery after a restart).
    public static func environment(_ w: WorkloadRecord, parent: [String: String]) -> [String: String] {
        var env = CommandEnvironment.minimal(from: parent)
        env[ExecutionMarker.workloadId] = w.id
        env[ExecutionMarker.project] = w.projectId
        env[ExecutionMarker.category] = w.category.rawValue
        if let ns = w.execution?.namespaceId { env[ExecutionMarker.namespaceId] = ns }
        if let d = w.execution?.destinationDeviceId { env[ExecutionMarker.deviceId] = d }
        if let b = w.buildIdentity { env[ExecutionMarker.buildIdentity] = b }
        return env
    }
}

/// Launches and supervises one authorized build. Only the child started here is ever signalled, and
/// only on this adapter's own timeout.
public final class XcodeBuildRunner: @unchecked Sendable {
    public struct Outcome: Codable, Sendable, Hashable {
        /// exited, signaled, still_running (timeout grace passed; not assumed stopped)
        public var state: String
        public var exitStatus: Int32?
        public var durationMilliseconds: Int64
        public var logPath: String
        public var pid: Int32?
        public var timedOut: Bool
    }

    private let process = Process()
    public let logPath: String
    private let startedNanos: UInt64

    public init?(workload: WorkloadRecord, logDirectory: String) {
        guard let e = workload.execution, let argv = XcodeBuildPlan.arguments(e) else { return nil }
        guard (try? FileManager.default.createDirectory(atPath: logDirectory, withIntermediateDirectories: true,
                                                         attributes: [.posixPermissions: 0o700])) != nil else { return nil }
        logPath = logDirectory + "/" + workload.id + ".log"
        let fd = open(logPath, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return nil }
        let log = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        process.executableURL = URL(fileURLWithPath: XcodeBuildPlan.executable)
        process.arguments = argv
        process.environment = XcodeBuildPlan.environment(workload, parent: ProcessInfo.processInfo.environment)
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = log
        process.standardError = log
        process.currentDirectoryURL = URL(fileURLWithPath: (e.request.containerPath as NSString).deletingLastPathComponent)
        startedNanos = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
    }

    /// Starts the child; returns (pid, start time in µs) for `workload.attach`.
    public func launch() -> (pid: Int32, start: Int64)? {
        do { try process.run() } catch { return nil }
        let pid = process.processIdentifier
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return (pid, 0) }
        return (pid, Int64(clamping: info.pbi_start_tvsec) &* 1_000_000 &+ Int64(clamping: info.pbi_start_tvusec))
    }

    public var isRunning: Bool { process.isRunning }

    private func elapsed() -> Int64 { Int64((clock_gettime_nsec_np(CLOCK_UPTIME_RAW) &- startedNanos) / 1_000_000) }

    public func finished(timedOut: Bool) -> Outcome {
        if process.isRunning {
            return Outcome(state: "still_running", exitStatus: nil, durationMilliseconds: elapsed(), logPath: logPath,
                           pid: process.processIdentifier, timedOut: timedOut)
        }
        let signaled = process.terminationReason == .uncaughtSignal
        return Outcome(state: signaled ? "signaled" : "exited", exitStatus: process.terminationStatus,
                       durationMilliseconds: elapsed(), logPath: logPath, pid: process.processIdentifier, timedOut: timedOut)
    }

    /// Own child only: SIGTERM on timeout. Whether it stopped is decided by observation afterwards.
    public func terminateOwnChild() {
        if process.isRunning { process.terminate() }
    }
}

/// `xcrun simctl boot|shutdown <UDID>` for an authorized power operation. The UDID must be an exact
/// canonical UUID; nothing else reaches argv.
public enum SimctlPowerCommand {
    public static func spec(udid: String, action: DevicePowerAction) -> CommandSpec? {
        guard UUID(uuidString: udid)?.uuidString == udid else { return nil }
        return CommandSpec(executablePath: "/usr/bin/xcrun", arguments: ["simctl", action.rawValue, udid],
                           label: "simctl.\(action.rawValue)", timeout: .seconds(180), maxStdoutBytes: 16_384,
                           maxStderrBytes: 16_384)
    }

    /// The managed logs directory next to the managed DerivedData directories.
    public static func logDirectory(derivedDataPath: String) -> String {
        ((derivedDataPath as NSString).deletingLastPathComponent as NSString).appendingPathComponent("logs")
    }
}

/// Exit semantics of `loadvian build run` (pilot finding 3). The build result and Loadvian's lifecycle
/// acknowledgement are separate facts, both kept in the structured output.
public enum BuildRunStatus {
    public enum Completion: String, Codable, Sendable {
        /// Loadvian recorded the completion and released the reservation.
        case acknowledged
        /// The build process, related processes or their state are still running or uncertain; Loadvian keeps
        /// the workload accounted (`loadvian workloads inspect <id>`).
        case pending
        /// Loadvian refused or could not record the completion for another reason.
        case failed
    }

    /// 0 build succeeded and acknowledged · 3 build failed and acknowledged · 75 completion pending ·
    /// 4 coordination failure (never 0 unless both the build and the acknowledgement succeeded).
    public static func exitCode(outcome: XcodeBuildRunner.Outcome, completion: Completion) -> ExitCode {
        switch completion {
        case .pending: return .tempFailure
        case .failed: return .coordinationFailed
        case .acknowledged:
            return outcome.state == "exited" && outcome.exitStatus == 0 ? .success : .buildFailed
        }
    }

    /// Completion answers that mean "not yet": retry within the grace, then report pending.
    public static func isPending(_ code: LeaseReasonCode) -> Bool {
        code == .executionStillRunning
    }

    /// A completion refused with `workload_state_conflict` may only mean the daemon already ended the
    /// workload itself after observing the process (and any related processes) gone, e.g. at the end
    /// of the descendant grace (M4-B simulator pilot). That is an acknowledgement, not a failure; any
    /// other end state stays a coordination failure.
    public static func endedByObservation(_ w: WorkloadRecord) -> Bool {
        w.state == .ended && w.endReason == .processExited
    }
}
