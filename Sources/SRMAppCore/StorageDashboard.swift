import Foundation
import SRMCore
import StorageKit

// M7-B developer storage dashboard: a pure view of one `StorageInventory`. Unknown is never zero; only
// complete measurements are summed; runtimes are counted once; roots are a fixed, disjoint allow-list.

public enum StorageGroup: String, Sendable, Hashable, CaseIterable, Identifiable {
    case simulatorDevices = "simulator_devices"
    case runtimes
    case derivedData = "derived_data"
    case testResults = "test_results"
    case caches
    case archives
    case other

    public var id: String { rawValue }

    public static func of(_ c: StorageCategory) -> StorageGroup {
        switch c {
        case .simulatorDeviceData: .simulatorDevices
        case .simulatorRuntimes: .runtimes
        case .derivedDataBuildProducts, .derivedDataIntermediates, .derivedDataIndex, .derivedDataLogs,
             .derivedDataPackages, .derivedDataSharedCaches, .derivedDataOther: .derivedData
        case .xctestResults, .xctestDeviceClones: .testResults
        case .simulatorCaches, .simulatorLogs, .simulatorTemporary, .previewDevices, .xcodeCaches, .spmCache,
             .deviceSupport: .caches
        case .xcodeArchives: .archives
        case .spmConfiguration, .unknownDeveloperStorage: .other
        }
    }
}

public struct StorageGroupSummary: Sendable, Hashable, Identifiable {
    public var id: StorageGroup { group }
    public var group: StorageGroup
    /// Sum of complete measurements; nil when nothing in the group was measured completely.
    public var allocatedBytes: UInt64?
    public var logicalBytes: UInt64?
    /// Sum of private sizes, only when every complete item reported one.
    public var privateBytes: UInt64?
    /// Upper bound of what potentially eligible items could free (never a promise).
    public var reclaimableUpperBytes: UInt64?
    public var measuredItems: Int
    public var totalItems: Int
    /// Runtimes only: reported image sizes, counted once per runtime (not scanned).
    public var reportedBytes: UInt64?

    public var isComplete: Bool { totalItems > 0 && measuredItems == totalItems }
}

public struct StorageDashboard: Sendable, Hashable {
    public var collectedAt: Date
    public var level: ObservationLevel
    public var totalCapacityBytes: UInt64?
    public var availableBytes: UInt64?
    public var groups: [StorageGroupSummary]
    /// Largest completely measured items (never partial ones).
    public var largest: [StorageItem]
    public var scannedRoots: Int
    public var incompleteRoots: Int

    public static func make(_ inv: StorageInventory, review: CleanupReview?, largestLimit: Int = 10) -> StorageDashboard {
        let eligible = Set((review?.candidates ?? []).filter { $0.cleanupClass == .potentiallyEligible }.map(\.id))
        let byGroup = Dictionary(grouping: inv.items, by: { StorageGroup.of($0.category) })
        var groups: [StorageGroupSummary] = []
        for g in StorageGroup.allCases {
            let items = byGroup[g] ?? []
            let complete = items.filter { $0.measurement.completeness.status == .complete && $0.measurement.allocatedBytes.isValid }
            let alloc = complete.compactMap(\.measurement.allocatedBytes.value)
            let logical = complete.compactMap(\.measurement.logicalBytes.value)
            let priv = complete.compactMap(\.measurement.privateBytes.value)
            var reclaim: UInt64?
            if let review {
                let ups = review.candidates.filter { eligible.contains($0.id) && StorageGroup.of(groupCategory($0)) == g }
                    .compactMap(\.reclaimableUpperBytes)
                reclaim = ups.isEmpty ? nil : StorageInventoryBuilder.saturatingSum(ups)
            }
            var reported: UInt64?
            if g == .runtimes {
                let r = inv.runtimes.runtimes.compactMap { $0.reportedBytes.isValid ? $0.reportedBytes.value : nil }
                reported = r.isEmpty ? nil : StorageInventoryBuilder.saturatingSum(r)
            }
            if items.isEmpty && reported == nil { continue }
            groups.append(StorageGroupSummary(
                group: g, allocatedBytes: alloc.isEmpty ? nil : StorageInventoryBuilder.saturatingSum(alloc),
                logicalBytes: logical.count == complete.count && !logical.isEmpty ? StorageInventoryBuilder.saturatingSum(logical) : nil,
                privateBytes: priv.count == complete.count && !priv.isEmpty ? StorageInventoryBuilder.saturatingSum(priv) : nil,
                reclaimableUpperBytes: reclaim, measuredItems: complete.count, totalItems: items.count, reportedBytes: reported))
        }
        let largest = inv.items
            .filter { $0.measurement.completeness.status == .complete && ($0.measurement.allocatedBytes.value ?? 0) > 0 }
            .sorted { ($0.measurement.allocatedBytes.value ?? 0, $1.id) > ($1.measurement.allocatedBytes.value ?? 0, $0.id) }
            .prefix(largestLimit)
        let total = inv.volume?.totalBytes.value.flatMap { $0 >= 0 ? UInt64($0) : nil }
        let avail = inv.volume?.availableBytes.value.flatMap { $0 >= 0 ? UInt64($0) : nil }
        return StorageDashboard(collectedAt: inv.collectedAt.wallClock, level: inv.level, totalCapacityBytes: total,
                                availableBytes: avail, groups: groups, largest: Array(largest), scannedRoots: inv.scans.count,
                                incompleteRoots: inv.scans.filter { $0.stopReason != nil || !$0.incompleteReasons.isEmpty
                                    || $0.rootError != nil }.count)
    }

    /// Items of one group, largest complete measurements first; incomplete items follow and are never ranked by size.
    public static func items(in group: StorageGroup, of inv: StorageInventory) -> [StorageItem] {
        let all = inv.items.filter { StorageGroup.of($0.category) == group }
        func complete(_ i: StorageItem) -> Bool {
            i.measurement.completeness.status == .complete && i.measurement.allocatedBytes.isValid
        }
        let done = all.filter(complete).filter { ($0.measurement.allocatedBytes.value ?? 0) > 0 }
            .sorted { ($0.measurement.allocatedBytes.value ?? 0, $1.id) > ($1.measurement.allocatedBytes.value ?? 0, $0.id) }
        return done + all.filter { !complete($0) }.sorted { $0.id < $1.id }
    }

    /// DerivedData project candidates carry a generic category; map them back to their group.
    static func groupCategory(_ c: CleanupCandidate) -> StorageCategory {
        if case .derivedData = c.target { return .derivedDataOther }
        return c.category
    }
}

/// Locally persisted simulator pins. A pinned device is protected from every cleanup plan.
public struct DevicePins: Sendable, Hashable, Codable {
    public var udids: Set<String>

    public init(udids: Set<String> = []) { self.udids = Set(udids.map { $0.uppercased() }) }

    public func contains(_ udid: String) -> Bool { udids.contains(udid.uppercased()) }

    public func toggling(_ udid: String) -> DevicePins {
        var s = udids
        let k = udid.uppercased()
        if s.contains(k) { s.remove(k) } else { s.insert(k) }
        return DevicePins(udids: s)
    }

    static let key = "loadvian.simulators.pins"

    public static func load(_ d: UserDefaults = .standard) -> DevicePins {
        DevicePins(udids: Set(d.stringArray(forKey: key) ?? []))
    }

    public func save(_ d: UserDefaults = .standard) { d.set(udids.sorted(), forKey: Self.key) }
}

/// Persisted result of the last on-demand developer storage scan (Caches; bounded by the inventory limits).
public enum StorageScanCache {
    public static func url(fileManager: FileManager = .default) -> URL? {
        fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "com.onemsoft.labs.loadvian", isDirectory: true)
            .appendingPathComponent("developer-storage.json")
    }

    /// Bounded read (M7-B.1 Low): an inventory within the scan limits is far smaller; a larger file is ignored.
    public static let maxFileBytes = 8 * 1_048_576

    public static func load(_ url: URL?) -> StorageInventory? {
        guard let url, let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber,
              size.intValue <= maxFileBytes, let data = try? Data(contentsOf: url) else { return nil }
        return try? SRMJSON.decoder().decode(StorageInventory.self, from: data)
    }

    public static func save(_ inv: StorageInventory, to url: URL?) {
        guard let url, let data = try? SRMJSON.encoder(pretty: false).encode(inv) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
