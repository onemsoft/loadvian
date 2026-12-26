import Darwin
import Foundation
import IPCKit
import ResourceKit
@testable import SRMCLI
import SRMCore
@testable import StorageKit
import XCTest

private let now = FixedClock().now()
private let udid = "FA4E0000-0000-4000-8000-000000000001"

private final class PressureBox: @unchecked Sendable {
    private let lock = NSLock()
    private var level: MemoryPressureState
    init(_ l: MemoryPressureState) { level = l }
    var value: MemoryPressureState {
        get { lock.withLock { level } }
        set { lock.withLock { level = newValue } }
    }
}

/// Test-owned fake home directory with a small developer-storage layout.
private final class FakeHome {
    let root: String
    init() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("srm-cli-storage-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let r = realpath(base.path, nil)!
        root = String(cString: r)
        free(r)
    }

    func file(_ rel: String, _ bytes: Int) throws {
        let p = root + "/" + rel
        try FileManager.default.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: p, contents: Data(repeating: 0x41, count: bytes))
    }

    func cleanup() { try? FileManager.default.removeItem(atPath: root) }
}

private func simulators() -> SimulatorInventory {
    let rt = SimulatorRuntime(identifier: "com.apple.CoreSimulator.SimRuntime.iOS-27-2", name: "iOS 27.2", platform: "iOS",
                              version: "27.2", buildVersion: "24B8117", availability: .available, isInternal: false)
    let d = SimulatorDevice(udid: udid, name: "iPhone 17", state: .shutdown, availability: .available,
                            runtimeIdentifier: rt.identifier, deviceTypeIdentifier: nil, lastUsedAt: nil,
                            reportedDataSizeBytes: 1_000)
    return SimulatorInventory(runtimes: [rt], deviceTypes: [], devices: [d], issues: [], isPartial: false, source: "t",
                              collectedAt: now)
}

private func deps(home: FakeHome, pressure: PressureBox) -> CLIDependencies {
    let image = RuntimeImage(imageID: "IMG", runtimeIdentifier: "com.apple.CoreSimulator.SimRuntime.iOS-27-2",
                             version: "27.2", build: "24B8117", platformIdentifier: nil, state: "Ready", kind: "Disk Image",
                             reportedBytes: .valid(8_000_000_000, unit: "bytes", source: "t"), deletable: true,
                             mounted: true, lastUsedAt: nil)
    let root = home.root
    let storage = StorageEnvironment(
        resolver: StorageRootResolver(homeDirectory: root),
        volume: { DarwinVolumeCapacityProbe().volume(path: root, label: "~", at: $0) },
        runtimeImages: { .success([image]) },
        pressure: { pressure.value },
        activity: { t in
            ActivityObservation(observedAt: t, xcodeRunning: false, xcodebuildRunning: false, xctestRunning: false,
                                simulatorAppRunning: false, bootedDeviceCount: nil, source: "fixture")
        })
    let collector = HostCollector(probe: referenceProbe(pressure: 1), clock: FixedClock())
    let xcode = XcodeEnvironment(status: .available, developerDirectory: "/Applications/Xcode.app/Contents/Developer",
                                 xcodeVersion: "27.2", buildVersion: "27B52", issues: [], collectedAt: now)
    return CLIDependencies(inventory: { () async throws(DiagnosticError) -> SimulatorInventory in simulators() },
                           xcode: { xcode }, host: { collector.hostEnvironment() },
                           snapshot: { collector.resourceSnapshot() }, clock: FixedClock(), storage: storage)
}

private func json(_ out: CLIOutput) throws -> [String: Any] {
    try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(out.stdout.utf8)) as? [String: Any])
}

final class Phase03CLITests: XCTestCase {
    private var home: FakeHome!
    private let pressure = PressureBox(.normal)
    private let ddName = "App-" + DerivedDataAttributor.xcodeHash(ofPath: "/Users/someone/App/App.xcodeproj")

    override func setUpWithError() throws {
        ScanAdmission.isolateForUnitTests()
        home = try FakeHome()
        try home.file("Library/Developer/CoreSimulator/Devices/\(udid)/data/Documents/a.bin", 4_000)
        try home.file("Library/Developer/CoreSimulator/Devices/device_set.plist", 100)
        try home.file("Library/Developer/Xcode/DerivedData/\(ddName)/Index.noindex/DataStore/x", 2_000)
        try home.file("Library/Developer/Xcode/DerivedData/ModuleCache.noindex/m.pcm", 3_000)
        let plist = try PropertyListSerialization.data(fromPropertyList: ["WorkspacePath": "/Users/someone/App/App.xcodeproj"],
                                                       format: .xml, options: 0)
        FileManager.default.createFile(atPath: home.root + "/Library/Developer/Xcode/DerivedData/\(ddName)/info.plist",
                                       contents: plist)
        try home.file("Library/Logs/CoreSimulator/old.log", 500)
        try home.file("Library/Developer/Xcode/Archives/2026/App.xcarchive/dSYMs/x", 900)
    }

    override func tearDown() { home.cleanup() }

    private func run(_ args: [String]) async -> CLIOutput {
        await SRMCommandLine.run(args, dependencies: deps(home: home, pressure: pressure))
    }

    func testSummaryIsLightweightAndJSONIsClean() async throws {
        pressure.value = .warning
        let text = await run(["storage", "summary"])
        XCTAssertEqual(text.exitCode, .success, text.stderr)
        XCTAssertTrue(text.stdout.contains("lightweight observation"))
        XCTAssertTrue(text.stdout.contains("not measured"))
        let out = await run(["storage", "summary", "--json"])
        let j = try json(out)
        XCTAssertEqual(j["command"] as? String, "storage summary")
        let data = try XCTUnwrap(j["data"] as? [String: Any])
        XCTAssertEqual(data["level"] as? String, "lightweight")
        XCTAssertTrue((data["scans"] as? [Any])?.isEmpty ?? false)
        XCTAssertFalse(out.stdout.contains(home.root), "the home directory is never printed")
        let derived = try XCTUnwrap(data["derivedData"] as? [[String: Any]])
        XCTAssertEqual(derived.first?["level"] as? String, "confirmed")
    }

    func testCriticalPressureReducesInventoryToExistenceChecks() async throws {
        pressure.value = .critical
        let out = await run(["storage", "summary", "--json"])
        XCTAssertEqual(out.exitCode, .partial)
        XCTAssertTrue(out.stderr.contains("unsafe_conditions"))
        let data = try XCTUnwrap(try json(out)["data"] as? [String: Any])
        XCTAssertEqual(data["level"] as? String, "minimal")
    }

    func testDetailedScanRefusedUnderUnsafePressure() async throws {
        for level in [MemoryPressureState.warning, .critical, .unknown(rawLevel: nil)] {
            pressure.value = level
            let out = await run(["storage", "scan", "--json"])
            XCTAssertEqual(out.exitCode, .tempFailure, level.label)
            XCTAssertTrue(out.stderr.contains("unsafe_conditions"))
            XCTAssertEqual(try json(out)["ok"] as? Bool, false)
        }
    }

    func testDetailedScanMeasuresFixtureUnderNormalPressure() async throws {
        pressure.value = .normal
        let out = await run(["storage", "scan", "--json"])
        XCTAssertEqual(out.exitCode, .success, out.stderr)
        let data = try XCTUnwrap(try json(out)["data"] as? [String: Any])
        XCTAssertEqual(data["level"] as? String, "detailed")
        let items = try XCTUnwrap(data["items"] as? [[String: Any]])
        let dev = try XCTUnwrap(items.first { $0["id"] as? String == "devices:" + udid })
        let m = try XCTUnwrap(dev["measurement"] as? [String: Any])
        let logical = try XCTUnwrap(m["logicalBytes"] as? [String: Any])
        XCTAssertEqual(logical["value"] as? Int, 4_000)
        XCTAssertEqual((dev["protection"] as? [String: Any])?["status"] as? String, "protected")
        let text = await run(["storage", "scan"])
        XCTAssertTrue(text.stdout.contains("Largest measured items"))
    }

    func testCategoryFilterAndPartialResults() async throws {
        pressure.value = .normal
        for i in 0..<1_100 { try home.file("Library/Logs/CoreSimulator/many/f\(i)", 1) }
        let out = await run(["storage", "scan", "--category", "simulator-logs", "--max-entries", "1000", "--json"])
        XCTAssertEqual(out.exitCode, .partial)
        let data = try XCTUnwrap(try json(out)["data"] as? [String: Any])
        let scans = try XCTUnwrap(data["scans"] as? [[String: Any]])
        XCTAssertEqual(scans.map { $0["rootID"] as? String }, ["simulator-logs"])
        XCTAssertEqual(scans.first?["stopReason"] as? String, "entry_budget")
    }

    func testDevicesAndRuntimes() async throws {
        pressure.value = .warning
        let d = await run(["storage", "devices"])
        XCTAssertEqual(d.exitCode, .success, d.stderr)
        XCTAssertTrue(d.stdout.contains(udid))
        XCTAssertTrue(d.stdout.contains("unmanaged"))
        let r = await run(["storage", "runtimes", "--json"])
        let data = try XCTUnwrap(try json(r)["data"] as? [String: Any])
        let runtimes = try XCTUnwrap(data["runtimes"] as? [[String: Any]])
        XCTAssertEqual(runtimes.first?["dependency"] as? String, "referenced")
        XCTAssertEqual((runtimes.first?["protection"] as? [String: Any])?["status"] as? String, "protected")
    }

    func testPlanPreviewIsNonExecutable() async throws {
        pressure.value = .normal
        let out = await run(["storage", "plan", "--json"])
        XCTAssertEqual(out.exitCode, .success, out.stderr)
        let data = try XCTUnwrap(try json(out)["data"] as? [String: Any])
        XCTAssertEqual(data["executable"] as? Bool, false)
        let entries = try XCTUnwrap(data["entries"] as? [[String: Any]])
        let archive = entries.first { ($0["category"] as? String) == "xcode-archives" }
        XCTAssertEqual(archive?["disposition"] as? String, "protected")
        let text = await run(["storage", "plan"])
        XCTAssertTrue(text.stdout.contains("Nothing was deleted"))

        pressure.value = .warning
        let refused = await run(["storage", "plan", "--json"])
        XCTAssertEqual(refused.exitCode, .partial, "plan falls back to the lightweight inventory")
        XCTAssertTrue(refused.stderr.contains("unsafe_conditions"))
        let rd = try XCTUnwrap(try json(refused)["data"] as? [String: Any])
        XCTAssertEqual((rd["totals"] as? [String: Any])?["candidateCount"] as? Int, 0)
    }

    func testNoDestructiveCommandsAndInvalidArguments() {
        for args in [["storage", "apply"], ["storage", "delete"], ["storage", "purge"], ["storage", "force-clean"],
                     ["storage", "clean"], ["storage", "scan", "--category", "bogus"],
                     ["storage", "summary", "--max-entries", "5000"], ["storage", "scan", "--max-entries", "10"],
                     ["storage", "scan", "--max-duration", "0"], ["storage", "scan", "--root", "/"],
                     ["storage", "scan", "--force"]] {
            if case .success = SRMCommandLine.parse(args) { XCTFail("\(args) must be rejected") }
        }
        XCTAssertEqual(try SRMCommandLine.parse(["storage", "plan", "--category", "simulator-logs",
                                                 "--category", "xcode-caches"]).get().options.categories,
                       ["simulator-logs", "xcode-caches"])
        XCTAssertTrue(SRMCommandLine.helpText.contains("storage plan"))
    }

    /// D-441: the texts follow the gate and what optimization really does.
    func testTheTextsSayWhatThisVersionDoes() async {
        for args in [["storage", "summary"], ["storage", "runtimes"]] {
            let t = await run(args).stdout
            XCTAssertFalse(t.lowercased().contains("removal disabled") || t.contains("removal is disabled"), t)
            if args[1] == "runtimes" { XCTAssertEqual(t.contains("maintenance remove-runtime"), CleanupReleaseGate.runtimeRemoval) }
        }
        let help = SRMCommandLine.helpText
        XCTAssertFalse(help.contains("restarts a running simulator"))
        XCTAssertFalse(help.contains("removal disabled"))
    }

    func testUsageExitCode() async {
        let out = await run(["storage", "apply"])
        XCTAssertEqual(out.exitCode, .usage)
    }

    func testFixtureFilesAreUntouchedByEveryCommand() async throws {
        pressure.value = .normal
        let before = try FileManager.default.subpathsOfDirectory(atPath: home.root).sorted()
        for args in [["storage", "summary"], ["storage", "scan"], ["storage", "devices"], ["storage", "runtimes"],
                     ["storage", "plan"]] {
            _ = await run(args)
        }
        let after = try FileManager.default.subpathsOfDirectory(atPath: home.root).sorted()
        XCTAssertEqual(before, after)
    }

    // MARK: M7-A on-demand device storage (D-135)

    func testDeviceStorageMeasurementScansOnlyListedDevices() async throws {
        let d = deps(home: home, pressure: pressure)
        let r = await SRMCommandLine.measureDeviceStorage(try XCTUnwrap(d.storage), d)
        XCTAssertNil(r.refusal)
        XCTAssertNil(r.stopReason)
        XCTAssertEqual(Array(r.measurements.keys), [udid.uppercased()], "only simctl-listed device folders")
        let m = try XCTUnwrap(r.measurements[udid.uppercased()])
        XCTAssertEqual(m.completeness.status, .complete)
        XCTAssertEqual(m.logicalBytes.value, 4_000)
        XCTAssertGreaterThanOrEqual(m.allocatedBytes.value ?? 0, 4_000)
        XCTAssertGreaterThan(r.entries, 0)
    }

    func testDeviceStorageMeasurementSkipsASymlinkedDeviceFolder() async throws {
        let devices = home.root + "/Library/Developer/CoreSimulator/Devices"
        try FileManager.default.moveItem(atPath: devices + "/" + udid, toPath: home.root + "/elsewhere")
        try FileManager.default.createSymbolicLink(atPath: devices + "/" + udid, withDestinationPath: home.root + "/elsewhere")
        let d = deps(home: home, pressure: pressure)
        let r = await SRMCommandLine.measureDeviceStorage(try XCTUnwrap(d.storage), d)
        XCTAssertTrue(r.measurements.isEmpty, "a symlinked device folder is never followed")
        XCTAssertEqual(r.errors.first?.context["problem"], StorageRootProblem.symbolicLink.rawValue)
    }

    func testDeviceStorageMeasurementRefusedUnlessPressureIsNormal() async throws {
        for level in [MemoryPressureState.warning, .critical, .unknown(rawLevel: nil)] {
            pressure.value = level
            let d = deps(home: home, pressure: pressure)
            let r = await SRMCommandLine.measureDeviceStorage(try XCTUnwrap(d.storage), d)
            XCTAssertEqual(r.refusal?.code, .unsafeConditions, level.label)
            XCTAssertTrue(r.measurements.isEmpty, "unmeasured is never a value")
        }
    }

    func testDeviceStorageMeasurementCancellationGivesNoCompleteValue() async throws {
        let d = deps(home: home, pressure: pressure)
        let env = try XCTUnwrap(d.storage)
        let (gate, open) = AsyncStream<Void>.makeStream()
        let task = Task {
            for await _ in gate { break }
            return await SRMCommandLine.measureDeviceStorage(env, d, budget: ScanBudget(checkInterval: 1))
        }
        task.cancel()
        open.yield()
        open.finish()
        let r = await task.value
        XCTAssertEqual(r.stopReason, .cancelled)
        if let m = r.measurements[udid.uppercased()] {
            XCTAssertNotEqual(m.completeness.status, .complete, "a cancelled device is never complete")
            XCTAssertNil(m.allocatedBytes.value, "a cancelled scan never reports a partial total")
        }
    }
}
