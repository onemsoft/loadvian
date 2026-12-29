import Foundation
import IPCKit
import PolicyKit
@testable import SRMCLI
import SRMCore
import XCTest

/// Records the specs it is asked to run; never spawns anything.
private final class SpecRecorder: CommandRunner, @unchecked Sendable {
    let lock = NSLock()
    var specs: [CommandSpec] = []
    let exit: Int32
    init(exit: Int32) { self.exit = exit }
    func run(_ spec: CommandSpec) async throws -> CommandResult {
        lock.withLock { specs.append(spec) }
        return CommandResult(label: spec.label, termination: .exited(exit), stdout: Data(), stderr: Data())
    }
}

final class Phase05CLITests: XCTestCase {
    func testParsingValidatesCategoriesFixturesAndPaths() {
        guard case .success(let p) = Phase05CLI.parse(["workloads", "run", "--category", "simulator_independent",
                                                       "--project", "demo", "--fixture", "sleep", "--wait-seconds", "5"])
        else { return XCTFail("parse") }
        XCTAssertEqual(p.category, .simulatorIndependent)
        XCTAssertEqual(p.fixture, .sleep)
        XCTAssertEqual(p.waitSeconds, 5)
        for bad in [["--category", "boot"], ["--fixture", "/bin/sh"], ["--session-file", "relative"],
                    ["--outcome", "maybe"], ["--wait-seconds", "0"]] {
            guard case .failure(let e) = Phase05CLI.parse(["workloads", "submit"] + bad) else {
                return XCTFail("accepted \(bad)")
            }
            XCTAssertEqual(e.code, .usage)
        }
        guard case .success(let q) = Phase05CLI.parse(["workloads", "submit", "--category", "build", "--project", "p",
                                                       "--lease-id", "lea_x"]) else { return XCTFail("parse") }
        guard case .failure = Phase05CLI.submitParams(q) else { return XCTFail("lease id without fence accepted") }
    }

    func testUntilAdmittedNeedsABoundedWait() async {
        let base = ["workloads", "submit", "--category", "build", "--project", "p", "--session-file", "/nonexistent/s"]
        guard case .success(let p) = Phase05CLI.parse(base + ["--until-admitted", "--wait-seconds", "5"]) else { return XCTFail("parse") }
        XCTAssertTrue(p.untilAdmitted)
        guard case .success(let q) = Phase05CLI.parse(base + ["--until-admitted"]) else { return XCTFail("parse") }
        let out = Phase05CLI.submit(q, Phase04CLI.Parsed(words: q.words, json: false), "workloads submit", "/nonexistent/x.sock", .live())
        XCTAssertEqual(out.exitCode, .usage)
    }

    func testFixtureAdapterRunsOnlyFixedCommands() async {
        XCTAssertEqual(FixtureWorkload.allCases.map(\.spec.executablePath).sorted(),
                       ["/bin/sleep", "/usr/bin/false", "/usr/bin/true"])
        XCTAssertTrue(FixtureWorkload.allCases.allSatisfy { $0.spec.arguments.count <= 1 })
        let w = WorkloadRecord(id: "wkl_x", sessionId: "ses_x", requestId: "r", category: .build, projectId: "p",
                               buildIdentity: nil, leaseId: nil, deviceId: nil, label: nil, state: .running,
                               lastEvaluation: PolicyEvaluation(decision: .allow, reasons: []), createdAt: Date())
        let ok = SpecRecorder(exit: 0)
        let r1 = await FixtureExecutionAdapter(fixture: .succeed, runner: ok, clock: FixedClock()).execute(w)
        XCTAssertEqual(r1.outcome, .succeeded)
        XCTAssertEqual(ok.specs.map(\.label), ["fixture.succeed"])
        let bad = SpecRecorder(exit: 1)
        let r2 = await FixtureExecutionAdapter(fixture: .fail, runner: bad, clock: FixedClock()).execute(w)
        XCTAssertEqual(r2.outcome, .failed)
        XCTAssertEqual(r2.exitStatus, 1)
    }

    func testEveryPolicyReasonHasEnglishText() {
        for code in PolicyReasonCode.allCases { XCTAssertFalse(PolicyReasonText.english(code).isEmpty) }
    }
}
