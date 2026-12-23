import Foundation
@testable import ProviderKit
import SRMCore
import XCTest

private let exe = "/opt/homebrew/bin/simslim"
private let udid = "FA4E0000-0000-4000-8000-000000000001"

private final class Runner: CommandRunner, @unchecked Sendable {
    private let lock = NSLock()
    private var _argv: [[String]] = []
    var version = "simslim 0.16.0\n"
    var profiles = """
    [{"id":"widgets","name":"W","downside":"no widgets","approxMemoryMB":10,"labels":["com.apple.a","com.apple.shared"]},
     {"id":"store","name":"S","downside":"no push","labels":["com.apple.b","com.apple.shared","com.apple.always"],
      "alwaysEnabled":[{"label":"com.apple.always","reason":"r"}]},
     {"id":"future","name":"F","downside":"?","labels":["com.apple.f"]}]
    """
    var status = #"{"managedDisabled":0,"managedTotal":4,"booted":true,"dropped":[]}"#
    var mutation: Result<CommandTermination, CommandError> = .success(.exited(0))
    var argv: [[String]] { lock.withLock { _argv } }

    func run(_ spec: CommandSpec) async throws -> CommandResult {
        lock.withLock { _argv.append(spec.arguments) }
        func out(_ s: String) -> CommandResult { CommandResult(label: spec.label, termination: .exited(0), stdout: Data(s.utf8), stderr: Data()) }
        switch spec.arguments[0] {
        case "--version": return out(version)
        case "profiles": return out(profiles)
        case "status": return out(status)
        default: return CommandResult(label: spec.label, termination: try mutation.get(), stdout: Data("x".utf8), stderr: Data())
        }
    }
}

final class SimSlimOptimizerTests: XCTestCase {
    private let runner = Runner()
    private var root: String!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("opt-" + UUID().uuidString).path
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: root) }

    private var tool: SimSlimOptimizer {
        SimSlimOptimizer(runner: runner, provider: SimSlimProvider(runner: runner, homeDirectory: "/Users/x", isExecutable: { $0 == exe }),
                         storeRoot: root)
    }

    private var storeDir: String { root + "/com.apple.CoreSimulator.SimDevice." + udid }

    private func writeStore(_ d: [String: Bool]) throws {
        try FileManager.default.createDirectory(atPath: storeDir, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: d, format: .xml, options: 0)
            .write(to: URL(fileURLWithPath: storeDir + "/disabled.plist"))
    }

    func testCatalogGatesAndProfileTargets() async throws {
        let c = try await tool.catalog().get()
        XCTAssertEqual(c.labels, ["com.apple.a", "com.apple.shared", "com.apple.b", "com.apple.f"], "always-enabled services are never a target")
        XCTAssertEqual(OptimizationProfile.maximum.target(in: c), ["com.apple.a", "com.apple.shared", "com.apple.b"],
                       "an unreviewed category stays on")
        XCTAssertEqual(OptimizationProfile.balanced.target(in: c), ["com.apple.a"], "a service shared with a kept category stays on")
        XCTAssertEqual(OptimizationProfile.maximum.target(in: c, alsoKeeping: ["widgets"]), ["com.apple.b"])

        XCTAssertTrue(SimSlimOptimizer.canOptimize(version: "0.16.0"))
        XCTAssertFalse(SimSlimOptimizer.canOptimize(version: "0.18.1"))
        XCTAssertTrue(SimSlimOptimizer.canRestore(version: "0.18.1"))
        for v in ["0.15.0", "0.19.0", "1.16.0"] {
            XCTAssertFalse(SimSlimOptimizer.canRestore(version: v), v)
            runner.version = "simslim \(v)\n"
            let r = await tool.catalog()
            XCTAssertEqual(r, .failure(.incompatible), v)
        }
        runner.version = "simslim 0.16.0\n"
        runner.profiles = #"[{"id":"widgets","name":"W","labels":["com.apple.a,--all"]}]"#
        let bad = await tool.catalog()
        XCTAssertEqual(bad, .failure(.incompatible), "a label that could change the argument list is refused")
    }

    func testRuntimeGate() {
        for v in ["18.5", "26.5", "27.3"] { XCTAssertTrue(OptimizationRuntimeGate.isSupported(platform: "iOS", version: v), v) }
        for v in ["18.4", "17.5", "28.0", "26", "26.x", ""] { XCTAssertFalse(OptimizationRuntimeGate.isSupported(platform: "iOS", version: v), v) }
        XCTAssertFalse(OptimizationRuntimeGate.isSupported(platform: "watchOS", version: "26.5"))
        XCTAssertFalse(OptimizationRuntimeGate.isSupported(platform: nil, version: "26.5"))
    }

    func testObservationReadsTheStoreAndRefusesWhatItCannotTrust() async throws {
        let c = try await tool.catalog().get()
        let none = try await tool.observe(udid: udid, booted: false, catalog: c).get()
        XCTAssertEqual(none.disabled, [], "no store means nothing is disabled")
        try writeStore(["com.apple.a": true, "com.apple.b": false, "com.apple.foreign": true, "com.apple.always": true])
        let o = try await tool.observe(udid: udid, booted: false, catalog: c).get()
        XCTAssertEqual(o.disabled, ["com.apple.a"])
        XCTAssertEqual(o.disabledAlwaysEnabled, ["com.apple.always"])

        // Booted: launchd's answer and the store must agree.
        let contradiction = await tool.observe(udid: udid, booted: true, catalog: c)
        XCTAssertEqual(contradiction, .failure(.contradictoryState))
        runner.status = #"{"managedDisabled":1,"managedTotal":4,"booted":true,"dropped":[{"labels":["com.apple.a"]}]}"#
        let live = try await tool.observe(udid: udid, booted: true, catalog: c).get()
        XCTAssertEqual(live.disabled, ["com.apple.a"])
        runner.status = #"{"managedDisabled":1,"managedTotal":4,"booted":true,"auto":true,"dropped":[{"labels":["com.apple.a"]}]}"#
        let auto = await tool.observe(udid: udid, booted: true, catalog: c)
        XCTAssertEqual(auto, .failure(.managedByAuto))

        try Data("garbage".utf8).write(to: URL(fileURLWithPath: storeDir + "/disabled.plist"))
        let broken = await tool.observe(udid: udid, booted: false, catalog: c)
        XCTAssertEqual(broken, .failure(.unreadableState))
        try FileManager.default.removeItem(atPath: storeDir)
        try FileManager.default.createSymbolicLink(atPath: storeDir, withDestinationPath: root)
        let link = await tool.observe(udid: udid, booted: false, catalog: c)
        XCTAssertEqual(link, .failure(.unreadableState), "a linked store is refused")
    }

    func testExactArgumentsAndRunOutcomes() async throws {
        let c = try await tool.catalog().get()
        XCTAssertEqual(SimSlimOptimizer.arguments(udid: udid, target: [], catalog: c), ["off", "--preserve-boot-state", udid])
        XCTAssertEqual(SimSlimOptimizer.arguments(udid: udid, target: ["com.apple.a"], catalog: c),
                       ["on", "--preserve-boot-state", "--keep", "com.apple.b,com.apple.f,com.apple.shared", udid])
        XCTAssertEqual(SimSlimOptimizer.arguments(udid: udid, target: c.labels, catalog: c), ["on", "--preserve-boot-state", udid])
        XCTAssertNil(SimSlimOptimizer.arguments(udid: udid, target: ["com.apple.foreign"], catalog: c))
        XCTAssertNil(SimSlimOptimizer.arguments(udid: "booted", target: [], catalog: c))

        let cases: [(Result<CommandTermination, CommandError>, OptimizationToolRun)] = [
            (.success(.exited(0)), .finished), (.success(.exited(1)), .failed), (.success(.signaled(9)), .interrupted),
            (.failure(.timedOut(label: "x", timeoutMilliseconds: 1)), .interrupted), (.failure(.cancelled(label: "x")), .interrupted),
            (.failure(.spawnFailed(label: "x", detail: "")), .notStarted),
        ]
        for (answer, expected) in cases {
            runner.mutation = answer
            let r = await tool.apply(udid: udid, target: ["com.apple.a"], catalog: c)
            XCTAssertEqual(r, expected)
        }
        let before = runner.argv.count
        runner.version = "simslim 0.18.1\n"
        let changed = await tool.apply(udid: udid, target: ["com.apple.a"], catalog: c)
        XCTAssertEqual(changed, .notStarted, "the binary changed since the approval")
        XCTAssertEqual(runner.argv.dropFirst(before).map { $0[0] }, ["--version"])
    }

    func testComparisonReportsUncertaintyAndCaveats() throws {
        func f(_ mb: [UInt64], uptime: Double? = 120, complete: Bool = true) -> SimulatorFootprint {
            SimulatorFootprint(systemBytes: mb.map { $0 << 20 }, appBytes: 0, processCount: 1, secondsSinceBoot: uptime, complete: complete,
                               takenAt: Date(timeIntervalSince1970: 0))
        }
        let good = try XCTUnwrap(FootprintComparison.compare(before: f([2000, 2010, 2020]), after: f([800, 805, 810])))
        XCTAssertEqual(good.differenceBytes, 1205 << 20)
        XCTAssertEqual(good.uncertaintyBytes, 15 << 20)
        XCTAssertEqual(good.quality, .comparable)
        XCTAssertEqual(good.caveats, [])
        let old = try XCTUnwrap(FootprintComparison.compare(before: f([2000, 2010, 2020], uptime: 90_000), after: f([800, 805, 810])))
        XCTAssertEqual(old.quality, .indicative)
        XCTAssertEqual(old.caveats, [.differentUptime])
        let noise = try XCTUnwrap(FootprintComparison.compare(before: f([1000, 1200, 1400]), after: f([1100, 1190, 1300], complete: false)))
        XCTAssertEqual(noise.caveats, [.unstable, .incomplete, .withinUncertainty])
        let grew = try XCTUnwrap(FootprintComparison.compare(before: f([100, 100, 100]), after: f([150, 150, 150])))
        XCTAssertLessThan(grew.differenceBytes, 0)
        XCTAssertNil(FootprintComparison.compare(before: nil, after: f([1])))
    }
}
