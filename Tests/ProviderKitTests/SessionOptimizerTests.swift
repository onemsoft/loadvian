import Foundation
@testable import ProviderKit
import SRMCore
import XCTest

private let exe = "/opt/homebrew/bin/simslim"
private let udid = "FA4E0000-0000-4000-8000-000000000001"

/// The processes a simulator would hold: every `spawn -w` command appears suspended and waits to be resumed or ended.
private final class Procs: @unchecked Sendable {
    private let lock = NSLock()
    private var table: [Int32: (child: SessionChild, parent: Int32)] = [:]
    private var pid: Int32 = 100
    private var _resumed: [SessionChild] = [], _killed: [SessionChild] = []
    /// The `launchd_sim` under which new commands appear.
    var parent: Int32 = 7
    var stopped = true
    var readable = true
    /// The command runs at once, as if `-w` had no effect.
    var unbound = false
    var resumed: [SessionChild] { lock.withLock { _resumed } }
    var killed: [SessionChild] { lock.withLock { _killed } }

    func spawn(_ arguments: [String]) -> SessionChild {
        lock.withLock {
            pid += 1
            let c = SessionChild(pid: pid, startMicroseconds: SessionOptimizer.nowMicroseconds(), stopped: stopped, arguments: arguments)
            table[pid] = (c, parent)
            return c
        }
    }
    /// nil while suspended; true once resumed, false once ended.
    func outcome(_ c: SessionChild) -> Bool? {
        lock.withLock { _resumed.contains(c) ? true : _killed.contains(c) ? false : nil }
    }
    var value: SessionProcesses {
        SessionProcesses(children: { [self] parent in
            lock.withLock { readable ? table.values.filter { $0.parent == parent }.map(\.child) : nil }
        }, signal: { [self] child, signal in
            lock.withLock {
                guard table.removeValue(forKey: child.pid) != nil else { return false }
                if signal == SIGCONT { _resumed.append(child) } else { _killed.append(child) }
                return true
            }
        })
    }
}

private final class Runner: CommandRunner, @unchecked Sendable {
    let procs = Procs()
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
        if spec.arguments.contains("-w"), !procs.unbound {
            // Suspended until someone resumes or ends it; a cancelled `simctl` leaves it behind.
            let child = procs.spawn(Array(spec.arguments.dropFirst(4)))
            while true {
                if let resumed = procs.outcome(child) {
                    if resumed { break }
                    return CommandResult(label: spec.label, termination: .signaled(15), stdout: Data(), stderr: Data())
                }
                if Task.isCancelled { throw CommandError.cancelled(label: spec.label) }
                try? await Task.sleep(for: .milliseconds(1))
            }
        }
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

    private func tool(sessions: (@Sendable (String) -> [SimulatorBootSession]?)? = nil) -> SessionOptimizer {
        let one = [running]
        return SessionOptimizer(runner: runner, catalog: Self.parse(runner.profiles), sessions: sessions ?? { _ in one }, storeRoot: root,
            processes: runner.procs.value, bindWait: .milliseconds(150))
    }

    private static func parse(_ json: String) -> OptimizationCatalog {
        let t = OptimizationToolIdentity(version: "1", executableSHA256: "built-in", catalogSHA256: SimSlimTrust.sha256(Data(json.utf8)))
        return SessionOptimizer.parseCatalog(Data(json.utf8), tool: t) ?? OptimizationCatalog(tool: t, categories: [])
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
        XCTAssertEqual(bad, .failure(.failed), "a label that could change an argument is refused")
    }

    /// D-299: the list is part of Loadvian, runs nothing, and stops exactly the services that were checked on iOS 26.5.
    func testTheBuiltInListIsTheReviewedOne() async throws {
        let c = try await SessionOptimizer(runner: runner, sessions: { _ in nil }).catalog().get()
        XCTAssertTrue(runner.argv.isEmpty, "nothing is executed")
        XCTAssertEqual(c.categories.map(\.id), ["widgets", "siri", "search", "icloud", "store", "pim", "web", "family", "health", "photos", "apps", "messaging",
                                                "connectivity", "telemetry", "mdm", "other"])
        // The verified SimSlim 0.16.0 output, read by the same parser: 173 services less those that are never stopped.
        XCTAssertEqual(SimSlimTrust.sha256(Data(c.labels.sorted().joined(separator: "\n").utf8)), "62874999f49861ca4e2ccbdfca6f195de7401862e3771af44ad1088e88737932")
        XCTAssertEqual(OptimizationProfile.maximum.target(in: c), c.labels)
        XCTAssertTrue(c.labels.isDisjoint(with: SessionOptimizer.onDemand.union(["com.apple.assistantd", "com.apple.gamed", "com.apple.sharingd"])))
        XCTAssertFalse(OptimizationProfile.maximum.target(in: c, alsoKeeping: ["widgets"]).contains("com.apple.linkd"), "widget buttons need it")
        // A changed list is another identity: an approval and a record are bound to it.
        XCTAssertEqual(c.tool.catalogSHA256, "050a3dabb4cb797560a28c9d477a802fa869de45f3583b2faaf24bd714f5f7eb")
    }

    /// D-236: exactly the measured combination, nothing near it.
    func testOnlyMeasuredCombinationsAreVerified() {
        func ok(_ p: String? = "iOS", _ v: String? = "26.5", _ b: String? = "23F73", _ f: String? = "iPhone") -> Bool {
            OptimizationCompatibility.isVerified(platform: p, version: v, build: b, deviceFamily: f)
        }
        XCTAssertTrue(ok())
        XCTAssertTrue(ok("iOS", "27.2", "24B8117"))
        XCTAssertTrue(ok("iOS", "27.2", "24B8117", "iPad"))
        for other in [ok("watchOS"), ok(nil), ok("iOS", "26.6"), ok("iOS", "27.2"), ok("iOS", "27.2", "24B8118"), ok("iOS", "26.5", "24B8117"), ok("iOS", "27.2", "24B8117", "Apple Watch"), ok("iOS", nil), ok("iOS", "26.5", "23F74"),
                      ok("iOS", "26.5", nil), ok("iOS", "26.5", "23F73", "iPad"), ok("iOS", "26.5", "23F73", nil)] { XCTAssertFalse(other) }
        XCTAssertEqual(OptimizationCompatibility.scope, "iOS 26.5 (23F73), iPhone; iOS 27.2 (24B8117), iPhone; iOS 27.2 (24B8117), iPad")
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
        XCTAssertEqual(Set(runner.argv), Set(services.map { ["/usr/bin/xcrun", "simctl", "spawn", "-w", udid, "launchctl", "bootout", "system/" + $0] }))
        XCTAssertEqual(runner.procs.resumed.count, 12)
        XCTAssertEqual(runner.procs.killed, [])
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

    /// D-238: a restore runs no command; it only waits for another start of the simulator.
    func testWaitingForARestartOnlyReads() async {
        let one = running, checks = Counter(), clock = ContinuousClock()
        let waited: Duration = await clock.measure {
            // A gap and a simulator that is shut down are not a new start.
            await tool(sessions: { _ in [[one], nil, [], [SimulatorBootSession(processID: 8, startMicroseconds: 2)]][Int(min(checks.next() - 1, 3))] })
                .awaitRestart(udid: udid, from: one)
        }
        XCTAssertEqual(checks.next(), 5)
        XCTAssertLessThan(waited, .seconds(20))
        await SessionOptimizer(runner: runner, sessions: { _ in [one] }, restartWait: .zero)
            .awaitRestart(udid: udid, from: one)
        XCTAssertEqual(runner.argv, [])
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
        }
        XCTAssertEqual(runner.argv, [], "nothing was started")

        // Another start once five commands were created: what was resumed ends, nothing else is resumed.
        let runner = self.runner
        let stop = await tool(sessions: { _ in [runner.argv.count <= 5 ? one : other] }).stop(udid: udid, services: services, in: one)
        XCTAssertEqual(stop, .sessionChanged)
        XCTAssertLessThan(runner.argv.count, 12)
        XCTAssertLessThanOrEqual(runner.procs.resumed.count, 5)
        // A single gap in the process list is read again.
        let gaps = Counter()
        let read = await tool(sessions: { _ in gaps.next() % 2 == 0 ? [one] : nil }).stop(udid: udid, services: ["com.apple.a"], in: one)
        XCTAssertEqual(read, .finished)
    }

    /// D-284: a stop command runs only as a stopped, direct child of the approved start.
    func testAStopCommandIsResumedOnlyUnderTheApprovedStart() async {
        let one = running, other = SimulatorBootSession(processID: 8, startMicroseconds: 2), procs = runner.procs
        let service: Set<String> = ["com.apple.a"]
        let expected = ["launchctl", "bootout", "system/com.apple.a"]

        // A command left suspended by an earlier run is not resumed; the new one is.
        let old = procs.spawn(expected)
        var r = await tool.stop(udid: udid, services: service, in: one)
        XCTAssertEqual(r, .finished)
        XCTAssertEqual(procs.resumed.map(\.arguments), [expected])
        XCTAssertFalse(procs.resumed.contains(old))

        // It appears under another start of the simulator: never resumed.
        procs.parent = other.processID
        r = await tool.stop(udid: udid, services: service, in: one)
        XCTAssertEqual(r, .interrupted)
        XCTAssertEqual(procs.resumed.count, 1)
        // The simulator now runs in that other start: the command is ended there, and the answer is "another start".
        r = await tool(sessions: { _ in [other] }).stop(udid: udid, services: service, in: one)
        XCTAssertEqual(r, .wrongSession)
        procs.parent = one.processID

        // It is not stopped, so it is not what was created: never resumed.
        procs.stopped = false
        r = await tool.stop(udid: udid, services: service, in: one)
        XCTAssertEqual(r, .interrupted)
        XCTAssertEqual(procs.resumed.count, 1)
        procs.stopped = true

        // The approved start is replaced while the command is suspended: it is ended, not resumed.
        let runner = self.runner, started = runner.argv.count
        r = await tool(sessions: { _ in [runner.argv.count == started ? one : other] }).stop(udid: udid, services: service, in: one)
        XCTAssertEqual(r, .wrongSession)
        XCTAssertEqual(procs.resumed.count, 1)
        XCTAssertEqual(procs.killed.count, 1)

        // The command ran without being resumed (as if `-w` had no effect): never a success, and never "nothing was
        // started". In another start it may have acted there.
        procs.unbound = true
        r = await tool.stop(udid: udid, services: service, in: one)
        XCTAssertEqual(r, .failed)
        let ran = runner.argv.count
        r = await tool(sessions: { _ in [runner.argv.count == ran ? one : other] }).stop(udid: udid, services: service, in: one)
        XCTAssertEqual(r, .sessionChanged)
        procs.unbound = false

        // The children of the approved start cannot be read: nothing is created.
        procs.readable = false
        let before = runner.argv.count
        r = await tool.stop(udid: udid, services: service, in: one)
        XCTAssertEqual(r, .wrongSession)
        XCTAssertEqual(runner.argv.count, before)
    }

    /// The real reader finds a stopped child of this process with its arguments, and signals only that exact process.
    func testLiveProcessesReadAndSignalAStoppedChild() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sleep")
        p.arguments = ["30"]
        try p.run()
        defer { kill(p.processIdentifier, SIGKILL); p.waitUntilExit() }
        kill(p.processIdentifier, SIGSTOP)
        var child: SessionChild?
        for _ in 0..<200 where child?.stopped != true {
            usleep(10_000)
            child = SessionProcesses.live.children(getpid())?.first { $0.pid == p.processIdentifier }
        }
        let found = try XCTUnwrap(child)
        XCTAssertTrue(found.stopped)
        XCTAssertEqual(found.arguments, ["/bin/sleep", "30"])
        var stale = found
        stale.startMicroseconds += 1
        XCTAssertFalse(SessionProcesses.live.signal(stale, SIGCONT), "another process with this pid is not signalled")
        XCTAssertFalse(SessionProcesses.live.signal(found, SIGTERM), "only resume and end")
        XCTAssertTrue(SessionProcesses.live.signal(found, SIGCONT))
        usleep(50_000)
        XCTAssertEqual(SessionProcesses.live.children(getpid())?.first { $0.pid == p.processIdentifier }?.stopped, false)
        XCTAssertNil(SessionProcesses.live.children(1))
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
