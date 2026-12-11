import Foundation
import ImageIO
import IPCKit
import SRMAppCore
import SRMCore
import SimulatorKit
import StorageKit
import UniformTypeIdentifiers
import XCTest

/// M7-C (D-143…D-146): filters, gates, caches, icons, reveal validation and "measured so far" wording.
/// Synthetic data and test-owned temporary directories only.
final class AppInventoryTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let ios = "com.apple.CoreSimulator.SimRuntime.iOS-26-5"

    func udid(_ n: Int) -> String { String(format: "00000000-0000-4000-8000-%012d", n) }

    func rows(_ devices: [(String, DeviceState, String?)], presence: [String: AppPresence] = [:]) -> [SimulatorRow] {
        let inv = SimulatorInventory(
            runtimes: [SimulatorRuntime(identifier: ios, name: "iOS 26.5", platform: "iOS", version: "26.5", buildVersion: "x",
                                        availability: .available, isInternal: false)],
            deviceTypes: [], devices: devices.enumerated().map { i, d in
                SimulatorDevice(udid: udid(i), name: d.0, state: d.1, availability: .available, runtimeIdentifier: ios,
                                deviceTypeIdentifier: nil, lastUsedAt: d.2, reportedDataSizeBytes: nil)
            }, issues: [], isPartial: false, source: "fixture", collectedAt: FixedClock().now())
        return SimulatorBrowser.rows(inventory: inv, pool: [], daemonObserved: false, leases: [], sessions: [], cache: nil,
                                     now: now, appPresence: presence)
    }

    func iso(_ d: Date) -> String { ISO8601DateFormatter().string(from: d) }

    // MARK: Filters

    func testRefinementFilters() {
        let r = rows([("A", .shutdown, iso(now.addingTimeInterval(-3600))),
                      ("B", .booted, iso(now.addingTimeInterval(-8 * 86400))),
                      ("C", .shutdown, nil),
                      ("Clone 1 of iPhone 17", .shutdown, nil),
                      ("SRM-Bench-1", .shutdown, "not a date")],
                     presence: [udid(0): .apps(3), udid(1): .none(.emptyBundleDirectory), udid(2): .unknown("x"),
                                udid(3): .none(.noBundleDirectory)])
        func names(_ ref: SimulatorRefinement) -> [String] {
            SimulatorBrowser.apply(SimulatorQuery(filter: .all, sort: .name, refinement: ref), search: "", to: r, now: now).map(\.name)
        }
        XCTAssertEqual(names(.recentlyUsed), ["A"], "7-day window; missing or unparsable last use is not recent")
        XCTAssertEqual(names(.withApps), ["A"])
        XCTAssertEqual(names(.empty), ["B", "Clone 1 of iPhone 17"], "unknown and unprobed presence is never empty")
        XCTAssertEqual(names(.testClones), ["Clone 1 of iPhone 17", "SRM-Bench-1"])
        XCTAssertFalse(SimulatorRefinement.allCases.map(\.rawValue).contains("preview_devices"),
                       "preview devices are counted only, never offered as a filter of listed rows")
        // Combined with the main filter.
        XCTAssertEqual(SimulatorBrowser.apply(SimulatorQuery(filter: .running, refinement: .empty), search: "", to: r, now: now)
            .map(\.name), ["B"])
        // Existing filters keep working without a refinement.
        XCTAssertEqual(SimulatorBrowser.apply(SimulatorQuery(filter: .all), search: "", to: r, now: now).count, 5)
    }

    func testRecentWindowBoundaryAndFutureDates() {
        let r = rows([("Edge", .shutdown, iso(now.addingTimeInterval(-SimulatorRefinement.recentWindow))),
                      ("Old", .shutdown, iso(now.addingTimeInterval(-SimulatorRefinement.recentWindow - 1))),
                      ("Future", .shutdown, iso(now.addingTimeInterval(86400)))])
        XCTAssertTrue(r[0].isRecentlyUsed(now: now))
        XCTAssertFalse(r[1].isRecentlyUsed(now: now))
        XCTAssertFalse(r[2].isRecentlyUsed(now: now), "a last use far in the future is not trusted")
    }

    func testSelectingRefinementWidensRunningOnlyAndKeepsDefault() {
        XCTAssertEqual(SimulatorQuery().filter, .running, "default stays Running")
        XCTAssertNil(SimulatorQuery().refinement)
        let q = SimulatorBrowser.selecting(.withApps, in: SimulatorQuery())
        XCTAssertEqual(q.filter, .all)
        XCTAssertEqual(q.refinement, .withApps)
        let m = SimulatorBrowser.selecting(.empty, in: SimulatorQuery(filter: .managed))
        XCTAssertEqual(m.filter, .managed)
        XCTAssertEqual(SimulatorBrowser.selecting(nil, in: q).filter, .all)
        XCTAssertNil(SimulatorBrowser.selecting(nil, in: q).refinement)
    }

    func testSavedQueryWithoutRefinementStillDecodes() throws {
        let old = #"{"filter":"shutdown","sort":"name","ascending":false}"#
        let q = try JSONDecoder().decode(SimulatorQuery.self, from: Data(old.utf8))
        XCTAssertEqual(q.filter, .shutdown)
        XCTAssertNil(q.refinement)
        let round = try JSONDecoder().decode(SimulatorQuery.self, from: JSONEncoder().encode(SimulatorQuery(refinement: .testClones)))
        XCTAssertEqual(round.refinement, .testClones)
    }

    func testCloneClassificationIsHeuristicByName() {
        XCTAssertEqual(TestCloneEvidence.classify(name: "Clone 2 of iPhone 17 Pro"), .xcodeCloneName)
        XCTAssertEqual(TestCloneEvidence.classify(name: "SRM-Bench-abc"), .benchmarkCloneName)
        XCTAssertNil(TestCloneEvidence.classify(name: "My Clone of iPhone"))
        XCTAssertNil(TestCloneEvidence.classify(name: "iPhone 17"))
        XCTAssertNil(TestCloneEvidence.classify(name: "Clone of iPhone"))
    }

    func testRowsDefaultToUnknownPresence() {
        let r = rows([("A", .shutdown, nil)])
        XCTAssertNil(r[0].apps.appCount)
    }

    // MARK: Gates and demo isolation

    func testDemoNeverReadsTheDeviceSet() {
        XCTAssertEqual(AppInventoryGate.metadataRefusal(isDemo: true, pressure: .normal), .demo)
        XCTAssertEqual(AppInventoryGate.measureRefusal(isDemo: true, hostCondition: .headroom, policyConstrained: false,
                                                       otherScanRunning: false), .demo)
    }

    func testPressureAndConcurrencyGates() {
        XCTAssertNil(AppInventoryGate.metadataRefusal(isDemo: false, pressure: .normal))
        XCTAssertNil(AppInventoryGate.metadataRefusal(isDemo: false, pressure: .warning))
        XCTAssertEqual(AppInventoryGate.metadataRefusal(isDemo: false, pressure: .critical), .constrained)
        XCTAssertEqual(AppInventoryGate.metadataRefusal(isDemo: false, pressure: nil), .constrained)
        XCTAssertEqual(AppInventoryGate.metadataRefusal(isDemo: false, pressure: .unknown(rawLevel: nil)), .constrained)
        XCTAssertNil(AppInventoryGate.measureRefusal(isDemo: false, hostCondition: .headroom, policyConstrained: false,
                                                     otherScanRunning: false))
        XCTAssertEqual(AppInventoryGate.measureRefusal(isDemo: false, hostCondition: .warning, policyConstrained: false,
                                                       otherScanRunning: false), .constrained)
        XCTAssertEqual(AppInventoryGate.measureRefusal(isDemo: false, hostCondition: .headroom, policyConstrained: true,
                                                       otherScanRunning: false), .constrained)
        XCTAssertEqual(AppInventoryGate.measureRefusal(isDemo: false, hostCondition: .headroom, policyConstrained: false,
                                                       otherScanRunning: true), .busy)
    }

    // MARK: Cache

    func inventory(_ n: Int, cancelled: Bool = false, at: Date? = nil) -> SimulatorAppInventory {
        var i = SimulatorAppInventory(udid: udid(n), collectedAt: at ?? now, presence: .apps(1), apps: [])
        i.cancelled = cancelled
        return i
    }

    func testCacheIsBoundedLeastRecentlyUsed() {
        var c = AppInventoryCache()
        for n in 0..<AppInventoryCache.maxDevices { c.put(inventory(n)) }
        c.touch(udid(0))
        c.put(inventory(99))
        XCTAssertEqual(c.count, AppInventoryCache.maxDevices)
        XCTAssertNotNil(c.get(udid(0)), "recently touched entry stays")
        XCTAssertNil(c.get(udid(1)), "least recently used entry is evicted")
        XCTAssertNotNil(c.get(udid(99).lowercased()))
    }

    func testCancelledCollectionNeverReplacesCachedResult() {
        var c = AppInventoryCache()
        var full = inventory(1)
        full.apps = [InstalledApp(bundleContainer: udid(5), bundleIdentifier: "a", displayName: nil, version: nil, build: nil,
                                  kind: .application, iconFile: nil, reportedBundleBytes: nil, bundleSize: .notMeasured,
                                  dataSize: .noContainer, dataContainers: [], problems: [])]
        c.put(full)
        c.put(inventory(1, cancelled: true))
        XCTAssertEqual(c.get(udid(1))?.apps.count, 1)
        XCTAssertFalse(AppInventoryCache.isStale(full, now: now.addingTimeInterval(60)))
        XCTAssertTrue(AppInventoryCache.isStale(full, now: now.addingTimeInterval(AppInventoryCache.staleAfter)))
    }

    // MARK: Measured so far

    func testMeasurementScopeWording() {
        XCTAssertEqual(MeasurementScope.of(measured: 0, total: 5), .none)
        XCTAssertEqual(MeasurementScope.of(measured: 5, total: 5), .complete)
        XCTAssertEqual(MeasurementScope.of(measured: 2, total: 5), .measuredSoFar(measured: 2, total: 5))
        XCTAssertTrue(MeasurementScope.of(measured: 2, total: 5).isPartial)
        let rowsMeasured = rows([("A", .shutdown, nil), ("B", .shutdown, nil)])
        let s = SimulatorSummary.make(rows: rowsMeasured, daemonObserved: false, runtimes: nil)
        XCTAssertEqual(s.deviceStorageScope, .none)
    }

    func testAppSummaryAndSortingKeepUnknownsApart() {
        func app(_ n: Int, _ name: String, _ b: ContainerSize, _ d: ContainerSize) -> InstalledApp {
            InstalledApp(bundleContainer: udid(n), bundleIdentifier: "id.\(n)", displayName: name, version: nil, build: nil,
                         kind: .application, iconFile: nil, reportedBundleBytes: nil, bundleSize: b, dataSize: d,
                         dataContainers: [], problems: [])
        }
        var inv = inventory(1)
        inv.apps = [app(1, "Big", .measured(allocated: 900, logical: 900), .measured(allocated: 100, logical: 100)),
                    app(2, "Half", .measured(allocated: 50, logical: 50), .incomplete),
                    app(3, "NoData", .measured(allocated: 300, logical: 300), .noContainer),
                    app(4, "Unmeasured", .notMeasured, .notMeasured)]
        XCTAssertEqual(inv.sortedApps(.storage).map(\.name), ["Big", "NoData", "Half", "Unmeasured"])
        XCTAssertNil(AppInventorySummary.make(inv).appsMeasured, "no size run: nothing is summed")
        inv.sizes = .init(measuredAt: now, complete: false, stopReason: nil, reasons: ["permission_denied"], measuredAllocated: 2_000)
        let s = AppInventorySummary.make(inv)
        XCTAssertEqual(s.appsMeasured, 1_300)
        XCTAssertEqual(s.appsScope, .measuredSoFar(measured: 2, total: 4))
        XCTAssertTrue(s.containerScope.isPartial)
    }

    func testTestRunnersArePartitionedFromApplications() {
        var inv = inventory(1)
        inv.apps = [InstalledApp(bundleContainer: udid(1), bundleIdentifier: "a.UITests.xctrunner", displayName: "AUITests-Runner",
                                 version: nil, build: nil, kind: .testRunner, iconFile: nil, reportedBundleBytes: nil,
                                 bundleSize: .notMeasured, dataSize: .notMeasured, dataContainers: [], problems: []),
                    InstalledApp(bundleContainer: udid(2), bundleIdentifier: "a", displayName: "Alpha", version: nil, build: nil,
                                 kind: .application, iconFile: nil, reportedBundleBytes: 10, bundleSize: .notMeasured,
                                 dataSize: .notMeasured, dataContainers: [], problems: [])]
        let (apps, runners) = inv.partitioned(.name)
        XCTAssertEqual(apps.map(\.name), ["Alpha"])
        XCTAssertEqual(runners.map(\.name), ["AUITests-Runner"])
        XCTAssertEqual(inv.userAppCount, 1)
        XCTAssertEqual(inv.testRunnerCount, 1)
    }

    // MARK: Icons

    func png(side: Int) throws -> Data {
        let ctx = try XCTUnwrap(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(red: 0, green: 0.5, blue: 0.5, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        let img = try XCTUnwrap(ctx.makeImage())
        let out = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, img, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return out as Data
    }

    func testIconDecodingIsBoundedAndPNGOnly() throws {
        let big = try XCTUnwrap(AppIconCache.decode(try png(side: 180)))
        XCTAssertLessThanOrEqual(max(big.width, big.height), AppIconCache.maxPixelSize)
        XCTAssertNil(AppIconCache.decode(Data("not an image".utf8)))
        XCTAssertNil(AppIconCache.decode(Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3])), "truncated PNG")
    }

    func testIconCacheLimitsEntriesAndCachesFailures() async throws {
        let dir = try TempDir()
        defer { dir.remove() }
        let good = dir.path + "/icon.png"
        try png(side: 60).write(to: URL(fileURLWithPath: good))
        let cache = AppIconCache()
        let first = await cache.image(path: good)
        XCTAssertNotNil(first)
        _ = await cache.image(path: good)
        var decodes = await cache.decodes
        XCTAssertEqual(decodes, 1, "a cached icon is not decoded again")
        _ = await cache.image(path: dir.path + "/missing.png")
        _ = await cache.image(path: dir.path + "/missing.png")
        decodes = await cache.decodes
        XCTAssertEqual(decodes, 2, "a failure is cached too")
        for i in 0..<(AppIconCache.maxEntries + 10) { _ = await cache.image(path: dir.path + "/m\(i).png") }
        let count = await cache.count
        XCTAssertEqual(count, AppIconCache.maxEntries)
        // Oversized files are not decoded.
        let huge = dir.path + "/huge.png"
        var data = try png(side: 8)
        data.append(Data(count: AppIconCache.maxFileBytes))
        try data.write(to: URL(fileURLWithPath: huge))
        let hugeImage = await cache.image(path: huge)
        XCTAssertNil(hugeImage)
        // A symbolic link is not followed.
        let link = dir.path + "/link.png"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: good)
        let linked = await AppIconCache().image(path: link)
        XCTAssertNil(linked)
    }

    // MARK: Reveal and census

    func testRevealValidatesTheDeviceDirectory() throws {
        let home = try TempDir()
        defer { home.remove() }
        let resolver = StorageRootResolver(homeDirectory: home.path)
        let devices = home.path + "/" + StorageRoot.simulatorDevices.homeRelativePath
        try FileManager.default.createDirectory(atPath: devices + "/" + udid(1), withIntermediateDirectories: true)
        guard case .success(let p) = DeviceDirectoryLocator.validated(udid: udid(1).lowercased(), resolver: resolver) else {
            return XCTFail("existing device directory must validate")
        }
        XCTAssertEqual(p, devices + "/" + udid(1))
        guard case .failure(.missing) = DeviceDirectoryLocator.validated(udid: udid(2), resolver: resolver) else { return XCTFail() }
        guard case .failure(.invalidRoot) = DeviceDirectoryLocator.validated(udid: "../../etc", resolver: resolver) else { return XCTFail() }
        try FileManager.default.createSymbolicLink(atPath: devices + "/" + udid(3), withDestinationPath: devices + "/" + udid(1))
        guard case .failure(.symbolicLink) = DeviceDirectoryLocator.validated(udid: udid(3), resolver: resolver) else {
            return XCTFail("a symlinked device directory must not be revealed")
        }
        // Validation never creates anything.
        XCTAssertFalse(FileManager.default.fileExists(atPath: devices + "/" + udid(2)))
    }

    func testDeviceSetCensusAndProbe() throws {
        let home = try TempDir()
        defer { home.remove() }
        XCTAssertEqual(DeviceSetCensus.observe(homeDirectory: home.path), DeviceSetCensus(previewDevices: 0, testDevices: 0))
        let previews = home.path + "/" + StorageRoot.previews.homeRelativePath + "/Simulator Devices/" + udid(7)
        try FileManager.default.createDirectory(atPath: previews, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: home.path + "/" + StorageRoot.xctestDevices.homeRelativePath + "/notes",
                                                withIntermediateDirectories: true)
        XCTAssertEqual(DeviceSetCensus.observe(homeDirectory: home.path), DeviceSetCensus(previewDevices: 1, testDevices: 0))
        let devices = home.path + "/" + StorageRoot.simulatorDevices.homeRelativePath
        try FileManager.default.createDirectory(atPath: devices + "/" + udid(1) + "/data/Containers/Bundle/Application/" + udid(9),
                                                withIntermediateDirectories: true)
        let snap = AppPresenceSnapshot.probe(udids: [udid(1), udid(2)],
                                             collector: SimulatorAppInventoryCollector(homeDirectory: home.path), now: now)
        XCTAssertEqual(snap.devices[udid(1)], .apps(1))
        XCTAssertNil(snap.devices[udid(2)]?.appCount, "missing device is unknown")
        // Incremental probe: the unchanged shut-down device keeps its earlier result without a listing.
        var prev = snap
        prev.devices[udid(5)] = .apps(4)
        prev.states = [udid(1): .shutdown, udid(5): .shutdown]
        let next = AppPresenceSnapshot.probe(states: [udid(1): .booted, udid(5): .shutdown], previous: prev, force: false,
                                             collector: SimulatorAppInventoryCollector(homeDirectory: home.path),
                                             now: now.addingTimeInterval(90))
        XCTAssertEqual(next.listed, 1)
        XCTAssertEqual(next.devices[udid(5)], .apps(4))
        XCTAssertEqual(next.devices[udid(1)], .apps(1))
        XCTAssertEqual(next.states[udid(1)], .booted)
        XCTAssertEqual(next.probedAt, now, "reused entries keep the older probe time")
    }

    // MARK: Localization of M7-C dynamic keys

    func testDynamicKeysAreLocalized() throws {
        let url = LocalizationCatalogTests.root.appendingPathComponent("Sources/SRMApp/Resources/Localizable.xcstrings")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let strings = try XCTUnwrap(json["strings"] as? [String: Any])
        var keys = SimulatorRefinement.allCases.map { "sim.refine.\($0.rawValue)" }
        keys += [AppPresence.EmptyEvidence.noBundleDirectory, .emptyBundleDirectory].map { "apps.empty.\($0.rawValue)" }
        keys += ["no_container_directory", "layout_unverified", "layout_unrecognized"].map { "apps.unknown.\($0)" }
        keys += ["apps.layout.unverified", "apps.runners.section", "apps.runners.help", "apps.empty.onlyRunners",
                 "apps.size.package", "apps.size.package.measured", "apps.size.package.reported", "apps.size.data",
                 "apps.size.data.measured", "sim.refine.sets", "sim.refine.sets.preview", "sim.refine.sets.tests"]
        keys += [AppMetadataProblem.containerMetadataUnreadable, .noAppBundle, .multipleAppBundles, .infoPlistUnreadable,
                 .identifierMismatch].map { "apps.problem.\($0.rawValue)" }
        for k in ["apps.shared.appGroups", "apps.shared.extensions", "apps.shared.systemData", "apps.shared.unmatched",
                  "apps.shared.other"] { keys += [k, k + ".help"] }
        for k in keys { XCTAssertNotNil(strings[k], k) }
        // PO M7-C closure: Turkish filter terminology.
        func tr(_ k: String) -> String? {
            (((strings[k] as? [String: Any])?["localizations"] as? [String: Any])?["tr"] as? [String: Any])
                .flatMap { ($0["stringUnit"] as? [String: Any])?["value"] as? String }
        }
        XCTAssertEqual(tr("sim.refine.with_apps"), "Uygulama İçerenler")
        XCTAssertEqual(tr("sim.refine.empty"), "Uygulama Bulunmayanlar")
        XCTAssertEqual(tr("sim.refine.recently_used"), "Son 7 Günde Kullanılanlar")
        XCTAssertEqual(tr("sim.refine.test_clones"), "Olası Test Kopyaları")
    }

    // MARK: Layout compatibility (D-148)

    func testUnverifiedLayoutNeverClaimsEmpty() {
        let other = "com.apple.CoreSimulator.SimRuntime.iOS-27-2"
        XCTAssertTrue(AppLayoutSupport.isVerified(runtimeIdentifier: ios))
        XCTAssertEqual(AppLayoutSupport.qualified(.none(.emptyBundleDirectory), runtimeIdentifier: ios), .none(.emptyBundleDirectory))
        XCTAssertEqual(AppLayoutSupport.qualified(.none(.emptyBundleDirectory), runtimeIdentifier: other), .unknown("layout_unverified"))
        XCTAssertEqual(AppLayoutSupport.qualified(.apps(2), runtimeIdentifier: other), .apps(2), "found apps stay positive evidence")
        XCTAssertEqual(AppLayoutSupport.qualified(.unknown("x"), runtimeIdentifier: other), .unknown("x"))
    }

    // MARK: Probe reuse

    func testProbeReusesUnchangedShutDownDevicesOnly() {
        let prev = { () -> AppPresenceSnapshot in
            var p = AppPresenceSnapshot(probedAt: now.addingTimeInterval(-120),
                                        devices: [udid(0): .apps(2), udid(1): .none(.emptyBundleDirectory),
                                                  udid(2): .unknown("x"), udid(3): .apps(1)],
                                        census: DeviceSetCensus(previewDevices: 0, testDevices: 0))
            p.states = [udid(0): .shutdown, udid(1): .shutdown, udid(2): .shutdown, udid(3): .booted]
            return p
        }()
        let states: [String: DeviceState] = [udid(0): .shutdown, udid(1): .booted, udid(2): .shutdown,
                                             udid(3): .shutdown, udid(4): .shutdown]
        XCTAssertEqual(AppPresenceSnapshot.devicesToProbe(states, previous: prev, force: false, now: now),
                       [udid(1), udid(2), udid(3), udid(4)],
                       "only an unchanged shut-down device with a known result is reused")
        XCTAssertEqual(AppPresenceSnapshot.devicesToProbe(states, previous: prev, force: true, now: now).count, 5)
        XCTAssertEqual(AppPresenceSnapshot.devicesToProbe(states, previous: prev, force: false,
                                                          now: now.addingTimeInterval(AppPresenceSnapshot.reuseLimit)).count, 5,
                       "an old snapshot is never reused")
        XCTAssertEqual(AppPresenceSnapshot.devicesToProbe(states, previous: nil, force: false, now: now).count, 5)
    }
}

/// A test-owned temporary directory (canonical path); only it is removed.
final class TempDir {
    let path: String
    init() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("loadvian-m7c-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        guard let r = realpath(url.path, nil) else { throw POSIXError(.ENOENT) }
        path = String(cString: r)
        free(r)
    }
    func remove() { try? FileManager.default.removeItem(atPath: path) }
}
