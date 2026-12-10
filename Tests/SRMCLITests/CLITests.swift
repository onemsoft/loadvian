import Foundation
import ResourceKit
@testable import SimulatorKit
@testable import SRMCLI
import SRMCore
import XCTest

private let ts = FixedClock().now()

private func inventory(partial: Bool = false) -> SimulatorInventory {
    let runtime = SimulatorRuntime(identifier: "com.apple.CoreSimulator.SimRuntime.iOS-27-2", name: "iOS 27.2",
                                   platform: "iOS", version: "27.2", buildVersion: "24B8117",
                                   availability: .available, isInternal: false)
    let devices = [
        SimulatorDevice(udid: "FA4E0000-0000-4000-8000-000000000001", name: "iPhone 17", state: .shutdown,
                        availability: .available, runtimeIdentifier: runtime.identifier,
                        deviceTypeIdentifier: "com.apple.CoreSimulator.SimDeviceType.iPhone-17",
                        lastUsedAt: nil, reportedDataSizeBytes: 10),
        SimulatorDevice(udid: "FA4E0000-0000-4000-8000-000000000002", name: "iPad (A16)", state: .booted,
                        availability: .available, runtimeIdentifier: runtime.identifier,
                        deviceTypeIdentifier: nil, lastUsedAt: nil, reportedDataSizeBytes: nil),
    ]
    return SimulatorInventory(runtimes: [runtime], deviceTypes: [], devices: devices,
                              issues: partial ? [InventoryIssue(code: .partialData, message: "m")] : [],
                              isPartial: partial, source: "test", collectedAt: ts)
}

private func deps(inventory inv: Result<SimulatorInventory, DiagnosticError> = .success(inventory()),
                  pressure: Int64 = 1,
                  xcodeStatus: XcodeStatus = .available) -> CLIDependencies {
    let collector = HostCollector(probe: referenceProbe(pressure: pressure), clock: FixedClock())
    let xcode = XcodeEnvironment(status: xcodeStatus, developerDirectory: "/Applications/Xcode.app/Contents/Developer",
                                 xcodeVersion: "27.2", buildVersion: "27B52", issues: [], collectedAt: ts)
    return CLIDependencies(
        inventory: { () async throws(DiagnosticError) -> SimulatorInventory in try inv.get() },
        xcode: { xcode },
        host: { collector.hostEnvironment() },
        snapshot: { collector.resourceSnapshot() },
        clock: FixedClock()
    )
}

private func json(_ out: CLIOutput) throws -> [String: Any] {
    try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(out.stdout.utf8)) as? [String: Any])
}

final class CLITests: XCTestCase {
    func testParse() {
        XCTAssertEqual(try SRMCommandLine.parse([]).get().command, .help)
        XCTAssertEqual(try SRMCommandLine.parse(["--help"]).get().command, .help)
        XCTAssertEqual(try SRMCommandLine.parse(["devices", "list", "--json"]).get(),
                       SRMCommandLine.Invocation(command: .devicesList, json: true))
        XCTAssertEqual(try SRMCommandLine.parse(["--json", "resources", "snapshot"]).get().command, .resourcesSnapshot)
        XCTAssertEqual(try SRMCommandLine.parse(["--version"]).get().command, .version)
        guard case .failure(let e) = SRMCommandLine.parse(["devices", "boot"]) else { return XCTFail("expected usage error") }
        XCTAssertEqual(e.code, .usage)
        guard case .failure = SRMCommandLine.parse(["status", "--force"]) else { return XCTFail("expected usage error") }
    }

    func testHelpAndVersion() async throws {
        let help = await SRMCommandLine.run(["--help"], dependencies: deps())
        XCTAssertEqual(help.exitCode, .success)
        XCTAssertTrue(help.stdout.contains("devices list"))
        XCTAssertTrue(help.stdout.contains("read-only"))
        XCTAssertEqual(help.stderr, "")
        let v = await SRMCommandLine.run(["--version"], dependencies: deps())
        XCTAssertEqual(v.stdout, "loadvian \(SRMIdentity.version)\n")
        let vj = await SRMCommandLine.run(["--version", "--json"], dependencies: deps())
        XCTAssertEqual(try json(vj)["toolVersion"] as? String, SRMIdentity.version)
    }

    func testUnknownCommandIsUsageError() async {
        for args in [["devices", "erase"], ["boot"], ["status", "--x"], ["resources"]] {
            let out = await SRMCommandLine.run(args, dependencies: deps())
            XCTAssertEqual(out.exitCode, .usage, "\(args)")
            XCTAssertEqual(out.stdout, "", "usage errors never print to stdout")
            XCTAssertTrue(out.stderr.contains("usage"))
        }
    }

    func testDevicesListJSON() async throws {
        let out = await SRMCommandLine.run(["devices", "list", "--json"], dependencies: deps())
        XCTAssertEqual(out.exitCode, .success)
        XCTAssertEqual(out.stderr, "")
        XCTAssertFalse(out.stdout.contains("\u{1B}"), "no ANSI in JSON")
        let obj = try json(out)
        XCTAssertEqual(obj["schemaVersion"] as? Int, 1)
        XCTAssertEqual(obj["tool"] as? String, "loadvian")
        XCTAssertEqual(obj["command"] as? String, "devices list")
        XCTAssertEqual(obj["ok"] as? Bool, true)
        let data = try XCTUnwrap(obj["data"] as? [String: Any])
        let devices = try XCTUnwrap(data["devices"] as? [[String: Any]])
        XCTAssertEqual(devices.count, 2)
        XCTAssertEqual(devices.first?["state"] as? String, "Shutdown")
        XCTAssertEqual((devices.first?["availability"] as? [String: Any])?["status"] as? String, "available")
    }

    func testJSONIsDeterministic() async {
        let a = await SRMCommandLine.run(["status", "--json"], dependencies: deps())
        let b = await SRMCommandLine.run(["status", "--json"], dependencies: deps())
        XCTAssertEqual(a.stdout, b.stdout)
    }

    func testDevicesListHuman() async {
        let out = await SRMCommandLine.run(["devices", "list"], dependencies: deps())
        XCTAssertEqual(out.exitCode, .success)
        XCTAssertTrue(out.stdout.hasPrefix("UDID"))
        XCTAssertTrue(out.stdout.contains("FA4E0000-0000-4000-8000-000000000002  Booted"))
        XCTAssertTrue(out.stdout.contains("2 devices"))
    }

    func testRuntimesList() async throws {
        let out = await SRMCommandLine.run(["runtimes", "list"], dependencies: deps())
        XCTAssertEqual(out.exitCode, .success)
        XCTAssertTrue(out.stdout.contains("iOS 27.2"))
        let j = await SRMCommandLine.run(["runtimes", "list", "--json"], dependencies: deps())
        let data = try XCTUnwrap(try json(j)["data"] as? [String: Any])
        XCTAssertEqual((data["runtimes"] as? [Any])?.count, 1)
    }

    func testPartialInventoryExitsOne() async throws {
        let out = await SRMCommandLine.run(["devices", "list", "--json"], dependencies: deps(inventory: .success(inventory(partial: true))))
        XCTAssertEqual(out.exitCode, .partial)
        XCTAssertEqual(try json(out)["ok"] as? Bool, false)
        XCTAssertTrue(out.stderr.contains("partial_data"))
    }

    func testFailureExitCodes() async throws {
        let cases: [(DiagnosticCode, ExitCode)] = [
            (.xcodeNotFound, .unavailable), (.commandLineToolsOnly, .unavailable),
            (.simulatorServiceUnavailable, .unavailable), (.commandTimedOut, .tempFailure),
            (.invalidOutput, .dataError), (.emptyOutput, .dataError), (.outputTruncated, .dataError),
            (.commandCancelled, .cancelled), (.internalError, .software),
        ]
        for (code, exit) in cases {
            let d = deps(inventory: .failure(DiagnosticError(code: code, message: "m")))
            let out = await SRMCommandLine.run(["devices", "list", "--json"], dependencies: d)
            XCTAssertEqual(out.exitCode, exit, "\(code)")
            let obj = try json(out)
            XCTAssertEqual(obj["ok"] as? Bool, false)
            XCTAssertTrue(obj["data"] is NSNull || obj["data"] == nil)
            XCTAssertEqual(((obj["errors"] as? [[String: Any]])?.first)?["code"] as? String, code.rawValue)
            XCTAssertTrue(out.stderr.hasPrefix("loadvian: error: \(code.rawValue)"))
            let human = await SRMCommandLine.run(["devices", "list"], dependencies: d)
            XCTAssertEqual(human.stdout, "", "errors go to stderr only")
            XCTAssertEqual(human.exitCode, exit)
        }
    }

    func testStatusDegradesToPartialWhenSimulatorsUnavailable() async throws {
        let d = deps(inventory: .failure(DiagnosticError(code: .simulatorServiceUnavailable, message: "m")))
        let out = await SRMCommandLine.run(["status", "--json"], dependencies: d)
        XCTAssertEqual(out.exitCode, .partial)
        let data = try XCTUnwrap(try json(out)["data"] as? [String: Any])
        XCTAssertNil(data["simulators"] as? [String: Any])
        XCTAssertNotNil(data["host"] as? [String: Any])
        let human = await SRMCommandLine.run(["status"], dependencies: d)
        XCTAssertTrue(human.stdout.contains("Simulators: unavailable"))
    }

    func testStatusHuman() async {
        let out = await SRMCommandLine.run(["status"], dependencies: deps(pressure: 2))
        XCTAssertEqual(out.exitCode, .success)
        XCTAssertTrue(out.stdout.contains("Mac16,1 arm64"))
        XCTAssertTrue(out.stdout.contains("Xcode:      available 27.2 (27B52)"))
        XCTAssertTrue(out.stdout.contains("Booted=1"))
        XCTAssertTrue(out.stdout.contains("Pressure:   warning"))
    }

    func testSnapshotUnknownPressureIsPartial() async throws {
        let out = await SRMCommandLine.run(["resources", "snapshot", "--json"], dependencies: deps(pressure: 3))
        XCTAssertEqual(out.exitCode, .partial)
        let data = try XCTUnwrap(try json(out)["data"] as? [String: Any])
        let memory = try XCTUnwrap(data["memory"] as? [String: Any])
        let pressure = try XCTUnwrap(memory["pressure"] as? [String: Any])
        XCTAssertEqual((pressure["state"] as? [String: Any])?["state"] as? String, "unknown")
        XCTAssertNil(memory["availableBytes"], "no simplistic available-memory figure")
    }

    func testSnapshotHuman() async {
        let out = await SRMCommandLine.run(["resources", "snapshot"], dependencies: deps())
        XCTAssertEqual(out.exitCode, .success)
        XCTAssertTrue(out.stdout.contains("Memory pressure:      normal (raw level 1)"))
        XCTAssertTrue(out.stdout.contains("(4P + 6E)"))
    }

    func testExitCodeValuesAreStable() {
        XCTAssertEqual(ExitCode.allCases.map(\.rawValue), [0, 1, 2, 3, 4, 64, 65, 69, 70, 75, 130])
    }
}
