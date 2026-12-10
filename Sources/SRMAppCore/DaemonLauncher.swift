import Darwin
import Foundation
import IPCKit

/// Which daemon the app talks to.
public enum DaemonTarget: String, Sendable, Hashable, Codable {
    /// The per-user daemon at the default socket (production namespace: observation and read-only
    /// coordination; every mutation stays disabled).
    case standard
    /// An isolated test-namespace daemon with synthetic fixture devices and fixture signals.
    case demo
}

/// Paths of the isolated demo namespace. Outside every production location (validated again by
/// `loadviand` itself, F-05) and reused between runs, so the app never has to delete anything.
public struct DemoPaths: Sendable, Hashable {
    public var root: String
    public var stateDirectory: String { root + "/state" }
    public var runtimeDirectory: String { root + "/run" }
    public var socketPath: String { runtimeDirectory + "/" + SRMPaths.socketFileName }
    public var poolFixture: String { root + "/pool-fixture.json" }
    public var signalsFixture: String { root + "/signals-fixture.json" }
    public var logFile: String { root + "/loadviand-demo.log" }

    public init(root: String) { self.root = root }

    /// `$TMPDIR/loadvian-demo` (short enough for the 104-byte socket path limit).
    public static func standard() -> DemoPaths {
        var tmp = NSTemporaryDirectory()
        while tmp.hasSuffix("/") { tmp.removeLast() }
        return DemoPaths(root: tmp + "/loadvian-demo")
    }
}

/// Synthetic demo fixtures. Every device id starts with `synthetic-` (required by `loadviand`).
public enum DemoFixtures {
    public static func poolJSON() -> Data {
        let devices: [[String: String]] = [
            ["id": "synthetic-demo-01", "name": "Demo iPhone A", "pool": "demo", "workload": "idle"],
            ["id": "synthetic-demo-02", "name": "Demo iPhone B", "pool": "demo", "workload": "idle"],
            ["id": "synthetic-demo-03", "name": "Demo iPad", "pool": "demo", "workload": "unknown"],
        ]
        let object: [String: Any] = ["schemaVersion": 1, "devices": devices]
        return (try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])) ?? Data()
    }

    /// Demo host condition written to the signals fixture; the daemon re-reads it at every refresh.
    public enum Condition: String, Sendable, CaseIterable, Hashable {
        case normal, warning, critical

        public var signalsJSON: Data {
            let object: [String: Any] = switch self {
            case .normal:
                ["pressure": "normal", "swapOutBytesPerSecond": 0, "cpuBusyPercent": 22,
                 "diskAvailableBytes": 120_000_000_000, "swapUsedBytes": 0]
            case .warning:
                ["pressure": "warning", "swapOutBytesPerSecond": 4_000_000, "cpuBusyPercent": 64,
                 "diskAvailableBytes": 120_000_000_000, "swapUsedBytes": 1_500_000_000]
            case .critical:
                ["pressure": "critical", "swapOutBytesPerSecond": 24_000_000, "cpuBusyPercent": 97,
                 "diskAvailableBytes": 8_000_000_000, "swapUsedBytes": 6_000_000_000]
            }
            return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
        }
    }
}

/// Where the `loadviand` executable is: bundled in the app (`Contents/Helpers/loadviand`) or, for a
/// development build, next to the app executable in `.build/<configuration>/`.
public enum DaemonLocator {
    public static func candidates(bundleURL: URL, executableURL: URL?) -> [URL] {
        var out: [URL] = []
        if bundleURL.pathExtension == "app" {
            out.append(bundleURL.appendingPathComponent("Contents/Helpers/loadviand"))
        }
        if let exe = executableURL {
            out.append(exe.deletingLastPathComponent().appendingPathComponent("loadviand"))
        }
        return out
    }

    public static func locate(bundle: Bundle = .main, isExecutable: (String) -> Bool = {
        FileManager.default.isExecutableFile(atPath: $0)
    }) -> URL? {
        candidates(bundleURL: bundle.bundleURL, executableURL: bundle.executableURL).first { isExecutable($0.path) }
    }
}

/// How a daemon the app started ended. Exit codes are `loadviand`'s (sysexits).
public enum DaemonExit: Sendable, Hashable {
    case stopped
    /// Another daemon already holds the instance lock; it was not touched.
    case alreadyRunning
    case configurationRejected
    case unavailable
    case failed(code: Int32)
    case signalled(Int32)

    public static func from(status: Int32, reason: Process.TerminationReason) -> DaemonExit {
        if reason == .uncaughtSignal { return status == SIGTERM ? .stopped : .signalled(status) }
        switch status {
        case 0: return .stopped
        case 75: return .alreadyRunning
        case 64, 65: return .configurationRejected
        case 69: return .unavailable
        default: return .failed(code: status)
        }
    }
}

/// A daemon process started by this app (explicit user action only). The app terminates only a
/// process it started, only with SIGTERM (graceful shutdown), and never one it did not start.
public final class LaunchedDaemon: @unchecked Sendable {
    public let target: DaemonTarget
    /// Valid once the process has been started (`Process.processIdentifier` is 0 before `run()`).
    public var pid: Int32 { process.processIdentifier }
    public let startedAt: Date
    public let logPath: String
    private let process: Process
    private let lock = NSLock()
    private var exit: DaemonExit?

    init(target: DaemonTarget, process: Process, logPath: String) {
        self.target = target
        self.process = process
        startedAt = Date()
        self.logPath = logPath
    }

    public var isRunning: Bool { process.isRunning }
    public var exitStatus: DaemonExit? { lock.withLock { exit } }

    func recordExit(_ e: DaemonExit) { lock.withLock { exit = e } }

    /// SIGTERM, then waits up to `timeout` for the daemon's graceful shutdown. Never SIGKILL: a
    /// daemon that does not stop in time is left running and reported.
    @discardableResult
    public func terminate(waitSeconds timeout: Double = 3) -> Bool {
        guard process.isRunning else { return true }
        process.terminate()
        let end = Date().addingTimeInterval(timeout)
        while process.isRunning && Date() < end { usleep(20_000) }
        return !process.isRunning
    }
}

public enum DaemonLaunchError: Error, Sendable, Hashable {
    case executableNotFound
    case directoryRejected
    case spawnFailed(String)
}

/// Starts `loadviand` in the foreground as a child process. Never with a shell, never as root, never
/// installed as a LaunchAgent; a second authoritative daemon is refused by `loadviand`'s instance lock.
public enum DaemonLauncher {
    public static func arguments(for target: DaemonTarget, demo: DemoPaths) -> [String] {
        switch target {
        case .standard: ["run"]
        case .demo:
            ["run", "--test-namespace", "--state-dir", demo.stateDirectory, "--runtime-dir", demo.runtimeDirectory,
             "--fixture", demo.poolFixture, "--policy-fixture", demo.signalsFixture]
        }
    }

    /// Prepares the demo directory (0700) and writes the fixtures. Writes only inside `demo.root`.
    public static func prepareDemo(_ demo: DemoPaths, condition: DemoFixtures.Condition) throws(DaemonLaunchError) {
        do {
            try SecureDirectory.ensure(demo.root, create: true)
            try DemoFixtures.poolJSON().write(to: URL(fileURLWithPath: demo.poolFixture), options: .atomic)
            try writeCondition(condition, demo)
        } catch {
            throw .directoryRejected
        }
    }

    public static func writeCondition(_ condition: DemoFixtures.Condition, _ demo: DemoPaths) throws {
        try condition.signalsJSON.write(to: URL(fileURLWithPath: demo.signalsFixture), options: .atomic)
    }

    public static func launch(executable: URL, target: DaemonTarget, demo: DemoPaths, appLogDirectory: String,
                              onExit: @escaping @Sendable (DaemonExit) -> Void) throws(DaemonLaunchError) -> LaunchedDaemon {
        let logDir = target == .demo ? demo.root : appLogDirectory
        do { try SecureDirectory.ensure(logDir, create: true) } catch { throw .directoryRejected }
        if target == .standard { try prepareStandardParent() }
        let logPath = target == .demo ? demo.logFile : appLogDirectory + "/loadviand.log"
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments(for: target, demo: demo)
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        if FileManager.default.fileExists(atPath: logPath) || FileManager.default.createFile(atPath: logPath, contents: nil,
                                                                                              attributes: [.posixPermissions: 0o600]),
           let handle = FileHandle(forWritingAtPath: logPath) {
            handle.seekToEndOfFile()
            process.standardError = handle
        } else {
            process.standardError = FileHandle.nullDevice
        }
        let launched = LaunchedDaemon(target: target, process: process, logPath: logPath)
        process.terminationHandler = { p in
            let e = DaemonExit.from(status: p.terminationStatus, reason: p.terminationReason)
            launched.recordExit(e)
            onExit(e)
        }
        do { try process.run() } catch { throw .spawnFailed(String(describing: type(of: error))) }
        return launched
    }

    /// `loadviand` creates only the leaf of its state directory (`.../Loadvian/authority`);
    /// on a fresh host the private product folder above it does not exist yet. Creates that one
    /// folder (0700, validated like every private directory) and nothing else.
    public static func prepareStandardParent(stateDirectory: String = SRMPaths.defaultStateDirectory())
        throws(DaemonLaunchError) {
        let parent = (stateDirectory as NSString).deletingLastPathComponent
        do { try SecureDirectory.ensure(parent, create: true) } catch { throw .directoryRejected }
    }

    /// `$TMPDIR/loadvian-app` for the app-started daemon's stderr log (the daemon itself writes nowhere else).
    public static func defaultLogDirectory() -> String {
        var tmp = NSTemporaryDirectory()
        while tmp.hasSuffix("/") { tmp.removeLast() }
        return tmp + "/loadvian-app"
    }
}
