import Darwin
import Foundation
import SRMCore
@testable import StorageKit
import XCTest

/// M7-C (D-144): installed-application inventory from synthetic device layouts only. No simulator, no simctl.
final class SimulatorAppInventoryTests: XCTestCase {
    let udid = "11111111-2222-4333-8444-555555555555"
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var tree: FixtureTree!

    override func setUpWithError() throws {
        ScanAdmission.isolateForUnitTests()
        tree = try FixtureTree("apps")
    }
    override func tearDown() { tree.cleanup() }

    var collector: SimulatorAppInventoryCollector { SimulatorAppInventoryCollector(homeDirectory: tree.root) }
    var device: String { "Library/Developer/CoreSimulator/Devices/\(udid)" }
    var containers: String { device + "/data/Containers" }

    func uuid(_ n: Int) -> String { String(format: "AAAAAAAA-0000-4000-8000-%012d", n) }

    func plist(_ relative: String, _ value: [String: Any]) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: value, format: .binary, options: 0)
        try tree.dir((relative as NSString).deletingLastPathComponent)
        XCTAssertTrue(FileManager.default.createFile(atPath: tree.path(relative), contents: data))
    }

    func metadata(_ containerRel: String, id: String, staticUsage: Int? = nil) throws {
        var m: [String: Any] = ["MCMMetadataIdentifier": id]
        if let staticUsage { m["MCMMetadataInfo"] = ["StaticDiskUsage": staticUsage] }
        try plist(containerRel + "/" + SimulatorAppInventoryCollector.metadataName, m)
    }

    /// One installed app: bundle container with metadata, `<name>.app/Info.plist`, optional icon and data container.
    @discardableResult
    func app(_ n: Int, id: String, name: String, display: String? = nil, version: String = "1.0", build: String = "7",
             icon: Bool = true, dataBytes: Int? = 2_000, bundleBytes: Int = 5_000) throws -> String {
        let c = containers + "/Bundle/Application/" + uuid(n)
        try metadata(c, id: id, staticUsage: 123_456)
        var info: [String: Any] = ["CFBundleIdentifier": id, "CFBundleName": name, "CFBundleShortVersionString": version,
                                   "CFBundleVersion": build]
        if let display { info["CFBundleDisplayName"] = display }
        if icon {
            info["CFBundleIcons"] = ["CFBundlePrimaryIcon": ["CFBundleIconFiles": ["AppIcon60x60"], "CFBundleIconName": "AppIcon"]]
            try tree.file(c + "/\(name).app/AppIcon60x60@2x.png", bytes: 200)
            try tree.file(c + "/\(name).app/AppIcon76x76@2x~ipad.png", bytes: 200)
        }
        try plist(c + "/\(name).app/Info.plist", info)
        try tree.file(c + "/\(name).app/\(name)", bytes: bundleBytes)
        if let dataBytes {
            let d = containers + "/Data/Application/" + uuid(100 + n)
            try metadata(d, id: id)
            try tree.file(d + "/Documents/db.sqlite", bytes: dataBytes)
        }
        return c
    }

    func standardDevice() throws {
        try app(1, id: "com.example.alpha", name: "Alpha", display: "Alpha Display")
        try app(2, id: "com.example.beta.uitests.xctrunner", name: "BetaUITests-Runner", icon: false, dataBytes: nil)
        try metadata(containers + "/Data/Application/" + uuid(301), id: "com.apple.mobilesafari")
        try tree.file(containers + "/Data/Application/" + uuid(301) + "/Library/x", bytes: 3_000)
        try metadata(containers + "/Data/Application/" + uuid(302), id: "com.example.removed")
        try metadata(containers + "/Shared/AppGroup/" + uuid(401), id: "group.com.example.shared")
        try tree.file(containers + "/Shared/AppGroup/" + uuid(401) + "/shared.db", bytes: 9_000)
        try metadata(containers + "/Data/PluginKitPlugin/" + uuid(501), id: "com.example.alpha.widget")
        try tree.dir(containers + "/Shared/SystemGroup/" + uuid(601))
    }

    // MARK: Discovery

    func testDiscoversInstalledAppsWithMetadataWithoutBooting() throws {
        try standardDevice()
        let inv = collector.metadata(udid: udid, now: now)
        XCTAssertEqual(inv.presence, .apps(2))
        XCTAssertEqual(inv.apps.count, 2)
        let alpha = try XCTUnwrap(inv.apps.first { $0.bundleIdentifier == "com.example.alpha" })
        XCTAssertEqual(alpha.displayName, "Alpha Display")
        XCTAssertEqual(alpha.version, "1.0")
        XCTAssertEqual(alpha.build, "7")
        XCTAssertEqual(alpha.kind, .application)
        XCTAssertEqual(alpha.iconFile, "Alpha.app/AppIcon60x60@2x.png")
        XCTAssertEqual(alpha.reportedBundleBytes, 123_456)
        XCTAssertEqual(alpha.dataContainers, [uuid(101)])
        XCTAssertEqual(alpha.bundleSize, .notMeasured)
        XCTAssertEqual(alpha.dataSize, .notMeasured)
        XCTAssertTrue(alpha.problems.isEmpty)

        let runner = try XCTUnwrap(inv.apps.first { $0.kind == .testRunner })
        XCTAssertEqual(runner.displayName, "BetaUITests-Runner")
        XCTAssertNil(runner.iconFile)
        XCTAssertEqual(runner.dataSize, .noContainer)
        XCTAssertEqual(inv.userAppCount, 1)
        XCTAssertEqual(inv.testRunnerCount, 1)

        // System app data, unmatched data, app groups and extension data are separate and unattributed.
        XCTAssertEqual(inv.systemAppData.containers, 1)
        XCTAssertEqual(inv.unmatchedData.containers, 1)
        XCTAssertEqual(inv.appGroups.containers, 1)
        XCTAssertEqual(inv.extensionData.containers, 1)
        XCTAssertNil(inv.sizes)
        XCTAssertFalse(inv.cancelled)
    }

    // MARK: Presence: unknown versus empty

    func testMissingContainerDirectoryIsUnknownNotEmpty() throws {
        try tree.file(device + "/device.plist", bytes: 10)
        try tree.dir(device + "/data/Library")
        XCTAssertEqual(collector.presence(udid: udid), .unknown("no_container_directory"),
                       "a missing Containers directory proves neither empty nor never started")
        let inv = collector.metadata(udid: udid, now: now)
        XCTAssertTrue(inv.apps.isEmpty)
        XCTAssertNil(inv.presence.appCount)
    }

    func testUnrecognizedLayoutIsUnknownNotEmpty() throws {
        try tree.dir(containers + "/Shared/AppGroup")   // Containers without Bundle or Data/Application
        XCTAssertEqual(collector.presence(udid: udid), .unknown("layout_unrecognized"))
    }

    func testEmptyBundleDirectoryAndMissingBundleDirectoryAreEmpty() throws {
        try tree.dir(containers + "/Data/Application")
        XCTAssertEqual(collector.presence(udid: udid), .none(.noBundleDirectory))
        try tree.dir(containers + "/Bundle/Application")
        XCTAssertEqual(collector.presence(udid: udid), .none(.emptyBundleDirectory))
    }

    func testMissingOrUnreadableDeviceIsUnknownNeverEmpty() throws {
        guard case .unknown = collector.presence(udid: udid) else { return XCTFail("missing device must be unknown") }
        try tree.file(device + "/device.plist", bytes: 10)   // device without `data`
        guard case .unknown = collector.presence(udid: udid) else { return XCTFail("no data directory must be unknown") }
        try tree.dir(containers)
        chmod(tree.path(containers), 0)
        defer { chmod(tree.path(containers), 0o755) }
        guard case .unknown = collector.presence(udid: udid) else { return XCTFail("unreadable containers must be unknown") }
        XCTAssertNil(collector.presence(udid: udid).appCount)
        guard case .unknown = collector.presence(udid: "not-a-udid") else { return XCTFail("invalid UDID must be unknown") }
    }

    // MARK: Missing and malformed metadata

    func testMalformedAndMissingMetadataAreReportedNotGuessed() throws {
        let c1 = containers + "/Bundle/Application/" + uuid(1)
        try tree.file(c1 + "/" + SimulatorAppInventoryCollector.metadataName, bytes: 64, random: true)   // malformed
        try tree.file(c1 + "/Broken.app/Info.plist", bytes: 40, random: true)                              // malformed
        let c2 = containers + "/Bundle/Application/" + uuid(2)
        try metadata(c2, id: "com.example.noapp")                                                          // no .app
        let c3 = containers + "/Bundle/Application/" + uuid(3)
        try metadata(c3, id: "com.example.meta")
        try plist(c3 + "/Mismatch.app/Info.plist", ["CFBundleIdentifier": "com.example.info", "CFBundleName": 42])
        let inv = collector.metadata(udid: udid, now: now)
        XCTAssertEqual(inv.apps.count, 3)
        let broken = try XCTUnwrap(inv.apps.first { $0.bundleContainer == uuid(1) })
        XCTAssertNil(broken.bundleIdentifier)
        XCTAssertNil(broken.displayName)
        XCTAssertEqual(broken.name, uuid(1))
        XCTAssertTrue(broken.problems.contains(.containerMetadataUnreadable))
        XCTAssertTrue(broken.problems.contains(.infoPlistUnreadable))
        let noApp = try XCTUnwrap(inv.apps.first { $0.bundleContainer == uuid(2) })
        XCTAssertEqual(noApp.bundleIdentifier, "com.example.noapp")
        XCTAssertTrue(noApp.problems.contains(.noAppBundle))
        let mismatch = try XCTUnwrap(inv.apps.first { $0.bundleContainer == uuid(3) })
        XCTAssertTrue(mismatch.problems.contains(.identifierMismatch))
        XCTAssertNil(mismatch.displayName, "a non-string CFBundleName is not used")
        XCTAssertNil(mismatch.version)
    }

    func testOversizedPlistIsNotRead() throws {
        let c = containers + "/Bundle/Application/" + uuid(1)
        try metadata(c, id: "com.example.big")
        try tree.file(c + "/Big.app/Info.plist", bytes: 2 * 1024 * 1024)
        let app = try XCTUnwrap(collector.metadata(udid: udid, now: now).apps.first)
        XCTAssertTrue(app.problems.contains(.infoPlistUnreadable))
    }

    func testTextIsBoundedAndControlCharactersRemoved() {
        XCTAssertEqual(SimulatorAppInventoryCollector.text("A\u{0}B\nC"), "ABC")
        XCTAssertEqual(SimulatorAppInventoryCollector.text(String(repeating: "x", count: 500))?.count, 200)
        XCTAssertNil(SimulatorAppInventoryCollector.text("   "))
        XCTAssertNil(SimulatorAppInventoryCollector.text(7))
    }

    // MARK: Path safety

    func testSymbolicLinksAreNeverFollowed() throws {
        let outside = try FixtureTree("outside")
        defer { outside.cleanup() }
        try outside.file("secret.png", bytes: 100)
        try outside.dir("Fake.app")
        try plistAt(outside.path("Fake.app/Info.plist"), ["CFBundleIdentifier": "com.evil", "CFBundleName": "Evil"])
        // A symlinked bundle container, a symlinked .app and a symlinked icon inside a real app.
        try tree.dir(containers + "/Bundle/Application")
        try tree.symlink(containers + "/Bundle/Application/" + uuid(9), to: outside.root)
        let c = containers + "/Bundle/Application/" + uuid(1)
        try metadata(c, id: "com.example.real")
        try tree.symlink(c + "/Fake.app", to: outside.path("Fake.app"))
        let c2 = try app(2, id: "com.example.icon", name: "Icon", icon: false)
        try plist(c2 + "/Icon.app/Info.plist", ["CFBundleIdentifier": "com.example.icon",
                                               "CFBundleIcons": ["CFBundlePrimaryIcon": ["CFBundleIconFiles": ["AppIcon60x60"]]]])
        try tree.symlink(c2 + "/Icon.app/AppIcon60x60@2x.png", to: outside.path("secret.png"))

        let inv = collector.metadata(udid: udid, now: now)
        XCTAssertFalse(inv.apps.contains { $0.bundleContainer == uuid(9) }, "a symlinked container is not a directory")
        XCTAssertFalse(inv.apps.contains { $0.bundleIdentifier == "com.evil" })
        XCTAssertTrue(try XCTUnwrap(inv.apps.first { $0.bundleContainer == uuid(1) }).problems.contains(.noAppBundle))
        let icon = try XCTUnwrap(inv.apps.first { $0.bundleIdentifier == "com.example.icon" })
        if let path = collector.iconPath(udid: udid, app: icon) {
            guard case .failure(.symbolicLink) = SafeRead.file(path, maxBytes: 1_000) else {
                return XCTFail("a symlinked icon must not be read")
            }
        }
        // A symlinked device directory is refused as a whole.
        let other = "22222222-2222-4333-8444-555555555555"
        try tree.symlink("Library/Developer/CoreSimulator/Devices/" + other, to: tree.path(device))
        guard case .unknown = collector.presence(udid: other) else { return XCTFail("symlinked device must be unknown") }
    }

    func plistAt(_ path: String, _ value: [String: Any]) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: value, format: .binary, options: 0)
        XCTAssertTrue(FileManager.default.createFile(atPath: path, contents: data))
    }

    func testSafeReadRefusesFifoDirectoriesAndRelativePaths() throws {
        let fifo = tree.path("pipe")
        XCTAssertEqual(mkfifo(fifo, 0o600), 0)
        guard case .failure(.notRegularFile) = SafeRead.file(fifo, maxBytes: 10) else { return XCTFail("FIFO must not be read") }
        guard case .failure(.notRegularFile) = SafeRead.file(tree.root, maxBytes: 10) else { return XCTFail() }
        guard case .failure(.invalidPath) = SafeRead.file("relative/x", maxBytes: 10) else { return XCTFail() }
        try tree.file("big", bytes: 100)
        guard case .failure(.tooLarge) = SafeRead.file(tree.path("big"), maxBytes: 99) else { return XCTFail() }
        guard case .success(let d) = SafeRead.file(tree.path("big"), maxBytes: 100) else { return XCTFail() }
        XCTAssertEqual(d.count, 100)
    }

    func testIconPathRevalidatesEveryComponent() {
        var a = InstalledApp(bundleContainer: uuid(1), bundleIdentifier: "x", displayName: nil, version: nil, build: nil,
                             kind: .application, iconFile: "X.app/AppIcon60x60@2x.png", reportedBundleBytes: nil,
                             bundleSize: .notMeasured, dataSize: .noContainer, dataContainers: [], problems: [])
        XCTAssertEqual(collector.iconPath(udid: udid, app: a),
                       tree.root + "/" + containers + "/Bundle/Application/" + uuid(1) + "/X.app/AppIcon60x60@2x.png")
        for bad in ["../X.app/a.png", "X.app/../../a.png", "X.app/a.jpg", "a.png", "X.app/sub/a.png", "Y/a.png", "X.app/"] {
            a.iconFile = bad
            XCTAssertNil(collector.iconPath(udid: udid, app: a), bad)
        }
        a.iconFile = "X.app/a.png"
        a.bundleContainer = "../escape"
        XCTAssertNil(collector.iconPath(udid: udid, app: a))
        XCTAssertNil(collector.iconPath(udid: "../x", app: a))
    }

    func testIconSelectionPrefersLargerDeclaredPNG() {
        let info: [String: Any] = ["CFBundleIcons": ["CFBundlePrimaryIcon": ["CFBundleIconFiles": ["AppIcon60x60"]]]]
        XCTAssertEqual(SimulatorAppInventoryCollector.iconFile(
            info: info, files: ["AppIcon76x76@2x~ipad.png", "AppIcon60x60@2x.png", "Other.png", "AppIcon60x60@3x.png"]),
                       "AppIcon60x60@3x.png")
        XCTAssertNil(SimulatorAppInventoryCollector.iconFile(info: info, files: ["Assets.car", "Other.png"]))
        XCTAssertEqual(SimulatorAppInventoryCollector.iconFile(info: nil, files: ["AppIcon.png"]), "AppIcon.png")
    }

    // MARK: Sizes and shared container attribution

    func testMeasurementAttributesBundleDataAndSharedContainersOnce() async throws {
        try standardDevice()
        let meta = collector.metadata(udid: udid, now: now)
        let scanner = StorageScanner(pressure: { .normal })
        let inv = try await collector.measure(meta, resolver: StorageRootResolver(homeDirectory: tree.root), scanner: scanner,
                                              budget: ScanBudget(measurePrivateSize: false), now: { [now] in now })
        let sizes = try XCTUnwrap(inv.sizes)
        XCTAssertTrue(sizes.complete)
        let alpha = try XCTUnwrap(inv.apps.first { $0.bundleIdentifier == "com.example.alpha" })
        guard case .measured(let bundleAlloc, let bundleLogical) = alpha.bundleSize,
              case .measured(_, let dataLogical) = alpha.dataSize else { return XCTFail("alpha must be measured") }
        XCTAssertGreaterThan(bundleAlloc, 0)
        XCTAssertGreaterThanOrEqual(bundleLogical, 5_000)
        XCTAssertGreaterThanOrEqual(dataLogical, 2_000)
        XCTAssertLessThan(dataLogical, 9_000, "app-group data is never added to an app")
        let runner = try XCTUnwrap(inv.apps.first { $0.kind == .testRunner })
        XCTAssertEqual(runner.dataSize, .noContainer)
        XCTAssertTrue(inv.appGroups.isComplete)
        XCTAssertGreaterThan(inv.appGroups.measuredAllocated, 0)
        XCTAssertTrue(inv.systemAppData.isComplete)
        XCTAssertTrue(inv.extensionData.isComplete)
        // Nothing is counted twice: apps + aggregates never exceed the container total.
        let parts = inv.apps.compactMap(\.bundleSize.allocated) + inv.apps.compactMap(\.dataSize.allocated)
            + [inv.appGroups, inv.extensionData, inv.systemAppData, inv.unmatchedData, inv.other].map(\.measuredAllocated)
        XCTAssertEqual(parts.reduce(0, +), sizes.measuredAllocated)
    }

    func testIncompleteGroupIsNeverReportedAsAValue() {
        var meta = SimulatorAppInventory(udid: udid, collectedAt: now, presence: .apps(1), apps: [
            InstalledApp(bundleContainer: uuid(1), bundleIdentifier: "a", displayName: "A", version: nil, build: nil,
                         kind: .application, iconFile: nil, reportedBundleBytes: nil, bundleSize: .notMeasured,
                         dataSize: .notMeasured, dataContainers: [uuid(101)], problems: []),
        ])
        meta.containerKinds = [uuid(1): .bundle, uuid(101): .appData, uuid(401): .appGroup]
        meta.appGroups.containers = 1
        var ok = GroupTally(); ok.addAllocated(4_096); ok.addLogical(100)
        var bad = GroupTally(); bad.addAllocated(8_192); bad.stats.unreadableEntries = 1
        let r = TreeScanResult(rootID: "apps", groups: ["Bundle/Application/" + uuid(1): ok,
                                                         "Data/Application/" + uuid(101): bad,
                                                         "Shared/AppGroup/" + uuid(401): ok],
                               total: GroupTally(), stopReason: nil, incompleteReasons: ["permission_denied"], rootError: nil,
                               durationSeconds: 0, peakOpenDirectories: 1, hardLinkIdentitiesRetained: 0)
        let inv = SimulatorAppInventoryCollector.attribute(r, to: meta, at: now)
        XCTAssertEqual(inv.apps[0].bundleSize, .measured(allocated: 4_096, logical: 100))
        XCTAssertEqual(inv.apps[0].dataSize, .incomplete)
        XCTAssertFalse(try XCTUnwrap(inv.sizes).complete)
        XCTAssertEqual(inv.sizes?.measuredAllocated, 8_192, "only complete groups are summed (measured so far)")
        XCTAssertTrue(inv.appGroups.isComplete)

        // A stopped scan makes every group incomplete.
        var stopped = r
        stopped.stopReason = .cancelled
        stopped.incompleteReasons = []
        let s = SimulatorAppInventoryCollector.attribute(stopped, to: meta, at: now)
        XCTAssertEqual(s.apps[0].bundleSize, .incomplete)
        XCTAssertFalse(s.appGroups.isComplete)
        XCTAssertEqual(s.sizes?.measuredAllocated, 0)
    }

    func testMeasurementRefusedUnderPressure() async throws {
        try standardDevice()
        let meta = collector.metadata(udid: udid, now: now)
        do {
            _ = try await collector.measure(meta, resolver: StorageRootResolver(homeDirectory: tree.root),
                                            scanner: StorageScanner(pressure: { .warning }), budget: .standard, now: { [now] in now })
            XCTFail("must be refused")
        } catch {
            XCTAssertEqual(error.code, .unsafeConditions)
        }
    }

    // MARK: Cancellation and bounds

    func testCancelledCollectionIsMarked() async throws {
        try standardDevice()
        let c = collector
        let u = udid, n = now
        let task = Task.detached { () -> SimulatorAppInventory in
            withUnsafeCurrentTask { $0?.cancel() }
            return c.metadata(udid: u, now: n)
        }
        let inv = await task.value
        XCTAssertTrue(inv.cancelled)
    }

    func testListingBoundMarksTruncation() throws {
        try standardDevice()
        var c = collector
        c.maxContainersPerKind = 1
        let inv = c.metadata(udid: udid, now: now)
        XCTAssertTrue(inv.truncated)
        XCTAssertLessThanOrEqual(inv.apps.count, 1)
    }
}
