import Foundation
@testable import HostIntelKit
import SRMCore
import XCTest

private let me: UInt32 = 501
private let udidA = "FA4E0000-0000-4000-8000-00000000000A"
private let udidB = "FA4E0000-0000-4000-8000-00000000000B"
private let MB: UInt64 = 1_048_576

private func rec(_ pid: Int32, _ ppid: Int32, _ path: String?, start: Int64? = nil, uid: UInt32 = me,
                 footprint: UInt64? = 10 * MB, cpuNs: UInt64? = 0, name: String? = nil) -> ProcessRecord {
    let src = "test"
    return ProcessRecord(
        identity: ProcessIdentity(pid: pid, startMicroseconds: start ?? Int64(pid) * 1_000),
        parentPID: ppid, uid: uid, executablePath: path,
        name: name ?? path.map { ($0 as NSString).lastPathComponent } ?? "pid-\(pid)",
        footprintBytes: footprint.map { .valid($0, unit: "bytes", source: src) }
            ?? .missing(unit: "bytes", source: src, validity: .permissionDenied),
        residentBytes: footprint.map { .valid($0 * 2, unit: "bytes", source: src) }
            ?? .missing(unit: "bytes", source: src, validity: .permissionDenied),
        virtualBytes: .valid(400_000 * MB, unit: "bytes", source: src),
        cpuTimeNanoseconds: cpuNs.map { .valid($0, unit: "ns", source: src) }
            ?? .missing(unit: "ns", source: src, validity: .permissionDenied))
}

final class FakeProcessProbe: ProcessProbe, @unchecked Sendable {
    let currentUID: UInt32 = me
    var table: [Int32: ProcessReadResult]
    var simArgs: [Int32: [String]]
    var bundles: [String: String]
    var argsReadFor: [Int32] = []
    var bundleReads = 0

    init(_ records: [ProcessRecord], exited: [Int32] = [], denied: [Int32] = [], simArgs: [Int32: [String]] = [:],
         bundles: [String: String] = [:]) {
        var t: [Int32: ProcessReadResult] = [:]
        for r in records { t[r.identity.pid] = .record(r) }
        for p in exited { t[p] = .exited }
        for p in denied { t[p] = .denied }
        table = t
        self.simArgs = simArgs
        self.bundles = bundles
    }
    func listPIDs() -> Result<[Int32], ProbeFailure> { .success(table.keys.sorted()) }
    func read(pid: Int32) -> ProcessReadResult { table[pid] ?? .exited }
    /// What is known about processes that could not be read.
    var owners: [Int32: ProcessOwner] = [:]
    func owner(pid: Int32) -> ProcessOwner { if case .record(let r)? = table[pid] { .user(r.uid) } else { owners[pid] ?? .gone } }
    func launchdSimUDIDs(pid: Int32) -> Result<[String], ProbeFailure> {
        argsReadFor.append(pid)
        return .success(simArgs[pid] ?? [])
    }
    func bundleIdentifier(appPath: String) -> String? {
        bundleReads += 1
        return bundles[appPath]
    }
}

private let xcodeApp = "/Applications/Xcode.app"
private let bundles: [String: String] = [
    xcodeApp: "com.apple.dt.Xcode",
    xcodeApp + "/Contents/Developer/Applications/Simulator.app": "com.apple.iphonesimulator",
    "/Applications/Google Chrome.app": "com.google.Chrome",
    "/Applications/Google Chrome.app/Contents/Frameworks/Helpers/Google Chrome Helper (Renderer).app": "com.google.Chrome.helper.renderer",
    "/Applications/Cursor.app": "com.todesktop.230313mzl4w4u92",
    "/Applications/Grok Build.app": "com.todesktop.230313mzl4w4u92",
    "/Applications/Claude.app": "com.anthropic.claudefordesktop",
    "/Applications/Notes.app": "com.apple.Notes",
]
private let coreSim = "/Library/Developer/PrivateFrameworks/CoreSimulator.framework/Versions/A/XPCServices/com.apple.CoreSimulator.CoreSimulatorService.xpc/Contents/MacOS/com.apple.CoreSimulator.CoreSimulatorService"
private let runtime = "/Library/Developer/CoreSimulator/Volumes/iOS_24B8117/Library/Developer/CoreSimulator/Profiles/Runtimes/iOS 27.2.simruntime/Contents/Resources/RuntimeRoot"

/// A representative process table (fixture): pid → record.
private func table() -> [ProcessRecord] {
    [
        rec(1, 0, "/sbin/launchd", uid: 0, footprint: nil),
        rec(90, 1, "/System/Library/CoreServices/WindowServer", uid: 88, footprint: nil),
        rec(100, 1, xcodeApp + "/Contents/MacOS/Xcode", footprint: 900 * MB),
        rec(101, 100, xcodeApp + "/Contents/SharedFrameworks/XCBuild.framework/PlugIns/XCBBuildService.bundle/Contents/MacOS/XCBBuildService", footprint: 200 * MB),
        rec(110, 1, xcodeApp + "/Contents/Developer/usr/bin/xcodebuild", footprint: 150 * MB),
        rec(111, 110, xcodeApp + "/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swift-frontend", footprint: 700 * MB),
        rec(120, 1, xcodeApp + "/Contents/Developer/Applications/Simulator.app/Contents/MacOS/Simulator", footprint: 120 * MB),
        rec(130, 1, coreSim, footprint: 60 * MB),
        rec(140, 130, xcodeApp + "/../../Library/Developer/CoreSimulator/launchd_sim", name: "launchd_sim"),
        rec(141, 140, runtime + "/usr/libexec/SpringBoard", footprint: 300 * MB),
        rec(142, 141, runtime + "/Applications/MobileSafari.app/MobileSafari", footprint: 80 * MB),
        rec(150, 130, "/Library/Developer/CoreSimulator/launchd_sim_other", name: "launchd_sim"),
        rec(151, 150, runtime + "/usr/libexec/backboardd", footprint: 40 * MB),
        rec(200, 1, "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", footprint: 500 * MB),
        rec(201, 200, "/Applications/Google Chrome.app/Contents/Frameworks/Helpers/Google Chrome Helper (Renderer).app/Contents/MacOS/Google Chrome Helper (Renderer)", footprint: 250 * MB),
        // Orphaned renderer (parent exited): still Chrome via enclosing bundle.
        rec(202, 1, "/Applications/Google Chrome.app/Contents/Frameworks/Helpers/Google Chrome Helper (Renderer).app/Contents/MacOS/Google Chrome Helper (Renderer)", footprint: 50 * MB),
        rec(300, 1, "/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal", footprint: 90 * MB),
        rec(301, 300, "/bin/zsh", footprint: 5 * MB),
        rec(302, 301, "/Users/someone/.local/share/claude/versions/2.4.1", footprint: 400 * MB),
        rec(303, 302, "/opt/homebrew/bin/node", footprint: 120 * MB),          // MCP server under Claude Code
        rec(304, 303, "/opt/homebrew/bin/python3", footprint: 30 * MB),        // grandchild
        rec(310, 301, "/opt/homebrew/bin/node", footprint: 70 * MB),           // node with no agent ancestor
        rec(320, 301, "/opt/homebrew/bin/codex", footprint: 110 * MB),
        rec(400, 1, "/Applications/Cursor.app/Contents/MacOS/Cursor", footprint: 600 * MB),
        rec(401, 400, "/Applications/Cursor.app/Contents/Frameworks/Cursor Helper (Plugin).app/Contents/MacOS/Cursor Helper (Plugin)", footprint: 200 * MB),
        rec(402, 401, "/opt/homebrew/bin/node", footprint: 90 * MB),           // extension host child
        rec(410, 1, "/Applications/Grok Build.app/Contents/MacOS/Grok Build", footprint: 10 * MB),
        rec(500, 1, "/Applications/Claude.app/Contents/MacOS/Claude", footprint: 350 * MB),
        rec(600, 1, "/Applications/Notes.app/Contents/MacOS/Notes", footprint: 70 * MB),
        rec(700, 1, "/usr/libexec/some_agent", footprint: nil),                // same user, unreadable footprint
        // PID reuse: parent pid 800 started AFTER the child → chain not trusted.
        rec(800, 1, xcodeApp + "/Contents/Developer/usr/bin/xcodebuild", start: 9_000_000, footprint: 10 * MB),
        rec(801, 800, "/usr/bin/clang", start: 5_000, footprint: 20 * MB),
    ]
}

private func input(booted: Set<String> = [udidA], simArgs: [Int32: [String]] = [140: [udidA], 150: [udidB]]) -> Attributor.Input {
    var records: [Int32: ProcessRecord] = [:]
    for r in table() { records[r.identity.pid] = r }
    return Attributor.Input(records: records, currentUID: me, launchdSimUDIDs: simArgs, bootedUDIDs: booted,
                            bundleIdentifiers: bundles)
}

final class AttributionTests: XCTestCase {
    func testAssignmentRules() {
        let (a, devices) = Attributor().assign(input())
        func kind(_ pid: Int32) -> ApplicationKind? { a[pid]?.kind }
        XCTAssertEqual(kind(1), .otherUsers)
        XCTAssertEqual(kind(90), .otherUsers)
        XCTAssertEqual(kind(100), .xcode)
        XCTAssertEqual(a[100]?.basis, .bundleMainExecutable)
        XCTAssertEqual(kind(101), .xcode, "XCBBuildService inherits from Xcode")
        XCTAssertEqual(kind(110), .xcodebuild, "xcodebuild inside Xcode.app is not Xcode")
        XCTAssertEqual(kind(111), .xcodebuild, "compiler under xcodebuild is attributed to xcodebuild")
        XCTAssertEqual(a[111]?.basis, .inheritedFromAncestor)
        XCTAssertEqual(kind(120), .simulatorApp, "Simulator.app nested in Xcode.app")
        XCTAssertEqual(kind(130), .coreSimulatorServices)
        XCTAssertEqual(kind(140), .simulatorDevice)
        XCTAssertEqual(a[141]?.groupID, "simulator_device:\(udidA)")
        XCTAssertEqual(a[142]?.groupID, "simulator_device:\(udidA)")
        XCTAssertEqual(kind(151), .simulatorUnresolved, "launchd_sim of a device that is not booted")
        XCTAssertEqual(kind(200), .chrome)
        XCTAssertEqual(kind(201), .chrome)
        XCTAssertEqual(kind(202), .chrome)
        XCTAssertEqual(a[202]?.basis, .enclosingBundle)
        XCTAssertEqual(a[300]?.groupID, "bundle:Terminal.app", "unknown bundle without readable plist keyed by name")
        XCTAssertEqual(kind(301), .unattributed)
        XCTAssertEqual(kind(302), .claudeCodeCLI, "native install named by version")
        XCTAssertEqual(kind(303), .claudeCodeCLI, "node MCP server under Claude Code")
        XCTAssertEqual(kind(304), .claudeCodeCLI, "grandchild via verified chain")
        XCTAssertEqual(kind(310), .ambiguousRuntime, "node without agent ancestor")
        XCTAssertEqual(kind(320), .codex)
        XCTAssertEqual(kind(400), .cursor)
        XCTAssertEqual(kind(410), .cursor, "renamed app (D-301)")
        XCTAssertEqual(kind(401), .cursor)
        XCTAssertEqual(kind(402), .cursor)
        XCTAssertEqual(kind(500), .claudeDesktop)
        XCTAssertEqual(a[600]?.groupID, "bundle:com.apple.Notes")
        XCTAssertEqual(kind(700), .macosServices, "same-user service in a system location")
        XCTAssertEqual(a[700]?.basis, .systemPath)
        XCTAssertEqual(kind(801), .unattributed, "PID reuse: parent newer than child is not trusted")
        XCTAssertEqual(devices[140], .resolved(udidA))
        XCTAssertEqual(devices[150], .notFound)
        XCTAssertEqual(a.count, table().count, "every process assigned exactly once")
    }

    func testAmbiguousDeviceResolution() {
        XCTAssertEqual(Attributor.resolveDevice(candidates: [udidA, udidB], booted: [udidA, udidB]), .ambiguous([udidA, udidB]))
        XCTAssertEqual(Attributor.resolveDevice(candidates: [udidA.lowercased()], booted: [udidA]), .resolved(udidA))
        XCTAssertEqual(Attributor.resolveDevice(candidates: [], booted: [udidA]), .notFound)
        let (a, _) = Attributor().assign(input(booted: [udidA, udidB], simArgs: [140: [udidA, udidB], 150: [udidB]]))
        XCTAssertEqual(a[141]?.kind, .simulatorUnresolved, "ambiguous launchd_sim is never guessed")
        XCTAssertEqual(a[151]?.groupID, "simulator_device:\(udidB)")
    }

    func testDepthLimit() {
        var records: [Int32: ProcessRecord] = [:]
        records[10] = rec(10, 1, "/opt/homebrew/bin/claude")
        for pid in Int32(11)...Int32(40) { records[pid] = rec(pid, pid - 1, "/usr/bin/tool\(pid)") }
        let (a, _) = Attributor(maxAncestorDepth: 5).assign(Attributor.Input(records: records, currentUID: me))
        XCTAssertEqual(a[12]?.kind, .claudeCodeCLI)
        XCTAssertEqual(a[40]?.kind, .unattributed, "beyond the depth limit")
    }

    func testCycleIsSafe() {
        // A reparenting race can produce a cycle; the depth limit and start-time check must terminate.
        let records: [Int32: ProcessRecord] = [20: rec(20, 21, "/usr/bin/a", start: 100), 21: rec(21, 20, "/usr/bin/b", start: 100)]
        let (a, _) = Attributor().assign(Attributor.Input(records: records, currentUID: me))
        XCTAssertEqual(a.count, 2)
    }

    func testScanAggregatesWithoutDoubleCounting() async throws {
        let probe = FakeProcessProbe(table(), exited: [900], denied: [901], simArgs: [140: [udidA], 150: [udidB]],
                                     bundles: bundles)
        let scanner = AttributionScanner(probe: probe, clock: FixedClock())
        let scan = try await scanner.scan(bootedUDIDs: [udidA]).get()
        XCTAssertEqual(scan.processesListed, table().count + 2)
        XCTAssertEqual(scan.processesRead, table().count)
        XCTAssertEqual(scan.exitedDuringScan, 1)
        XCTAssertEqual(scan.deniedBasicInfo, 1)
        XCTAssertEqual(scan.groups.map(\.processCount).reduce(0, +), table().count, "exclusive groups")
        let readableTotal = table().compactMap(\.footprintBytes.value).reduce(0, +)
        XCTAssertEqual(scan.groups.compactMap(\.footprintBytes.value).reduce(0, +), readableTotal)

        let xb = try XCTUnwrap(scan.groups.first { $0.kind == .xcodebuild })
        XCTAssertEqual(xb.footprintBytes.value, 150 * MB + 700 * MB + 10 * MB, "includes the untrusted-parent xcodebuild itself")
        XCTAssertEqual(xb.confidence, .partial)
        let chrome = try XCTUnwrap(scan.groups.first { $0.kind == .chrome })
        XCTAssertEqual(chrome.footprintBytes.value, 800 * MB)
        let core = try XCTUnwrap(scan.groups.first { $0.kind == .coreSimulatorServices })
        XCTAssertEqual(core.footprintBytes.value, 60 * MB)
        let dev = try XCTUnwrap(scan.groups.first { $0.kind == .simulatorDevice })
        XCTAssertEqual(dev.key, udidA)
        XCTAssertEqual(dev.footprintBytes.value, 10 * MB + 300 * MB + 80 * MB, "shared services not included")
        XCTAssertEqual(dev.confidence, .partial)
        let services = try XCTUnwrap(scan.groups.first { $0.kind == .macosServices })
        XCTAssertEqual(services.footprintUnreadableCount, 1)
        XCTAssertEqual(services.footprintBytes.validity, .permissionDenied, "only member unreadable")
        let unattributed = try XCTUnwrap(scan.groups.first { $0.kind == .unattributed })
        XCTAssertEqual(unattributed.processCount, 2, "zsh and clang with untrusted parent")
        XCTAssertEqual(unattributed.confidence, .unknown)
        let others = try XCTUnwrap(scan.groups.first { $0.kind == .otherUsers })
        XCTAssertEqual(others.footprintBytes.validity, .permissionDenied)
        XCTAssertEqual(others.confidence, .unknown)
        XCTAssertEqual(scan.groups.first { $0.kind == .ambiguousRuntime }?.confidence, .ambiguous)
        XCTAssertNotEqual(xb.residentBytesNonAdditive.value, xb.footprintBytes.value, "RSS kept separate")

        XCTAssertEqual(scan.simulatorDevices.count, 1)
        XCTAssertEqual(scan.simulatorDevices[0].status, .matchedPartial)
        XCTAssertEqual(scan.simulatorDevices[0].footprintBytes.value, 390 * MB)
        XCTAssertEqual(Set(probe.argsReadFor), [140, 150], "arguments read for launchd_sim only")
        XCTAssertEqual(scan.cpuIntervalSeconds, nil)
        XCTAssertEqual(xb.cpuPercent.validity, .insufficientData)
    }

    func testNoBootedDeviceReportsNotFound() async throws {
        let probe = FakeProcessProbe([rec(130, 1, coreSim)], bundles: bundles)
        let scan = try await AttributionScanner(probe: probe, clock: FixedClock()).scan(bootedUDIDs: [udidA]).get()
        XCTAssertEqual(scan.simulatorDevices.first?.status, .notFound)
        XCTAssertNil(scan.simulatorDevices.first?.footprintBytes.value)
    }

    func testCPUDeltasAndPIDReuse() async throws {
        let clock = ManualClock()
        let first = [rec(10, 1, "/opt/homebrew/bin/claude", start: 1_000, cpuNs: 1_000_000_000),
                     rec(11, 1, "/opt/homebrew/bin/codex", start: 1_000, cpuNs: 0)]
        let probe = FakeProcessProbe(first)
        let scanner = AttributionScanner(probe: probe, clock: clock)
        _ = try await scanner.scan().get()
        clock.advance(seconds: 10)
        // pid 10 used 5 s of CPU in 10 s → 50 %; pid 11 was replaced by a new process (different start time).
        probe.table = [10: .record(rec(10, 1, "/opt/homebrew/bin/claude", start: 1_000, cpuNs: 6_000_000_000)),
                       11: .record(rec(11, 1, "/opt/homebrew/bin/codex", start: 2_000, cpuNs: 50))]
        let scan = try await scanner.scan().get()
        XCTAssertEqual(try XCTUnwrap(scan.cpuIntervalSeconds), 10, accuracy: 0.001)
        let claude = try XCTUnwrap(scan.groups.first { $0.kind == .claudeCodeCLI })
        XCTAssertEqual(try XCTUnwrap(claude.cpuPercent.value), 50, accuracy: 0.001)
        let codex = try XCTUnwrap(scan.groups.first { $0.kind == .codex })
        XCTAssertEqual(codex.cpuPercent.validity, .insufficientData, "reused PID has no delta")
    }

    func testBundleIdentifierCache() async throws {
        let probe = FakeProcessProbe(table(), bundles: bundles)
        let scanner = AttributionScanner(probe: probe, clock: FixedClock())
        _ = try await scanner.scan().get()
        let firstReads = probe.bundleReads
        _ = try await scanner.scan().get()
        XCTAssertEqual(probe.bundleReads, firstReads, "Info.plist read once per bundle")
    }

    func testReportsCarryNoFullPaths() async throws {
        let probe = FakeProcessProbe(table(), simArgs: [140: [udidA]], bundles: bundles)
        let scan = try await AttributionScanner(probe: probe, clock: FixedClock()).scan(bootedUDIDs: [udidA]).get()
        let json = String(decoding: try SRMJSON.encoder(pretty: false).encode(scan), as: UTF8.self)
        XCTAssertFalse(json.contains("/Users/"))
        XCTAssertFalse(json.contains("/Applications/"))
        XCTAssertFalse(json.contains("someone"))
    }

    func testUDIDScanAndProcArgsParsing() {
        XCTAssertEqual(UDIDScan.uuids(in: "/x/Devices/\(udidA.lowercased())/data"), [udidA])
        XCTAssertEqual(UDIDScan.uuids(in: "no uuid here"), [])
        XCTAssertEqual(UDIDScan.uuids(in: "A\(udidA)"), [], "embedded in a longer hex run")
        // argc=2, exec path, padding, two args, then an environment entry containing a UUID that must be ignored.
        var buf: [UInt8] = []
        withUnsafeBytes(of: Int32(2).littleEndian) { buf.append(contentsOf: $0) }
        buf += Array("/path/launchd_sim".utf8) + [0, 0, 0]
        buf += Array("launchd_sim".utf8) + [0]
        buf += Array("/Devices/\(udidA)/data/var/run/launchd_bootstrap.plist".utf8) + [0]
        buf += Array("SECRET_TOKEN=\(udidB)".utf8) + [0]
        XCTAssertEqual(ProcArgs.udids(inProcArgs2: buf), [udidA])
        XCTAssertEqual(ProcArgs.udids(inProcArgs2: [1, 0]), [])
    }

    /// M9: one simulator's memory, installed apps kept apart; no number without an exact attribution.
    func testSimulatorFootprintReader() throws {
        let app = "/Users/x/Library/Developer/CoreSimulator/Devices/\(udidA)/data/Containers/Bundle/Application/1/My.app/My"
        let records = table() + [rec(143, 140, app, footprint: 500 * MB)]
        let probe = FakeProcessProbe(records, simArgs: [140: [udidA], 150: [udidB]])
        let now = Date(timeIntervalSince1970: 60 + 140_000 / 1e6)
        let r = try XCTUnwrap(SimulatorFootprintReader.read(udid: udidA, bootedUDIDs: [udidA], probe: probe, now: now))
        XCTAssertEqual(r.systemBytes, 390 * MB)
        XCTAssertEqual(r.appBytes, 500 * MB)
        XCTAssertEqual(r.processCount, 4)
        XCTAssertEqual(r.appProcessCount, 2, "the installed app and Safari")
        let hosts = FakeProcessProbe(records + [rec(147, 140, runtime + "/Applications/PosterBoard.app/PosterBoard", footprint: MB),
                                                rec(148, 140, runtime + "/Applications/WidgetRenderer_Default.app/WidgetRenderer_Default", footprint: MB)],
                                     simArgs: [140: [udidA], 150: [udidB]])
        let h = try XCTUnwrap(SimulatorFootprintReader.read(udid: udidA, bootedUDIDs: [udidA], probe: hosts, now: now))
        XCTAssertEqual(h.appProcessCount, 2, "wallpaper and widgets are not apps somebody opened")
        XCTAssertEqual(h.systemBytes, 392 * MB)
        XCTAssertTrue(r.complete)
        XCTAssertEqual(try XCTUnwrap(r.secondsSinceBoot), 60, accuracy: 0.01)
        XCTAssertNil(SimulatorFootprintReader.read(udid: udidB, bootedUDIDs: [udidA], probe: probe), "not booted")
        let partial = FakeProcessProbe(records + [rec(144, 140, runtime + "/usr/libexec/x", footprint: nil)], simArgs: [140: [udidA]])
        XCTAssertEqual(SimulatorFootprintReader.read(udid: udidA, bootedUDIDs: [udidA], probe: partial)?.complete, false)
        // M-01: a process that cannot be read is a gap, also when not even its owner is known. Only one that verifiably
        // ended or belongs to another user is not.
        for (result, owner, complete) in [(ProcessReadResult.denied, ProcessOwner.user(me), false), (.exited, .user(me), false),
                                          (.exited, .unknown, false), (.denied, .unknown, false),
                                          (.denied, .user(0), true), (.exited, .gone, true)] {
            let hidden = FakeProcessProbe(records, simArgs: [140: [udidA], 150: [udidB]])
            hidden.table[145] = result
            hidden.owners = [145: owner]
            XCTAssertEqual(SimulatorFootprintReader.read(udid: udidA, bootedUDIDs: [udidA], probe: hidden)?.complete, complete, "\(result) \(owner)")
        }
        // Live: an existing process has an owner, a pid that cannot exist is gone.
        XCTAssertEqual(DarwinProcessProbe().owner(pid: getpid()), .user(getuid()))
        XCTAssertEqual(DarwinProcessProbe().owner(pid: 99_999_999), .gone)
        let ended = FakeProcessProbe(records, exited: [145], simArgs: [140: [udidA], 150: [udidB]])
        XCTAssertEqual(SimulatorFootprintReader.read(udid: udidA, bootedUDIDs: [udidA], probe: ended)?.complete, true)
        let orphan = FakeProcessProbe(records + [rec(146, 1, runtime + "/usr/libexec/y", footprint: MB)], simArgs: [140: [udidA], 150: [udidB]])
        XCTAssertEqual(SimulatorFootprintReader.read(udid: udidA, bootedUDIDs: [udidA], probe: orphan)?.complete, false, "no simulator can be told")
    }

    /// D-231: one start of a simulator is its `launchd_sim` process; an unreadable process of this user hides one.
    func testSimulatorRoots() {
        let records = table()
        let probe = FakeProcessProbe(records, simArgs: [140: [udidA], 150: [udidB]])
        XCTAssertEqual(SimulatorFootprintReader.roots(udid: udidA, probe: probe)?.map(\.pid), [140])
        XCTAssertEqual(SimulatorFootprintReader.roots(udid: "FA4E0000-0000-4000-8000-0000000000FF", probe: probe), [])
        XCTAssertNil(SimulatorFootprintReader.roots(udid: udidA, probe: FakeProcessProbe(records, simArgs: [140: [udidA]])), "whose is 150?")
        for (owner, readable) in [(ProcessOwner.user(me), false), (.unknown, false), (.user(0), true), (.gone, true)] {
            let hidden = FakeProcessProbe(records, simArgs: [140: [udidA], 150: [udidB]])
            hidden.table[145] = .denied
            hidden.owners = [145: owner]
            XCTAssertEqual(SimulatorFootprintReader.roots(udid: udidA, probe: hidden) != nil, readable, "\(owner)")
        }
    }
}
