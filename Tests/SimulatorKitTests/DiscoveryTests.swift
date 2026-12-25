import Foundation
import SRMCore
@testable import SimulatorKit
import XCTest

final class DiscoveryTests: XCTestCase {
    private let label = KnownCommand.simctlListAll.spec.label
    private let sanitizer = DiagnosticSanitizer(homeDirectory: "/Users/tester")

    private func discover(_ reply: FakeRunner.Reply) async -> (Result<SimulatorInventory, DiagnosticError>, FakeRunner) {
        let runner = FakeRunner([label: reply])
        let d = SimulatorDiscovery(runner: runner, clock: FixedClock(), sanitizer: sanitizer)
        do throws(DiagnosticError) { return (.success(try await d.inventory()), runner) } catch { return (.failure(error), runner) }
    }

    func testRunsExactlyOneReadOnlyListCommand() async throws {
        let (result, runner) = await discover(ok(label, try Fixture.data("normal")))
        XCTAssertEqual(try result.get().devices.count, 3)
        XCTAssertEqual(runner.recordedSpecs.count, 1)
        XCTAssertEqual(runner.recordedSpecs.first?.executablePath, "/usr/bin/xcrun")
        XCTAssertEqual(runner.recordedSpecs.first?.arguments, ["simctl", "list", "-j"])
    }

    func testNoKnownCommandCanMutateSimulators() {
        let forbidden: Set<String> = ["boot", "bootstatus", "shutdown", "erase", "delete", "create", "clone",
                                      "install", "uninstall", "launch", "terminate", "spawn", "rename", "add",
                                      "mount", "unmount", "dyld_shared_cache", "match", "pair", "upgrade"]
        for c in KnownCommand.allCases {
            XCTAssertTrue(forbidden.isDisjoint(with: c.spec.arguments), "\(c) must be read-only")
            XCTAssertTrue(c.spec.executablePath.hasPrefix("/usr/bin/") || c.spec.executablePath == "/usr/sbin/diskutil")
            if c.spec.executablePath.hasSuffix("diskutil") { XCTAssertEqual(c.spec.arguments, ["apfs", "list", "-plist"]) }
            // The only permitted `simctl runtime` form is the listing.
            if let i = c.spec.arguments.firstIndex(of: "runtime") {
                XCTAssertEqual(Array(c.spec.arguments[i...]), ["runtime", "list", "-j"], "\(c)")
            }
        }
    }

    func testCommandLineToolsOnly() async {
        let (r, _) = await discover(fail(label, status: 72, stderr: "xcrun: error: unable to find utility \"simctl\", not a developer tool or in PATH"))
        XCTAssertEqual(r.failureCode, .commandLineToolsOnly)
    }

    func testInvalidDeveloperDirectory() async {
        let (r, _) = await discover(fail(label, status: 1, stderr: "xcrun: error: invalid active developer path (/Applications/Gone.app/Contents/Developer)"))
        XCTAssertEqual(r.failureCode, .developerDirectoryInvalid)
    }

    func testServiceUnavailable() async {
        let (r, _) = await discover(fail(label, status: 1, stderr: "Failed to initialize simulator device set. CoreSimulatorService connection became invalid."))
        XCTAssertEqual(r.failureCode, .simulatorServiceUnavailable)
    }

    func testUnknownFailureSanitizesStderr() async {
        let (r, _) = await discover(fail(label, status: 3, stderr: "boom at /Users/tester/Library/x and /Users/other/y \u{1B}[31m"))
        guard case .failure(let e) = r else { return XCTFail("expected failure") }
        XCTAssertEqual(e.code, .commandFailed)
        XCTAssertEqual(e.context["exit_status"], "3")
        let stderr = e.context["stderr"] ?? ""
        XCTAssertFalse(stderr.contains("tester"))
        XCTAssertFalse(stderr.contains("other"))
        XCTAssertFalse(stderr.contains("\u{1B}"))
    }

    func testXcrunMissing() async {
        let (r, _) = await discover(.error(CommandError.spawnFailed(label: label, detail: "No such file")))
        XCTAssertEqual(r.failureCode, .xcodeNotFound)
    }

    func testTimeoutAndCancellation() async {
        let (t, _) = await discover(.error(CommandError.timedOut(label: label, timeoutMilliseconds: 30_000)))
        XCTAssertEqual(t.failureCode, .commandTimedOut)
        let (c, _) = await discover(.error(CommandError.cancelled(label: label)))
        XCTAssertEqual(c.failureCode, .commandCancelled)
        let (c2, _) = await discover(.error(CancellationError()))
        XCTAssertEqual(c2.failureCode, .commandCancelled)
    }

    func testTruncatedOutputIsRejected() async {
        let r = CommandResult(label: label, termination: .exited(0), stdout: Data("{".utf8), stderr: Data(),
                              stdoutTruncated: true, stdoutTotalBytes: 99_999_999)
        let (res, _) = await discover(.result(r))
        XCTAssertEqual(res.failureCode, .outputTruncated)
    }

    func testMalformedAndEmptyOutput() async {
        let (m, _) = await discover(ok(label, Data("{not json".utf8)))
        XCTAssertEqual(m.failureCode, .invalidOutput)
        let (e, _) = await discover(ok(label, Data()))
        XCTAssertEqual(e.failureCode, .emptyOutput)
    }
}

extension Result where Failure == DiagnosticError {
    var failureCode: DiagnosticCode? {
        if case .failure(let e) = self { return e.code }
        return nil
    }
}
