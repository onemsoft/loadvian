import Foundation
import SRMCore
@testable import StorageKit
import XCTest

final class StorageAttributionTests: XCTestCase {
    let udidA = "AAAAAAAA-0000-4000-8000-000000000001"
    let udidB = "BBBBBBBB-0000-4000-8000-000000000002"
    let udidC = "CCCCCCCC-0000-4000-8000-000000000003"
    let rt = "com.apple.CoreSimulator.SimRuntime.iOS-27-2"

    func inputs(_ sims: SimulatorInventory?, images: [RuntimeImage]? = nil, deviceDirs: [String]? = nil,
                dd: [String]? = nil, attribution: [DerivedDataAttribution] = [], scans: [TreeScanResult] = [],
                activity: ActivityObservation = idleActivity(), roots: [RootObservation]? = nil) -> InventoryInputs {
        let obs = roots ?? StorageRoot.all.map {
            RootObservation(rootID: $0.id, location: $0.displayLocation, category: $0.category, exists: true,
                            entryCount: 1, lastModified: Date(timeIntervalSince1970: 1_700_000_000), device: 1, problem: nil)
        }
        return InventoryInputs(now: fixedNow, pressure: .warning, simulators: sims, runtimeImages: images, volume: nil,
                               roots: obs, deviceDirectories: deviceDirs, derivedDataDirectories: dd,
                               derivedDataAttribution: attribution, scans: scans, activity: activity)
    }

    func testDevicesSharingARuntimeCountRuntimeStorageOnce() {
        let inv = StorageInventoryBuilder.build(inputs(simInventory([device(udidA), device(udidB)]), images: [image()]))
        let runtimeItems = inv.items.filter { $0.category == .simulatorRuntimes }
        XCTAssertEqual(runtimeItems.count, 1)
        XCTAssertEqual(runtimeItems[0].reportedBytes?.value, 8_000_000_000)
        XCTAssertEqual(inv.runtimes.runtimes.first?.deviceCount, 2)
        XCTAssertEqual(inv.runtimes.runtimes.first?.dependency, .referenced)
        XCTAssertEqual(inv.runtimes.runtimes.first?.protection.status, .protected)
        XCTAssertTrue(inv.devices.allSatisfy { $0.notes.contains(StorageReason(.runtimeReportedOnce)) })
        let summary = inv.categories.first { $0.category == .simulatorRuntimes }
        XCTAssertEqual(summary?.reportedBytes.value, 8_000_000_000, "runtime bytes are not multiplied by device count")
    }

    func testRuntimeWithoutDevicesIsStillProtected() {
        let other = "com.apple.CoreSimulator.SimRuntime.iOS-26-5"
        let inv = StorageInventoryBuilder.build(inputs(simInventory([device(udidA)], runtimes: [runtime(), runtime(other, version: "26.5")]),
                                                       images: [image(), image(other)]))
        let r = inv.runtimes.runtimes.first { $0.runtimeIdentifier == other }
        XCTAssertEqual(r?.dependency, .noDiscoveredReference)
        XCTAssertEqual(r?.protection.status, .protected)
        XCTAssertTrue(r?.protection.reasons.contains(.runtimeRemovalDisabled) ?? false)
        let plan = CleanupPlanner.plan(inv)
        XCTAssertTrue(plan.entries.filter { $0.category == .simulatorRuntimes }.allSatisfy { $0.disposition == .protected })
    }

    func testUnknownRuntimeReferencesAndPartialInventory() {
        let ghost = "com.apple.CoreSimulator.SimRuntime.iOS-17-0"
        let inv = StorageInventoryBuilder.build(inputs(simInventory([device(udidA, runtime: ghost)])))
        XCTAssertEqual(inv.runtimes.unknownRuntimeReferences, [ghost])
        let partial = RuntimeDependencyResolver.resolve(inventory: simInventory([], partial: true), images: [image()])
        XCTAssertEqual(partial.runtimes.first?.dependency, .unknown, "a partial inventory cannot prove absence of references")
    }

    func testUnavailableDeviceRequiresReviewAndIsNeverACandidate() {
        let d = device(udidA, availability: .unavailable(reason: "runtime missing"))
        let inv = StorageInventoryBuilder.build(inputs(simInventory([d]), deviceDirs: [udidA],
                                                       scans: [scan(root: .simulatorDevices, groups: [udidA: 50_000])]))
        let item = inv.items.first { $0.id == "devices:" + udidA }
        XCTAssertEqual(item?.protection.status, .requiresReview)
        XCTAssertTrue(item?.protection.reasons.contains(.unavailableDevice) ?? false)
        let entry = CleanupPlanner.plan(inv).entries.first { $0.itemID == "devices:" + udidA }
        XCTAssertEqual(entry?.disposition, .requiresManualReview)
        XCTAssertEqual(entry?.risk, .high)
    }

    func testBootedAndShutdownUserDevicesAreProtected() {
        let inv = StorageInventoryBuilder.build(inputs(simInventory([device(udidA, state: .booted), device(udidB)])))
        let booted = inv.items.first { $0.id == "devices:" + udidA }
        let shut = inv.items.first { $0.id == "devices:" + udidB }
        XCTAssertEqual(booted?.protection.status, .protected)
        XCTAssertTrue(booted?.protection.reasons.contains(.activeSimulator) ?? false)
        XCTAssertEqual(shut?.protection.status, .protected, "shutdown is not disposable")
        XCTAssertEqual(inv.runtimes.runtimes.first?.dependency, .activelyReferenced)
        XCTAssertTrue(inv.devices.allSatisfy { $0.management == "unmanaged" })
    }

    func testUnlistedDeviceDirectoryHasUnknownOwnership() {
        let inv = StorageInventoryBuilder.build(inputs(simInventory([device(udidA)]), deviceDirs: [udidA, udidC, "device_set.plist"]))
        let orphan = inv.items.first { $0.id == "devices:" + udidC }
        XCTAssertEqual(orphan?.ownership, .unknown)
        XCTAssertEqual(orphan?.attribution, .unknown)
        XCTAssertEqual(orphan?.protection.status, .requiresReview)
        XCTAssertNil(inv.items.first { $0.id == "devices:device_set.plist" })
    }

    func testDeviceNamePrefixNeverMakesADeviceProductOwned() {
        let inv = StorageInventoryBuilder.build(inputs(simInventory([device(udidA, name: "SRM-Bench-1")])))
        XCTAssertEqual(inv.items.first { $0.id == "devices:" + udidA }?.ownership, .user)
        XCTAssertFalse(inv.items.contains { $0.ownership == .productOwned })
    }

    // MARK: DerivedData

    func hashDir(_ project: String, path: String) -> String {
        project + "-" + DerivedDataAttributor.xcodeHash(ofPath: path)
    }

    func testXcodeHashShape() {
        let h = DerivedDataAttributor.xcodeHash(ofPath: "/Users/someone/Projects/App/App.xcodeproj")
        XCTAssertEqual(h.count, 28)
        XCTAssertTrue(h.allSatisfy { $0 >= "a" && $0 <= "z" })
        XCTAssertEqual(h, DerivedDataAttributor.xcodeHash(ofPath: "/Users/someone/Projects/App/App.xcodeproj"))
        XCTAssertNotNil(DerivedDataLayout.projectDirectory("App-" + h))
        XCTAssertNil(DerivedDataLayout.projectDirectory("ModuleCache.noindex"))
    }

    func testDerivedDataAttributionLevelsAndWorktrees() {
        let p1 = "/Users/someone/src/App/App.xcworkspace"
        let p2 = "/Users/someone/worktrees/feature/App/App.xcworkspace"
        let confirmed1 = hashDir("App", path: p1)
        let confirmed2 = hashDir("App", path: p2)
        let probable = "Tool-" + String(repeating: "q", count: 28)
        let unknown = "Lib-" + String(repeating: "z", count: 28)
        let attributions = DerivedDataAttributor().attribute(
            directories: [confirmed1, confirmed2, probable, unknown, "ModuleCache.noindex"],
            facts: [confirmed1: .init(workspacePath: p1, lastAccessed: nil),
                    confirmed2: .init(workspacePath: p2, lastAccessed: nil),
                    probable: .init(workspacePath: "/Users/someone/src/Tool/Tool.xcodeproj", lastAccessed: nil),
                    unknown: nil])
        let byName = Dictionary(uniqueKeysWithValues: attributions.map { ($0.directoryName, $0) })
        XCTAssertEqual(attributions.count, 4, "shared caches are not project directories")
        XCTAssertEqual(byName[confirmed1]?.level, .confirmed)
        XCTAssertEqual(byName[confirmed2]?.level, .confirmed)
        XCTAssertTrue(byName[confirmed1]?.notes.contains(.multipleWorktreesOrCheckouts) ?? false)
        XCTAssertNotEqual(byName[confirmed1]?.workspaceKey, byName[confirmed2]?.workspaceKey)
        XCTAssertEqual(byName[probable]?.level, .probable)
        XCTAssertEqual(byName[unknown]?.level, .unknown)
        // Paths never leak into the attribution record.
        let json = String(decoding: try! SRMJSON.encoder().encode(attributions), as: UTF8.self)
        XCTAssertFalse(json.contains("/Users/someone"))
    }

    func testDuplicateWorkspaceIsAmbiguous() {
        let p = "/Users/someone/src/App/App.xcodeproj"
        let a = hashDir("App", path: p)
        let b = "App-" + String(repeating: "b", count: 28)
        let r = DerivedDataAttributor().attribute(directories: [a, b], facts: [a: .init(workspacePath: p, lastAccessed: nil),
                                                                               b: .init(workspacePath: p, lastAccessed: nil)])
        XCTAssertTrue(r.allSatisfy { $0.level == .ambiguous })
        XCTAssertTrue(r.allSatisfy { $0.notes.contains(.duplicateWorkspace) })
    }

    func testInfoPlistReadIsBoundedAndDoesNotFollowSymlinks() throws {
        let tree = try FixtureTree()
        defer { tree.cleanup() }
        let dir = "App-" + String(repeating: "a", count: 28)
        try tree.dir(dir)
        let plist = try PropertyListSerialization.data(fromPropertyList: ["WorkspacePath": "/Users/someone/App.xcodeproj",
                                                                          "LastAccessedDate": Date(timeIntervalSince1970: 1)],
                                                       format: .xml, options: 0)
        FileManager.default.createFile(atPath: tree.path(dir + "/info.plist"), contents: plist)
        XCTAssertEqual(DerivedDataAttributor.readFacts(rootPath: tree.root, directoryName: dir)?.workspacePath,
                       "/Users/someone/App.xcodeproj")
        let linked = "Lnk-" + String(repeating: "c", count: 28)
        try tree.dir(linked)
        try tree.symlink(linked + "/info.plist", to: tree.path(dir + "/info.plist"))
        XCTAssertNil(DerivedDataAttributor.readFacts(rootPath: tree.root, directoryName: linked))
        let big = "Big-" + String(repeating: "d", count: 28)
        try tree.file(big + "/info.plist", bytes: DerivedDataAttributor.maxPlistBytes + 1)
        XCTAssertNil(DerivedDataAttributor.readFacts(rootPath: tree.root, directoryName: big))
        XCTAssertNil(DerivedDataAttributor.readFacts(rootPath: tree.root, directoryName: "../x"))
    }

    func testDerivedDataLayoutCategories() {
        let p = "App-" + String(repeating: "a", count: 28)
        XCTAssertEqual(DerivedDataLayout.category(forGroupKey: p + "/Build/Products"), .derivedDataBuildProducts)
        XCTAssertEqual(DerivedDataLayout.category(forGroupKey: p + "/Build/Intermediates.noindex"), .derivedDataIntermediates)
        XCTAssertEqual(DerivedDataLayout.category(forGroupKey: p + "/Index.noindex"), .derivedDataIndex)
        XCTAssertEqual(DerivedDataLayout.category(forGroupKey: p + "/Logs/Test"), .xctestResults)
        XCTAssertEqual(DerivedDataLayout.category(forGroupKey: p + "/Logs/Build"), .derivedDataLogs)
        XCTAssertEqual(DerivedDataLayout.category(forGroupKey: p + "/SourcePackages"), .derivedDataPackages)
        XCTAssertEqual(DerivedDataLayout.category(forGroupKey: "ModuleCache.noindex"), .derivedDataSharedCaches)
        XCTAssertEqual(DerivedDataLayout.category(forGroupKey: "random"), .derivedDataOther)
    }

    func testUncertainBuildActivityProtectsDerivedData() {
        let dir = "App-" + String(repeating: "a", count: 28)
        let attr = [DerivedDataAttribution(directoryName: dir, projectLabel: "App", level: .confirmed, notes: [],
                                           lastAccessed: nil, workspaceKey: "k")]
        let s = scan(root: .derivedData, groups: [dir + "/Index.noindex": 1_000_000, "ModuleCache.noindex": 2_000_000])
        let unknownActivity = StorageInventoryBuilder.build(inputs(nil, dd: [dir], attribution: attr, scans: [s],
                                                                   activity: .unknown))
        let index = unknownActivity.items.first { $0.category == .derivedDataIndex }
        XCTAssertEqual(index?.protection.status, .requiresReview)
        XCTAssertTrue(index?.protection.reasons.contains(.staleObservation) ?? false)

        var building = idleActivity()
        building.xcodebuildRunning = true
        let active = StorageInventoryBuilder.build(inputs(nil, dd: [dir], attribution: attr, scans: [s], activity: building))
        XCTAssertEqual(active.items.first { $0.category == .derivedDataIndex }?.protection.status, .protected)
        let shared = active.items.first { $0.category == .derivedDataSharedCaches }
        XCTAssertEqual(shared?.protection.status, .protected)
        XCTAssertEqual(shared?.dependencies.first?.kind, .sharedCache)

        let idle = StorageInventoryBuilder.build(inputs(nil, dd: [dir], attribution: attr, scans: [s]))
        let idleIndex = idle.items.first { $0.category == .derivedDataIndex }
        XCTAssertEqual(idleIndex?.protection.status, .unprotected)
        XCTAssertEqual(idleIndex?.label, "App/Index.noindex")
    }

    func testSharedPackageCachesAreAttributedToSwiftPM() {
        let s = scan(root: .spmCache, groups: ["repositories": 5_000_000])
        let inv = StorageInventoryBuilder.build(inputs(nil, scans: [s]))
        let item = inv.items.first { $0.category == .spmCache && $0.id.hasSuffix("repositories") }
        XCTAssertEqual(item?.ownership, .swiftPM)
        XCTAssertTrue(item?.recreationCosts.contains(.redownload) ?? false)
        let config = inv.items.first { $0.category == .spmConfiguration }
        XCTAssertEqual(config?.protection.status, .protected)
    }

    func testRuntimeImageParser() throws {
        let json = """
        {"ABC": {"identifier": "ABC", "runtimeIdentifier": "com.apple.CoreSimulator.SimRuntime.iOS-27-2", "version": "27.2",
                 "build": "24B8117", "state": "Ready", "kind": "Disk Image", "sizeBytes": 8315434484, "deletable": true,
                 "mountPath": "/private/var/run/x", "path": "/System/Library/AssetsV2/secret.dmg"},
         "BAD": 3}
        """
        let parsed = try XCTUnwrap(RuntimeImageParser.parse(Data(json.utf8)))
        XCTAssertEqual(parsed.images.count, 1)
        XCTAssertEqual(parsed.skipped, 1)
        XCTAssertEqual(parsed.images[0].reportedBytes.value, 8_315_434_484)
        XCTAssertTrue(parsed.images[0].mounted)
        let encoded = String(decoding: try SRMJSON.encoder().encode(parsed.images), as: UTF8.self)
        XCTAssertFalse(encoded.contains("AssetsV2"), "image paths are not retained")
        XCTAssertNil(RuntimeImageParser.parse(Data("not json".utf8)))
    }
}

/// A synthetic complete scan of one root with the given group sizes.
func scan(root: StorageRoot, groups: [String: UInt64], incomplete: [String] = []) -> TreeScanResult {
    var map: [String: GroupTally] = [:]
    var total = GroupTally()
    for (k, v) in groups {
        var t = GroupTally()
        t.addLogical(v)
        t.addAllocated(v)
        t.addPrivate(v / 2)
        t.stats.files = 1
        t.newestModification = 1_700_000_000
        map[k] = t
        total.merge(t)
    }
    return TreeScanResult(rootID: root.id, groups: map, total: total, stopReason: nil, incompleteReasons: incomplete,
                          rootError: nil, durationSeconds: 0.01, peakOpenDirectories: 2, hardLinkIdentitiesRetained: 0)
}
