import Darwin
import Foundation
import SRMCore

// M7-C Simulator App Intelligence (D-144). Read-only installed-application inventory of one simulator
// device, from the device's on-disk container layout. Works for shut-down devices: nothing is booted,
// `simctl listapps` is not used (it requires a booted device), no application binary is executed and no
// container content is opened. Only container-manager metadata plists, the app's `Info.plist` and,
// lazily, one icon PNG are read; sizes come from the existing bounded `StorageScanner` (metadata only).

// MARK: - Safe reading

/// Why a bounded read-only file or directory access failed.
public enum SafeReadProblem: String, Sendable, Hashable, Codable, Error {
    case missing
    case symbolicLink = "symbolic_link"
    case notRegularFile = "not_regular_file"
    case notDirectory = "not_directory"
    case tooLarge = "too_large"
    case unreadable
    case invalidPath = "invalid_path"
}

/// Bounded, read-only access below an absolute canonical path. Every open uses `O_NOFOLLOW_ANY` (no
/// symbolic link in any component) and `O_NONBLOCK` (a FIFO never blocks the reader); files must be
/// regular and below a size cap. Nothing is ever created, written, renamed or deleted.
public enum SafeRead {
    /// A single path component that is safe to append: non-empty, no `/`, not `.`/`..`, no NUL, ≤ 255 bytes.
    public static func isSafeComponent(_ s: String) -> Bool {
        !s.isEmpty && s != "." && s != ".." && !s.contains("/") && !s.contains("\0") && s.utf8.count <= 255
    }

    static func problem(_ e: Int32) -> SafeReadProblem {
        switch e {
        case ENOENT: .missing
        case ELOOP: .symbolicLink
        case ENOTDIR: .notDirectory
        default: .unreadable
        }
    }

    /// Reads a regular file of at most `maxBytes`.
    public static func file(_ path: String, maxBytes: Int) -> Result<Data, SafeReadProblem> {
        guard path.hasPrefix("/") else { return .failure(.invalidPath) }
        let fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | FileTreeScanner.oNoFollowAny)
        guard fd >= 0 else { return .failure(problem(errno)) }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0 else { return .failure(.unreadable) }
        guard (st.st_mode & S_IFMT) == S_IFREG else { return .failure(.notRegularFile) }
        guard st.st_size >= 0, st.st_size <= off_t(maxBytes) else { return .failure(.tooLarge) }
        var data = Data(count: Int(st.st_size))
        var total = 0
        let ok = data.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return true }
            while total < raw.count {
                let n = read(fd, base.advanced(by: total), raw.count - total)
                if n < 0 { if errno == EINTR { continue }; return false }
                if n == 0 { break }
                total += n
            }
            return true
        }
        guard ok else { return .failure(.unreadable) }
        return .success(data.prefix(total))
    }

    public struct Entry: Sendable, Hashable {
        public var name: String
        public var isDirectory: Bool
    }

    /// Immediate children of a directory (no `.`/`..`), at most `limit`; `truncated` when the limit was hit.
    /// Entry types come from `fstatat(AT_SYMLINK_NOFOLLOW)`: a symbolic link is never a directory.
    public static func list(_ path: String, limit: Int) -> Result<(entries: [Entry], truncated: Bool), SafeReadProblem> {
        guard path.hasPrefix("/") else { return .failure(.invalidPath) }
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NONBLOCK | O_CLOEXEC | FileTreeScanner.oNoFollowAny)
        guard fd >= 0 else { return .failure(problem(errno)) }
        guard let dir = fdopendir(fd) else {
            close(fd)
            return .failure(.unreadable)
        }
        defer { closedir(dir) }
        let dfd = dirfd(dir)
        var out: [Entry] = []
        var truncated = false
        while let e = readdir(dir) {
            let p = UnsafeMutableRawPointer(e).advanced(by: MemoryLayout<dirent>.offset(of: \dirent.d_name)!)
                .assumingMemoryBound(to: CChar.self)
            if p[0] == 0x2E && (p[1] == 0 || (p[1] == 0x2E && p[2] == 0)) { continue }
            if out.count >= limit {
                truncated = true
                break
            }
            var st = stat()
            let isDir = fstatat(dfd, p, &st, AT_SYMLINK_NOFOLLOW) == 0 && (st.st_mode & S_IFMT) == S_IFDIR
            out.append(Entry(name: String(decoding: UnsafeRawBufferPointer(start: p, count: strlen(p)), as: UTF8.self),
                             isDirectory: isDir))
        }
        return .success((out.sorted { $0.name < $1.name }, truncated))
    }
}

// MARK: - Models

/// Whether a device holds user-installed applications, from one-level directory evidence only.
/// `unknown` is never treated as empty.
public enum AppPresence: Sendable, Hashable {
    /// `n` app bundle containers (`data/Containers/Bundle/Application/<UUID>`).
    case apps(Int)
    /// Positive evidence that no user-installed app exists.
    case none(EmptyEvidence)
    case unknown(String)

    /// Empty is claimed only inside a recognized container layout (validated on iOS 26.5 only, D-148). A
    /// missing `data/Containers` is not evidence of anything: it stays `unknown("no_container_directory")`.
    public enum EmptyEvidence: String, Sendable, Hashable {
        /// `data/Containers` exists with its data container directory but without a bundle container directory.
        case noBundleDirectory = "no_bundle_directory"
        /// The bundle container directory exists and is empty.
        case emptyBundleDirectory = "empty_bundle_directory"
    }

    public var appCount: Int? {
        switch self {
        case .apps(let n): n
        case .none: 0
        case .unknown: nil
        }
    }
}

/// Kind of a user-installed bundle. System apps live in the runtime image and are never listed as apps.
public enum InstalledAppKind: String, Sendable, Hashable, Codable {
    case application
    /// Xcode UI-test runner (`*.xctrunner` bundle identifier; Xcode naming convention, heuristic).
    case testRunner = "test_runner"
}

/// Size of one container. Unknown is never zero.
public enum ContainerSize: Sendable, Hashable {
    /// Complete bounded scan of the container: allocated (`st_blocks * 512`) and logical bytes.
    case measured(allocated: UInt64, logical: UInt64)
    /// Scanned, but the scan did not complete for this container (value not shown).
    case incomplete
    /// Not measured yet.
    case notMeasured
    /// No container of this kind was found for the app (for example an app that never ran).
    case noContainer

    public var allocated: UInt64? { if case .measured(let a, _) = self { return a } else { return nil } }
}

public enum AppMetadataProblem: String, Sendable, Hashable, Codable {
    case containerMetadataUnreadable = "container_metadata_unreadable"
    case noAppBundle = "no_app_bundle"
    case multipleAppBundles = "multiple_app_bundles"
    case infoPlistUnreadable = "info_plist_unreadable"
    case identifierMismatch = "identifier_mismatch"
}

public struct InstalledApp: Sendable, Hashable, Identifiable {
    public var id: String { bundleContainer }
    /// Bundle container directory name (UUID).
    public var bundleContainer: String
    public var bundleIdentifier: String?
    /// `CFBundleDisplayName`, else `CFBundleName`; nil when neither is readable.
    public var displayName: String?
    public var version: String?
    public var build: String?
    public var kind: InstalledAppKind
    /// Icon PNG relative to the bundle container (`<Name>.app/<file>.png`); nil when none was found
    /// (for example an icon only in `Assets.car`, which is not decoded).
    public var iconFile: String?
    /// `StaticDiskUsage` reported by the installer in the container metadata: reported, not measured.
    public var reportedBundleBytes: UInt64?
    public var bundleSize: ContainerSize
    public var dataSize: ContainerSize
    /// Data containers (`Data/Application`) whose identifier equals the bundle identifier.
    public var dataContainers: [String]
    public var problems: [AppMetadataProblem]

    public var name: String { displayName ?? bundleIdentifier ?? bundleContainer }

    public init(bundleContainer: String, bundleIdentifier: String?, displayName: String?, version: String?, build: String?,
                kind: InstalledAppKind, iconFile: String?, reportedBundleBytes: UInt64?, bundleSize: ContainerSize,
                dataSize: ContainerSize, dataContainers: [String], problems: [AppMetadataProblem]) {
        self.bundleContainer = bundleContainer
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
        self.version = version
        self.build = build
        self.kind = kind
        self.iconFile = iconFile
        self.reportedBundleBytes = reportedBundleBytes
        self.bundleSize = bundleSize
        self.dataSize = dataSize
        self.dataContainers = dataContainers
        self.problems = problems
    }
}

/// A group of containers that is not attributed to a single app. Counted once.
public struct ContainerAggregate: Sendable, Hashable {
    public var containers: Int = 0
    /// Sum of completely measured containers.
    public var measuredAllocated: UInt64 = 0
    public var measuredContainers = 0
    public var measured = false

    public init() {}
    public var isComplete: Bool { measured && measuredContainers == containers }
}

/// Kinds of container the inventory distinguishes.
public enum AppContainerKind: String, Sendable, Hashable {
    case bundle
    /// `Data/Application` of an installed app.
    case appData = "app_data"
    /// `Data/Application` with an Apple identifier and no installed bundle (system app data; heuristic).
    case systemAppData = "system_app_data"
    /// `Data/Application` with a non-Apple identifier and no installed bundle.
    case unmatchedData = "unmatched_data"
    /// `Shared/AppGroup`: shared between apps and extensions; never attributed to one app.
    case appGroup = "app_group"
    /// `Data/PluginKitPlugin`: app-extension data; not attributed.
    case extensionData = "extension_data"
    /// Everything else below `data/Containers` (system groups, daemons, staging).
    case other
}

public struct SimulatorAppInventory: Sendable, Hashable {
    public var udid: String
    public var collectedAt: Date
    public var presence: AppPresence
    public var apps: [InstalledApp]
    public var appGroups = ContainerAggregate()
    public var extensionData = ContainerAggregate()
    public var systemAppData = ContainerAggregate()
    public var unmatchedData = ContainerAggregate()
    public var other = ContainerAggregate()
    /// Metadata listing hit a bound (apps or containers beyond the bound are not shown).
    public var truncated = false
    /// Collection stopped by cancellation (partial metadata is never cached as complete).
    public var cancelled = false
    public var sizes: SizeRun?
    /// Data container UUID → kind (bounded by the listing limit).
    public var containerKinds: [String: AppContainerKind] = [:]

    /// One size measurement of `data/Containers`.
    public struct SizeRun: Sendable, Hashable {
        public var measuredAt: Date
        /// Every container measured completely.
        public var complete: Bool
        public var stopReason: String?
        public var reasons: [String]
        /// Sum of every completely measured group below `data/Containers` (apps, shared and other).
        public var measuredAllocated: UInt64

        public init(measuredAt: Date, complete: Bool, stopReason: String?, reasons: [String], measuredAllocated: UInt64) {
            self.measuredAt = measuredAt
            self.complete = complete
            self.stopReason = stopReason
            self.reasons = reasons
            self.measuredAllocated = measuredAllocated
        }
    }

    public init(udid: String, collectedAt: Date, presence: AppPresence, apps: [InstalledApp]) {
        self.udid = udid
        self.collectedAt = collectedAt
        self.presence = presence
        self.apps = apps
    }

    public var userAppCount: Int { apps.filter { $0.kind == .application }.count }
    public var testRunnerCount: Int { apps.filter { $0.kind == .testRunner }.count }
}

// MARK: - Collector

/// Reads one device's installed applications. Pure filesystem reads below the canonical device set;
/// every path component is validated and every open refuses symbolic links.
public struct SimulatorAppInventoryCollector: Sendable {
    public let homeDirectory: String
    /// Bounds (no unlimited mode).
    public var maxContainersPerKind = 4_000
    public var maxMetadataBytes = 256 * 1024
    public var maxInfoPlistBytes = 1024 * 1024
    public var maxBundleEntries = 4_096
    static let metadataName = ".com.apple.mobile_container_manager.metadata.plist"

    public init(resolver: StorageRootResolver) {
        homeDirectory = resolver.homeDirectory
    }

    public init(homeDirectory: String) {
        self.homeDirectory = homeDirectory
    }

    /// `~/Library/Developer/CoreSimulator/Devices/<UDID>`; nil when the UDID is not UUID-shaped.
    public func deviceDirectory(_ udid: String) -> String? {
        guard StorageInventoryBuilder.isUUIDLike(udid) else { return nil }
        return homeDirectory + "/" + StorageRoot.simulatorDevices.homeRelativePath + "/" + udid.uppercased()
    }

    /// Relative path (below home) of the device's container root, for a `StorageRoot`.
    public func containersRelativePath(_ udid: String) -> String? {
        guard StorageInventoryBuilder.isUUIDLike(udid) else { return nil }
        return StorageRoot.simulatorDevices.homeRelativePath + "/" + udid.uppercased() + "/data/Containers"
    }

    // MARK: Presence (one-level)

    /// App presence from directory existence and one listing. Never recursive, never reads a file.
    public func presence(udid: String) -> AppPresence {
        guard let dev = deviceDirectory(udid) else { return .unknown("invalid_udid") }
        switch SafeRead.list(dev, limit: 64) {
        case .failure(let p): return .unknown("device_" + p.rawValue)
        case .success: break
        }
        let data = dev + "/data"
        if case .failure(let p) = SafeRead.list(data, limit: 1) { return .unknown("data_" + p.rawValue) }
        let containers = data + "/Containers"
        switch SafeRead.list(containers, limit: 1) {
        case .failure(.missing): return .unknown("no_container_directory")
        case .failure(let p): return .unknown("containers_" + p.rawValue)
        case .success: break
        }
        let bundles = containers + "/Bundle/Application"
        switch SafeRead.list(bundles, limit: maxContainersPerKind) {
        case .failure(.missing):
            if case .failure(let p) = SafeRead.list(containers + "/Bundle", limit: 1), p != .missing {
                return .unknown("bundle_" + p.rawValue)
            }
            // Only a recognized layout (the data container directory exists) supports an empty claim.
            guard case .success = SafeRead.list(containers + "/Data/Application", limit: 1) else {
                return .unknown("layout_unrecognized")
            }
            return .none(.noBundleDirectory)
        case .failure(let p): return .unknown("bundle_" + p.rawValue)
        case .success(let r):
            if r.truncated { return .unknown("bundle_truncated") }
            let n = r.entries.filter { $0.isDirectory && StorageInventoryBuilder.isUUIDLike($0.name) }.count
            return n == 0 ? .none(.emptyBundleDirectory) : .apps(n)
        }
    }

    // MARK: Metadata

    /// Installed applications with metadata only (no size scan). Cancellation is checked between containers.
    public func metadata(udid: String, now: Date) -> SimulatorAppInventory {
        var inv = SimulatorAppInventory(udid: udid.uppercased(), collectedAt: now, presence: presence(udid: udid), apps: [])
        guard inv.presence.appCount != nil || isContainerRootReadable(udid),
              let dev = deviceDirectory(udid) else { return inv }
        let root = dev + "/data/Containers"

        // Data containers first, so apps can be matched to them.
        var dataByIdentifier: [String: [String]] = [:]
        var dataIdentifiers: [String: String] = [:]
        for uuid in containerNames(root + "/Data/Application", &inv) {
            if Task.isCancelled { inv.cancelled = true; return inv }
            if let id = metadataIdentifier(root + "/Data/Application/" + uuid) {
                dataByIdentifier[id, default: []].append(uuid)
                dataIdentifiers[uuid] = id
            } else {
                dataIdentifiers[uuid] = ""
            }
        }

        var bundleIDs = Set<String>()
        for uuid in containerNames(root + "/Bundle/Application", &inv) {
            if Task.isCancelled { inv.cancelled = true; return inv }
            let app = readApp(containerPath: root + "/Bundle/Application/" + uuid, container: uuid,
                              dataByIdentifier: dataByIdentifier)
            if let id = app.bundleIdentifier { bundleIDs.insert(id) }
            inv.apps.append(app)
            inv.containerKinds[uuid] = .bundle
        }
        inv.apps.sort {
            let c = $0.name.localizedStandardCompare($1.name)
            return c != .orderedSame ? c == .orderedAscending : $0.bundleContainer < $1.bundleContainer
        }

        for (uuid, id) in dataIdentifiers {
            let kind: AppContainerKind = bundleIDs.contains(id) ? .appData
                : (id.hasPrefix("com.apple.") ? .systemAppData : .unmatchedData)
            inv.containerKinds[uuid] = kind
            switch kind {
            case .systemAppData: inv.systemAppData.containers += 1
            case .unmatchedData: inv.unmatchedData.containers += 1
            default: break
            }
        }
        for uuid in containerNames(root + "/Shared/AppGroup", &inv) {
            inv.containerKinds[uuid] = .appGroup
            inv.appGroups.containers += 1
        }
        for uuid in containerNames(root + "/Data/PluginKitPlugin", &inv) {
            inv.containerKinds[uuid] = .extensionData
            inv.extensionData.containers += 1
        }
        if Task.isCancelled { inv.cancelled = true }
        return inv
    }

    private func isContainerRootReadable(_ udid: String) -> Bool {
        guard let dev = deviceDirectory(udid) else { return false }
        if case .success = SafeRead.list(dev + "/data/Containers", limit: 1) { return true }
        return false
    }

    /// UUID-shaped directory names of one container kind (bounded).
    private func containerNames(_ path: String, _ inv: inout SimulatorAppInventory) -> [String] {
        guard case .success(let r) = SafeRead.list(path, limit: maxContainersPerKind) else { return [] }
        if r.truncated { inv.truncated = true }
        return r.entries.filter { $0.isDirectory && StorageInventoryBuilder.isUUIDLike($0.name) }.map(\.name)
    }

    private func metadataPlist(_ containerPath: String) -> [String: Any]? {
        guard case .success(let data) = SafeRead.file(containerPath + "/" + Self.metadataName, maxBytes: maxMetadataBytes)
        else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }

    private func metadataIdentifier(_ containerPath: String) -> String? {
        metadataPlist(containerPath).flatMap { Self.text($0["MCMMetadataIdentifier"]) }
    }

    func readApp(containerPath: String, container: String, dataByIdentifier: [String: [String]]) -> InstalledApp {
        var problems: [AppMetadataProblem] = []
        let meta = metadataPlist(containerPath)
        if meta == nil { problems.append(.containerMetadataUnreadable) }
        let metaID = meta.flatMap { Self.text($0["MCMMetadataIdentifier"]) }
        let reported = (meta?["MCMMetadataInfo"] as? [String: Any]).flatMap { Self.bytes($0["StaticDiskUsage"]) }

        var info: [String: Any]?
        var appDir: String?
        var iconFile: String?
        switch SafeRead.list(containerPath, limit: 64) {
        case .success(let r):
            let apps = r.entries.filter { $0.isDirectory && $0.name.hasSuffix(".app") && SafeRead.isSafeComponent($0.name) }
            if apps.isEmpty { problems.append(.noAppBundle) }
            if apps.count > 1 { problems.append(.multipleAppBundles) }
            if apps.count == 1 { appDir = apps[0].name }
        case .failure:
            problems.append(.noAppBundle)
        }
        if let appDir {
            if case .success(let data) = SafeRead.file(containerPath + "/" + appDir + "/Info.plist", maxBytes: maxInfoPlistBytes),
               let plist = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] {
                info = plist
            } else {
                problems.append(.infoPlistUnreadable)
            }
            if case .success(let r) = SafeRead.list(containerPath + "/" + appDir, limit: maxBundleEntries) {
                let pngs = r.entries.filter { !$0.isDirectory }.map(\.name)
                iconFile = Self.iconFile(info: info, files: pngs).map { appDir + "/" + $0 }
            }
        }
        let infoID = info.flatMap { Self.text($0["CFBundleIdentifier"]) }
        if let infoID, let metaID, infoID != metaID { problems.append(.identifierMismatch) }
        let bundleID = infoID ?? metaID
        let display = info.flatMap { Self.text($0["CFBundleDisplayName"]) ?? Self.text($0["CFBundleName"]) }
        let data = bundleID.flatMap { dataByIdentifier[$0] }?.sorted() ?? []
        return InstalledApp(
            bundleContainer: container, bundleIdentifier: bundleID, displayName: display,
            version: info.flatMap { Self.text($0["CFBundleShortVersionString"]) },
            build: info.flatMap { Self.text($0["CFBundleVersion"]) },
            kind: (bundleID?.hasSuffix(".xctrunner") ?? false) ? .testRunner : .application,
            iconFile: iconFile, reportedBundleBytes: reported, bundleSize: .notMeasured,
            dataSize: data.isEmpty ? .noContainer : .notMeasured, dataContainers: data, problems: problems)
    }

    /// Picks the best loose PNG icon: names from `CFBundleIcons` (`CFBundleIconFiles`, `CFBundleIconName`)
    /// or `AppIcon`, larger iPhone variants first. Only plain file names ending in `.png` are accepted.
    static func iconFile(info: [String: Any]?, files: [String]) -> String? {
        var bases: [String] = []
        for key in ["CFBundleIcons", "CFBundleIcons~ipad"] {
            if let primary = (info?[key] as? [String: Any])?["CFBundlePrimaryIcon"] as? [String: Any] {
                bases += (primary["CFBundleIconFiles"] as? [String] ?? [])
                if let n = primary["CFBundleIconName"] as? String { bases.append(n) }
            }
        }
        bases += (info?["CFBundleIconFiles"] as? [String] ?? [])
        bases.append("AppIcon")
        let candidates = files.filter { name in
            SafeRead.isSafeComponent(name) && name.lowercased().hasSuffix(".png")
                && bases.contains { !$0.isEmpty && name.hasPrefix($0) }
        }
        func rank(_ n: String) -> Int {
            if n.contains("60x60@3x") { return 0 }
            if n.contains("60x60@2x") { return 1 }
            if n.contains("@3x") { return 2 }
            if n.contains("76x76@2x") { return 3 }
            if n.contains("@2x") { return 4 }
            return 5
        }
        return candidates.min { (rank($0), $0) < (rank($1), $1) }
    }

    /// Bounded, printable text from a plist value (control characters removed, ≤ 200 characters).
    static func text(_ v: Any?) -> String? {
        guard let s = v as? String else { return nil }
        let clean = String(s.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.prefix(200))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? nil : clean
    }

    static func bytes(_ v: Any?) -> UInt64? {
        if let n = v as? NSNumber, n.int64Value >= 0 { return UInt64(n.int64Value) }
        return nil
    }

    // MARK: Sizes

    /// Measures `data/Containers` once with the shared bounded scanner (group depth 3: one group per
    /// container) and attributes complete groups. Refused unless memory pressure is normal; stopped by
    /// cancellation, budget or a pressure change. Returns the inventory with `sizes` set (or a refusal).
    public func measure(_ inventory: SimulatorAppInventory, resolver: StorageRootResolver, scanner: StorageScanner,
                        budget: ScanBudget, now: @Sendable () -> Date) async throws(DiagnosticError) -> SimulatorAppInventory {
        guard let rel = containersRelativePath(inventory.udid) else {
            throw DiagnosticError(code: .measurementUnavailable, message: "invalid device identifier")
        }
        let root = StorageRoot(id: "apps:" + inventory.udid, homeRelativePath: rel, category: .simulatorDeviceData,
                               ownership: .user, groupDepth: 3)
        let path: String
        switch resolver.resolve(root) {
        case .success(let p): path = p
        case .failure(let p):
            throw DiagnosticError(code: .measurementUnavailable, message: "container directory not measurable",
                                  context: ["problem": p.rawValue])
        }
        let results = try await scanner.scan([ScanRequest(root: root, path: path)], budget: budget)
        guard let r = results.first else {
            throw DiagnosticError(code: .measurementUnavailable, message: "no scan result")
        }
        return Self.attribute(r, to: inventory, at: now())
    }

    /// Pure attribution of one container-root scan (tested with synthetic results).
    public static func attribute(_ r: TreeScanResult, to inventory: SimulatorAppInventory, at: Date) -> SimulatorAppInventory {
        var inv = inventory
        let globalFailure: Set<String> = ["group_limit", "hardlink_table_full", "overflow", "read_error"]
        let globalOK = r.rootError == nil && r.stopReason == nil && globalFailure.isDisjoint(with: r.incompleteReasons)
        func complete(_ t: GroupTally) -> Bool {
            let s = t.stats
            return globalOK && !t.overflow && s.unreadableEntries == 0 && s.vanishedEntries == 0 && s.replacedEntries == 0
                && s.skippedMountPoints == 0 && s.skippedDepth == 0
        }
        func size(_ uuid: String, under prefix: String) -> ContainerSize {
            guard let t = r.groups[prefix + uuid] else { return globalOK ? .measured(allocated: 0, logical: 0) : .incomplete }
            return complete(t) ? .measured(allocated: t.allocatedBytes, logical: t.logicalBytes) : .incomplete
        }
        for i in inv.apps.indices {
            inv.apps[i].bundleSize = size(inv.apps[i].bundleContainer, under: "Bundle/Application/")
            let data = inv.apps[i].dataContainers.map { size($0, under: "Data/Application/") }
            if data.isEmpty {
                inv.apps[i].dataSize = .noContainer
            } else if data.allSatisfy({ $0.allocated != nil }) {
                var a: UInt64 = 0, l: UInt64 = 0
                for case .measured(let x, let y) in data { a = a &+ x; l = l &+ y }
                inv.apps[i].dataSize = .measured(allocated: a, logical: l)
            } else {
                inv.apps[i].dataSize = .incomplete
            }
        }
        // Unattributed aggregates: each listed container once, never split between apps.
        func aggregate(_ kind: AppContainerKind, listed: Int) -> ContainerAggregate {
            var a = ContainerAggregate()
            a.containers = listed
            a.measured = true
            for (uuid, k) in inv.containerKinds where k == kind {
                if let t = r.groups[Self.prefix(kind) + uuid], complete(t) {
                    a.measuredAllocated = a.measuredAllocated &+ t.allocatedBytes
                    a.measuredContainers += 1
                }
            }
            return a
        }
        inv.appGroups = aggregate(.appGroup, listed: inv.appGroups.containers)
        inv.extensionData = aggregate(.extensionData, listed: inv.extensionData.containers)
        inv.systemAppData = aggregate(.systemAppData, listed: inv.systemAppData.containers)
        inv.unmatchedData = aggregate(.unmatchedData, listed: inv.unmatchedData.containers)

        // Everything not listed above (system groups, daemons, staging, the directories themselves) is "other".
        var other = ContainerAggregate()
        other.measured = true
        var total: UInt64 = 0
        var allComplete = globalOK
        for (key, t) in r.groups {
            let ok = complete(t)
            if !ok { allComplete = false }
            if ok { total = total.addingReportingOverflow(t.allocatedBytes).overflow ? .max : total + t.allocatedBytes }
            let parts = key.split(separator: "/", omittingEmptySubsequences: false)
            let known = parts.count == 3 && inv.containerKinds[String(parts[2])].map { Self.prefix($0) == parts[0] + "/" + parts[1] + "/" } == true
            if known { continue }
            if parts.count == 3 { other.containers += 1 }
            if ok {
                other.measuredAllocated = other.measuredAllocated &+ t.allocatedBytes
                if parts.count == 3 { other.measuredContainers += 1 }
            }
        }
        inv.other = other
        var reasons = r.incompleteReasons
        if let e = r.rootError { reasons.append(e) }
        inv.sizes = SimulatorAppInventory.SizeRun(measuredAt: at, complete: allComplete, stopReason: r.stopReason?.rawValue,
                                                  reasons: reasons, measuredAllocated: total)
        return inv
    }

    static func prefix(_ kind: AppContainerKind) -> String {
        switch kind {
        case .bundle: "Bundle/Application/"
        case .appData, .systemAppData, .unmatchedData: "Data/Application/"
        case .appGroup: "Shared/AppGroup/"
        case .extensionData: "Data/PluginKitPlugin/"
        case .other: ""
        }
    }

    /// Absolute path of an app's icon file, re-validated component by component; nil when unsafe.
    public func iconPath(udid: String, app: InstalledApp) -> String? {
        guard let dev = deviceDirectory(udid), let icon = app.iconFile,
              StorageInventoryBuilder.isUUIDLike(app.bundleContainer) else { return nil }
        let parts = icon.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2, parts.allSatisfy(SafeRead.isSafeComponent), parts[0].hasSuffix(".app"),
              parts[1].lowercased().hasSuffix(".png") else { return nil }
        return dev + "/data/Containers/Bundle/Application/" + app.bundleContainer + "/" + icon
    }
}
