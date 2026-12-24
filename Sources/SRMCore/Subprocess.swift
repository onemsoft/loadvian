import Foundation

// MARK: - Specification

/// A fully specified, argv-based command. There is no shell and no string interpolation.
///
/// `CommandSpec` values are created only by internal code (see `KnownCommand` in SimulatorKit);
/// the initializer is `package`-scoped so CLI input can never become an arbitrary command.
public struct CommandSpec: Sendable, Hashable {
    /// Absolute path of the executable.
    public let executablePath: String
    public let arguments: [String]
    public let timeout: Duration
    public let maxStdoutBytes: Int
    public let maxStderrBytes: Int
    /// Grace period between SIGTERM and SIGKILL for this command's own child process.
    public let terminationGrace: Duration
    /// How long to wait for pipe EOF after the child exits (a grandchild may hold the pipe).
    public let eofGrace: Duration
    /// A short label used in diagnostics (never the full argv).
    public let label: String
    /// Nil: the directory of this process.
    public let workingDirectory: String?
    /// Added to the runner's minimal environment, replacing keys of the same name.
    public let extraEnvironment: [String: String]

    package init(
        executablePath: String,
        arguments: [String],
        label: String,
        timeout: Duration = .seconds(30),
        maxStdoutBytes: Int = 8 * 1024 * 1024,
        maxStderrBytes: Int = 64 * 1024,
        terminationGrace: Duration = .seconds(2),
        eofGrace: Duration = .seconds(1),
        workingDirectory: String? = nil,
        extraEnvironment: [String: String] = [:]
    ) {
        self.workingDirectory = workingDirectory
        self.extraEnvironment = extraEnvironment
        self.executablePath = executablePath
        self.arguments = arguments
        self.label = label
        self.timeout = timeout
        self.maxStdoutBytes = max(0, maxStdoutBytes)
        self.maxStderrBytes = max(0, maxStderrBytes)
        self.terminationGrace = terminationGrace
        self.eofGrace = eofGrace
    }
}

// MARK: - Result

public enum CommandTermination: Sendable, Hashable {
    case exited(Int32)
    case signaled(Int32)
}

public struct CommandResult: Sendable, Hashable {
    public let label: String
    public let termination: CommandTermination
    public let stdout: Data
    public let stderr: Data
    public let stdoutTruncated: Bool
    public let stderrTruncated: Bool
    public let stdoutTotalBytes: Int
    public let durationNanoseconds: UInt64

    public init(label: String, termination: CommandTermination, stdout: Data, stderr: Data,
                stdoutTruncated: Bool = false, stderrTruncated: Bool = false,
                stdoutTotalBytes: Int? = nil, durationNanoseconds: UInt64 = 0) {
        self.label = label
        self.termination = termination
        self.stdout = stdout
        self.stderr = stderr
        self.stdoutTruncated = stdoutTruncated
        self.stderrTruncated = stderrTruncated
        self.stdoutTotalBytes = stdoutTotalBytes ?? stdout.count
        self.durationNanoseconds = durationNanoseconds
    }

    public var succeeded: Bool { termination == .exited(0) }
}

/// Distinguishes the ways a command can fail before producing a usable result.
public enum CommandError: Error, Sendable, Hashable {
    case spawnFailed(label: String, detail: String)
    case timedOut(label: String, timeoutMilliseconds: Int64)
    case cancelled(label: String)

    public func diagnostic() -> DiagnosticError {
        switch self {
        case .spawnFailed(let label, let detail):
            DiagnosticError(code: .commandSpawnFailed, message: "Could not start \(label)", context: ["detail": detail])
        case .timedOut(let label, let ms):
            DiagnosticError(code: .commandTimedOut, message: "\(label) did not finish in time", context: ["timeout_ms": String(ms)])
        case .cancelled(let label):
            DiagnosticError(code: .commandCancelled, message: "\(label) was cancelled")
        }
    }
}

// MARK: - Runner

public protocol CommandRunner: Sendable {
    func run(_ spec: CommandSpec) async throws -> CommandResult
}

/// Minimal, allow-listed environment for child processes. Values are never logged.
public enum CommandEnvironment {
    public static let allowedKeys: Set<String> = ["HOME", "USER", "LOGNAME", "TMPDIR", "DEVELOPER_DIR"]
    public static let fixedPath = "/usr/bin:/bin:/usr/sbin:/sbin"

    public static func minimal(from parent: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var env = parent.filter { allowedKeys.contains($0.key) }
        env["PATH"] = fixedPath
        env["LC_ALL"] = "C"
        return env
    }
}

/// Runs commands with `Foundation.Process`.
///
/// Guarantees:
/// - argv only, absolute executable path, stdin is /dev/null
/// - stdout and stderr are drained concurrently (no pipe-buffer deadlock)
/// - output beyond the per-stream limit is read and discarded, and flagged as truncated
/// - timeout and Swift task cancellation terminate ONLY the child this runner started
///   (SIGTERM, then SIGKILL after `terminationGrace` if it is still running)
/// - if a grandchild keeps a pipe open after the child exits, EOF is not awaited past `eofGrace`
public struct ProcessCommandRunner: CommandRunner {
    private let environment: [String: String]

    public init(environment: [String: String] = CommandEnvironment.minimal()) {
        self.environment = environment
    }

    public func run(_ spec: CommandSpec) async throws -> CommandResult {
        guard spec.executablePath.hasPrefix("/") else {
            throw CommandError.spawnFailed(label: spec.label, detail: "executable path must be absolute")
        }
        let execution = ProcessExecution(spec: spec, environment: environment)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<CommandResult, any Error>) in
                execution.start(continuation: continuation)
            }
        } onCancel: {
            execution.cancel()
        }
    }
}

// MARK: - Internals

private struct BoundedBuffer {
    let limit: Int
    var data = Data()
    var total = 0
    var truncated = false

    init(limit: Int) { self.limit = limit }

    mutating func append(_ chunk: Data) {
        total += chunk.count
        let room = limit - data.count
        if room <= 0 {
            if !chunk.isEmpty { truncated = true }
            return
        }
        if chunk.count > room {
            data.append(chunk.prefix(room))
            truncated = true
        } else {
            data.append(chunk)
        }
    }
}

private enum Interruption { case timedOut, cancelled }

/// Mutable state of one child process. All state is guarded by `lock`.
private final class ProcessExecution: @unchecked Sendable {
    private let spec: CommandSpec
    private let environment: [String: String]
    private let lock = NSLock()
    private let process = Process()
    private let stdoutPipe = Pipe()
    private let stderrPipe = Pipe()
    private var stdoutBuffer: BoundedBuffer
    private var stderrBuffer: BoundedBuffer
    private var stdoutEOF = false
    private var stderrEOF = false
    private var exited = false
    private var started = false
    private var finished = false
    private var interruption: Interruption?
    private var continuation: CheckedContinuation<CommandResult, any Error>?
    private var startNanos: UInt64 = 0
    private let queue = DispatchQueue(label: "loadvian.subprocess.timer")

    init(spec: CommandSpec, environment: [String: String]) {
        self.spec = spec
        self.environment = environment
        self.stdoutBuffer = BoundedBuffer(limit: spec.maxStdoutBytes)
        self.stderrBuffer = BoundedBuffer(limit: spec.maxStderrBytes)
    }

    func start(continuation: CheckedContinuation<CommandResult, any Error>) {
        lock.lock()
        self.continuation = continuation
        if interruption == .cancelled {
            // Cancelled before the child was started: never spawn it.
            finished = true
            self.continuation = nil
            lock.unlock()
            continuation.resume(throwing: CommandError.cancelled(label: spec.label))
            return
        }
        lock.unlock()

        process.executableURL = URL(fileURLWithPath: spec.executablePath)
        process.arguments = spec.arguments
        process.environment = environment.merging(spec.extraEnvironment) { $1 }
        if let d = spec.workingDirectory { process.currentDirectoryURL = URL(fileURLWithPath: d, isDirectory: true) }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            self?.consume(handle.availableData, isStdout: true)
        }
        stderrPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            self?.consume(handle.availableData, isStdout: false)
        }
        process.terminationHandler = { [weak self] _ in
            self?.childExited()
        }

        startNanos = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
        do {
            try process.run()
        } catch {
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            process.terminationHandler = nil
            let detail = DiagnosticSanitizer().sanitize((error as NSError).localizedDescription)
            finish(with: .failure(CommandError.spawnFailed(label: spec.label, detail: detail)))
            return
        }
        lock.lock()
        started = true
        let cancelledMeanwhile = interruption == .cancelled
        lock.unlock()
        if cancelledMeanwhile { terminateOwnChild() }

        queue.asyncAfter(deadline: .now() + spec.timeout.dispatchInterval) { [weak self] in
            self?.timeoutFired()
        }
    }

    func cancel() {
        lock.lock()
        if finished || interruption != nil { lock.unlock(); return }
        interruption = .cancelled
        let shouldTerminate = started && !exited
        lock.unlock()
        if shouldTerminate { terminateOwnChild() }
    }

    private func timeoutFired() {
        lock.lock()
        if finished || exited || interruption != nil { lock.unlock(); return }
        interruption = .timedOut
        lock.unlock()
        terminateOwnChild()
    }

    /// Sends SIGTERM to the child this execution started, then SIGKILL after the grace period
    /// if that same child is still running. Never signals any other process.
    private func terminateOwnChild() {
        guard process.isRunning else { return }
        process.terminate()
        let pid = process.processIdentifier
        queue.asyncAfter(deadline: .now() + spec.terminationGrace.dispatchInterval) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let stillOurs = !self.exited && self.process.isRunning && self.process.processIdentifier == pid
            self.lock.unlock()
            if stillOurs, pid > 0 { kill(pid, SIGKILL) }
        }
    }

    private func consume(_ chunk: Data, isStdout: Bool) {
        lock.lock()
        if chunk.isEmpty {
            if isStdout {
                stdoutEOF = true
                stdoutPipe.fileHandleForReading.readabilityHandler = nil
            } else {
                stderrEOF = true
                stderrPipe.fileHandleForReading.readabilityHandler = nil
            }
        } else if isStdout {
            stdoutBuffer.append(chunk)
        } else {
            stderrBuffer.append(chunk)
        }
        lock.unlock()
        finishIfComplete()
    }

    private func childExited() {
        lock.lock()
        exited = true
        lock.unlock()
        finishIfComplete()
        // A grandchild may still hold the write end of a pipe; do not wait forever for EOF.
        queue.asyncAfter(deadline: .now() + spec.eofGrace.dispatchInterval) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            if !self.stdoutEOF {
                self.stdoutEOF = true
                self.stdoutPipe.fileHandleForReading.readabilityHandler = nil
            }
            if !self.stderrEOF {
                self.stderrEOF = true
                self.stderrPipe.fileHandleForReading.readabilityHandler = nil
            }
            self.lock.unlock()
            self.finishIfComplete()
        }
    }

    private func finishIfComplete() {
        lock.lock()
        guard !finished, exited, stdoutEOF, stderrEOF else { lock.unlock(); return }
        let elapsed = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) &- startNanos
        let outcome: Result<CommandResult, CommandError>
        switch interruption {
        case .timedOut:
            let ms = Int64(spec.timeout.components.seconds * 1000)
                + Int64(spec.timeout.components.attoseconds / 1_000_000_000_000_000)
            outcome = .failure(.timedOut(label: spec.label, timeoutMilliseconds: ms))
        case .cancelled:
            outcome = .failure(.cancelled(label: spec.label))
        case nil:
            let termination: CommandTermination = process.terminationReason == .uncaughtSignal
                ? .signaled(process.terminationStatus)
                : .exited(process.terminationStatus)
            outcome = .success(CommandResult(
                label: spec.label,
                termination: termination,
                stdout: stdoutBuffer.data,
                stderr: stderrBuffer.data,
                stdoutTruncated: stdoutBuffer.truncated,
                stderrTruncated: stderrBuffer.truncated,
                stdoutTotalBytes: stdoutBuffer.total,
                durationNanoseconds: elapsed
            ))
        }
        lock.unlock()
        finish(with: outcome)
    }

    private func finish(with outcome: Result<CommandResult, CommandError>) {
        lock.lock()
        guard !finished, let continuation else { lock.unlock(); return }
        finished = true
        self.continuation = nil
        lock.unlock()
        switch outcome {
        case .success(let r): continuation.resume(returning: r)
        case .failure(let e): continuation.resume(throwing: e)
        }
    }
}

extension Duration {
    var dispatchInterval: DispatchTimeInterval {
        let (seconds, attoseconds) = components
        let nanos = seconds.multipliedReportingOverflow(by: 1_000_000_000)
        if nanos.overflow { return .never }
        let total = nanos.partialValue.addingReportingOverflow(attoseconds / 1_000_000_000)
        if total.overflow { return .never }
        return .nanoseconds(Int(clamping: max(0, total.partialValue)))
    }
}
