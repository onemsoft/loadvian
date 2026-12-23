import Foundation
import HostIntelKit
import ProviderKit
import ResourceKit
@testable import SRMCLI
import SRMCore
import XCTest

private final class Lines: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    func append(_ s: String) { lock.withLock { items.append(s) } }
    var all: [String] { lock.withLock { items } }
}

private struct ClockSleeper: SamplingSleeper {
    let clock: ManualClock
    func sleep(nanoseconds: UInt64) async throws {
        try Task.checkCancellation()
        clock.advance(nanoseconds: nanoseconds)
    }
}

private struct TableProbe: ProcessProbe {
    let currentUID: UInt32 = 501
    let records: [ProcessRecord]
    func listPIDs() -> Result<[Int32], ProbeFailure> { .success(records.map(\.identity.pid)) }
    func read(pid: Int32) -> ProcessReadResult {
        records.first { $0.identity.pid == pid }.map { .record($0) } ?? .exited
    }
    func owner(pid: Int32) -> ProcessOwner { records.contains { $0.identity.pid == pid } ? .user(501) : .gone }
    func launchdSimUDIDs(pid: Int32) -> Result<[String], ProbeFailure> {
        pid == 40 ? .success(["FA4E0000-0000-4000-8000-000000000002"]) : .failure(ProbeFailure(validity: .unsupported, detail: "x"))
    }
    func bundleIdentifier(appPath: String) -> String? { appPath.hasSuffix("Xcode.app") ? "com.apple.dt.Xcode" : nil }
}

private func record(_ pid: Int32, _ ppid: Int32, _ path: String, _ mb: UInt64, name: String? = nil) -> ProcessRecord {
    ProcessRecord(identity: ProcessIdentity(pid: pid, startMicroseconds: Int64(pid)), parentPID: ppid, uid: 501,
                  executablePath: path, name: name ?? (path as NSString).lastPathComponent,
                  footprintBytes: .valid(mb * 1_048_576, unit: "bytes", source: "t"),
                  residentBytes: .valid(mb * 2 * 1_048_576, unit: "bytes", source: "t"),
                  virtualBytes: .valid(1, unit: "bytes", source: "t"), cpuTimeNanoseconds: .valid(UInt64(pid), unit: "ns", source: "t"))
}

private let processTable = [
    record(10, 1, "/Applications/Xcode.app/Contents/MacOS/Xcode", 900),
    record(20, 1, "/Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild", 100),
    record(30, 1, "/Library/Developer/PrivateFrameworks/CoreSimulator.framework/Versions/A/XPCServices/x.xpc/Contents/MacOS/com.apple.CoreSimulator.CoreSimulatorService", 60),
    record(40, 30, "/Library/Developer/CoreSimulator/launchd_sim", 10, name: "launchd_sim"),
    record(41, 40, "/Library/Developer/CoreSimulator/Volumes/iOS/RuntimeRoot/usr/libexec/SpringBoard", 300),
]

private func hostSample(clock: ManualClock) -> @Sendable (UInt64) -> HostSample {
    { seq in
        let vm = VMCounters(pageSizeBytes: 16_384, freePages: 1, activePages: 1, inactivePages: 1, speculativePages: 0,
                            wiredPages: 1, purgeablePages: 0, compressorPages: 1, internalPages: 1, externalPages: 1,
                            cumulativeSwapins: 100 + seq, cumulativeSwapouts: 200 + seq * 64, cumulativeCompressions: 0,
                            cumulativeDecompressions: 0, cumulativePageins: 0, cumulativePageouts: 0)
        return HostSample(sequence: seq, collectedAt: clock.now(), bootTimeMicroseconds: .valid(1, unit: "us", source: "t"),
                          pressure: MemoryPressureReading(level: .valid(2, unit: "level", source: "t")),
                          swap: .missing(unit: "bytes", source: "t", validity: .unavailable),
                          vmCounters: .valid(vm, unit: "pages", source: "t"),
                          cpuTicks: .valid(CPUTicks(user: 10 * seq, system: 5 * seq, idle: 85 * seq + 1, nice: 0), unit: "ticks", source: "t"),
                          loadAverages: .valid(LoadAverages(oneMinute: 3, fiveMinutes: 2, fifteenMinutes: 1), unit: "x", source: "t"),
                          diskIO: .missing(unit: "bytes", source: "t", validity: .unsupported))
    }
}

private func deps(lines: Lines, clock: ManualClock = ManualClock(), booted: Bool = true,
                  providers: [any OptimizationProvider] = []) -> CLIDependencies {
    let collector = HostCollector(probe: referenceProbe(pressure: 2), clock: FixedClock())
    let ts = FixedClock().now()
    let device = SimulatorDevice(udid: "FA4E0000-0000-4000-8000-000000000002", name: "iPhone 17",
                                 state: booted ? .booted : .shutdown, availability: .available,
                                 runtimeIdentifier: "r", deviceTypeIdentifier: nil, lastUsedAt: nil, reportedDataSizeBytes: nil)
    let inventory = SimulatorInventory(runtimes: [], deviceTypes: [], devices: [device], issues: [], isPartial: false,
                                       source: "test", collectedAt: ts)
    let xcode = XcodeEnvironment(status: .available, developerDirectory: nil, xcodeVersion: nil, buildVersion: nil,
                                 issues: [], collectedAt: ts)
    return CLIDependencies(
        inventory: { () async throws(DiagnosticError) -> SimulatorInventory in inventory },
        xcode: { xcode }, host: { collector.hostEnvironment() }, snapshot: { collector.resourceSnapshot() },
        clock: clock, sample: hostSample(clock: clock),
        makeScanner: { AttributionScanner(probe: TableProbe(records: processTable), clock: clock) },
        providers: { providers }, sleeper: ClockSleeper(clock: clock), write: { lines.append($0) })
}

private func object(_ line: String) throws -> [String: Any] {
    try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
}

final class Phase02CLITests: XCTestCase {
    func testParseNewCommandsAndBounds() throws {
        let w = try SRMCommandLine.parse(["resources", "watch", "--interval", "2", "--count", "3", "--json"]).get()
        XCTAssertEqual(w.command, .resourcesWatch)
        XCTAssertEqual(w.options.interval, 2)
        XCTAssertEqual(w.options.count, 3)
        XCTAssertEqual(try SRMCommandLine.parse(["host", "top", "--limit", "5"]).get().options.limit, 5)
        XCTAssertEqual(try SRMCommandLine.parse(["providers", "simslim", "status", "--catalog"]).get().command, .providersSimSlimStatus)
        XCTAssertEqual(try SRMCommandLine.parse(["devices", "resources"]).get().command, .devicesResources)
        XCTAssertEqual(try SRMCommandLine.parse(["providers", "list"]).get().command, .providersList)
        let bad: [[String]] = [
            ["resources", "watch", "--interval", "0.1"], ["resources", "watch", "--interval"],
            ["resources", "watch", "--count", "0"], ["resources", "watch", "--count", "1.5"],
            ["resources", "watch", "--count", "nan"], ["resources", "watch", "--duration", "100000"],
            ["host", "top", "--count", "3"], ["status", "--interval", "1"], ["host", "top", "--interval", "60"],
            ["providers", "simslim", "optimize"], ["providers", "simslim", "on"], ["providers", "simslim", "watch"],
            ["host", "kill"], ["devices", "resources", "--catalog"],
        ]
        for args in bad {
            guard case .failure(let e) = SRMCommandLine.parse(args) else { XCTFail("\(args) should fail"); continue }
            XCTAssertEqual(e.code, .usage, "\(args)")
        }
    }

    func testHelpListsNoMutationCommands() async {
        let help = await SRMCommandLine.run(["--help"], dependencies: deps(lines: Lines()))
        XCTAssertTrue(help.stdout.contains("resources watch"))
        XCTAssertTrue(help.stdout.contains("host top"))
        for word in ["optimize", "restore", " boot ", "shutdown", "erase", "kill"] {
            XCTAssertFalse(help.stdout.lowercased().contains("loadvian providers simslim \(word)"), word)
        }
    }

    func testWatchJSONStreamsBoundedTicks() async throws {
        let lines = Lines()
        let out = await SRMCommandLine.run(["resources", "watch", "--count", "3", "--interval", "1", "--json"],
                                           dependencies: deps(lines: lines))
        XCTAssertEqual(out.exitCode, .success)
        XCTAssertEqual(lines.all.count, 3, "one line per tick")
        let first = try object(lines.all[0])
        XCTAssertEqual(first["command"] as? String, "resources watch")
        let data0 = try XCTUnwrap(first["data"] as? [String: Any])
        let rates0 = try XCTUnwrap(data0["rates"] as? [String: Any])
        let swap0 = try XCTUnwrap(rates0["swapOutBytesPerSecond"] as? [String: Any])
        XCTAssertEqual(swap0["validity"] as? String, "insufficient_data")
        XCTAssertNil(swap0["value"], "first sample has no rate")
        let data1 = try XCTUnwrap(try object(lines.all[1])["data"] as? [String: Any])
        let swap1 = try XCTUnwrap((data1["rates"] as? [String: Any])?["swapOutBytesPerSecond"] as? [String: Any])
        XCTAssertEqual(swap1["validity"] as? String, "valid")
        XCTAssertEqual(swap1["unit"] as? String, "B/s")
        XCTAssertEqual(swap1["value"] as? Double, 64 * 16_384)
        XCTAssertNotNil(data1["collectedAt"])
        let summary = try object(out.stdout)
        XCTAssertEqual((summary["data"] as? [String: Any])?["ticks"] as? Int, 3)
    }

    func testWatchDefaultIsBoundedAndHumanOutput() async {
        let lines = Lines()
        let out = await SRMCommandLine.run(["resources", "watch"], dependencies: deps(lines: lines))
        XCTAssertEqual(out.exitCode, .success)
        // The test sleeper returns instantly, so the producer can outrun the consumer and the
        // bounded drop-oldest stream buffer may legitimately drop ticks. The bound is what matters:
        // delivered + dropped must equal the default count of 10.
        let summary = out.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let numbers = summary.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        XCTAssertEqual(numbers.count, 3, summary)
        let delivered = numbers.first ?? -1
        let dropped = numbers.count == 3 ? numbers[2] : -1
        XCTAssertEqual(delivered + dropped, 10, "default count is 10 samples: \(summary)")
        XCTAssertEqual(lines.all.count, delivered + 1, "header + delivered samples")
        XCTAssertTrue(lines.all[0].hasPrefix("SEQ"))
        XCTAssertTrue(lines.all[2].contains("warning"))
    }

    func testWatchWithAttribution() async throws {
        let lines = Lines()
        _ = await SRMCommandLine.run(["resources", "watch", "--count", "2", "--attribution", "--json"],
                                     dependencies: deps(lines: lines))
        let data = try XCTUnwrap(try object(lines.all[0])["data"] as? [String: Any])
        let attribution = try XCTUnwrap(data["attribution"] as? [String: Any])
        XCTAssertNotNil(attribution["groups"])
        XCTAssertNotNil(data["rates"], "host rates stay separate from attribution")
    }

    func testHostTopSeparatesHostAndAttribution() async throws {
        let out = await SRMCommandLine.run(["host", "top", "--json"], dependencies: deps(lines: Lines()))
        XCTAssertEqual(out.exitCode, .success)
        let data = try XCTUnwrap(try object(out.stdout)["data"] as? [String: Any])
        XCTAssertNotNil(data["host"])
        let attribution = try XCTUnwrap(data["attribution"] as? [String: Any])
        let groups = try XCTUnwrap(attribution["groups"] as? [[String: Any]])
        XCTAssertEqual(groups.first?["kind"] as? String, "xcode")
        XCTAssertNotNil(attribution["cpuIntervalSeconds"], "two scans give a CPU interval")
        XCTAssertFalse(out.stdout.contains("/Applications/"), "no full paths in output")
        let human = await SRMCommandLine.run(["host", "top", "--limit", "2"], dependencies: deps(lines: Lines()))
        XCTAssertTrue(human.stdout.contains("HOST (not attributed)"))
        XCTAssertTrue(human.stdout.contains("Xcode"))
    }

    func testDevicesResources() async throws {
        let out = await SRMCommandLine.run(["devices", "resources", "--json"], dependencies: deps(lines: Lines()))
        let data = try XCTUnwrap(try object(out.stdout)["data"] as? [String: Any])
        let devices = try XCTUnwrap(data["devices"] as? [[String: Any]])
        XCTAssertEqual(devices.count, 1)
        XCTAssertEqual(devices[0]["status"] as? String, "matched/partial")
        XCTAssertEqual(((devices[0]["footprintBytes"] as? [String: Any])?["value"] as? Double), Double(310 * 1_048_576))
        let shared = try XCTUnwrap(data["sharedServices"] as? [String: Any])
        XCTAssertEqual(shared["kind"] as? String, "core_simulator_services")

        let none = await SRMCommandLine.run(["devices", "resources"], dependencies: deps(lines: Lines(), booted: false))
        XCTAssertEqual(none.exitCode, .success)
        XCTAssertTrue(none.stdout.contains("No booted simulator"))
    }

    func testProvidersWhenSimSlimAbsent() async throws {
        let absent = SimSlimProvider(runner: ProcessCommandRunner(), candidates: ["/nonexistent/simslim"],
                                     isExecutable: { _ in false })
        let d = deps(lines: Lines(), providers: [absent])
        let list = await SRMCommandLine.run(["providers", "list"], dependencies: d)
        XCTAssertEqual(list.exitCode, .success)
        XCTAssertTrue(list.stdout.contains("not_installed"))
        let status = await SRMCommandLine.run(["providers", "simslim", "status", "--json"], dependencies: d)
        XCTAssertEqual(status.exitCode, .success)
        let obj = try object(status.stdout)
        XCTAssertEqual(obj["ok"] as? Bool, false)
        let data = try XCTUnwrap(obj["data"] as? [String: Any])
        XCTAssertEqual((data["status"] as? [String: Any])?["availability"] as? String, "not_installed")
        XCTAssertEqual((data["compatibilityProfiles"] as? [Any])?.count, 2)
        let none = await SRMCommandLine.run(["providers", "simslim", "status"], dependencies: deps(lines: Lines()))
        XCTAssertEqual(none.exitCode, .unavailable)
    }

    func testPhase01InitStillWorks() async {
        let collector = HostCollector(probe: referenceProbe(), clock: FixedClock())
        let d = CLIDependencies(inventory: { () async throws(DiagnosticError) -> SimulatorInventory in
                                    throw DiagnosticError(code: .xcodeNotFound, message: "x") },
                                xcode: { XcodeEnvironment(status: .notFound, developerDirectory: nil, xcodeVersion: nil,
                                                          buildVersion: nil, issues: [], collectedAt: FixedClock().now()) },
                                host: { collector.hostEnvironment() }, snapshot: { collector.resourceSnapshot() },
                                clock: FixedClock())
        let out = await SRMCommandLine.run(["resources", "watch"], dependencies: d)
        XCTAssertEqual(out.exitCode, .unavailable, "feature reported unavailable, not crashed")
    }
}
