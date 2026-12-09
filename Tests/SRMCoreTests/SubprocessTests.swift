import Foundation
import XCTest
@testable import SRMCore

final class SubprocessTests: XCTestCase {
    private let runner = ProcessCommandRunner()

    private func spec(_ path: String, _ args: [String], timeout: Duration = .seconds(10),
                      maxStdout: Int = 1 << 20, maxStderr: Int = 1 << 20,
                      grace: Duration = .seconds(2), eofGrace: Duration = .seconds(1)) -> CommandSpec {
        CommandSpec(executablePath: path, arguments: args, label: "test", timeout: timeout,
                    maxStdoutBytes: maxStdout, maxStderrBytes: maxStderr, terminationGrace: grace, eofGrace: eofGrace)
    }

    func testCapturesStdoutAndExitZero() async throws {
        let r = try await runner.run(spec("/bin/echo", ["hello", "world"]))
        XCTAssertEqual(r.termination, .exited(0))
        XCTAssertEqual(String(decoding: r.stdout, as: UTF8.self), "hello world\n")
        XCTAssertFalse(r.stdoutTruncated)
        XCTAssertTrue(r.succeeded)
    }

    func testNonZeroExitIsAResultNotAnError() async throws {
        let r = try await runner.run(spec("/usr/bin/false", []))
        XCTAssertEqual(r.termination, .exited(1))
        XCTAssertFalse(r.succeeded)
    }

    func testArgumentsAreNotInterpretedByAShell() async throws {
        let r = try await runner.run(spec("/bin/echo", ["$HOME", ";", "rm", "-rf", "x", "`id`"]))
        XCTAssertEqual(String(decoding: r.stdout, as: UTF8.self), "$HOME ; rm -rf x `id`\n")
    }

    func testConcurrentStdoutAndStderrDoNotDeadlock() async throws {
        // ~200 KB on each stream, interleaved: exceeds pipe buffers if not drained concurrently.
        let script = "i=0; while [ $i -lt 20000 ]; do echo out$i; echo err$i >&2; i=$((i+1)); done"
        let r = try await runner.run(spec("/bin/sh", ["-c", script], timeout: .seconds(30)))
        XCTAssertEqual(r.termination, .exited(0))
        let out = String(decoding: r.stdout, as: UTF8.self).split(separator: "\n")
        let err = String(decoding: r.stderr, as: UTF8.self).split(separator: "\n")
        XCTAssertEqual(out.count, 20000)
        XCTAssertEqual(err.count, 20000)
        XCTAssertEqual(out.last, "out19999")
        XCTAssertEqual(err.last, "err19999")
    }

    func testOutputBeyondLimitIsDrainedAndFlaggedTruncated() async throws {
        let r = try await runner.run(spec("/bin/sh", ["-c", "head -c 1000000 /dev/zero"], maxStdout: 1000))
        XCTAssertEqual(r.termination, .exited(0))
        XCTAssertEqual(r.stdout.count, 1000)
        XCTAssertTrue(r.stdoutTruncated)
        XCTAssertEqual(r.stdoutTotalBytes, 1_000_000)
    }

    func testStderrLimitIsIndependent() async throws {
        let r = try await runner.run(spec("/bin/sh", ["-c", "head -c 5000 /dev/zero >&2; echo ok"], maxStderr: 100))
        XCTAssertEqual(r.stderr.count, 100)
        XCTAssertTrue(r.stderrTruncated)
        XCTAssertFalse(r.stdoutTruncated)
        XCTAssertEqual(String(decoding: r.stdout, as: UTF8.self), "ok\n")
    }

    func testTimeoutTerminatesOwnChild() async {
        let start = ContinuousClock.now
        do {
            _ = try await runner.run(spec("/bin/sleep", ["30"], timeout: .milliseconds(200)))
            XCTFail("expected timeout")
        } catch let e as CommandError {
            guard case .timedOut(_, let ms) = e else { return XCTFail("unexpected \(e)") }
            XCTAssertEqual(ms, 200)
        } catch {
            XCTFail("unexpected \(error)")
        }
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(5))
    }

    func testTimeoutEscalatesToKillWhenTermIsIgnored() async {
        // The shell ignores SIGTERM; the runner must SIGKILL its own child after the grace period.
        // The `sleep` grandchild keeps the pipes open; EOF grace must prevent a hang.
        let start = ContinuousClock.now
        do {
            _ = try await runner.run(spec("/bin/sh", ["-c", "trap '' TERM; sleep 30"], timeout: .milliseconds(200),
                                          grace: .milliseconds(300), eofGrace: .milliseconds(300)))
            XCTFail("expected timeout")
        } catch let e as CommandError {
            guard case .timedOut = e else { return XCTFail("unexpected \(e)") }
        } catch {
            XCTFail("unexpected \(error)")
        }
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(5))
    }

    func testCancellationTerminatesOwnChild() async {
        let runner = self.runner
        let s = spec("/bin/sleep", ["30"], timeout: .seconds(60))
        let start = ContinuousClock.now
        let task = Task { try await runner.run(s) }
        try? await Task.sleep(for: .milliseconds(200))
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("expected cancellation")
        } catch let e as CommandError {
            XCTAssertEqual(e, .cancelled(label: "test"))
        } catch {
            XCTFail("unexpected \(error)")
        }
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(5))
    }

    func testCancelledBeforeStartNeverSpawns() async {
        let runner = self.runner
        let s = spec("/bin/sleep", ["30"])
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await runner.run(s)
        }
        do {
            _ = try await task.value
            XCTFail("expected cancellation")
        } catch let e as CommandError {
            XCTAssertEqual(e, .cancelled(label: "test"))
        } catch {
            XCTFail("unexpected \(error)")
        }
    }

    func testSpawnFailureIsDistinct() async {
        do {
            _ = try await runner.run(spec("/nonexistent/srm-test-binary", []))
            XCTFail("expected spawn failure")
        } catch let e as CommandError {
            guard case .spawnFailed = e else { return XCTFail("unexpected \(e)") }
            XCTAssertEqual(e.diagnostic().code, .commandSpawnFailed)
        } catch {
            XCTFail("unexpected \(error)")
        }
    }

    func testRelativeExecutableIsRejected() async {
        do {
            _ = try await runner.run(spec("echo", ["x"]))
            XCTFail("expected rejection")
        } catch let e as CommandError {
            guard case .spawnFailed = e else { return XCTFail("unexpected \(e)") }
        } catch {
            XCTFail("unexpected \(error)")
        }
    }

    func testChildEnvironmentIsAllowListed() async throws {
        let env = CommandEnvironment.minimal(from: ["HOME": "/tmp/h", "SECRET_TOKEN": "s3cr3t", "AWS_SECRET_ACCESS_KEY": "k"])
        let r = try await ProcessCommandRunner(environment: env).run(spec("/usr/bin/env", []))
        let text = String(decoding: r.stdout, as: UTF8.self)
        XCTAssertTrue(text.contains("HOME=/tmp/h"))
        XCTAssertTrue(text.contains("PATH=/usr/bin:/bin:/usr/sbin:/sbin"))
        XCTAssertFalse(text.contains("SECRET"))
        XCTAssertFalse(text.contains("s3cr3t"))
    }

    func testStdinIsNullDevice() async throws {
        let r = try await runner.run(spec("/bin/cat", [], timeout: .seconds(5)))
        XCTAssertEqual(r.termination, .exited(0))
        XCTAssertEqual(r.stdout.count, 0)
    }
}
