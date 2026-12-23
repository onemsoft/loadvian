import Foundation
@testable import ProviderKit
import SRMCore
import XCTest

private let exe = "/opt/homebrew/bin/simslim"
private let udid = "FA4E0000-0000-4000-8000-000000000001"

private final class Runner: CommandRunner, @unchecked Sendable {
    private let lock = NSLock()
    private var _argv: [[String]] = []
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

    private var tool: SimSlimOptimizer { tool(.catalog(runner.profiles)) }

    private func tool(_ trust: FakeTrust, installed: Bool = true) -> SimSlimOptimizer {
        SimSlimOptimizer(runner: runner, provider: SimSlimProvider(runner: runner, homeDirectory: "/Users/x", trust: trust,
                                                                   isExecutable: { installed && $0 == exe }), storeRoot: root)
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

        runner.profiles = #"[{"id":"widgets","name":"W","labels":["com.apple.a,--all"]}]"#
        let bad = await tool.catalog()
        XCTAssertEqual(bad, .failure(.incompatible), "a label that could change the argument list is refused")
    }

    /// H-01: which tool may do what, and that the catalog itself is part of the identity.
    func testOnlyTheVerifiedBuildAndItsExactCatalogAreUsed() async throws {
        let good = FakeTrust.catalog(runner.profiles)
        let c = try await tool(good).catalog().get()
        XCTAssertFalse(c.restoreOnly)
        XCTAssertEqual(c.tool, good.identity)
        // The installed file was replaced: nothing runs; with a kept copy, that copy restores only.
        let before = runner.argv.count
        let replaced = await tool(.catalog(runner.profiles, untrusted: [exe])).catalog()
        XCTAssertEqual(replaced, .failure(.incompatible))
        let absent = await tool(good, installed: false).catalog()
        XCTAssertEqual(absent, .failure(.notInstalled))
        XCTAssertEqual(runner.argv.count, before, "nothing was executed")
        let kept = try await tool(.catalog(runner.profiles, untrusted: [exe], kept: true)).catalog().get()
        XCTAssertTrue(kept.restoreOnly)
        // The same executable with another catalog output.
        runner.profiles = runner.profiles.replacingOccurrences(of: "no push", with: "nothing")
        let altered = await tool(good).catalog()
        XCTAssertEqual(altered, .failure(.incompatible))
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
        try writeStore(["com.apple.a": true, "com.apple.b": false, "com.apple.foreign": true, "com.apple.always": true,
                        "com.apple.foreign2": false])
        let o = try await tool.observe(udid: udid, booted: false, catalog: c).get()
        XCTAssertEqual(o.disabled, ["com.apple.a"])
        XCTAssertEqual(o.disabledAlwaysEnabled, ["com.apple.always"])
        XCTAssertEqual(o.disabledOther, ["com.apple.foreign"], "every stored override is seen, not only the managed ones")
        XCTAssertEqual(o.explicitlyEnabled, ["com.apple.b"])
        XCTAssertEqual(o.enabledOther, ["com.apple.foreign2"], "an explicit \"enabled\" is not the same as no override")

        // Booted: launchd's answer and the store must agree.
        let contradiction = await tool.observe(udid: udid, booted: true, catalog: c)
        XCTAssertEqual(contradiction, .failure(.contradictoryState))
        runner.status = #"{"managedDisabled":1,"managedTotal":4,"booted":true,"dropped":[{"labels":["com.apple.a"]}]}"#
        let live = try await tool.observe(udid: udid, booted: true, catalog: c).get()
        XCTAssertEqual(live.disabled, ["com.apple.a"])
        runner.status = #"{"managedDisabled":1,"managedTotal":4,"booted":true,"auto":true,"dropped":[{"labels":["com.apple.a"]}]}"#
        let auto = await tool.observe(udid: udid, booted: true, catalog: c)
        XCTAssertEqual(auto, .failure(.managedByAuto))

        try PropertyListSerialization.data(fromPropertyList: ["com.apple.a": "yes"], format: .xml, options: 0)
            .write(to: URL(fileURLWithPath: storeDir + "/disabled.plist"))
        let shape = await tool.observe(udid: udid, booted: false, catalog: c)
        XCTAssertEqual(shape, .failure(.unreadableState), "an override that cannot be recorded")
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
        var other = FakeTrust.catalog(runner.profiles)
        other.identity.executableSHA256 = "another build"
        let changed = await tool(other).apply(udid: udid, target: ["com.apple.a"], catalog: c)
        XCTAssertEqual(changed, .notStarted, "the approved build is not there any more")
        XCTAssertEqual(runner.argv.count, before)
    }

    /// M-01: a number only under comparable conditions.
    func testComparisonNeedsComparableConditions() throws {
        func f(_ mb: [UInt64], uptime: Double? = 120, complete: Bool = true, apps: [Int]? = nil) -> SimulatorFootprint {
            SimulatorFootprint(systemBytes: mb.map { $0 << 20 }, appBytes: 0, appProcessCounts: apps ?? mb.map { _ in 0 }, processCount: 1,
                               secondsSinceBoot: uptime, complete: complete, takenAt: Date(timeIntervalSince1970: 0))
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
        let noise = try XCTUnwrap(FootprintComparison.compare(before: f([1000, 1200, 1400]), after: f([1100, 1190, 1300])))
        XCTAssertEqual(noise.caveats, [.unstable, .withinUncertainty])
        XCTAssertEqual(noise.quality, .indicative)
        let grew = try XCTUnwrap(FootprintComparison.compare(before: f([100, 100, 100]), after: f([150, 150, 150])))
        XCTAssertLessThan(grew.differenceBytes, 0)
    }
}
