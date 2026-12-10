import Foundation
import IPCKit
import SRMCore

/// Phase 05 execution adapter boundary. Coordination (admission, reservation, queue) lives in the
/// daemon; execution lives here, in the client process that was admitted. The daemon never receives
/// or runs a command, and nothing here can terminate a process it did not start.
///
/// A future `xcodebuild` adapter must: build its argv from validated, typed options only (no shell,
/// no free-form arguments); inject `-destination id=<leased UDID>` and the managed `-derivedDataPath`
/// of its build identity; cap test parallelism by policy; run through `CommandRunner` with a timeout;
/// re-validate the lease (`lease.validate`) before starting; and report completion. It needs separate
/// approval before it may run against any real project (Phase 05 brief §7).
protocol WorkloadExecutionAdapter: Sendable {
    func execute(_ workload: WorkloadRecord) async -> WorkloadExecutionResult
}

struct WorkloadExecutionResult: Codable, Sendable, Hashable {
    var outcome: WorkloadOutcome
    var exitStatus: Int32?
    var durationMilliseconds: Int64
    /// Machine-readable failure (spawn failure, timeout); nil when the command exited.
    var errorCode: String?
}

/// Harmless, explicitly controlled fixture commands used to verify the coordination lifecycle.
/// Fixed absolute executables and fixed arguments only; no user input reaches argv.
enum FixtureWorkload: String, CaseIterable, Sendable {
    /// `/usr/bin/true`
    case succeed
    /// `/usr/bin/false`
    case fail
    /// `/bin/sleep 1`
    case sleep

    var spec: CommandSpec {
        switch self {
        case .succeed: CommandSpec(executablePath: "/usr/bin/true", arguments: [], label: "fixture.succeed",
                                   timeout: .seconds(10), maxStdoutBytes: 1_024, maxStderrBytes: 1_024)
        case .fail: CommandSpec(executablePath: "/usr/bin/false", arguments: [], label: "fixture.fail",
                                timeout: .seconds(10), maxStdoutBytes: 1_024, maxStderrBytes: 1_024)
        case .sleep: CommandSpec(executablePath: "/bin/sleep", arguments: ["1"], label: "fixture.sleep",
                                 timeout: .seconds(10), maxStdoutBytes: 1_024, maxStderrBytes: 1_024)
        }
    }
}

struct FixtureExecutionAdapter: WorkloadExecutionAdapter {
    let fixture: FixtureWorkload
    let runner: any CommandRunner
    let clock: any SRMClock

    func execute(_ workload: WorkloadRecord) async -> WorkloadExecutionResult {
        let start = clock.now().monotonicNanoseconds
        func elapsed() -> Int64 { Int64((clock.now().monotonicNanoseconds &- start) / 1_000_000) }
        do {
            let result = try await runner.run(fixture.spec)
            switch result.termination {
            case .exited(let code):
                return WorkloadExecutionResult(outcome: code == 0 ? .succeeded : .failed, exitStatus: code,
                                               durationMilliseconds: elapsed(), errorCode: nil)
            case .signaled:
                return WorkloadExecutionResult(outcome: .failed, exitStatus: nil, durationMilliseconds: elapsed(),
                                               errorCode: "signaled")
            }
        } catch let e as CommandError {
            return WorkloadExecutionResult(outcome: .failed, exitStatus: nil, durationMilliseconds: elapsed(),
                                           errorCode: e.diagnostic().code.rawValue)
        } catch {
            return WorkloadExecutionResult(outcome: .failed, exitStatus: nil, durationMilliseconds: elapsed(),
                                           errorCode: "internal_error")
        }
    }
}
