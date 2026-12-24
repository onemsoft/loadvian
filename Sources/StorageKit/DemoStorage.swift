import Foundation
import SRMCore

/// Synthetic storage inventory for the demo environment (M7-B). Nothing here describes this Mac:
/// the volume, items, devices and coordination facts are fixed fixtures, every name is fictional and every
/// UDID uses the reserved `DE000000-` prefix. Demo mode shows only this inventory, never a real scan or the
/// real volume, and cleanup can never execute in demo mode (`CleanupFeatureGate`).
public enum DemoStorageFixture {
    public static let udidPrefix = "DE000000-"
    public static let unavailableDevice = "DE000000-0000-4000-8000-000000000001"
    public static let leasedDevice = "DE000000-0000-4000-8000-000000000002"
    public static let availableDevice = "DE000000-0000-4000-8000-000000000003"

    public static let directoryNames: Set<String> = [
        "DemoShop-aaaaaaaaaaaaaaaaaaaaaaaaaaaa", "DemoNotes-bbbbbbbbbbbbbbbbbbbbbbbbbbbb", "DemoGame-cccccccccccccccccccccccccccc",
        "DemoPhotos-dddddddddddddddddddddddddddd", "DemoTravel-eeeeeeeeeeeeeeeeeeeeeeeeeeee",
    ]

    /// True for a target that only exists in the synthetic inventory; the executor refuses it.
    public static func isSynthetic(_ target: CleanupTarget) -> Bool {
        switch target {
        case .simulator(let udid): udid.uppercased().hasPrefix(udidPrefix)
        case .derivedData(let name), .buildProducts(let name), .buildLeftover(_, let name): directoryNames.contains(name)
        case .item, .packageCache: false
        }
    }

    /// Coordination facts of the synthetic world: one leased device, no managed device, no running workload.
    public static let context = CleanupReviewContext(pinnedDevices: [], leasedDevices: [leasedDevice], managedDevices: [],
                                                     runningWorkloads: 0)

    public static func inventory(at now: Date) -> StorageInventory {
        let t = MeasurementTimestamp(wallClock: now, monotonicNanoseconds: 1)
        func m(_ bytes: UInt64, complete: Bool = true) -> StorageMeasurement {
            var g = GroupTally()
            g.logicalBytes = bytes - bytes / 20
            g.allocatedBytes = bytes
            g.privateBytes = bytes - bytes / 10
            return StorageInventoryBuilder.measurement(
                g, completeness: .init(status: complete ? .complete : .partial, reasons: complete ? [] : ["duration_budget"]),
                privateMeasured: complete)
        }
        func item(_ id: String, _ c: StorageCategory, _ label: String, _ location: String, _ bytes: UInt64?,
                  owner: StorageOwnership = .xcode, protection: Protection = .none, complete: Bool = true) -> StorageItem {
            StorageItem(id: id, category: c, label: label, location: location, ownership: owner, attribution: .confirmed,
                        measurement: bytes.map { m($0, complete: complete) } ?? .notMeasured("demo"), lastObservedAt: t,
                        protection: protection, recreationCosts: StorageRiskClassifier.baseline(c).costs)
        }
        let dd = "~/Library/Developer/Xcode/DerivedData/"
        let devs = "~/Library/Developer/CoreSimulator/Devices/"
        let shop = "DemoShop-aaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        let notes = "DemoNotes-bbbbbbbbbbbbbbbbbbbbbbbbbbbb"
        let game = "DemoGame-cccccccccccccccccccccccccccc"
        let photos = "DemoPhotos-dddddddddddddddddddddddddddd"
        let travel = "DemoTravel-eeeeeeeeeeeeeeeeeeeeeeeeeeee"
        assert(directoryNames == [shop, notes, game, photos, travel])
        // Days since the last use, for Smart Optimize.
        let used: [(String, Double)] = [(shop, 41), (notes, 3), (game, 0.01), (photos, 96), (travel, 23)]
        let review = Protection(status: .requiresReview, reasons: [.userSimulatorData, .unavailableDevice])
        let userData = Protection(status: .protected, reasons: [.userSimulatorData])
        var items = [
            item("derived-data:\(shop)/Build/Products", .derivedDataBuildProducts, "DemoShop/Build/Products",
                 dd + shop + "/Build/Products", 3_400_000_000),
            item("derived-data:\(shop)/Index.noindex", .derivedDataIndex, "DemoShop/Index.noindex",
                 dd + shop + "/Index.noindex", 1_100_000_000),
            item("derived-data:\(notes)/Build/Products", .derivedDataBuildProducts, "DemoNotes/Build/Products",
                 dd + notes + "/Build/Products", 1_800_000_000),
            item("derived-data:\(game)/Build/Products", .derivedDataBuildProducts, "DemoGame/Build/Products",
                 dd + game + "/Build/Products", 2_600_000_000,
                 protection: Protection(status: .protected, reasons: [.possibleActiveBuild])),
            item("derived-data:\(game)/Index.noindex", .derivedDataIndex, "DemoGame/Index.noindex",
                 dd + game + "/Index.noindex", 900_000_000, complete: false),
            item("derived-data:\(photos)/Build/Products", .derivedDataBuildProducts, "DemoPhotos/Build/Products",
                 dd + photos + "/Build/Products", 2_900_000_000),
            item("derived-data:\(travel)/Build/Products", .derivedDataBuildProducts, "DemoTravel/Build/Products",
                 dd + travel + "/Build/Products", 1_200_000_000),
            item("derived-data:ModuleCache.noindex", .derivedDataSharedCaches, "ModuleCache.noindex",
                 dd + "ModuleCache.noindex", 1_400_000_000),
            item("xctest-devices:demo", .xctestDeviceClones, "XCTest device clones", "~/Library/Developer/XCTestDevices", 2_200_000_000),
            item("xcode-caches:", .xcodeCaches, "Xcode caches", "~/Library/Caches/com.apple.dt.Xcode", 640_000_000),
            item("simulator-logs:", .simulatorLogs, "Simulator logs and diagnostics", "~/Library/Logs/CoreSimulator", 310_000_000,
                 owner: .coreSimulator),
            item("archives:2026", .xcodeArchives, "2026", "~/Library/Developer/Xcode/Archives/2026", 1_900_000_000, owner: .user,
                 protection: Protection(status: .protected, reasons: [.symbolicationData])),
        ]
        let deviceSpecs: [(String, String, String, String, UInt64, Protection)] = [
            (unavailableDevice, "Demo iPhone (iOS 17, unavailable)", "Shutdown", "unavailable", 4_200_000_000, review),
            (leasedDevice, "Demo iPad (iOS 17, unavailable)", "Shutdown", "unavailable", 2_900_000_000, review),
            (availableDevice, "Demo iPhone 17", "Shutdown", "available", 6_100_000_000, userData),
        ]
        var devices: [DeviceStorage] = []
        for (udid, name, state, availability, bytes, protection) in deviceSpecs {
            items.append(item("devices:\(udid)", .simulatorDeviceData, name, devs + udid, bytes, owner: .user, protection: protection))
            devices.append(.assemble(
                udid: udid, name: name, deviceTypeIdentifier: nil, runtimeIdentifier: "com.apple.CoreSimulator.SimRuntime.iOS-17-0",
                runtimeVersion: "17.0", state: state, availability: availability, location: devs + udid, directoryPresent: true,
                management: "unmanaged", reportedBytes: .missing(unit: "bytes", source: "demo", validity: .unavailable),
                measurement: m(bytes), protection: protection, notes: []))
        }
        let scans = ["derived-data", "devices", "xctest-devices", "xcode-caches", "simulator-logs", "archives"].map {
            ScanSummary.assemble(rootID: $0, durationSeconds: 1, entries: 1, stopReason: nil,
                                 incompleteReasons: $0 == "derived-data" ? ["duration_budget"] : [], rootError: nil,
                                 peakOpenDirectories: 1, hardLinkIdentitiesRetained: 0)
        }
        var inventory = StorageInventory.assemble(
            snapshotID: "inv-demo", collectedAt: t, pressure: "normal", level: .detailed, volume: nil, roots: [], items: items,
            devices: devices, runtimes: .assemble(runtimes: [], unknownRuntimeReferences: [], unmatchedImages: []),
            derivedData: used.map {
                DerivedDataAttribution(directoryName: $0.0, projectLabel: String($0.0.prefix { $0 != "-" }), level: .confirmed, notes: [],
                                       lastAccessed: now.addingTimeInterval(-$0.1 * 86_400), workspaceKey: nil)
            }, scans: scans, categories: [],
            activity: ActivityObservation(observedAt: t, xcodeRunning: false, xcodebuildRunning: false, xctestRunning: false,
                                          simulatorAppRunning: false, bootedDeviceCount: 0, source: "demo"),
            issues: [], notes: [])
        func cache(_ tool: PackageTool, _ files: Int, _ bytes: UInt64, days: Double) -> PackageCacheFinding {
            var s = BuildTreeSummary()
            (s.files, s.logicalBytes, s.allocatedBytes) = (files, bytes - bytes / 20, bytes)
            return PackageCacheFinding(tool: tool, content: s, newest: now.addingTimeInterval(-days * 86_400), problem: nil, measuredAt: now,
                                       programFound: tool.support == .native)
        }
        inventory.packageCaches = [cache(.npm, 38_400, 2_900_000_000, days: 27), cache(.composer, 6_100, 740_000_000, days: 5),
                                   cache(.homebrew, 48, 1_600_000_000, days: 12), cache(.pnpm, 91_000, 3_300_000_000, days: 2),
                                   cache(.yarnBerry, 2_200, 610_000_000, days: 60)]
        return inventory
    }
}
