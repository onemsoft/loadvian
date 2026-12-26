import Darwin
import Foundation
import SRMCore

// M21-B: where the space of this Mac went. Read only: names of fixed places, sizes and dates, never contents. Places that
// macOS guards or that hold private data are named and not looked into, and what nobody measured is never called junk.

public enum StorageMapGroup: String, Sendable, Hashable, Codable, CaseIterable {
    case simulators, xcode, builds, packages, ai, browsers, temporary, caches, applications, projects, system
    /// Known to exist, not looked into.
    case notRead = "not_read"
}

public enum StorageMapState: String, Sendable, Hashable, Codable {
    case complete
    /// The size is a lower bound.
    case partial
    /// The number comes from the tool that owns the data; Loadvian did not measure it.
    case reported
    /// macOS or its owner did not allow it.
    case noAccess = "no_access"
    /// Loadvian does not look there on purpose.
    case notRead = "not_read"
    /// The scan ended before this place.
    case notReached = "not_reached"
}

public struct StorageMapArea: Sendable, Hashable, Codable, Identifiable {
    public var id: String
    public var group: StorageMapGroup
    public var name: String
    /// With `~` for the home folder.
    public var location: String
    public var state: StorageMapState
    public var logicalBytes: UInt64?
    /// Space the files take. APFS clones count in every place that has one.
    public var allocatedBytes: UInt64?
    /// The part that no other file shares; nil when it could not be read for every file.
    public var privateBytes: UInt64?
    public var files: Int?
    /// On another volume than the home folder: not part of the sums.
    public var otherVolume: Bool
    public var reasons: [String]

    public init(id: String, group: StorageMapGroup, name: String, location: String, state: StorageMapState, logicalBytes: UInt64? = nil,
                allocatedBytes: UInt64? = nil, privateBytes: UInt64? = nil, files: Int? = nil, otherVolume: Bool = false, reasons: [String] = []) {
        self.id = id
        self.group = group
        self.name = name
        self.location = location
        self.state = state
        self.logicalBytes = logicalBytes
        self.allocatedBytes = allocatedBytes
        self.privateBytes = privateBytes
        self.files = files
        self.otherVolume = otherVolume
        self.reasons = reasons
    }

    public var isPartial: Bool { state != .complete && state != .reported }
}

/// One APFS container as `diskutil apfs list` describes it. All its volumes share the free space.
public struct APFSContainer: Sendable, Hashable, Codable {
    public struct Volume: Sendable, Hashable, Codable, Identifiable {
        public var id: String
        public var name: String
        public var roles: [String]
        public var usedBytes: UInt64
    }

    public var capacityBytes: UInt64
    public var freeBytes: UInt64
    public var volumes: [Volume]

    public var data: Volume? { volumes.first { $0.roles.contains("Data") } }

    /// The container with the Data volume: the disk this Mac works on. Nil when there is not exactly one.
    public static func parse(_ plist: Data) -> APFSContainer? {
        guard let root = try? PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any],
              let list = root["Containers"] as? [[String: Any]] else { return nil }
        let all = list.compactMap { c -> APFSContainer? in
            guard let size = (c["CapacityCeiling"] as? NSNumber)?.uint64Value, let free = (c["CapacityFree"] as? NSNumber)?.uint64Value, free <= size,
                  let volumes = c["Volumes"] as? [[String: Any]] else { return nil }
            let read = volumes.compactMap { v -> Volume? in
                guard let id = v["DeviceIdentifier"] as? String, let used = (v["CapacityInUse"] as? NSNumber)?.uint64Value else { return nil }
                return Volume(id: id, name: v["Name"] as? String ?? id, roles: v["Roles"] as? [String] ?? [], usedBytes: used)
            }
            return read.count == volumes.count ? APFSContainer(capacityBytes: size, freeBytes: free, volumes: read) : nil
        }.filter { $0.data != nil }
        return all.count == 1 ? all[0] : nil
    }
}

public struct StorageMap: Sendable, Hashable, Codable {
    public var collectedAt: Date
    public var seconds: Double
    public var entries: Int
    public var container: APFSContainer?
    /// Free now, and free after macOS removed what it may remove by itself. The difference is purgeable space.
    public var freeBytes: UInt64?
    public var availableBytes: UInt64?
    public var areas: [StorageMapArea]
    public var stop: ScanStopReason?

    public init(collectedAt: Date, seconds: Double, entries: Int, container: APFSContainer? = nil, freeBytes: UInt64? = nil, availableBytes: UInt64? = nil,
                areas: [StorageMapArea], stop: ScanStopReason? = nil) {
        self.collectedAt = collectedAt
        self.seconds = seconds
        self.entries = entries
        self.container = container
        self.freeBytes = freeBytes
        self.availableBytes = availableBytes
        self.areas = areas
        self.stop = stop
    }

    public var purgeableBytes: UInt64? { freeBytes.flatMap { f in availableBytes.map { $0 > f ? $0 - f : 0 } } }
    /// Every place that was meant to be measured was measured to the end.
    public var isComplete: Bool { stop == nil && !areas.contains { $0.isPartial && $0.state != .notRead } }

    private var counted: [StorageMapArea] { areas.filter { !$0.otherVolume } }
    public var allocatedBytes: UInt64 { StorageInventoryBuilder.saturatingSum(counted.compactMap(\.allocatedBytes)) }

    public func bytes(_ g: StorageMapGroup) -> UInt64 { StorageInventoryBuilder.saturatingSum(counted.filter { $0.group == g }.compactMap(\.allocatedBytes)) }

    /// Something in the sum was read only partly or not at all: it is a lower bound and is shown as "at least".
    public func isLowerBound(_ g: StorageMapGroup) -> Bool { stop != nil || counted.contains { $0.group == g && $0.isPartial && $0.state != .notRead } }
    public var isLowerBound: Bool { StorageMapGroup.allCases.contains(where: isLowerBound) }

    /// What the Data volume uses beyond the measured places, as a range: clones count more than once in the allocated sizes.
    /// It holds everything not looked into, partly read places, local snapshots and data of the system. Nil without the volume.
    public var elsewhere: ClosedRange<UInt64>? {
        guard let used = container?.data?.usedBytes else { return nil }
        let least = StorageInventoryBuilder.saturatingSum(counted.compactMap { $0.privateBytes ?? ($0.state == .reported ? $0.allocatedBytes : 0) })
        let low = used > allocatedBytes ? used - allocatedBytes : 0
        return low...max(low, used > least ? used - least : 0)
    }
}

/// One place of the map before it is measured.
struct StorageMapPlace: Sendable, Hashable {
    var id: String
    var group: StorageMapGroup
    var name: String
    var path: String
    var location: String
}

public enum StorageMapPlaces {
    /// Fixed places in the home folder. A place inside another one of the list is counted once, on its own.
    static let home: [(StorageMapGroup, String, String)] = StorageRoot.all.map { r in
        let g: StorageMapGroup = switch r.category {
        case .simulatorDeviceData, .simulatorCaches, .simulatorTemporary, .simulatorLogs, .xctestDeviceClones, .previewDevices: .simulators
        case .derivedDataOther: .builds
        case .spmCache, .spmConfiguration: .packages
        default: .xcode
        }
        return (g, r.category == .unknownDeveloperStorage ? "Xcode products" : r.category == .derivedDataOther ? "DerivedData" : r.category.label, r.homeRelativePath)
    } + [
        (.xcode, "Other developer data", "Library/Developer"),
        (.packages, "npm", ".npm"), (.packages, "pnpm", "Library/pnpm"), (.packages, "pnpm cache", "Library/Caches/pnpm"), (.packages, "Yarn", "Library/Caches/Yarn"),
        (.packages, "Bun", ".bun"), (.packages, "Node versions", ".nvm"), (.packages, "Composer", "Library/Caches/composer"), (.packages, "Composer packages", ".composer"),
        (.packages, "pip", "Library/Caches/pip"), (.packages, "uv", ".cache/uv"), (.packages, "Homebrew downloads", "Library/Caches/Homebrew"),
        (.packages, "CocoaPods", "Library/Caches/CocoaPods"), (.packages, "CocoaPods specs", ".cocoapods"), (.packages, "Gradle", ".gradle"), (.packages, "Maven", ".m2"),
        (.packages, "Cargo", ".cargo"), (.packages, "Rust toolchains", ".rustup"), (.packages, "Go modules", "go/pkg"), (.packages, "Go build cache", "Library/Caches/go-build"),
        (.packages, "Dart and Flutter packages", ".pub-cache"), (.packages, "Ruby gems", ".gem"), (.packages, "Android SDK", "Library/Android"),
        (.browsers, "Chrome cache", "Library/Caches/Google"), (.browsers, "Brave cache", "Library/Caches/BraveSoftware"), (.browsers, "Firefox cache", "Library/Caches/Firefox"),
        (.browsers, "Edge cache", "Library/Caches/Microsoft Edge"), (.browsers, "Safari cache", "Library/Caches/com.apple.Safari"), (.browsers, "Arc cache", "Library/Caches/company.thebrowser.Browser"),
        (.caches, "Other tool caches", ".cache"), (.caches, "Other app caches", "Library/Caches"), (.caches, "Logs", "Library/Logs"),
        (.applications, "Apps of this user", "Applications"),
    ]

    static let shared: [(StorageMapGroup, String, String)] = [
        (.simulators, "Shared simulator caches", "/Library/Developer/CoreSimulator/Caches"),
        (.xcode, "Command line tools", "/Library/Developer/CommandLineTools"),
        (.xcode, "Shared developer data", "/Library/Developer"),
        (.packages, "Homebrew packages", "/opt/homebrew"), (.packages, "Local programs", "/usr/local"),
        (.temporary, "Temporary files", "/private/tmp"),
        (.applications, "Apps", "/Applications"),
        (.caches, "Shared caches", "/Library/Caches"),
    ]

    /// Personal or guarded. Looking would show a question of macOS, or read what is nobody's business.
    static let closed: [(String, String)] = [
        ("Documents", "Documents"), ("Desktop", "Desktop"), ("Downloads", "Downloads"), ("Pictures", "Pictures"), ("Movies", "Movies"), ("Music", "Music"),
        ("Trash", ".Trash"), ("Data of sandboxed apps, with Docker", "Library/Containers"), ("Data shared by apps", "Library/Group Containers"),
        ("iCloud Drive", "Library/Mobile Documents"), ("Data of other apps, with browser profiles", "Library/Application Support"), ("Mail", "Library/Mail"), ("Messages", "Library/Messages"),
    ]

    static func exists(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && st.st_mode & S_IFMT == S_IFDIR
    }

    /// Smaller and more useful places first, so that a stopped scan still says something about them.
    static func all(home h: String, folders: [String]) -> [StorageMapPlace] {
        var out = home.map { StorageMapPlace(id: "home:" + $0.2, group: $0.0, name: $0.1, path: h + "/" + $0.2, location: "~/" + $0.2) }
        out += AIRootCatalog.all.filter { $0.kind == .directory }.map {
            StorageMapPlace(id: "ai:" + $0.id, group: .ai, name: $0.homeRelativePath.split(separator: "/").last.map(String.init) ?? $0.id, path: h + "/" + $0.homeRelativePath, location: $0.displayLocation)
        }
        let apps = (try? FileManager.default.contentsOfDirectory(atPath: "/Applications")) ?? []
        out += apps.filter { $0.hasPrefix("Xcode") && $0.hasSuffix(".app") }.sorted().map {
            StorageMapPlace(id: "xcode:" + $0, group: .xcode, name: String($0.dropLast(4)), path: "/Applications/" + $0, location: "/Applications/" + $0)
        }
        out += shared.map { StorageMapPlace(id: "shared:" + $0.2, group: $0.0, name: $0.1, path: $0.2, location: $0.2) }
        for (n, name) in [(_CS_DARWIN_USER_TEMP_DIR, "Temporary files of apps"), (_CS_DARWIN_USER_CACHE_DIR, "Temporary caches of apps")] {
            var b = [CChar](repeating: 0, count: 1_024)
            guard confstr(n, &b, b.count) > 0, let r = realpath(b, nil) else { continue }
            let p = String(cString: r)
            free(r)
            out.append(StorageMapPlace(id: "user:\(n)", group: .temporary, name: name, path: p, location: "/private/var/folders/…/" + (p as NSString).lastPathComponent))
        }
        if let t = AITemporaryWork.folder() {
            out.append(StorageMapPlace(id: "ai-temporary:claude", group: .ai, name: "Claude Code temporary work", path: t, location: t))
        }
        out += folders.map { f in
            StorageMapPlace(id: "folder:" + f, group: .projects, name: (f as NSString).lastPathComponent, path: f, location: f.hasPrefix(h + "/") ? "~" + f.dropFirst(h.count) : f)
        }
        // Two lists can name the same place.
        var seen = Set<String>()
        return out.filter { exists($0.path) && seen.insert($0.path).inserted }
    }
}

public struct StorageMapScanner: Sendable {
    private let pressure: @Sendable () -> MemoryPressureState
    private let admission: ScanAdmission
    private let places: [StorageMapPlace]
    private let homePath: String

    /// - Parameter folders: folders the user added, already checked by `DiscoveryFolder`.
    public init(home: String, folders: [String], pressure: @escaping @Sendable () -> MemoryPressureState) {
        self.init(home: home, places: StorageMapPlaces.all(home: home, folders: folders), pressure: pressure, admission: .shared)
    }

    init(home: String, places: [StorageMapPlace], pressure: @escaping @Sendable () -> MemoryPressureState, admission: ScanAdmission) {
        (self.homePath, self.places, self.pressure, self.admission) = (home, places, pressure, admission)
    }

    public static let maxSeconds: Double = 180
    public static let maxEntries = 5_000_000

    /// Blocks a thread. One scan at a time on the whole Mac, only at normal memory pressure, and it stops when that changes.
    public func run(container: APFSContainer?, runtimes: [RuntimeImage]?, freeBytes: UInt64?, availableBytes: UInt64?, now: Date, seconds: Double = maxSeconds,
                    progress: @escaping @Sendable (String, Int) -> Void = { _, _ in }, isCancelled: @escaping @Sendable () -> Bool = { false }) -> Result<StorageMap, DiagnosticError> {
        if let refusal = ScanPolicy.detailedScanRefusal(pressure()) { return .failure(refusal) }
        do { try admission.acquire() } catch { return .failure(error) }
        defer { admission.release() }

        let budget = ScanBudget(maxDurationSeconds: seconds, maxEntries: Self.maxEntries, maxDepth: 64)
        let ids = places.map { p -> (device: Int32, inode: UInt64)? in
            var st = stat()
            return lstat(p.path, &st) == 0 ? (st.st_dev, st.st_ino) : nil
        }
        var homeStat = stat()
        let device = lstat(homePath, &homeStat) == 0 ? homeStat.st_dev : -1
        // The images behind the runtimes, which `simctl` reports.
        let images = runtimes == nil ? [] : ["Images", "Cryptex"].compactMap { n -> (device: Int32, inode: UInt64)? in
            var st = stat()
            return lstat("/Library/Developer/CoreSimulator/" + n, &st) == 0 ? (st.st_dev, st.st_ino) : nil
        }
        let context = ScanIdentityContext()
        let start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        var used = 0
        var stop: ScanStopReason?
        var areas: [StorageMapArea] = []
        for (i, p) in places.enumerated() {
            var area = StorageMapArea(id: p.id, group: p.group, name: p.name, location: p.location, state: .notReached, otherVolume: ids[i].map { $0.device != device } ?? false)
            defer { areas.append(area) }
            guard stop == nil else { continue }
            context.setExcluded(ids.enumerated().compactMap { $0.offset == i ? nil : $0.element } + images)
            progress(p.id, used)
            let r = FileTreeScanner().scan(rootID: p.id, rootPath: p.path, groupDepth: 0, budget: budget, entriesAlreadyUsed: used, startNanoseconds: start,
                                           monotonicNanoseconds: { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) },
                                           shouldStop: { isCancelled() ? .cancelled : ScanPolicy.detailedScanRefusal(pressure()) == nil ? nil : .pressureUnsafe },
                                           identities: context)
            used += r.total.stats.entries
            stop = r.stopReason
            if r.rootError != nil {
                area.state = .noAccess
                area.reasons = [r.rootError!]
                continue
            }
            // Another volume mounted inside is not part of this place.
            area.state = r.stopReason == nil && Set(r.incompleteReasons).isSubset(of: ["mount_boundary"]) ? .complete : .partial
            area.reasons = r.incompleteReasons + [r.stopReason?.rawValue].compactMap { $0 }
            area.logicalBytes = r.total.logicalBytes
            area.allocatedBytes = r.total.allocatedBytes
            // A hard link that also lies elsewhere has no size of its own here.
            area.privateBytes = r.total.privateUnknownFiles == 0 ? min(r.total.privateBytes, r.total.allocatedBytes) : nil
            area.files = r.total.stats.files
        }
        for r in runtimes ?? [] {
            areas.append(StorageMapArea(id: "runtime:" + r.imageID, group: .simulators, name: [r.runtimeIdentifier?.split(separator: ".").last.map { $0.replacingOccurrences(of: "-", with: " ") }, r.build.map { "(\($0))" }].compactMap { $0 }.joined(separator: " "),
                                        location: "Xcode › Settings › Components", state: r.reportedBytes.value == nil ? .noAccess : .reported, allocatedBytes: r.reportedBytes.value))
        }
        areas += StorageMapPlaces.closed.compactMap { name, path in
            StorageMapPlaces.exists(homePath + "/" + path) ? StorageMapArea(id: "closed:" + path, group: .notRead, name: name, location: "~/" + path, state: .notRead, reasons: ["private_or_guarded"]) : nil
        }
        // The user's own folders are measured only when they were added.
        let known = Set(StorageMapPlaces.closed.map(\.1)).union(["Library", "Applications", "Public"])
        let measured = Set(places.map(\.path))
        for n in ((try? FileManager.default.contentsOfDirectory(atPath: homePath)) ?? []).sorted() where !n.hasPrefix(".") && !known.contains(n) {
            guard !measured.contains(homePath + "/" + n), StorageMapPlaces.exists(homePath + "/" + n) else { continue }
            areas.append(StorageMapArea(id: "own:" + n, group: .notRead, name: n, location: "~/" + n, state: .notRead, reasons: ["not_added"]))
        }
        return .success(StorageMap(collectedAt: now, seconds: Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start) / 1e9, entries: used, container: container,
                                   freeBytes: freeBytes, availableBytes: availableBytes, areas: areas, stop: stop))
    }
}
