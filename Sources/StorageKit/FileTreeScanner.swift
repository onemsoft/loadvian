import Darwin
import Foundation
import SRMCore

/// Limits for one detailed scan. Every field is clamped; there is no unlimited mode.
public struct ScanBudget: Sendable, Hashable, Codable {
    public var maxDurationSeconds: Double
    public var maxEntries: Int
    public var maxDepth: Int
    /// Stop conditions (cancellation, pressure, time) are checked every this many entries ...
    public var checkInterval: Int
    /// ... and at least this often in monotonic time (R-017), whichever comes first. A check can only
    /// run between filesystem calls: a single blocking call (slow disk, network or FUSE volume) delays it.
    public var checkIntervalSeconds: Double
    /// Upper bound on distinct aggregation groups (devices, projects, ...); excess goes to `<other>`.
    public var maxGroups: Int
    /// Upper bound on remembered hard-link identities (device, inode) for de-duplication.
    public var maxHardLinkIdentities: Int
    /// Read APFS private size per file (`getattrlistat`); costs one extra syscall per file.
    public var measurePrivateSize: Bool

    public init(maxDurationSeconds: Double = 60, maxEntries: Int = 500_000, maxDepth: Int = 48,
                checkInterval: Int = 1_024, checkIntervalSeconds: Double = 0.25, maxGroups: Int = 10_000,
                maxHardLinkIdentities: Int = 200_000, measurePrivateSize: Bool = true) {
        self.maxDurationSeconds = min(max(maxDurationSeconds.isFinite ? maxDurationSeconds : 60, 0.05), 600)
        self.maxEntries = min(max(maxEntries, 1), 5_000_000)
        self.maxDepth = min(max(maxDepth, 1), 64)
        self.checkInterval = min(max(checkInterval, 1), 65_536)
        self.checkIntervalSeconds = min(max(checkIntervalSeconds.isFinite ? checkIntervalSeconds : 0.25, 0.01), 5)
        self.maxGroups = min(max(maxGroups, 1), 100_000)
        self.maxHardLinkIdentities = min(max(maxHardLinkIdentities, 0), 1_000_000)
        self.measurePrivateSize = measurePrivateSize
    }

    public static let standard = ScanBudget()
}

/// Why a scan stopped before finishing.
public enum ScanStopReason: String, Sendable, Hashable, Codable {
    case entryBudget = "entry_budget"
    case durationBudget = "duration_budget"
    case pressureUnsafe = "pressure_unsafe"
    case cancelled
}

/// Aggregated sizes and counters of one group (for example one simulator device directory).
public struct GroupTally: Sendable, Hashable, Codable {
    public var logicalBytes: UInt64 = 0
    public var allocatedBytes: UInt64 = 0
    public var privateBytes: UInt64 = 0
    /// Regular files whose private size could not be read (hard links, unsupported volume, errors).
    public var privateUnknownFiles = 0
    /// A sum saturated at UInt64.max.
    public var overflow = false
    public var stats = ScanStatistics()
    /// Newest `st_mtime` seen (seconds since 1970).
    public var newestModification: Double?
    /// M8-C (D-179): modification-age histogram of regular files, only when the scan was given an age
    /// reference (nil otherwise, so existing outputs are unchanged).
    public var age: ModificationAgeHistogram?

    public init() {}

    mutating func addLogical(_ v: UInt64) { if Self.addSaturating(&logicalBytes, v) { overflow = true } }
    mutating func addAllocated(_ v: UInt64) { if Self.addSaturating(&allocatedBytes, v) { overflow = true } }
    mutating func addPrivate(_ v: UInt64) { if Self.addSaturating(&privateBytes, v) { overflow = true } }

    /// Adds `v` to `target`, saturating at UInt64.max. Returns true when it saturated.
    private static func addSaturating(_ target: inout UInt64, _ v: UInt64) -> Bool {
        let (r, o) = target.addingReportingOverflow(v)
        if o { target = .max; return true }
        target = r
        return false
    }

    mutating func noteModification(_ seconds: Double) {
        if newestModification.map({ seconds > $0 }) ?? true { newestModification = seconds }
    }

    public mutating func merge(_ o: GroupTally) {
        addLogical(o.logicalBytes)
        addAllocated(o.allocatedBytes)
        addPrivate(o.privateBytes)
        privateUnknownFiles += o.privateUnknownFiles
        overflow = overflow || o.overflow
        stats.add(o.stats)
        if let m = o.newestModification { noteModification(m) }
        if let a = o.age {
            var h = age ?? ModificationAgeHistogram()
            h.merge(a)
            age = h
        }
    }

    mutating func noteAge(modification: Double?, reference: Double?, logical: UInt64, allocated: UInt64,
                          thresholdDays: Int? = nil) {
        guard let reference else { return }
        var h = age ?? ModificationAgeHistogram()
        h.add(modification: modification, reference: reference, logical: logical, allocated: allocated,
              thresholdDays: thresholdDays)
        age = h
    }
}

/// Result of scanning one allowed root.
public struct TreeScanResult: Sendable, Hashable, Codable {
    public var rootID: String
    /// Group key → tally. Keys are relative path prefixes up to the requested group depth
    /// (`""` is the root itself, `<other>` collects groups beyond `maxGroups`).
    public var groups: [String: GroupTally]
    public var total: GroupTally
    public var stopReason: ScanStopReason?
    /// Machine-readable reasons the result is incomplete (sorted).
    public var incompleteReasons: [String]
    /// Set when the root itself could not be opened.
    public var rootError: String?
    public var durationSeconds: Double
    /// Peak number of simultaneously open directories (bounded by the depth limit).
    public var peakOpenDirectories: Int
    public var hardLinkIdentitiesRetained: Int

    public var isComplete: Bool { rootError == nil && stopReason == nil && incompleteReasons.isEmpty }

    public static func otherGroupKey() -> String { "<other>" }
}

/// Progress of a detailed scan, reported every `checkInterval` entries.
public struct ScanProgress: Sendable, Hashable {
    public var rootID: String
    public var entries: Int
    public var allocatedBytes: UInt64
    public var elapsedSeconds: Double
}

/// Synchronous, single-threaded, bounded directory walker.
///
/// Safety properties (storage-safety.md §4, storage-measurement-methodology.md):
/// - the root must be an absolute canonical path and is opened with `O_NOFOLLOW_ANY` (no symlink anywhere);
/// - traversal uses directory file descriptors (`openat`/`fdopendir`), never re-resolved string paths;
/// - symbolic links are counted but never followed;
/// - directories on another device (`st_dev`) are not entered (mount boundaries, disk images);
/// - a directory whose (device, inode) changes between `fstatat` and `openat` is skipped (replacement);
/// - hard-linked files are counted once per (device, inode) while the identity table has room;
/// - memory is bounded: an explicit stack no deeper than `maxDepth`, a bounded group map and a bounded
///   hard-link table. No per-file list is retained.
/// It never writes, renames, deletes or changes permissions of anything.
public struct FileTreeScanner: Sendable {
    /// `O_NOFOLLOW_ANY` (macOS 11+): fail if any path component is a symbolic link.
    /// It already covers the final component; combining it with `O_NOFOLLOW` fails with EINVAL.
    static let oNoFollowAny: Int32 = 0x2000_0000

    public init() {}

    private struct FileID: Hashable {
        let device: Int32
        let inode: UInt64
    }

    private struct Frame {
        let dir: UnsafeMutablePointer<DIR>
        let key: String
        let depth: Int
    }

    /// Scans one root.
    /// - Parameters:
    ///   - groupDepth: number of leading path components that form a group key (0 = one group).
    ///   - entriesAlreadyUsed: entries consumed by earlier roots of the same request (shared budget).
    ///   - elapsedNanoseconds: monotonic time source (injected for tests).
    ///   - shouldStop: polled every `checkInterval` entries (and before starting).
    ///   - identities: optional context shared by several roots of one request (M8-B): hard-link
    ///     identities are de-duplicated across those roots, and entries whose identity belongs to another
    ///     root of the request (a nested root) are skipped instead of being counted twice. Nil keeps the
    ///     original per-root behaviour.
    ///   - rootFilesAsGroups: when true and `groupDepth > 0`, each non-directory entry directly in the
    ///     root forms its own group (keyed by its name) instead of joining the root group `""`.
    ///   - expandedGroupKeys: M8-C (D-180): group keys whose child directories form groups one level deeper
    ///     than `groupDepth` (per-project containers). Keys stay in memory; they are never reported.
    ///   - ageReference: M8-C (D-179): fixed reference (seconds since 1970) for the modification-age
    ///     histogram of regular files, collected in this same traversal. Nil collects nothing.
    ///   - ageThresholdDays: M8-D (D-184): exact per-file split at this minimum age (needs `ageReference`).
    public func scan(rootID: String, rootPath: String, groupDepth: Int, budget: ScanBudget,
                     entriesAlreadyUsed: Int = 0, startNanoseconds: UInt64,
                     monotonicNanoseconds: () -> UInt64,
                     shouldStop: () -> ScanStopReason?,
                     progress: ((ScanProgress) -> Void)? = nil,
                     identities: ScanIdentityContext? = nil,
                     rootFilesAsGroups: Bool = false,
                     expandedGroupKeys: Set<String> = [],
                     ageReference: Double? = nil,
                     ageThresholdDays: Int? = nil) -> TreeScanResult {
        var result = TreeScanResult(rootID: rootID, groups: [:], total: GroupTally(), stopReason: nil,
                                    incompleteReasons: [], rootError: nil, durationSeconds: 0,
                                    peakOpenDirectories: 0, hardLinkIdentitiesRetained: 0)
        walk(into: &result, rootPath: rootPath, groupDepth: groupDepth, budget: budget,
             entriesAlreadyUsed: entriesAlreadyUsed, startNanoseconds: startNanoseconds,
             monotonicNanoseconds: monotonicNanoseconds, shouldStop: shouldStop, progress: progress,
             identities: identities, rootFilesAsGroups: rootFilesAsGroups, expandedGroupKeys: expandedGroupKeys,
             ageReference: ageReference, ageThresholdDays: ageThresholdDays)
        let now = monotonicNanoseconds()
        result.durationSeconds = now >= startNanoseconds ? Double(now - startNanoseconds) / 1e9 : 0
        return result
    }

    private func walk(into result: inout TreeScanResult, rootPath: String, groupDepth: Int, budget: ScanBudget,
                      entriesAlreadyUsed: Int, startNanoseconds: UInt64, monotonicNanoseconds: () -> UInt64,
                      shouldStop: () -> ScanStopReason?, progress: ((ScanProgress) -> Void)?,
                      identities: ScanIdentityContext?, rootFilesAsGroups: Bool, expandedGroupKeys: Set<String>,
                      ageReference: Double?, ageThresholdDays: Int?) {
        let rootID = result.rootID
        func elapsed() -> Double {
            let now = monotonicNanoseconds()
            return now >= startNanoseconds ? Double(now - startNanoseconds) / 1e9 : 0
        }
        if let problem = Self.rootProblem(rootPath) {
            result.rootError = problem
            return
        }
        if let stop = shouldStop() {
            result.stopReason = stop
            return
        }
        let rootFD = open(rootPath, O_RDONLY | O_DIRECTORY | O_CLOEXEC | Self.oNoFollowAny)
        guard rootFD >= 0 else {
            result.rootError = Self.errnoLabel(errno)
            return
        }
        var rootStat = stat()
        guard fstat(rootFD, &rootStat) == 0, (rootStat.st_mode & S_IFMT) == S_IFDIR,
              let rootDir = fdopendir(rootFD) else {
            result.rootError = "root_not_directory"
            close(rootFD)
            return
        }
        let rootDevice = rootStat.st_dev
        var reasons = Set<String>()
        var stack: [Frame] = [Frame(dir: rootDir, key: "", depth: 0)]
        var groups: [String: GroupTally] = [:]
        var hardLinks = Set<FileID>()
        func excluded(_ st: stat) -> Bool {
            guard let identities, identities.isExcluded(device: st.st_dev, inode: st.st_ino) else { return false }
            identities.noteExcluded()
            return true
        }
        var entries = 0
        var sinceCheck = 0
        var lastCheckNanoseconds = monotonicNanoseconds()
        let checkIntervalNanoseconds = UInt64(budget.checkIntervalSeconds * 1e9)
        let depthLimit = budget.maxDepth
        let otherKey = TreeScanResult.otherGroupKey()
        defer {
            for frame in stack { closedir(frame.dir) }
        }

        func groupKey(_ key: String) -> String {
            if groups[key] != nil || groups.count < budget.maxGroups { return key }
            reasons.insert("group_limit")
            return otherKey
        }

        // The root directory's own allocation.
        var rootTally = GroupTally()
        rootTally.stats.directories = 1
        rootTally.addAllocated(UInt64(max(rootStat.st_blocks, 0)) &* 512)
        groups[""] = rootTally
        result.peakOpenDirectories = 1

        /// Runs the stop checks; returns false when the walk must stop.
        func checkStop() -> Bool {
            sinceCheck = 0
            lastCheckNanoseconds = monotonicNanoseconds()
            if elapsed() > budget.maxDurationSeconds {
                result.stopReason = .durationBudget
                return false
            }
            if let stop = shouldStop() {
                result.stopReason = stop
                return false
            }
            progress?(ScanProgress(rootID: rootID, entries: entries,
                                   allocatedBytes: groups.values.reduce(0) { $0 &+ $1.allocatedBytes },
                                   elapsedSeconds: elapsed()))
            return true
        }

        walk: while let frame = stack.last {
            // R-017: time-based check on every iteration (including directory pops), independent of
            // how many entries were counted. The clock read is cheap compared with fstatat.
            let now = monotonicNanoseconds()
            if now >= lastCheckNanoseconds, now - lastCheckNanoseconds >= checkIntervalNanoseconds {
                if !checkStop() { break walk }
            }
            errno = 0
            guard let entry = readdir(frame.dir) else {
                if errno != 0 { reasons.insert("read_error") }
                closedir(frame.dir)
                stack.removeLast()
                continue
            }
            let namePtr = UnsafeMutableRawPointer(entry)
                .advanced(by: MemoryLayout<dirent>.offset(of: \dirent.d_name)!)
                .assumingMemoryBound(to: CChar.self)
            if namePtr[0] == 0x2E && (namePtr[1] == 0 || (namePtr[1] == 0x2E && namePtr[2] == 0)) { continue }

            entries += 1
            sinceCheck += 1
            if entries + entriesAlreadyUsed > budget.maxEntries {
                result.stopReason = .entryBudget
                break walk
            }
            if sinceCheck >= budget.checkInterval {
                if !checkStop() { break walk }
            }

            let dirFD = dirfd(frame.dir)
            var st = stat()
            if fstatat(dirFD, namePtr, &st, AT_SYMLINK_NOFOLLOW) != 0 {
                let e = errno
                let k = groupKey(frame.key)
                var t = groups[k, default: GroupTally()]
                if e == ENOENT {
                    t.stats.vanishedEntries += 1
                    reasons.insert("vanished")
                } else {
                    t.stats.unreadableEntries += 1
                    reasons.insert(e == EACCES || e == EPERM ? "permission_denied" : "stat_error")
                }
                groups[k] = t
                continue
            }
            let type = st.st_mode & S_IFMT
            let name = String(decoding: UnsafeRawBufferPointer(start: namePtr, count: strlen(namePtr)), as: UTF8.self)
            let allocated = UInt64(max(st.st_blocks, 0)) &* 512
            let logical = UInt64(max(st.st_size, 0))
            let mtime = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9

            if excluded(st) { continue }
            if type == S_IFDIR {
                let deeper = frame.depth < groupDepth
                    || (frame.depth == groupDepth && expandedGroupKeys.contains(frame.key))
                let childKey = deeper ? (frame.key.isEmpty ? name : frame.key + "/" + name) : frame.key
                let key = groupKey(childKey)
                var t = groups[key, default: GroupTally()]
                if st.st_dev != rootDevice {
                    t.stats.skippedMountPoints += 1
                    reasons.insert("mount_boundary")
                    groups[key] = t
                    continue
                }
                if frame.depth + 1 >= depthLimit {
                    t.stats.skippedDepth += 1
                    reasons.insert("depth_limit")
                    groups[key] = t
                    continue
                }
                let fd = openat(dirFD, namePtr, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                if fd < 0 {
                    let e = errno
                    if e == ENOENT {
                        t.stats.vanishedEntries += 1
                        reasons.insert("vanished")
                    } else if e == ELOOP || e == ENOTDIR {
                        t.stats.replacedEntries += 1
                        reasons.insert("replaced")
                    } else {
                        t.stats.unreadableEntries += 1
                        reasons.insert(e == EACCES || e == EPERM ? "permission_denied" : "open_error")
                    }
                    groups[key] = t
                    continue
                }
                var opened = stat()
                guard fstat(fd, &opened) == 0, opened.st_dev == st.st_dev, opened.st_ino == st.st_ino,
                      let child = fdopendir(fd) else {
                    close(fd)
                    t.stats.replacedEntries += 1
                    reasons.insert("replaced")
                    groups[key] = t
                    continue
                }
                t.stats.directories += 1
                t.addAllocated(allocated)
                t.noteModification(mtime)
                groups[key] = t
                stack.append(Frame(dir: child, key: key, depth: frame.depth + 1))
                result.peakOpenDirectories = max(result.peakOpenDirectories, stack.count)
                continue
            }

            let key = groupKey(frame.depth == 0 && rootFilesAsGroups && groupDepth > 0 ? name : frame.key)
            var t = groups[key, default: GroupTally()]
            t.noteModification(mtime)
            switch type {
            case S_IFREG:
                if st.st_nlink > 1 {
                    let id = FileID(device: st.st_dev, inode: st.st_ino)
                    let seen: Bool
                    let full: Bool
                    if let identities {
                        (seen, full) = identities.recordHardLink(device: st.st_dev, inode: st.st_ino,
                                                                 capacity: budget.maxHardLinkIdentities)
                    } else {
                        seen = hardLinks.contains(id)
                        full = !seen && hardLinks.count >= budget.maxHardLinkIdentities
                        if !seen && !full { hardLinks.insert(id) }
                    }
                    if seen {
                        t.stats.duplicateHardLinks += 1
                        groups[key] = t
                        continue
                    }
                    if full { reasons.insert("hardlink_table_full") }
                    t.stats.hardLinkedFiles += 1
                    // Blocks shared with another link: private size is not attributable.
                    t.privateUnknownFiles += 1
                } else if budget.measurePrivateSize {
                    if let p = PrivateSize.read(directoryFD: dirFD, name: namePtr) {
                        t.addPrivate(p)
                    } else {
                        t.privateUnknownFiles += 1
                    }
                } else {
                    t.privateUnknownFiles += 1
                }
                t.stats.files += 1
                if allocated < logical { t.stats.sparseFiles += 1 }
                t.addLogical(logical)
                t.addAllocated(allocated)
                t.noteAge(modification: st.st_mtimespec.tv_sec > 0 ? mtime : nil, reference: ageReference,
                          logical: logical, allocated: allocated, thresholdDays: ageThresholdDays)
            case S_IFLNK:
                // Never followed. The link's own inode is counted; its target is not.
                t.stats.symlinks += 1
                t.addLogical(logical)
                t.addAllocated(allocated)
            default:
                t.stats.otherEntries += 1
                t.addAllocated(allocated)
            }
            groups[key] = t
        }

        var total = GroupTally()
        for t in groups.values { total.merge(t) }
        if total.overflow { reasons.insert("overflow") }
        result.groups = groups
        result.total = total
        result.hardLinkIdentitiesRetained = identities?.hardLinkCount ?? hardLinks.count
        result.incompleteReasons = reasons.sorted()
    }

    /// Rejects roots that are relative, contain `.`/`..` components or are not canonical.
    static func rootProblem(_ path: String) -> String? {
        guard path.hasPrefix("/"), path.count > 1 else { return "root_not_absolute" }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).dropFirst()
        if parts.contains(where: { $0 == "." || $0 == ".." || $0.isEmpty }) { return "root_not_canonical" }
        guard let resolved = realpath(path, nil) else { return errnoLabel(errno) }
        defer { free(resolved) }
        let canonical = String(cString: resolved)
        return canonical == path ? nil : "root_not_canonical"
    }

    static func errnoLabel(_ e: Int32) -> String {
        switch e {
        case ENOENT: "not_found"
        case EACCES, EPERM: "permission_denied"
        case ELOOP: "symlink_in_path"
        case ENOTDIR: "not_directory"
        default: "errno_\(e)"
        }
    }
}

/// Identity state shared by the roots of one multi-root request (M8-B, TD-M8A-01).
///
/// - `excluded`: `(st_dev, st_ino)` of the other roots of the request. A traversal that meets one of them
///   (a nested root) skips it, so its bytes are counted once, by its own root, with its own category.
/// - hard links: identities of hard-linked files already counted by any root of the request.
/// The context is used by one synchronous traversal at a time and is not thread-safe.
public final class ScanIdentityContext {
    private struct ID: Hashable {
        let device: Int32
        let inode: UInt64
    }

    private var excludedIDs: Set<ID>
    private var hardLinks = Set<ID>()
    /// Entries skipped because they are another root of the request.
    public private(set) var excludedEntries = 0
    /// True once the hard-link table reached its capacity (accounting is then uncertain).
    public private(set) var hardLinkTableFull = false

    public init(excluded: [(device: Int32, inode: UInt64)] = []) {
        excludedIDs = Set(excluded.map { ID(device: $0.device, inode: $0.inode) })
    }

    public var hardLinkCount: Int { hardLinks.count }

    /// Replaces the identities to skip (each root excludes every other root, never itself).
    public func setExcluded(_ ids: [(device: Int32, inode: UInt64)]) {
        excludedIDs = Set(ids.map { ID(device: $0.device, inode: $0.inode) })
    }

    func isExcluded(device: Int32, inode: UInt64) -> Bool { excludedIDs.contains(ID(device: device, inode: inode)) }

    func noteExcluded() { excludedEntries += 1 }

    /// Returns whether the identity was already counted and whether the table is full.
    public func recordHardLink(device: Int32, inode: UInt64, capacity: Int) -> (seen: Bool, full: Bool) {
        let id = ID(device: device, inode: inode)
        if hardLinks.contains(id) { return (true, false) }
        if hardLinks.count >= capacity {
            hardLinkTableFull = true
            return (false, true)
        }
        hardLinks.insert(id)
        return (false, false)
    }
}

/// APFS private size of one file via `getattrlistat(ATTR_CMNEXT_PRIVATESIZE)` (no symlink following).
/// Returns nil when the attribute is not returned (unsupported volume, error).
enum PrivateSize {
    static func read(directoryFD: Int32, name: UnsafePointer<CChar>) -> UInt64? {
        var list = attrlist()
        list.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        list.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS)
        list.forkattr = attrgroup_t(ATTR_CMNEXT_PRIVATESIZE)
        var buffer = (UInt64(0), UInt64(0), UInt64(0), UInt64(0), UInt64(0), UInt64(0), UInt64(0), UInt64(0))
        let options = UInt(FSOPT_ATTR_CMN_EXTENDED) | UInt(FSOPT_NOFOLLOW)
        let rc = withUnsafeMutableBytes(of: &buffer) { raw in
            getattrlistat(directoryFD, name, &list, raw.baseAddress, raw.count, options)
        }
        guard rc == 0 else { return nil }
        return withUnsafeBytes(of: &buffer) { raw -> UInt64? in
            let returned = raw.loadUnaligned(fromByteOffset: 4, as: attribute_set_t.self)
            guard returned.forkattr & attrgroup_t(ATTR_CMNEXT_PRIVATESIZE) != 0 else { return nil }
            let value = raw.loadUnaligned(fromByteOffset: 4 + MemoryLayout<attribute_set_t>.size, as: off_t.self)
            return value >= 0 ? UInt64(value) : nil
        }
    }
}
