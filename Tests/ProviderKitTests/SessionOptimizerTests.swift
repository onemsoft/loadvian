import Foundation
@testable import ProviderKit
import SRMCore
import XCTest

private let exe = "/opt/homebrew/bin/simslim"
private let udid = "FA4E0000-0000-4000-8000-000000000001"

private final class Runner: CommandRunner, @unchecked Sendable {
    private let lock = NSLock()
    private var _argv: [[String]] = []
    private var running = 0
    private(set) var mostAtOnce = 0
    var profiles = """
    [{"id":"widgets","name":"W","downside":"no widgets","approxMemoryMB":10,"labels":["com.apple.a","com.apple.shared","com.apple.siri.context.service"]},
     {"id":"store","name":"S","downside":"no push","labels":["com.apple.b","com.apple.shared","com.apple.always"],
      "alwaysEnabled":[{"label":"com.apple.always","reason":"r"}]},
     {"id":"future","name":"F","downside":"?","labels":["com.apple.f"]}]
    """
    var list = "PID\tStatus\tLabel\n12\t0\tcom.apple.a\n-\t0\tcom.apple.b\n-\t-9\tcom.apple.foreign\n"
    var onCommand: @Sendable (String) -> Void = { _ in }
    /// Answer by the last argument or, for `boot` and `shutdown`, by the verb.
    var answers: [String: Result<CommandTermination, CommandError>] = [:]
    var argv: [[String]] { lock.withLock { _argv } }

    func run(_ spec: CommandSpec) async throws -> CommandResult {
        let answer = lock.withLock {
            _argv.append([spec.executablePath] + spec.arguments)
            running += 1
            mostAtOnce = max(mostAtOnce, running)
            return answers[spec.arguments.last ?? ""] ?? answers[spec.arguments[1]] ?? .success(.exited(0))
        }
        defer { lock.withLock { running -= 1 } }
        if spec.arguments.contains("bootout") { try? await Task.sleep(for: .milliseconds(5)) }
        onCommand(spec.arguments.last ?? "")
        let out = spec.arguments[0] == "profiles" ? profiles : spec.arguments.last == "list" ? list : ""
        return CommandResult(label: spec.label, termination: try answer.get(), stdout: Data(out.utf8), stderr: Data())
    }
}

final class SessionOptimizerTests: XCTestCase {
    private let runner = Runner()
    private var root: String!
    private let running = SimulatorBootSession(processID: 7, startMicroseconds: 1)

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("opt-" + UUID().uuidString).path
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: root) }

    private var tool: SessionOptimizer { tool() }

    private func tool(_ trust: FakeTrust? = nil, installed: Bool = true,
                      sessions: (@Sendable (String) -> [SimulatorBootSession]?)? = nil) -> SessionOptimizer {
        let one = [running]
        return SessionOptimizer(runner: runner, provider: SimSlimProvider(
            runner: runner, homeDirectory: "/Users/x", trust: trust ?? .catalog(runner.profiles),
            isExecutable: { installed && $0 == exe }), sessions: sessions ?? { _ in one }, storeRoot: root)
    }

    private var storeDir: String { root + "/com.apple.CoreSimulator.SimDevice." + udid }

    private func writeStore(_ d: [String: Bool]) throws {
        try FileManager.default.createDirectory(atPath: storeDir, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: d, format: .xml, options: 0)
            .write(to: URL(fileURLWithPath: storeDir + "/disabled.plist"))
    }

    func testCatalogGatesAndProfileTargets() async throws {
        let c = try await tool.catalog().get()
        XCTAssertEqual(c.labels, ["com.apple.a", "com.apple.shared", "com.apple.b", "com.apple.f"], "always-enabled services and those apps register again are never a target")
        XCTAssertEqual(OptimizationProfile.maximum.target(in: c), ["com.apple.a", "com.apple.shared", "com.apple.b"],
                       "an unreviewed category stays on")
        XCTAssertEqual(OptimizationProfile.balanced.target(in: c), ["com.apple.a"], "a service shared with a kept category stays on")
        XCTAssertEqual(OptimizationProfile.maximum.target(in: c, alsoKeeping: ["widgets"]), ["com.apple.b"])

        runner.profiles = #"[{"id":"widgets","name":"W","labels":["com.apple.a/../x"]}]"#
        let bad = await tool.catalog()
        XCTAssertEqual(bad, .failure(.incompatible), "a label that could change an argument is refused")
    }

    /// H-01: which build may name the services, and that the catalog itself is part of the identity.
    func testOnlyTheVerifiedBuildAndItsExactCatalogAreUsed() async throws {
        let good = FakeTrust.catalog(runner.profiles)
        let c = try await tool(good).catalog().get()
        XCTAssertEqual(c.tool, good.identity)
        let before = runner.argv.count
        let replaced = await tool(.catalog(runner.profiles, untrusted: [exe])).catalog()
        XCTAssertEqual(replaced, .failure(.incompatible))
        let absent = await tool(good, installed: false).catalog()
        XCTAssertEqual(absent, .failure(.notInstalled))
        XCTAssertEqual(runner.argv.count, before, "nothing was executed")
        // The same executable with another catalog output.
        runner.profiles = runner.profiles.replacingOccurrences(of: "no push", with: "nothing")
        let altered = await tool(good).catalog()
        XCTAssertEqual(altered, .failure(.incompatible))
    }

    /// D-236: exactly the measured combination, nothing near it.
    func testOnlyMeasuredCombinationsAreVerified() {
        func ok(_ p: String? = "iOS", _ v: String? = "26.5", _ b: String? = "23F73", _ f: String? = "iPhone") -> Bool {
            OptimizationCompatibility.isVerified(platform: p, version: v, build: b, deviceFamily: f)
        }
        XCTAssertTrue(ok())
        for other in [ok("watchOS"), ok(nil), ok("iOS", "26.6"), ok("iOS", "27.2", "24B8117"), ok("iOS", nil), ok("iOS", "26.5", "23F74"),
                      ok("iOS", "26.5", nil), ok("iOS", "26.5", "23F73", "iPad"), ok("iOS", "26.5", "23F73", nil)] { XCTAssertFalse(other) }
        XCTAssertEqual(OptimizationCompatibility.scope, "iOS 26.5 (23F73), iPhone")
    }

    func testObservationReadsServicesAndSettingsAndRefusesWhatItCannotTrust() async throws {
        let services: Set = ["com.apple.a", "com.apple.b", "com.apple.c"]
        let o = try await tool.observe(udid: udid, booted: true, services: services).get()
        XCTAssertEqual(o, OptimizationObservation(session: running, loaded: ["com.apple.a", "com.apple.b"]), "loaded, with or without a process")
        XCTAssertEqual(runner.argv, [["/usr/bin/xcrun", "simctl", "spawn", udid, "launchctl", "list"]])
        try writeStore(["com.apple.a": true, "com.apple.foreign": false])
        let off = try await tool(sessions: { _ in [] }).observe(udid: udid, booted: false, services: services).get()
        XCTAssertEqual(off, OptimizationObservation(session: nil, loaded: [], overrides: ServiceOverrides(off: ["com.apple.a"], on: ["com.apple.foreign"])))
        XCTAssertEqual(runner.argv.count, 1, "nothing runs in a simulator that is off")

        func refused(_ why: String, _ t: SessionOptimizer? = nil, booted: Bool = true, line: UInt = #line) async {
            let r = await (t ?? tool).observe(udid: udid, booted: booted, services: services)
            XCTAssertEqual(r, .failure(.unreadableState), why, line: line)
        }
        let one = running
        await refused("processes unreadable", tool(sessions: { _ in nil }))
        await refused("booted without a process", tool(sessions: { _ in [] }))
        await refused("two processes", tool(sessions: { _ in [one, one] }))
        await refused("still running", booted: false)
        let count = Counter()
        await refused("restarted while reading", tool(sessions: { _ in [SimulatorBootSession(processID: count.next(), startMicroseconds: 1)] }))
        let good = runner.list
        for bad in ["", "PID\tStatus\tLabel\n", "Could not connect\n", good + "x\n"] {
            runner.list = bad
            await refused("list: \(bad)")
        }
        runner.list = good
        runner.answers["list"] = .success(.exited(1))
        await refused("failed")
        runner.answers = [:]

        try PropertyListSerialization.data(fromPropertyList: ["com.apple.a": "yes"], format: .xml, options: 0)
            .write(to: URL(fileURLWithPath: storeDir + "/disabled.plist"))
        await refused("a setting of another shape")
        try Data("garbage".utf8).write(to: URL(fileURLWithPath: storeDir + "/disabled.plist"))
        await refused("garbage")
        try FileManager.default.removeItem(atPath: storeDir)
        try FileManager.default.createSymbolicLink(atPath: storeDir, withDestinationPath: root)
        await refused("a linked store")
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var n: Int32 = 0
        func next() -> Int32 { lock.withLock { n += 1; return n } }
    }

    func testStopUsesExactArgumentsAndStopsAtTheFirstProblem() async throws {
        let services = Set((1...12).map { "com.apple.s" + String(format: "%02d", $0) })
        let done = await tool.stop(udid: udid, services: services, in: running)
        XCTAssertEqual(done, .finished)
        XCTAssertEqual(Set(runner.argv), Set(services.map { ["/usr/bin/xcrun", "simctl", "spawn", udid, "launchctl", "bootout", "system/" + $0] }))
        XCTAssertEqual(runner.argv.count, 12)
        XCTAssertLessThanOrEqual(runner.mostAtOnce, SessionOptimizer.concurrentStops)

        for bad in [Set<String>(), ["com.apple.a", "-k"], ["com.apple.a/b"]] {
            let r = await tool.stop(udid: udid, services: bad, in: running)
            XCTAssertEqual(r, .notStarted)
        }
        let any = await tool.stop(udid: "booted", services: ["com.apple.a"], in: running)
        XCTAssertEqual(any, .notStarted)
        XCTAssertEqual(runner.argv.count, 12)

        // The first one alone decides whether the rest is touched.
        let first: [(Result<CommandTermination, CommandError>, OptimizationToolRun, Int)] = [
            (.success(.exited(3)), .finished, 12), (.success(.exited(1)), .failed, 1), (.success(.signaled(9)), .interrupted, 1),
            (.failure(.timedOut(label: "x", timeoutMilliseconds: 1)), .interrupted, 1), (.failure(.spawnFailed(label: "x", detail: "")), .notStarted, 1),
        ]
        for (answer, expected, commands) in first {
            runner.answers = ["system/com.apple.s01": answer]
            let before = runner.argv.count
            let r = await tool.stop(udid: udid, services: services, in: running)
            XCTAssertEqual(r, expected)
            XCTAssertEqual(runner.argv.count - before, commands)
        }
        // Later ones: nothing new starts, and an unknown end counts more than an error.
        runner.answers = ["system/com.apple.s03": .success(.exited(1)), "system/com.apple.s04": .failure(.cancelled(label: "x"))]
        let before = runner.argv.count
        let r = await tool.stop(udid: udid, services: services, in: running)
        XCTAssertEqual(r, .interrupted)
        XCTAssertLessThan(runner.argv.count - before, 12)
        // Stopping the first one changed a stored setting: this system behaves differently, so it ends there.
        runner.answers = [:]
        try FileManager.default.createDirectory(atPath: storeDir, withIntermediateDirectories: true)
        let file = storeDir + "/disabled.plist"
        runner.onCommand = { _ in
            try? PropertyListSerialization.data(fromPropertyList: ["com.apple.s01": true], format: .xml, options: 0).write(to: URL(fileURLWithPath: file))
        }
        let start = runner.argv.count
        let wrote = await tool.stop(udid: udid, services: services, in: running)
        XCTAssertEqual(wrote, .failed)
        XCTAssertEqual(runner.argv.count - start, 1)
    }

    func testRestartIsShutdownThenBootOfExactlyThisSimulator() async {
        func restart(_ answers: [String: Result<CommandTermination, CommandError>]) async -> (OptimizationToolRun, [String]) {
            runner.answers = answers
            let before = runner.argv.count
            let r = await tool.restart(udid: udid, from: running)
            let new = runner.argv.dropFirst(before)
            XCTAssertTrue(new.allSatisfy { $0.count == 4 && $0[0] == "/usr/bin/xcrun" && $0[1] == "simctl" && $0[3] == udid })
            return (r, new.map { $0[2] })
        }
        let lost = Result<CommandTermination, CommandError>.failure(.timedOut(label: "x", timeoutMilliseconds: 1))
        let none = Result<CommandTermination, CommandError>.failure(.spawnFailed(label: "x", detail: ""))
        for (answers, run, verbs) in [
            ([:], OptimizationToolRun.finished, ["shutdown", "boot"]), (["shutdown": .success(.exited(1))], .failed, ["shutdown"]),
            (["shutdown": lost], .interrupted, ["shutdown"]), (["shutdown": none], .notStarted, ["shutdown"]),
            (["boot": .success(.exited(1))], .failed, ["shutdown", "boot"]), (["boot": lost], .interrupted, ["shutdown", "boot"]),
            (["boot": none], .failed, ["shutdown", "boot"]),
        ] as [([String: Result<CommandTermination, CommandError>], OptimizationToolRun, [String])] {
            let r = await restart(answers)
            XCTAssertEqual(r.0, run)
            XCTAssertEqual(r.1, verbs)
        }
        let all = await tool.restart(udid: "all", from: running)
        XCTAssertEqual(all, .notStarted)
    }

    /// D-235: the approved start is compared before every command.
    func testCommandsStopWithTheApprovedStart() async {
        let services = Set((1...12).map { "com.apple.s\($0)" }), one = running
        let other = SimulatorBootSession(processID: 8, startMicroseconds: 2)
        let readings: [[SimulatorBootSession]?] = [[other], [], nil, [one, other]]
        for reading in readings {
            let sessions: @Sendable (String) -> [SimulatorBootSession]? = { _ in reading }
            let stop = await tool(sessions: sessions).stop(udid: udid, services: services, in: one)
            XCTAssertEqual(stop, .wrongSession)
            let restart = await tool(sessions: sessions).restart(udid: udid, from: one)
            XCTAssertEqual(restart, .wrongSession)
        }
        XCTAssertEqual(runner.argv, [], "nothing was started")

        // Another start after five checks: the commands already running end, no other one starts.
        let checks = Counter()
        let stop = await tool(sessions: { _ in [checks.next() <= 5 ? one : other] }).stop(udid: udid, services: services, in: one)
        XCTAssertEqual(stop, .sessionChanged)
        XCTAssertEqual(runner.argv.count, 5)
        // A single gap in the process list is read again.
        let gaps = Counter()
        let read = await tool(sessions: { _ in gaps.next() % 2 == 0 ? [one] : nil }).stop(udid: udid, services: ["com.apple.a"], in: one)
        XCTAssertEqual(read, .finished)

        // Somebody else started it between our shutdown and our boot.
        let before = runner.argv.count, again = Counter()
        let restart = await tool(sessions: { _ in [again.next() == 1 ? one : other] }).restart(udid: udid, from: one)
        XCTAssertEqual(restart, .sessionChanged)
        XCTAssertEqual(runner.argv.dropFirst(before).map { $0[2] }, ["shutdown"])
    }

    /// M-01: a number only under comparable conditions.
    func testComparisonNeedsComparableConditions() throws {
        func f(_ mb: [UInt64], uptime: Double? = 120, complete: Bool = true, apps: [Int]? = nil, at: Double = 0) -> SimulatorFootprint {
            SimulatorFootprint(systemBytes: mb.map { $0 << 20 }, appBytes: 0, appProcessCounts: apps ?? mb.map { _ in 0 }, processCount: 1,
                               secondsSinceBoot: uptime, complete: complete, takenAt: Date(timeIntervalSince1970: at))
        }
        let after = f([800, 805, 810])
        let good = try XCTUnwrap(FootprintComparison.compare(before: f([2000, 2010, 2020]), after: after))
        XCTAssertEqual(good.differenceBytes, 1205 << 20)
        XCTAssertEqual(good.uncertaintyBytes, 15 << 20)
        XCTAssertEqual(good.quality, .comparable)
        XCTAssertEqual(good.caveats, [])
        let sides: [(SimulatorFootprint?, [FootprintComparison.Obstacle])] = [
            (nil, [.notMeasured]), (f([]), [.notMeasured]),
            (f([2000, 2010, 2020], uptime: 90_000), [.differentUptime]), (f([2000, 2010, 2020], uptime: nil), [.differentUptime]),
            (f([2000, 2010, 2020], uptime: 5), [.differentUptime]), (f([2000, 2010, 2020], uptime: 500), [.differentUptime]),
            (f([2000, 2010, 2020], complete: false), [.incomplete]), (f([2000, 2010]), [.fewReadings]),
            (f([2000, 2010, 2020], apps: [1, 1, 1]), [.differentWorkload]), (f([2000, 2010, 2020], apps: [0, 1, 0]), [.differentWorkload]),
            (f([2000], uptime: nil, complete: false, apps: [2]), [.incomplete, .fewReadings, .differentUptime, .differentWorkload]),
        ]
        for (side, expected) in sides {
            XCTAssertEqual(FootprintComparison.obstacles(before: side, after: after), expected)
            XCTAssertNil(FootprintComparison.compare(before: side, after: after), "\(expected)")
            XCTAssertNil(FootprintComparison.compare(before: after, after: side), "\(expected)")
        }
        // The same start of the simulator, however long ago; not too early and not too far apart.
        let long = f([2000, 2010, 2020], uptime: 90_000)
        XCTAssertNotNil(FootprintComparison.compare(before: long, after: f([800, 805, 810], uptime: 90_070, at: 70)))
        XCTAssertNil(FootprintComparison.compare(before: long, after: f([800, 805, 810], uptime: 90_400, at: 400)))
        XCTAssertNil(FootprintComparison.compare(before: long, after: f([800, 805, 810], uptime: 90_070, at: 5000)), "another start")
        XCTAssertNil(FootprintComparison.compare(before: f([2000, 2010, 2020], uptime: 10), after: f([800, 805, 810], uptime: 80, at: 70)))
        let noise = try XCTUnwrap(FootprintComparison.compare(before: f([1000, 1200, 1400]), after: f([1100, 1190, 1300])))
        XCTAssertEqual(noise.caveats, [.unstable, .withinUncertainty])
        XCTAssertEqual(noise.quality, .indicative)
        let grew = try XCTUnwrap(FootprintComparison.compare(before: f([100, 100, 100]), after: f([150, 150, 150])))
        XCTAssertLessThan(grew.differenceBytes, 0)
    }
}
