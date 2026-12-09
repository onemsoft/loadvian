import Foundation
import SRMCore

/// Read-only, single-shot simulator discovery. No polling, no CoreSimulator file access,
/// no private frameworks. Each call runs exactly one `simctl list -j`.
public struct SimulatorDiscovery: Sendable {
    private let runner: any CommandRunner
    private let clock: any SRMClock
    private let parser = SimctlParser()
    private let sanitizer: DiagnosticSanitizer

    public init(runner: any CommandRunner = ProcessCommandRunner(), clock: any SRMClock = SystemClock(),
                sanitizer: DiagnosticSanitizer = DiagnosticSanitizer()) {
        self.runner = runner
        self.clock = clock
        self.sanitizer = sanitizer
    }

    public func inventory() async throws(DiagnosticError) -> SimulatorInventory {
        let spec = KnownCommand.simctlListAll.spec
        let result: CommandResult
        do {
            result = try await runner.run(spec)
        } catch let e as CommandError {
            throw Self.map(e)
        } catch is CancellationError {
            throw CommandError.cancelled(label: spec.label).diagnostic()
        } catch {
            throw DiagnosticError(code: .internalError, message: sanitizer.sanitize(String(describing: error)))
        }
        let collectedAt = clock.now()

        guard result.succeeded else {
            throw Self.classifyFailure(result, sanitizer: sanitizer)
        }
        if result.stdoutTruncated {
            throw DiagnosticError(code: .outputTruncated, message: "simctl output exceeded the configured limit",
                                  context: ["limit_bytes": String(spec.maxStdoutBytes),
                                            "observed_bytes": String(result.stdoutTotalBytes)])
        }
        return try parser.parse(result.stdout, collectedAt: collectedAt)
    }

    static func map(_ e: CommandError) -> DiagnosticError {
        switch e {
        case .spawnFailed:
            var d = e.diagnostic()
            d.code = .xcodeNotFound
            d.message = "xcrun could not be started; Xcode or Command Line Tools may be missing"
            return d
        default:
            return e.diagnostic()
        }
    }

    /// Classifies a non-zero simctl/xcrun exit using stable substrings of known messages.
    static func classifyFailure(_ r: CommandResult, sanitizer: DiagnosticSanitizer) -> DiagnosticError {
        let stderr = sanitizer.sanitize(r.stderr)
        let lower = stderr.lowercased()
        var context: [String: String] = ["stderr": stderr]
        switch r.termination {
        case .exited(let s): context["exit_status"] = String(s)
        case .signaled(let s): context["signal"] = String(s)
        }
        if lower.contains("unable to find utility \"simctl\"") || lower.contains("not a developer tool or in path") {
            return DiagnosticError(code: .commandLineToolsOnly,
                                   message: "simctl is not available in the selected developer directory", context: context)
        }
        if lower.contains("xcode-select: error") || lower.contains("invalid active developer path") {
            return DiagnosticError(code: .developerDirectoryInvalid,
                                   message: "the active developer directory is invalid", context: context)
        }
        if lower.contains("coresimulatorservice") || lower.contains("unable to locate device set")
            || lower.contains("connection became invalid") || lower.contains("failed to initialize simulator device set") {
            return DiagnosticError(code: .simulatorServiceUnavailable,
                                   message: "CoreSimulator service is unavailable", context: context)
        }
        return DiagnosticError(code: .commandFailed, message: "simctl list failed", context: context)
    }
}
