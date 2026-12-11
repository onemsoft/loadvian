import Foundation
import ImageIO
import SRMCore
import SimulatorKit
import StorageKit

// M7-C Simulator App Intelligence (D-143…D-146). Presentation logic for installed applications, the
// secondary simulator filters, the device-directory reveal and "measured so far" wording. The only I/O
// here is bounded read-only filesystem access through StorageKit (`SafeRead`) and ImageIO decoding of
// one icon PNG at a time; nothing writes, boots, installs or removes anything.

// MARK: - Gate

/// Why an app inventory action may not start (checked before any filesystem access).
public enum AppInventoryGate: String, Sendable, Hashable {
    /// Demo mode never reads the real simulator device set.
    case demo
    /// Memory pressure critical or unknown (metadata), or anything but normal / a constrained host (sizes).
    case constrained
    /// Another bounded storage scan is running (device or app sizes): one scan at a time.
    case busy

    /// Metadata (one listing per container kind and small plists) is allowed at normal and warning pressure,
    /// matching the lightweight observation level; critical and unknown pressure defer it.
    public static func metadataRefusal(isDemo: Bool, pressure: MemoryPressureState?) -> AppInventoryGate? {
        if isDemo { return .demo }
        switch pressure {
        case .normal?, .warning?: return nil
        default: return .constrained
        }
    }

    /// Sizes need a detailed scan: normal pressure, no constrained host and no other scan.
    public static func measureRefusal(isDemo: Bool, hostCondition: HostCondition, policyConstrained: Bool?,
                                      otherScanRunning: Bool) -> AppInventoryGate? {
        if isDemo { return .demo }
        if otherScanRunning { return .busy }
        if DeviceMeasurementGate.refusal(isDemo: false, hostCondition: hostCondition, policyConstrained: policyConstrained) != nil {
            return .constrained
        }
        return nil
    }
}

// MARK: - Cache

/// In-memory, bounded inventory cache (least recently used out). Not persisted: app names and bundle
/// identifiers stay in the process.
public struct AppInventoryCache: Sendable {
    public static let maxDevices = 8
    /// Inventories older than this are shown with their age as stale; there is no automatic refresh.
    public static let staleAfter: TimeInterval = 30 * 60
    private var entries: [String: SimulatorAppInventory] = [:]
    private var order: [String] = []

    public init() {}

    public var count: Int { entries.count }

    public func get(_ udid: String) -> SimulatorAppInventory? { entries[udid.uppercased()] }

    /// Stores a result. A cancelled collection never replaces an earlier one; a metadata-only refresh keeps
    /// nothing from an older size run (sizes would no longer match the listed apps).
    public mutating func put(_ inv: SimulatorAppInventory) {
        let key = inv.udid.uppercased()
        if inv.cancelled, entries[key] != nil { return }
        entries[key] = inv
        order.removeAll { $0 == key }
        order.append(key)
        while order.count > Self.maxDevices {
            entries[order.removeFirst()] = nil
        }
    }

    /// Marks a device as recently used without changing its value.
    public mutating func touch(_ udid: String) {
        let key = udid.uppercased()
        guard entries[key] != nil else { return }
        order.removeAll { $0 == key }
        order.append(key)
    }

    public static func isStale(_ inv: SimulatorAppInventory, now: Date) -> Bool {
        now.timeIntervalSince(inv.collectedAt) >= staleAfter
    }
}

// MARK: - Secondary filters

/// Secondary filter applied on top of the main filter (All, Running, Shutdown, Managed, Unavailable).
public enum SimulatorRefinement: String, Sendable, Hashable, Codable, CaseIterable {
    case recentlyUsed = "recently_used"
    case withApps = "with_apps"
    case empty
    /// Probable test clones (naming heuristic only, D-145).
    case testClones = "test_clones"

    /// Documented window for "Recently Used": simctl `lastUsedAt` within the last 7 days.
    public static let recentWindow: TimeInterval = 7 * 24 * 3600
}

/// How a device was recognized as a test clone. Both are naming heuristics: Xcode keeps its parallel-testing
/// clones and preview devices in separate device sets that Loadvian does not list (D-145).
public enum TestCloneEvidence: String, Sendable, Hashable {
    /// `Clone <n> of <name>` (Xcode clone naming; heuristic).
    case xcodeCloneName = "xcode_clone_name"
    /// `SRM-Bench-*` (Loadvian disposable benchmark clone naming; heuristic).
    case benchmarkCloneName = "benchmark_clone_name"

    public static func classify(name: String) -> TestCloneEvidence? {
        if name.hasPrefix("SRM-Bench-") { return .benchmarkCloneName }
        if name.range(of: #"^Clone [0-9]+ of .+"#, options: .regularExpression) != nil { return .xcodeCloneName }
        return nil
    }
}

// MARK: - Layout compatibility

/// The on-disk container layout read by `SimulatorAppInventoryCollector` was validated on iOS 26.5 only
/// (D-148). On any other runtime, found apps are still shown (positive evidence) but an empty result is
/// downgraded to unknown: an unrecognized layout is never proof of an empty device.
public enum AppLayoutSupport {
    public static let verifiedRuntimeIdentifiers: Set<String> = ["com.apple.CoreSimulator.SimRuntime.iOS-26-5"]

    public static func isVerified(runtimeIdentifier: String) -> Bool {
        verifiedRuntimeIdentifiers.contains(runtimeIdentifier)
    }

    public static func qualified(_ presence: AppPresence, runtimeIdentifier: String) -> AppPresence {
        if case .none = presence, !isVerified(runtimeIdentifier: runtimeIdentifier) { return .unknown("layout_unverified") }
        return presence
    }
}

extension SimulatorRow {
    public var testClone: TestCloneEvidence? { TestCloneEvidence.classify(name: name) }

    /// Recently used only with a simctl `lastUsedAt` inside the window; an unknown last use is not recent.
    public func isRecentlyUsed(now: Date) -> Bool {
        guard let d = lastUsedDate else { return false }
        return now.timeIntervalSince(d) <= SimulatorRefinement.recentWindow && d <= now.addingTimeInterval(300)
    }
}

extension SimulatorBrowser {
    /// Unknown app presence matches neither With Apps nor Empty. Preview devices are not a filter: Xcode
    /// keeps them in a separate device set that is only counted (`DeviceSetCensus`), never listed as rows.
    public static func matches(_ row: SimulatorRow, refinement: SimulatorRefinement?, now: Date) -> Bool {
        switch refinement {
        case nil: true
        case .recentlyUsed?: row.isRecentlyUsed(now: now)
        case .withApps?: (row.apps.appCount ?? 0) > 0
        case .empty?: row.apps.appCount == 0
        case .testClones?: row.testClone != nil
        }
    }

    /// Choosing a secondary filter while the main filter is Running widens it to All (most simulators are
    /// shut down); any other main filter is kept. Clearing it keeps the main filter.
    public static func selecting(_ refinement: SimulatorRefinement?, in query: SimulatorQuery) -> SimulatorQuery {
        var q = query
        q.refinement = refinement
        if refinement != nil && q.filter == .running { q.filter = .all }
        return q
    }
}

// MARK: - Device sets outside the default set

/// Device counts of the separate Xcode device sets (lightweight: one listing each, never listed as rows).
public struct DeviceSetCensus: Sendable, Hashable {
    /// `~/Library/Developer/Xcode/UserData/Previews/Simulator Devices`; nil = not readable, 0 = absent or empty.
    public var previewDevices: Int?
    /// `~/Library/Developer/XCTestDevices`.
    public var testDevices: Int?

    public init(previewDevices: Int?, testDevices: Int?) {
        self.previewDevices = previewDevices
        self.testDevices = testDevices
    }

    static let previewsRelative = StorageRoot.previews.homeRelativePath + "/Simulator Devices"

    public static func observe(homeDirectory: String) -> DeviceSetCensus {
        func count(_ rel: String) -> Int? {
            switch SafeRead.list(homeDirectory + "/" + rel, limit: 10_000) {
            case .success(let r): return r.entries.filter { $0.isDirectory && StorageInventoryBuilder.isUUIDLike($0.name) }.count
            case .failure(.missing): return 0
            case .failure: return nil
            }
        }
        return DeviceSetCensus(previewDevices: count(previewsRelative), testDevices: count(StorageRoot.xctestDevices.homeRelativePath))
    }
}

/// App presence of every listed device plus the device-set census, from one lightweight probe.
public struct AppPresenceSnapshot: Sendable, Hashable {
    public var probedAt: Date
    /// Upper-case UDID → presence.
    public var devices: [String: AppPresence]
    public var census: DeviceSetCensus
    /// Boot state of each device at the probe (drives reuse of the next probe).
    public var states: [String: DeviceState] = [:]
    /// Devices actually listed by this probe (the others were carried over).
    public var listed = 0

    public init(probedAt: Date, devices: [String: AppPresence], census: DeviceSetCensus) {
        self.probedAt = probedAt
        self.devices = devices
        self.census = census
        self.listed = devices.count
    }

    /// Re-probe no more often than this (the page refresh button forces it).
    public static let minimumInterval: TimeInterval = 60

    /// A previous result older than this is never reused.
    public static let reuseLimit: TimeInterval = 10 * 60

    /// Devices to list again. Apps can only be installed or removed on a booted device, so a device that is
    /// shut down now and was shut down at the previous probe keeps its known result (until `reuseLimit`).
    /// Booted, new, changed-state and unknown devices are listed again; `force` lists every device.
    public static func devicesToProbe(_ states: [String: DeviceState], previous: AppPresenceSnapshot?,
                                      force: Bool, now: Date) -> Set<String> {
        let current = Dictionary(states.map { ($0.key.uppercased(), $0.value) }, uniquingKeysWith: { a, _ in a })
        let all = Set(current.keys)
        guard !force, let previous, now.timeIntervalSince(previous.probedAt) < reuseLimit,
              previous.probedAt <= now.addingTimeInterval(300) else { return all }
        return all.filter { u in
            !(current[u] == .shutdown && previous.states[u] == .shutdown && previous.devices[u]?.appCount != nil)
        }
    }

    /// Lists only `devicesToProbe` and carries the rest over from `previous`.
    public static func probe(states: [String: DeviceState], previous: AppPresenceSnapshot?, force: Bool,
                             collector: SimulatorAppInventoryCollector, now: Date) -> AppPresenceSnapshot {
        let todo = devicesToProbe(states, previous: previous, force: force, now: now)
        var snap = probe(udids: todo.sorted(), collector: collector, now: now)
        for (u, s) in states {
            let key = u.uppercased()
            snap.states[key] = s
            if !todo.contains(key), let p = previous?.devices[key] { snap.devices[key] = p }
        }
        // Reused entries keep the previous probe time as their age bound.
        if let previous, todo.count < states.count { snap.probedAt = min(previous.probedAt, now) }
        snap.listed = todo.count
        return snap
    }

    public static func probe(udids: [String], collector: SimulatorAppInventoryCollector, now: Date) -> AppPresenceSnapshot {
        var out: [String: AppPresence] = [:]
        for u in udids.prefix(2_000) {
            if Task.isCancelled { break }
            out[u.uppercased()] = collector.presence(udid: u)
        }
        return AppPresenceSnapshot(probedAt: now, devices: out, census: .observe(homeDirectory: collector.homeDirectory))
    }
}

// MARK: - Reveal in Finder

/// Validates a device data directory before it is revealed in Finder. The directory must be the canonical
/// `~/Library/Developer/CoreSimulator/Devices/<UDID>` (UUID-shaped, a real directory, no symbolic link).
/// Revealing only selects it in a Finder window; nothing is created or modified.
public enum DeviceDirectoryLocator {
    public static func validated(udid: String, resolver: StorageRootResolver) -> Result<String, StorageRootProblem> {
        guard StorageInventoryBuilder.isUUIDLike(udid) else { return .failure(.invalidRoot) }
        let root = StorageRoot(id: "device:" + udid.uppercased(),
                               homeRelativePath: StorageRoot.simulatorDevices.homeRelativePath + "/" + udid.uppercased(),
                               category: .simulatorDeviceData, ownership: .user, groupDepth: 0)
        return resolver.resolve(root)
    }
}

// MARK: - Measured so far

/// Wording scope of a sum: "Total" only when every item was measured completely, otherwise "Measured so far".
public enum MeasurementScope: Sendable, Hashable {
    case complete
    /// The sum covers only what was measured completely (counts when known).
    case measuredSoFar(measured: Int?, total: Int?)
    case none

    public static func of(measured: Int, total: Int) -> MeasurementScope {
        if measured <= 0 { return .none }
        return measured >= total ? .complete : .measuredSoFar(measured: measured, total: total)
    }

    public var isPartial: Bool { if case .measuredSoFar = self { return true } else { return false } }
}

extension StorageDashboard {
    /// The developer-storage bar's scope: complete only when every scanned folder and every group finished.
    public var distributionScope: MeasurementScope {
        let groups = self.groups.filter { $0.group != .runtimes }
        let measured = groups.map(\.measuredItems).reduce(0, +)
        let total = groups.map(\.totalItems).reduce(0, +)
        if measured == 0 { return .none }
        if incompleteRoots > 0 || measured < total { return .measuredSoFar(measured: measured, total: total) }
        return .complete
    }
}

extension SimulatorSummary {
    public var deviceStorageScope: MeasurementScope { .of(measured: measuredDevices, total: total) }
}

// MARK: - Presentation

public enum AppSortKey: String, Sendable, Hashable, CaseIterable {
    case name, storage
}

public struct AppInventorySummary: Sendable, Hashable {
    public var apps: Int
    public var testRunners: Int
    /// Sum of complete bundle + data sizes of listed apps.
    public var appsMeasured: UInt64?
    public var appsScope: MeasurementScope
    public var containerTotal: UInt64?
    public var containerScope: MeasurementScope

    public static func make(_ inv: SimulatorAppInventory) -> AppInventorySummary {
        var sum: UInt64 = 0
        var measured = 0
        for a in inv.apps {
            if let b = a.bundleSize.allocated {
                let d: UInt64? = a.dataSize == .noContainer ? 0 : a.dataSize.allocated
                if let d {
                    sum = sum &+ b &+ d
                    measured += 1
                }
            }
        }
        let sized = inv.sizes != nil
        return AppInventorySummary(
            apps: inv.userAppCount, testRunners: inv.testRunnerCount,
            appsMeasured: sized && measured > 0 ? sum : nil,
            appsScope: sized ? .of(measured: measured, total: inv.apps.count) : .none,
            containerTotal: inv.sizes.map(\.measuredAllocated),
            containerScope: inv.sizes.map { $0.complete ? MeasurementScope.complete : .measuredSoFar(measured: nil, total: nil) } ?? .none)
    }
}

extension SimulatorAppInventory {
    /// Regular apps and probable UI test runners (`.xctrunner` naming heuristic), each sorted by `key`.
    public func partitioned(_ key: AppSortKey) -> (applications: [InstalledApp], testRunners: [InstalledApp]) {
        let sorted = sortedApps(key)
        return (sorted.filter { $0.kind == .application }, sorted.filter { $0.kind == .testRunner })
    }

    /// Apps for display: by name, or by measured size (bundle + data; unmeasured last in both directions).
    public func sortedApps(_ key: AppSortKey) -> [InstalledApp] {
        switch key {
        case .name: return apps
        case .storage:
            func bytes(_ a: InstalledApp) -> UInt64? {
                guard let b = a.bundleSize.allocated else { return nil }
                if a.dataSize == .noContainer { return b }
                return a.dataSize.allocated.map { b &+ $0 }
            }
            return apps.sorted { x, y in
                switch (bytes(x), bytes(y)) {
                case let (a?, b?): return a != b ? a > b : x.name.localizedStandardCompare(y.name) == .orderedAscending
                case (.some, nil): return true
                case (nil, .some): return false
                case (nil, nil): return x.name.localizedStandardCompare(y.name) == .orderedAscending
                }
            }
        }
    }
}

// MARK: - Icons

/// Bounded, lazily filled icon cache. Each icon is read once (≤ 512 KB, no symbolic links) and decoded as a
/// small thumbnail off the main thread; failures are cached too, so a broken icon is not retried per frame.
public actor AppIconCache {
    public static let shared = AppIconCache()
    public static let maxEntries = 96
    public static let maxFileBytes = 512 * 1024
    public static let maxPixelSize = 64

    private var images: [String: CGImage?] = [:]
    private var order: [String] = []
    public private(set) var decodes = 0

    public init() {}

    public var count: Int { images.count }

    public func image(path: String) -> CGImage? {
        if let hit = images[path] {
            order.removeAll { $0 == path }
            order.append(path)
            return hit
        }
        let img: CGImage?
        switch SafeRead.file(path, maxBytes: Self.maxFileBytes) {
        case .success(let data): img = Self.decode(data)
        case .failure: img = nil
        }
        decodes += 1
        images[path] = .some(img)
        order.append(path)
        while order.count > Self.maxEntries { images[order.removeFirst()] = nil }
        return img
    }

    /// PNG only, thumbnail of at most `maxPixelSize` pixels; nil for anything else or a decoding failure.
    public static func decode(_ data: Data) -> CGImage? {
        guard data.count >= 8, data.prefix(8) == Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]),
              let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                                     kCGImageSourceShouldCacheImmediately: true]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }
}
