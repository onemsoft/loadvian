import SRMCore

/// Process exit codes of the developer CLI (based on sysexits.h). Part of the CLI contract.
public enum ExitCode: Int32, Sendable, CaseIterable {
    /// Completed; all requested data is present.
    case success = 0
    /// Completed, but some data is missing or partial (see `errors` / `isPartial` in JSON).
    case partial = 1
    /// Phase 04: the daemon refused the request (see the error code, e.g. `stale_fence`).
    case refused = 2
    /// `loadvian build run`: xcodebuild ran and failed (non-zero exit or signal); Loadvian acknowledged it.
    case buildFailed = 3
    /// `loadvian build run`: the build ended, but Loadvian could not record the completion (session or daemon
    /// lost, workload unknown). The daemon still accounts the workload; inspect it before retrying.
    case coordinationFailed = 4
    /// Invalid command line.
    case usage = 64
    /// A source returned malformed, empty or truncated data.
    case dataError = 65
    /// Xcode / simctl / CoreSimulator service is unavailable.
    case unavailable = 69
    /// Unexpected internal error.
    case software = 70
    /// A bounded operation timed out; retrying later may succeed.
    case tempFailure = 75
    /// Cancelled (SIGINT).
    case cancelled = 130

    public static func forDiagnostic(_ code: DiagnosticCode) -> ExitCode {
        switch code {
        case .xcodeNotFound, .commandLineToolsOnly, .developerDirectoryInvalid,
             .simulatorServiceUnavailable, .commandSpawnFailed, .commandFailed,
             .measurementUnavailable, .providerUnavailable, .providerIncompatible, .operationDisabled:
            .unavailable
        case .commandTimedOut, .unsafeConditions: .tempFailure
        case .invalidOutput, .emptyOutput, .outputTruncated: .dataError
        case .commandCancelled: .cancelled
        case .usage: .usage
        default: .software
        }
    }
}
