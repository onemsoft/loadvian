import Foundation
import SRMCore
@testable import SimulatorKit
import XCTest

enum Fixture {
    static func data(_ name: String) throws -> Data {
        guard let url = Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures") else {
            throw DiagnosticError(code: .internalError, message: "missing fixture \(name)")
        }
        return try Data(contentsOf: url)
    }
}

/// Scripted runner. Records every spec it was asked to run.
final class FakeRunner: CommandRunner, @unchecked Sendable {
    enum Reply { case result(CommandResult), error(any Error) }
    private let lock = NSLock()
    private var replies: [String: Reply]
    private(set) var specs: [CommandSpec] = []

    init(_ replies: [String: Reply]) { self.replies = replies }

    func run(_ spec: CommandSpec) async throws -> CommandResult {
        let reply = lock.withLock { () -> Reply? in
            specs.append(spec)
            return replies[spec.label]
        }
        switch reply {
        case .result(let r): return r
        case .error(let e): throw e
        case nil: throw CommandError.spawnFailed(label: spec.label, detail: "no scripted reply")
        }
    }

    var recordedSpecs: [CommandSpec] { lock.lock(); defer { lock.unlock() }; return specs }
}

func ok(_ label: String, _ stdout: Data, stderr: String = "") -> FakeRunner.Reply {
    .result(CommandResult(label: label, termination: .exited(0), stdout: stdout, stderr: Data(stderr.utf8)))
}

func fail(_ label: String, status: Int32, stderr: String) -> FakeRunner.Reply {
    .result(CommandResult(label: label, termination: .exited(status), stdout: Data(), stderr: Data(stderr.utf8)))
}
