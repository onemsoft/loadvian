import CoreServices
import CryptoKit
import Darwin
import Foundation

// M19: what lies in the folders the user added — projects and their dependency folders, large files, old packages, duplicates.
// Read only. Names, sizes and dates; contents only for duplicates, and only when the user asked for that run. Nothing here can
// delete, and no result is an approval (`docs/m19-all-in-one-plan.md` §6).

/// How sure Loadvian is about one finding. Nothing found here is a cleanup candidate of its own.
public enum DiscoveryClass: String, Sendable, Hashable, Codable, CaseIterable {
    /// Can be made again from what lies next to it, and nothing seems to use it.
    case regenerable
    case review
    case protected
    case unknown
}

/// Why a finding has its class. Stable codes; text lives in the presentation layers.
public enum DiscoveryReason: String, Sendable, Hashable, Codable, CaseIterable {
    case lockFile = "lock_file"
    case noLockFile = "no_lock_file"
    case notTracked = "not_tracked"
    case trackedByGit = "tracked_by_git"
    case gitUnknown = "git_unknown"
    case projectInactive = "project_inactive"
    case projectActive = "project_active"
    case activityUnknown = "activity_unknown"
    case oldPackage = "old_package"
    case archiveSymbols = "archive_symbols"
    /// Not changed for long, and the last opening that macOS recorded is as old.
    case dormant
    case recentlyUsed = "recently_used"
    case personalContent = "personal_content"
    case backup
    case credentials
    case sourceProject = "source_project"
    case workspaceGone = "workspace_gone"
    case volumeNotMounted = "volume_not_mounted"
    case sameContent = "same_content"
    case incomplete
}

public enum ProjectUseState: String, Sendable, Hashable, Codable { case active, inactive, unknown }

public struct DependencyFolder: Sendable, Hashable, Codable, Identifiable {
    public var id: String { path }
    public var path: String
    /// `node_modules`, `.next`, `vendor`, `.build`, `.venv`, `Pods`.
    public var name: String
    /// What the folder occupies, without hard links. Copies that share their blocks count fully.
    public var allocatedBytes: UInt64
    /// The part that no other file shares: what removing the folder frees at least, apart from snapshots.
    public var ownBytes: UInt64
    /// Files that share storage with another file, by hard link or as an APFS clone, as pnpm and uv make them.
    public var sharedFiles: Int
    public var files: Int
    public var complete: Bool
    public var assessment: DiscoveryClass
    public var reasons: [DiscoveryReason]

    public init(path: String, name: String, allocatedBytes: UInt64, ownBytes: UInt64, sharedFiles: Int, files: Int, complete: Bool, assessment: DiscoveryClass, reasons: [DiscoveryReason]) {
        self.path = path
        self.name = name
        self.allocatedBytes = allocatedBytes
        self.ownBytes = ownBytes
        self.sharedFiles = sharedFiles
        self.files = files
        self.complete = complete
        self.assessment = assessment
        self.reasons = reasons
    }
}

public struct ProjectFinding: Sendable, Hashable, Codable, Identifiable {
    public var id: String { path }
    public var path: String
    /// Marker files that made it a project, such as `package.json`.
    public var markers: [String]
    public var use: ProjectUseState
    /// Newest change of a file outside dependency folders.
    public var lastSourceChange: Date?
    /// Last commit, checkout or staging.
    public var lastGitActivity: Date?
    /// Newest installation or read of a file in the dependency folders: the project was run or built. macOS does not
    /// record every read, so an old date proves nothing.
    public var lastDependencyUse: Date?
    public var dependencies: [DependencyFolder]

    public var dependencyBytes: UInt64 { StorageInventoryBuilder.saturatingSum(dependencies.map(\.ownBytes)) }

    public init(path: String, markers: [String], use: ProjectUseState, lastSourceChange: Date? = nil, lastGitActivity: Date? = nil, lastDependencyUse: Date? = nil, dependencies: [DependencyFolder]) {
        self.path = path
        self.markers = markers
        self.use = use
        self.lastSourceChange = lastSourceChange
        self.lastGitActivity = lastGitActivity
        self.lastDependencyUse = lastDependencyUse
        self.dependencies = dependencies
    }
}

public struct FileFinding: Sendable, Hashable, Codable, Identifiable {
    public var id: String { path }
    public var path: String
    public var logicalBytes: UInt64
    public var allocatedBytes: UInt64
    public var modified: Date
    /// Newest known sign of use: opened by the user (Spotlight) or read. Nil when neither is known.
    public var lastUsed: Date?
    public var assessment: DiscoveryClass
    public var reasons: [DiscoveryReason]

    public init(path: String, logicalBytes: UInt64, allocatedBytes: UInt64, modified: Date, lastUsed: Date? = nil, assessment: DiscoveryClass, reasons: [DiscoveryReason]) {
        self.path = path
        self.logicalBytes = logicalBytes
        self.allocatedBytes = allocatedBytes
        self.modified = modified
        self.lastUsed = lastUsed
        self.assessment = assessment
        self.reasons = reasons
    }
}

public struct DuplicateGroup: Sendable, Hashable, Codable, Identifiable {
    public var id: String { paths.first ?? "" }
    public var fileBytes: UInt64
    public var paths: [String]
    /// If all but one were removed. Copies that already share their storage are not counted.
    public var reclaimableUpperBytes: UInt64

    public init(fileBytes: UInt64, paths: [String], reclaimableUpperBytes: UInt64) {
        self.fileBytes = fileBytes
        self.paths = paths
        self.reclaimableUpperBytes = reclaimableUpperBytes
    }
}

public struct OrphanedBuildData: Sendable, Hashable, Codable, Identifiable {
    public var id: String { directory }
    public var directory: String
    public var assessment: DiscoveryClass
    public var reasons: [DiscoveryReason]

    public init(directory: String, assessment: DiscoveryClass, reasons: [DiscoveryReason]) {
        self.directory = directory
        self.assessment = assessment
        self.reasons = reasons
    }
}

public struct DiscoveryReport: Sendable, Hashable, Codable {
    public var folders: [String]
    public var collectedAt: Date
    public var projects: [ProjectFinding] = []
    public var largeFiles: [FileFinding] = []
    public var duplicates: [DuplicateGroup] = []
    /// Files read completely for duplicates; nil: nobody asked.
    public var comparedFiles: Int?
    public var entries = 0
    /// Folders that could not be read or were left out by a limit.
    public var unreadable = 0
    public var stop: ScanStopReason?

    public init(folders: [String], collectedAt: Date) {
        self.folders = folders
        self.collectedAt = collectedAt
    }

    public var isComplete: Bool { stop == nil && unreadable == 0 }
    public var regenerableBytes: UInt64 {
        StorageInventoryBuilder.saturatingSum(projects.flatMap(\.dependencies).filter { $0.assessment == .regenerable }.map(\.ownBytes))
    }
}

public struct DiscoveryOptions: Sendable {
    public var maxEntries = 1_500_000
    public var maxSeconds: Double = 120
    public var largeFileBytes: UInt64 = 250_000_000
    public var maxProjectDepth = 6
    public var maxDepth = 32
    /// Compares contents. Only when the user asked for it in this run.
    public var findDuplicates = false
    public var duplicateMinimumBytes: UInt64 = 5_000_000
    /// Bytes read at most for all comparisons.
    public var maxReadBytes: UInt64 = 20_000_000_000

    public init() {}
}

/// A folder the user may add. The whole disk, the home folder itself, system places and hidden folders are not accepted.
public enum DiscoveryFolder {
    public enum Problem: String, Error, Sendable { case notAFolder = "not_a_folder", tooBroad = "too_broad", protected }

    public static func check(_ path: String, home: String) -> Result<String, Problem> {
        guard path.hasPrefix("/"), let r = realpath(path, nil) else { return .failure(.notAFolder) }
        let real = String(cString: r)
        free(r)
        var st = stat()
        guard lstat(real, &st) == 0, st.st_mode & S_IFMT == S_IFDIR else { return .failure(.notAFolder) }
        guard let h = realpath(home, nil) else { return .failure(.notAFolder) }
        let homeReal = String(cString: h)
        free(h)
        let parts = real.split(separator: "/").map(String.init)
        if real == homeReal || homeReal.hasPrefix(real == "/" ? "/" : real + "/") || parts.count < 2 || (parts.first == "Volumes" && parts.count < 3) {
            return .failure(.tooBroad)
        }
        if real.hasPrefix(homeReal + "/") {
            let first = real.dropFirst(homeReal.count + 1).split(separator: "/").first.map(String.init) ?? ""
            if first == "Library" || first.hasPrefix(".") { return .failure(.protected) }
        } else if ["System", "Library", "Applications", "usr", "bin", "sbin", "etc", "opt", "cores", "dev"].contains(parts[0])
                    || (parts[0] == "private" && ["etc", "var"].contains(parts[1]) && !real.hasPrefix("/private/var/folders/")) {
            return .failure(.protected)
        }
        return .success(real)
    }

    /// Without folders that lie inside another one of the list.
    public static func outermost(_ paths: [String]) -> [String] {
        let all = Set(paths).sorted()
        return all.filter { p in !all.contains { $0 != p && p.hasPrefix($0 + "/") } }
    }
}

public struct Discovery: Sendable {
    /// A project counts as unused after this many days without any sign of work.
    public static let inactiveDays = 30.0
    public static let dormantDays = 180.0
    public static let oldPackageDays = 90.0

    struct Kind: Sendable {
        let manifests: [String]
        let locks: [String]
        /// Must be inside the folder, so that a folder with an everyday name is not mistaken for it.
        let proof: [String]
    }

    static let kinds: [String: Kind] = [
        "node_modules": .init(manifests: ["package.json"], locks: ["package-lock.json", "yarn.lock", "pnpm-lock.yaml", "bun.lock", "bun.lockb"], proof: []),
        // A development server leaves the first file only in `dev`; such a folder is not recognized.
        ".next": .init(manifests: ["package.json"], locks: ["package-lock.json", "yarn.lock", "pnpm-lock.yaml", "bun.lock", "bun.lockb"], proof: ["build-manifest.json", "package.json"]),
        "vendor": .init(manifests: ["composer.json"], locks: ["composer.lock"], proof: ["autoload.php"]),
        ".build": .init(manifests: ["Package.swift"], locks: ["Package.resolved"], proof: []),
        ".venv": .init(manifests: ["pyproject.toml", "requirements.txt", "Pipfile"], locks: ["uv.lock", "poetry.lock", "Pipfile.lock", "requirements.txt"], proof: ["pyvenv.cfg"]),
        "venv": .init(manifests: ["pyproject.toml", "requirements.txt", "Pipfile"], locks: ["uv.lock", "poetry.lock", "Pipfile.lock", "requirements.txt"], proof: ["pyvenv.cfg"]),
        "Pods": .init(manifests: ["Podfile"], locks: ["Podfile.lock"], proof: ["Manifest.lock"]),
    ]
    static let markers: Set<String> = Set(kinds.values.flatMap(\.manifests)).union(["Cargo.toml", "go.mod", "Gemfile", "build.gradle", "build.gradle.kts", "artisan"])
    static let markerSuffixes = [".xcodeproj", ".xcworkspace"]

    static let packages: Set<String> = ["ipa", "dmg", "pkg", "xip", "aab", "apk"]
    static let personal: Set<String> = ["mov", "mp4", "m4v", "avi", "mkv", "mp3", "m4a", "wav", "aif", "aiff", "flac", "jpg", "jpeg", "png", "heic", "raw", "dng", "psd",
                                        "webm", "wmv", "flv", "mpg", "mpeg", "mts", "3gp", "ogg", "opus", "wma", "aac", "caf", "gif", "webp", "avif", "svg", "bmp", "cr2", "cr3", "nef", "arw", "orf", "rw2", "raf",
                                        "mbox", "eml", "emlx", "pst", "olm", "rtf", "odt", "ods", "odp", "txt", "md", "csv", "epub", "indd", "xd", "afphoto", "afdesign", "prproj", "aep", "band", "als",
                                        "tif", "tiff", "pdf", "doc", "docx", "pages", "key", "numbers", "xls", "xlsx", "ppt", "pptx", "sketch", "fig", "ai", "blend"]
    static let backups: Set<String> = ["bak", "backup", "sql", "dump", "sparsebundle", "sparseimage", "tar", "tgz", "gz", "bz2", "xz", "zst", "zip", "7z", "rar", "iso", "sqlite", "db"]
    static let secrets: Set<String> = ["pem", "p12", "pfx", "keychain", "keychain-db", "keystore", "jks", "mobileprovision", "p8", "kdbx", "kdb", "1pux", "opvault", "agilekeychain", "gpg", "pgp", "asc", "ovpn", "crt", "cer", "der", "env"]
    /// Folders the Finder shows as one item. They are not entered.
    static let bundles: Set<String> = ["app", "framework", "xcframework", "bundle", "photoslibrary", "musiclibrary", "tvlibrary", "imovielibrary", "fcpbundle", "logicx",
                                       "sparsebundle", "backupbundle", "xcarchive", "dsym", "xcresult", "utm", "pvm", "vmwarevm", "xcodeproj", "xcworkspace", "playground"]

    let options: DiscoveryOptions
    let now: Date
    let lastOpened: @Sendable (String) -> Date?
    let mayContinue: @Sendable () -> Bool
    let openUse: @Sendable ([String]) -> Set<String>?

    /// - Parameters:
    ///   - lastOpened: when the user last opened a file (Spotlight's date); nil when unknown.
    ///   - openUse: the folders of a list in which a program works or has a file open; nil when that is not known.
    ///   - mayContinue: false stops the run, such as for memory pressure. Asked now and then.
    public init(options: DiscoveryOptions = .init(), now: Date = Date(), lastOpened: @escaping @Sendable (String) -> Date? = Discovery.spotlightDate,
                mayContinue: @escaping @Sendable () -> Bool = { true }, openUse: @escaping @Sendable ([String]) -> Set<String>? = OpenHandleScanner.used) {
        self.openUse = openUse
        self.options = options
        self.now = now
        self.lastOpened = lastOpened
        self.mayContinue = mayContinue
    }

    @Sendable public static func spotlightDate(_ path: String) -> Date? {
        guard let item = MDItemCreate(nil, path as CFString) else { return nil }
        return MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
    }

    // MARK: Walk

    struct File {
        var path: String
        var st: stat
    }

    private struct State {
        var report: DiscoveryReport
        var files: [File] = []
        var large: [File] = []
        let deadline: UInt64
        var stopped: Bool { report.stop != nil }
    }

    /// Runs on the caller's thread and holds one folder open per level.
    public func run(_ folders: [String], home: String, isCancelled: @Sendable () -> Bool = { false }) -> DiscoveryReport {
        let roots = DiscoveryFolder.outermost(folders.compactMap { try? DiscoveryFolder.check($0, home: home).get() })
        var s = State(report: DiscoveryReport(folders: roots, collectedAt: now),
                      deadline: clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + UInt64(options.maxSeconds * 1e9))
        for root in roots {
            let fd = open(root, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
            guard fd >= 0 else {
                s.report.unreadable += 1
                continue
            }
            defer { close(fd) }
            var st = stat()
            guard fstat(fd, &st) == 0 else { continue }
            var newest = Date.distantPast
            directory(fd, root, device: st.st_dev, depth: 0, repository: repository(above: root), newest: &newest, &s, isCancelled)
        }
        checkOpenUse(&s.report.projects)
        s.report.projects.sort { ($0.dependencyBytes, $1.path) > ($1.dependencyBytes, $0.path) }
        s.report.largeFiles = s.large.map(assess).sorted { ($0.allocatedBytes, $1.path) > ($1.allocatedBytes, $0.path) }
        if options.findDuplicates, !s.stopped { duplicates(&s, isCancelled) }
        return s.report
    }

    /// Projects that would count as unused, looked up together because one pass over all processes takes about a second.
    private func checkOpenUse(_ projects: inout [ProjectFinding]) {
        let quiet = projects.indices.filter { projects[$0].use == .inactive && !projects[$0].dependencies.isEmpty }
        guard !quiet.isEmpty else { return }
        let used = openUse(quiet.map { projects[$0].path })
        for i in quiet where used?.contains(projects[i].path) != false {
            projects[i].use = used == nil ? .unknown : .active
            for d in projects[i].dependencies.indices {
                let f = projects[i].dependencies[d]
                let tracked: Bool? = f.reasons.contains(.trackedByGit) ? true : f.reasons.contains(.notTracked) ? false : nil
                (projects[i].dependencies[d].assessment, projects[i].dependencies[d].reasons) = Self.assess(
                    hasLock: f.reasons.contains(.lockFile), tracked: tracked, use: projects[i].use, complete: f.complete)
            }
        }
    }

    private func checkpoint(_ s: inout State, _ isCancelled: () -> Bool) -> Bool {
        if s.stopped { return false }
        s.report.entries += 1
        if s.report.entries > options.maxEntries { s.report.stop = .entryBudget }
        if s.report.entries % 512 == 0 {
            if isCancelled() { s.report.stop = .cancelled } else if clock_gettime_nsec_np(CLOCK_UPTIME_RAW) > s.deadline { s.report.stop = .durationBudget }
            else if s.report.entries % 8_192 == 0, !mayContinue() { s.report.stop = .pressureUnsafe }
        }
        return !s.stopped
    }

    /// `newest` collects the newest change of a file below, without dependency folders and generated data.
    private func directory(_ fd: Int32, _ path: String, device: dev_t, depth: Int, repository: String?, newest: inout Date, _ s: inout State, _ isCancelled: () -> Bool) {
        guard depth <= options.maxDepth, let names = BuildTreeInspector.names(fd) else {
            s.report.unreadable += 1
            return
        }
        let set = Set(names)
        let repository = set.contains(".git") ? path : repository
        let found = depth <= options.maxProjectDepth ? names.filter { n in Self.markers.contains(n) || Self.markerSuffixes.contains { n.hasSuffix($0) } }.sorted() : []
        var mine = Date.distantPast
        var dependencies: [(name: String, fd: Int32)] = []
        defer { for d in dependencies { close(d.fd) } }
        for name in names {
            guard checkpoint(&s, isCancelled) else { break }
            var st = stat()
            guard fstatat(fd, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else {
                s.report.unreadable += 1
                continue
            }
            // Another volume or a file that is only in the cloud: reading it would fetch it.
            guard st.st_dev == device, st.st_flags & UInt32(SF_DATALESS) == 0 else { continue }
            let full = path + "/" + name
            switch st.st_mode & S_IFMT {
            case S_IFDIR:
                let kind = Self.kinds[name].flatMap { k in k.manifests.contains(where: set.contains) ? k : nil }
                if kind == nil, name.hasPrefix(".") || Self.bundles.contains((name as NSString).pathExtension.lowercased()) { continue }
                let child = openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard child >= 0 else {
                    s.report.unreadable += 1
                    continue
                }
                if let kind, kind.proof.allSatisfy({ faccessat(child, $0, F_OK, AT_SYMLINK_NOFOLLOW) == 0 }) {
                    dependencies.append((name, child))
                    continue
                }
                defer { close(child) }
                // Not a project's folder of that name, but still nothing to look for files in.
                if name == "node_modules" { continue }
                directory(child, full, device: device, depth: depth + 1, repository: repository, newest: &mine, &s, isCancelled)
            case S_IFREG:
                if name != ".DS_Store" { mine = max(mine, Self.date(st.st_mtimespec)) }
                guard !name.hasPrefix(".") else { continue }
                let size = UInt64(max(st.st_size, 0))
                if size >= options.largeFileBytes { s.large.append(File(path: full, st: st)) }
                if options.findDuplicates, size >= options.duplicateMinimumBytes { s.files.append(File(path: full, st: st)) }
            default: continue
            }
        }
        newest = max(newest, mine)
        guard !found.isEmpty else { return }
        let git = repository.flatMap(Self.gitActivity)
        let use = Self.use([mine == .distantPast ? nil : mine, git], at: now)
        var p = ProjectFinding(path: path, markers: found, use: s.stopped ? .unknown : use, lastSourceChange: mine == .distantPast ? nil : mine,
                               lastGitActivity: git, dependencies: [])
        var measured: [(DependencyFolder, Bool?)] = []
        for d in dependencies {
            var used = Date.distantPast
            measured.append(measure(d.fd, d.name, path: path + "/" + d.name, repository: repository, device: device, used: &used, &s, isCancelled))
            if used > p.lastDependencyUse ?? .distantPast { p.lastDependencyUse = used }
        }
        // Edits are not the only use. A recent read or a running program shows the others; neither can prove that there is none.
        if p.use != .active, let u = p.lastDependencyUse, now.timeIntervalSince(u) < Self.inactiveDays * 86_400 { p.use = .active }
        for (var f, tracked) in measured {
            (f.assessment, f.reasons) = Self.assess(hasLock: Self.kinds[f.name]!.locks.contains(where: set.contains), tracked: tracked, use: p.use, complete: f.complete)
            p.dependencies.append(f)
        }
        s.report.projects.append(p)
    }

    /// At least two signs have to agree before a project counts as unused; one recent sign is enough for active.
    static func use(_ signs: [Date?], at now: Date) -> ProjectUseState {
        let known = signs.compactMap { $0 }
        if known.contains(where: { now.timeIntervalSince($0) < inactiveDays * 86_400 }) { return .active }
        return known.count >= 2 ? .inactive : .unknown
    }

    private func measure(_ fd: Int32, _ name: String, path: String, repository: String?, device: dev_t, used: inout Date,
                         _ s: inout State, _ isCancelled: () -> Bool) -> (DependencyFolder, tracked: Bool?) {
        var f = DependencyFolder(path: path, name: name, allocatedBytes: 0, ownBytes: 0, sharedFiles: 0, files: 0, complete: true, assessment: .unknown, reasons: [])
        size(fd, device: device, depth: 0, &f, used: &used, &s, isCancelled)
        // A repository of its own is not what a package tool leaves.
        let tracked = faccessat(fd, ".git", F_OK, AT_SYMLINK_NOFOLLOW) == 0 ? nil : repository.map { Self.isTracked(path, in: $0) } ?? .some(false)
        return (f, tracked)
    }

    static func assess(hasLock: Bool, tracked: Bool?, use: ProjectUseState, complete: Bool) -> (DiscoveryClass, [DiscoveryReason]) {
        var r: [DiscoveryReason] = [hasLock ? .lockFile : .noLockFile]
        r.append(tracked.map { $0 ? .trackedByGit : .notTracked } ?? .gitUnknown)
        r.append(use == .active ? .projectActive : use == .inactive ? .projectInactive : .activityUnknown)
        if !complete { r.append(.incomplete) }
        if tracked == true || use == .active { return (.protected, r) }
        if tracked == nil || use == .unknown || !complete { return (.unknown, r) }
        return (hasLock ? .regenerable : .review, r)
    }

    private func size(_ fd: Int32, device: dev_t, depth: Int, _ f: inout DependencyFolder, used: inout Date, _ s: inout State, _ isCancelled: () -> Bool) {
        guard depth <= 64, let names = BuildTreeInspector.names(fd) else {
            f.complete = false
            return
        }
        for name in names {
            guard checkpoint(&s, isCancelled) else {
                f.complete = false
                return
            }
            var st = stat()
            guard fstatat(fd, name, &st, AT_SYMLINK_NOFOLLOW) == 0, st.st_dev == device else {
                f.complete = false
                continue
            }
            if st.st_mode & S_IFMT == S_IFREG {
                f.files += 1
                // npm's own list is read by Loadvian and by every npm command; reading it is no use of the packages.
                used = max(used, Self.date(st.st_mtimespec), depth == 0 && name == NodeModules.installed ? .distantPast : Self.date(st.st_atimespec))
                let blocks = UInt64(max(st.st_blocks, 0)) * 512
                // Unknown counts as shared.
                let own = st.st_nlink > 1 ? 0 : blocks == 0 ? 0 : min(PrivateSize.read(directoryFD: fd, name: name) ?? 0, blocks)
                if st.st_nlink == 1 { f.allocatedBytes &+= blocks }
                f.ownBytes &+= own
                if st.st_nlink > 1 || own < blocks { f.sharedFiles += 1 }
            } else if st.st_mode & S_IFMT == S_IFDIR {
                let child = openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard child >= 0 else {
                    f.complete = false
                    continue
                }
                size(child, device: device, depth: depth + 1, &f, used: &used, &s, isCancelled)
                close(child)
            }
        }
    }

    // MARK: Git, from its own files. Git itself is never run: a repository's configuration can start programs.

    private func repository(above path: String) -> String? {
        var p = (path as NSString).deletingLastPathComponent
        while p.count > 1 {
            if access(p + "/.git", F_OK) == 0 { return p }
            p = (p as NSString).deletingLastPathComponent
        }
        return nil
    }

    static func gitActivity(_ repository: String) -> Date? {
        // `FETCH_HEAD` is left out: editors fetch on their own.
        ["HEAD", "index", "logs/HEAD"].compactMap { n -> Date? in
            var st = stat()
            return lstat(repository + "/.git/" + n, &st) == 0 ? date(st.st_mtimespec) : nil
        }.max()
    }

    /// Whether git tracks `path`, something below it, or a folder around it as one entry. Nil: cannot be told.
    static func isTracked(_ path: String, in repository: String) -> Bool? {
        tracking(path, in: repository)?.tracked
    }

    /// The same with the checksum of the index that was read. A missing index is no answer: a repository that has files and lost
    /// its index looks like a new one (D-436). A `.git` file points to another place.
    static func tracking(_ path: String, in repository: String) -> (tracked: Bool, checksum: String)? {
        guard path.hasPrefix(repository + "/"), let data = PrivateFile.read(URL(fileURLWithPath: repository + "/.git/index"), maxBytes: 64 * 1_048_576) else { return nil }
        // A split index keeps most paths in another file; a lock file says that git is writing a new index now.
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: repository + "/.git"),
              !names.contains(where: { $0.hasPrefix("sharedindex.") || $0 == "index.lock" }) else { return nil }
        let index = [UInt8](data)
        guard let sum = GitIndex.checksum(index), let tracked = GitIndex.tracks(String(path.dropFirst(repository.count + 1)), index: index) else { return nil }
        return (tracked, sum)
    }

    // MARK: Files

    private func assess(_ f: File) -> FileFinding {
        let modified = Self.date(f.st.st_mtimespec)
        let read = Self.date(f.st.st_atimespec)
        let opened = lastOpened(f.path)
        // A read date that equals the change date was never updated: it says nothing. macOS leaves out many of them, so a recent
        // one shows use and an old one does not show its absence.
        let used = [opened, read > modified ? read : nil].compactMap { $0 }.max()
        let ext = (f.path as NSString).pathExtension.lowercased()
        let (c, r) = Self.assess(extension: ext, modified: modified, opened: opened, used: used, at: now)
        return FileFinding(path: f.path, logicalBytes: UInt64(max(f.st.st_size, 0)), allocatedBytes: UInt64(max(f.st.st_blocks, 0)) * 512, modified: modified,
                           lastUsed: used, assessment: c, reasons: r)
    }

    static func assess(extension ext: String, modified: Date, opened: Date?, used: Date?, at now: Date) -> (DiscoveryClass, [DiscoveryReason]) {
        if secrets.contains(ext) { return (.protected, [.credentials]) }
        if personal.contains(ext) { return (.protected, [.personalContent]) }
        if backups.contains(ext) { return (.protected, [.backup]) }
        func age(_ d: Date) -> Double { now.timeIntervalSince(d) / 86_400 }
        let last = max(modified, used ?? .distantPast)
        if age(last) < inactiveDays { return (.unknown, [.recentlyUsed]) }
        if packages.contains(ext), age(modified) >= oldPackageDays { return (.review, [.oldPackage]) }
        if opened != nil, age(last) >= dormantDays { return (.review, [.dormant]) }
        return (.unknown, [.activityUnknown])
    }

    // MARK: Duplicates: size, then shared storage, then both ends, then everything

    private func duplicates(_ s: inout State, _ isCancelled: () -> Bool) {
        var budget = options.maxReadBytes
        var compared = 0
        var seen = Set<FileIdentity>()
        // A second name of the same file (hard link) is no copy.
        let files = s.files.filter { seen.insert(StagingArea.identity($0.st)).inserted }
        let bySize = Dictionary(grouping: files) { $0.st.st_size }.filter { $0.value.count > 1 }.sorted { $0.key > $1.key }
        for (size, same) in bySize {
            var ends: [String: [File]] = [:]
            for f in same {
                if isCancelled() { s.report.stop = .cancelled }
                if s.stopped { break }
                if let h = Self.hash(f, ends: true, isCancelled) { ends[h, default: []].append(f) }
            }
            for group in ends.values where group.count > 1 {
                var full: [String: [File]] = [:]
                for f in group {
                    guard !s.stopped else { break }
                    guard budget >= UInt64(size) else {
                        s.report.stop = .entryBudget
                        break
                    }
                    if !mayContinue() { s.report.stop = .pressureUnsafe }
                    budget -= UInt64(size)
                    if let h = Self.hash(f, ends: false, isCancelled) {
                        compared += 1
                        full[h, default: []].append(f)
                    }
                }
                for g in full.values where g.count > 1 {
                    // Clones share their blocks: only separate copies take space of their own. An unknown clone counts as shared.
                    let storages = Set(g.map { [UInt64(UInt32(bitPattern: $0.st.st_dev)), Self.cloneID($0.path) ?? 0] }).count
                    let one = UInt64(max(g.map(\.st.st_blocks).min() ?? 0, 0)) * 512
                    s.report.duplicates.append(DuplicateGroup(fileBytes: UInt64(size), paths: g.map(\.path).sorted(), reclaimableUpperBytes: one * UInt64(storages - 1)))
                }
            }
            if s.stopped { break }
        }
        s.report.comparedFiles = compared
        s.report.duplicates.sort { ($0.reclaimableUpperBytes, $1.id) > ($1.reclaimableUpperBytes, $0.id) }
    }

    /// Nil when the file changed since the walk or cannot be read.
    static func hash(_ f: File, ends: Bool, _ isCancelled: () -> Bool) -> String? {
        let fd = open(f.path, O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        func unchanged() -> Bool {
            var st = stat()
            return fstat(fd, &st) == 0 && st.st_ino == f.st.st_ino && st.st_dev == f.st.st_dev && st.st_size == f.st.st_size
                && st.st_mtimespec.tv_sec == f.st.st_mtimespec.tv_sec && st.st_mtimespec.tv_nsec == f.st.st_mtimespec.tv_nsec
        }
        guard unchanged() else { return nil }
        // Do not push other data out of the file cache.
        _ = fcntl(fd, F_NOCACHE, 1)
        var hash = SHA256()
        var buffer = [UInt8](repeating: 0, count: ends ? 65_536 : 1_048_576)
        var offset: off_t = 0
        while offset < f.st.st_size {
            if isCancelled() { return nil }
            let n = pread(fd, &buffer, buffer.count, offset)
            guard n > 0 else { return nil }
            buffer.withUnsafeBytes { hash.update(bufferPointer: UnsafeRawBufferPointer(rebasing: $0[0..<n])) }
            offset += off_t(n)
            if ends, offset < f.st.st_size - off_t(buffer.count) { offset = f.st.st_size - off_t(buffer.count) }
        }
        guard unchanged() else { return nil }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func cloneID(_ path: String) -> UInt64? {
        var list = attrlist()
        list.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        list.forkattr = attrgroup_t(ATTR_CMNEXT_CLONEID)
        var out = [UInt8](repeating: 0, count: 12)
        guard getattrlist(path, &list, &out, out.count, UInt32(FSOPT_NOFOLLOW | FSOPT_ATTR_CMN_EXTENDED)) == 0 else { return nil }
        return out.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt64.self) }
    }

    static func date(_ t: timespec) -> Date { Date(timeIntervalSince1970: Double(t.tv_sec) + Double(t.tv_nsec) / 1e9) }

    // MARK: DerivedData of projects that are gone

    public static func orphans(resolver: StorageRootResolver) -> [OrphanedBuildData] {
        guard case .success(let names) = resolver.childNames(of: .derivedData) else { return [] }
        let root = resolver.path(for: .derivedData)
        return names.filter { DerivedDataLayout.projectDirectory($0) != nil }.sorted().prefix(2_000).compactMap { d in
            guard let path = DerivedDataAttributor.readFacts(rootPath: root, directoryName: d)?.workspacePath, path.hasPrefix("/") else { return nil }
            var st = stat()
            if lstat(path, &st) == 0 { return nil }
            guard errno == ENOENT || errno == ENOTDIR else { return OrphanedBuildData(directory: d, assessment: .unknown, reasons: [.activityUnknown]) }
            let parts = path.split(separator: "/")
            if parts.first == "Volumes", parts.count > 1, access("/Volumes/" + parts[1], F_OK) != 0 {
                return OrphanedBuildData(directory: d, assessment: .unknown, reasons: [.volumeNotMounted])
            }
            return OrphanedBuildData(directory: d, assessment: .review, reasons: [.workspaceGone])
        }
    }
}

// MARK: - Growth

/// Totals of earlier scans, so that the user sees what grows. Categories and numbers only: no names, no paths.
public struct StorageGrowth: Sendable, Hashable, Codable {
    public struct Point: Sendable, Hashable, Codable {
        public var at: Date
        /// Allocated bytes of completely measured areas, by a stable key.
        public var bytes: [String: UInt64]
        public init(at: Date, bytes: [String: UInt64]) {
            self.at = at
            self.bytes = bytes
        }
    }

    public struct Change: Sendable, Hashable, Identifiable {
        public var id: String { key }
        public var key: String
        public var since: Date
        public var before: UInt64
        public var after: UInt64
        public var delta: Int64 { Int64(clamping: after) - Int64(clamping: before) }
    }

    public static let maxPoints = 60
    public var points: [Point] = []
    public init(points: [Point] = []) { self.points = points }

    /// One point a day: a later scan of the same day replaces the earlier one.
    public mutating func add(_ p: Point, calendar: Calendar = .current) {
        points.removeAll { $0.at >= p.at || calendar.isDate($0.at, inSameDayAs: p.at) }
        points.append(p)
        points.removeFirst(max(points.count - Self.maxPoints, 0))
    }

    /// The newest value of each area against its oldest one in the window. An area measured once shows no change.
    public func changes(days: Double = 30) -> [Change] {
        guard let last = points.last else { return [] }
        let window = points.dropLast().filter { last.at.timeIntervalSince($0.at) <= days * 86_400 }
        return last.bytes.compactMap { key, after in
            guard let first = window.first(where: { $0.bytes[key] != nil }) else { return nil }
            return Change(key: key, since: first.at, before: first.bytes[key]!, after: after)
        }.sorted { (abs($0.delta), $1.key) > (abs($1.delta), $0.key) }
    }

    public static func load(_ url: URL?) -> StorageGrowth {
        guard let url, let data = PrivateFile.read(url, maxBytes: 1_048_576), let g = try? JSONDecoder().decode(StorageGrowth.self, from: data) else { return .init() }
        return g
    }

    @discardableResult
    public func save(to url: URL?) -> Bool {
        guard let url, let data = try? JSONEncoder().encode(self) else { return false }
        return (try? PrivateFile.write(data, to: url)) != nil
    }
}
