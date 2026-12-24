import CryptoKit
import Darwin
import Foundation

// M10 (D-241–D-244): what Loadvian knows about the one category it can really remove, the build output of one Xcode
// project (`DerivedData/<Name>-<hash>/Build`). Everything in this file only reads; the remover is in
// `BuildProductsRemover.swift` and is compiled into development builds only.

/// The Xcode that will rebuild the output. Regenerability and the build database lock were physically verified per build;
/// an unknown build refuses, and an approval never carries over to another one.
public struct BuildToolchain: Sendable, Hashable, Codable {
    public var version: String
    public var build: String

    public init(version: String, build: String) {
        self.version = version
        self.build = build
    }

    public var label: String { "Xcode \(version) (\(build))" }

    /// Evidence: `docs/phases/m10-closure-report.md`.
    public static let verified: Set<BuildToolchain> = [BuildToolchain(version: "27.3", build: "27C47")]
    public var isVerified: Bool { Self.verified.contains(self) }
}

public enum BuildProductsLayout {
    public static let directoryName = "Build"
    /// The only directories `Build` may contain. Anything else (for example `ProfileData`) refuses the whole folder.
    public static let allowed: Set<String> = ["Products", "Intermediates.noindex"]
    public static let ignorableFiles: Set<String> = [".DS_Store"]
    public static let databasePath = "Intermediates.noindex/XCBuildData/build.db"

    /// Things that are never build output, wherever they are found inside the folder: sources, archives, test results,
    /// credentials. One of them refuses the whole folder.
    public static func isProtected(_ name: String) -> Bool {
        let n = name.lowercased()
        if [".git", ".hg", ".svn", ".ssh", "id_rsa", "id_ed25519", "id_ecdsa"].contains(n) { return true }
        if n == ".env" || n.hasPrefix(".env.") { return true }
        return [".xcodeproj", ".xcworkspace", ".xcarchive", ".xcresult", ".p12", ".p8", ".jks", ".keystore", ".keychain-db"]
            .contains(where: n.hasSuffix)
    }

    /// Debug symbols that may belong to a version somebody uses (D-298). A new build gets a new identifier, so nothing makes
    /// them again. Only symbols in the folder of a simulator build are replaceable: such a build cannot be distributed.
    /// Everything else counts as distributed: device and Mac builds, what an archive left behind, and unknown places.
    public static func isDistributionSymbols(_ relativePath: String) -> Bool {
        let parts = relativePath.lowercased().split(separator: "/")
        guard let name = parts.last, [".dsym", ".dsym.zip", ".bcsymbolmap", ".symbols"].contains(where: name.hasSuffix) else { return false }
        let folders = parts.dropLast()
        let simulator = ["-iphonesimulator", "-appletvsimulator", "-watchsimulator", "-xrsimulator"]
        return folders.contains("archiveintermediates") || !folders.contains { f in simulator.contains(where: f.hasSuffix) }
    }
}

/// Exactly what a folder contained when it was reviewed. `digest` covers every entry's relative path, type, inode, size,
/// modification and change time, mode and link count, so any change after the review is a different summary and needs a new
/// approval.
public struct BuildTreeSummary: Sendable, Hashable, Codable {
    public var files = 0
    public var directories = 0
    public var symbolicLinks = 0
    /// Files with more than one hard link: removing this name does not free their blocks. Not in `allocatedBytes`.
    public var hardLinkedFiles = 0
    public var logicalBytes: UInt64 = 0
    public var allocatedBytes: UInt64 = 0
    public var digest = ""
    /// Rest of an interrupted removal only: entries that were not approved, or changed since. They stay.
    public var kept: Int?

    public init() {}
    public var entries: Int { files + directories + symbolicLinks }
}

/// One entry of an inspected folder. A list of entries whose summary has the approved digest is the approved input set; the
/// remover deletes from that list only (M10-R1, D-248).
struct BuildTreeEntry: Sendable {
    let name: String
    let type: mode_t
    let mode: mode_t
    let device: dev_t
    let inode: UInt64
    let size: off_t
    let modified: timespec
    let changed: timespec
    let links: nlink_t
    var children: [BuildTreeEntry] = []
    /// A folder with something in it that is not approved: it stays, only its approved entries are deleted.
    var staysInPlace = false

    init(_ name: String, _ st: stat) {
        self.name = name
        type = st.st_mode & S_IFMT
        mode = st.st_mode
        device = st.st_dev
        inode = UInt64(st.st_ino)
        size = st.st_size
        modified = st.st_mtimespec
        changed = st.st_ctimespec
        links = st.st_nlink
    }

    /// - Parameters:
    ///   - removedLinks: names of the same file that Loadvian already removed.
    ///   - moved: Loadvian renamed it, which sets a new change time.
    func matches(_ st: stat, removedLinks: Int = 0, moved: Bool = false) -> Bool {
        guard st.st_dev == device, UInt64(st.st_ino) == inode, st.st_mode == mode else { return false }
        // The times and the size of a folder change while it is emptied.
        if type == S_IFDIR { return true }
        guard st.st_size == size, st.st_mtimespec.tv_sec == modified.tv_sec, st.st_mtimespec.tv_nsec == modified.tv_nsec,
              Int(st.st_nlink) + removedLinks == Int(links) else { return false }
        return moved || removedLinks > 0 || (st.st_ctimespec.tv_sec == changed.tv_sec && st.st_ctimespec.tv_nsec == changed.tv_nsec)
    }
}

public enum BuildTreeInspector {
    /// Loadvian's own folder for single entries on their way out; an interruption can leave one.
    static let capturePrefix = ".loadvian-captured-"
    public static let maxEntries = 1_000_000
    public static let maxDepth = 64

    /// Walks an open directory without following links. The descriptor stays open and is owned by the caller.
    public static func inspect(_ fd: Int32, maxEntries: Int = maxEntries, checkLayout: Bool = true,
                               isCancelled: () -> Bool = { false }) -> Result<BuildTreeSummary, CleanupPathProblem> {
        entries(fd, maxEntries: maxEntries, checkLayout: checkLayout, isCancelled: isCancelled).map(\.summary)
    }

    /// The summary together with the entries it was made of.
    /// - Parameters:
    ///   - approved: only entries of this list are returned; everything else is counted as kept and not looked into.
    ///   - record: also return the bytes of a `BuildManifest`.
    static func entries(_ fd: Int32, maxEntries: Int = maxEntries, checkLayout: Bool = true, approved: BuildManifest? = nil, record: Bool = false,
                        isCancelled: () -> Bool = { false }) -> Result<Listing, CleanupPathProblem> {
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { return .failure(.unreadable) }
        var walk = Walk(device: st.st_dev, maxEntries: maxEntries, approved: approved, manifest: record ? Data() : nil)
        if approved != nil { walk.summary.kept = 0 }
        var found: [BuildTreeEntry] = []
        if let problem = walk.directory(fd, path: "", depth: 0, checkLayout: checkLayout, into: &found, isCancelled: isCancelled) { return .failure(problem) }
        walk.summary.digest = walk.hash.finalize().map { String(format: "%02x", $0) }.joined()
        return .success(Listing(summary: walk.summary, entries: found, manifest: walk.manifest))
    }

    struct Listing {
        var summary: BuildTreeSummary
        var entries: [BuildTreeEntry]
        var manifest: Data?
    }

    /// Names in a directory (without `.` and `..`), sorted; nil when it cannot be read completely.
    static func names(_ fd: Int32) -> [String]? {
        let copy = openat(fd, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard copy >= 0 else { return nil }
        guard let dir = fdopendir(copy) else {
            close(copy)
            return nil
        }
        defer { closedir(dir) }
        var out: [String] = []
        while true {
            errno = 0
            guard let e = readdir(dir) else { return errno == 0 ? out.sorted() : nil }
            let name = withUnsafePointer(to: &e.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(e.pointee.d_namlen) + 1) { String(validatingCString: $0) }
            }
            // A name that is not valid UTF-8 could not be addressed again exactly.
            guard let name else { return nil }
            if name != ".", name != ".." { out.append(name) }
        }
    }

    private struct Walk {
        let device: dev_t
        let maxEntries: Int
        let approved: BuildManifest?
        var manifest: Data?
        var summary = BuildTreeSummary()
        var hash = SHA256()

        @discardableResult
        private mutating func add(_ line: Data) -> Bool {
            hash.update(data: line)
            guard manifest != nil else { return true }
            manifest?.append(line)
            return (manifest?.count ?? 0) <= BuildManifest.maxBytes
        }

        /// Loadvian's own folder for single entries, when it holds nothing but the one approved entry that was on its way out.
        private mutating func captureFolder(_ fd: Int32, _ name: String, _ st: stat, _ approved: BuildManifest) -> BuildTreeEntry? {
            guard name.hasPrefix(BuildTreeInspector.capturePrefix), st.st_mode & S_IFMT == S_IFDIR else { return nil }
            let child = openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard child >= 0 else { return nil }
            defer { close(child) }
            var folder = stat()
            guard fstat(child, &folder) == 0, folder.st_ino == st.st_ino, folder.st_dev == st.st_dev,
                  let names = BuildTreeInspector.names(child), names.count <= 1 else { return nil }
            var own = BuildTreeEntry(name, st)
            if let taken = names.first {
                var s = stat()
                guard fstatat(child, taken, &s, AT_SYMLINK_NOFOLLOW) == 0, s.st_dev == device, approved.containsCaptured(s, folder: folder) else { return nil }
                own.children = [BuildTreeEntry(taken, s)]
                if s.st_mode & S_IFMT == S_IFLNK { summary.symbolicLinks += 1 } else { count(s) }
            }
            summary.directories += 1
            return own
        }

        private mutating func count(_ st: stat) {
            summary.files += 1
            if st.st_nlink > 1 {
                summary.hardLinkedFiles += 1
            } else {
                summary.logicalBytes &+= UInt64(max(st.st_size, 0))
                summary.allocatedBytes &+= UInt64(max(st.st_blocks, 0)) * 512
            }
        }

        mutating func directory(_ fd: Int32, path: String, depth: Int, checkLayout: Bool, into entries: inout [BuildTreeEntry],
                                isCancelled: () -> Bool) -> CleanupPathProblem? {
            guard depth <= BuildTreeInspector.maxDepth else { return .tooLarge }
            guard let names = BuildTreeInspector.names(fd) else { return .unreadable }
            for name in names {
                if isCancelled() { return .cancelled }
                var st = stat()
                guard fstatat(fd, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else { return .unreadable }
                let relative = path.isEmpty ? name : path + "/" + name
                if let approved, !(st.st_dev == device && approved.contains(relative, st)) {
                    if depth == 0, st.st_dev == device, let own = captureFolder(fd, name, st, approved) {
                        add(BuildManifest.line(relative, st))
                        for e in own.children { add(Data("\(relative)/\(e.name)\0\(e.inode)\n".utf8)) }
                        entries.append(own)
                    } else {
                        summary.kept = (summary.kept ?? 0) + 1
                    }
                    continue
                }
                guard st.st_dev == device else { return .differentVolume }
                if BuildProductsLayout.isProtected(name) { return .protectedContent }
                if BuildProductsLayout.isDistributionSymbols(relative) { return .distributionSymbols }
                let type = st.st_mode & S_IFMT
                if checkLayout, depth == 0 {
                    let known = type == S_IFDIR ? BuildProductsLayout.allowed.contains(name)
                        : type == S_IFREG && BuildProductsLayout.ignorableFiles.contains(name)
                    guard known else { return .unexpectedContent }
                }
                var entry = BuildTreeEntry(name, st)
                guard add(BuildManifest.line(relative, st)) else { return .tooLarge }
                switch type {
                case S_IFDIR:
                    summary.directories += 1
                    let child = openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                    guard child >= 0 else { return .unreadable }
                    defer { close(child) }
                    var now = stat()
                    guard fstat(child, &now) == 0, now.st_ino == st.st_ino, now.st_dev == st.st_dev else { return .unreadable }
                    let before = summary.kept
                    if let p = directory(child, path: relative, depth: depth + 1, checkLayout: false, into: &entry.children, isCancelled: isCancelled) { return p }
                    if summary.kept != before {
                        entry.staysInPlace = true
                        summary.directories -= 1
                    }
                case S_IFREG:
                    count(st)
                case S_IFLNK:
                    summary.symbolicLinks += 1
                default:
                    // Sockets, devices, pipes: not build output.
                    return .unexpectedContent
                }
                if summary.entries > maxEntries { return .tooLarge }
                entries.append(entry)
            }
            return nil
        }
    }
}

/// Observes one project's build output for review and right before the removal.
public enum BuildProductsGuard {
    public static func observe(_ directory: String, resolver: StorageRootResolver, toolchain: BuildToolchain?,
                               isCancelled: () -> Bool = { false }) -> Result<CleanupIdentity, CleanupPathProblem> {
        let project: FileIdentity
        let root: FileIdentity
        switch DerivedDataPathGuard.observe(directory, resolver: resolver) {
        case .success(.directory(_, let p, let r)): (project, root) = (p, r)
        case .success: return .failure(.notDirectory)
        case .failure(let e): return .failure(e)
        }
        guard let toolchain, toolchain.isVerified else { return .failure(.toolchainUnverified) }
        guard case .success(let rootPath) = resolver.resolve(.derivedData) else { return .failure(.rootUnavailable) }
        let path = rootPath + "/" + directory + "/" + BuildProductsLayout.directoryName
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else {
            return .failure(errno == ENOENT ? .missing : errno == ELOOP ? .symbolicLink : errno == ENOTDIR ? .notDirectory : .unreadable)
        }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0 else { return .failure(.unreadable) }
        let build = FileIdentity(device: UInt64(bitPattern: Int64(st.st_dev)), inode: UInt64(st.st_ino))
        guard build.device == root.device else { return .failure(.differentVolume) }
        guard st.st_uid == getuid() else { return .failure(.notOwned) }
        guard hasLockableDatabase(fd) else { return .failure(.interlockUnavailable) }
        return BuildTreeInspector.inspect(fd, isCancelled: isCancelled).map {
            .buildProducts(canonicalPath: path, project: project, build: build, root: root, content: $0, toolchain: toolchain)
        }
    }

    /// The build system's database exists in the format whose locks were verified. Never call while holding the lock:
    /// closing any descriptor of a file drops the process's POSIX locks on it.
    static func hasLockableDatabase(_ buildFD: Int32) -> Bool {
        let fd = openat(buildFD, BuildProductsLayout.databasePath, O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        return isRollbackJournalDatabase(fd)
    }

    /// A regular, single-link SQLite file in rollback-journal mode (header bytes 18 and 19 are 1). WAL uses other locks.
    static func isRollbackJournalDatabase(_ fd: Int32) -> Bool {
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_nlink == 1, st.st_uid == getuid() else { return false }
        var header = [UInt8](repeating: 0, count: 100)
        guard pread(fd, &header, header.count, 0) == header.count else { return false }
        return Array(header[0..<16]) == Array("SQLite format 3\0".utf8) && header[18] == 1 && header[19] == 1
    }
}

/// Whether any process of this user uses something below a folder.
public enum OpenUse: Sendable, Hashable {
    case none
    case inUse
    /// A process could not be read: treated as in use.
    case unknown
}

/// Open files, working directories, executables and mapped files of this user's processes, compared with one path prefix.
/// Paths are compared and dropped; nothing is stored or shown. Processes of other users cannot be read without elevated
/// rights and are not covered (`docs/storage-safety.md`).
public enum OpenHandleScanner {
    public static func scan(under prefix: String) -> OpenUse {
        let needle = Array(prefix.utf8)
        return scan { below($0, needle) }
    }

    /// Which of the folders are in use, in one pass over the processes; nil when a process could not be read.
    public static func used(_ folders: [String]) -> Set<String>? {
        let needles = folders.map { ($0, Array($0.utf8)) }
        var out: Set<String> = []
        let r = scan { path in
            for (f, n) in needles where below(path, n) { out.insert(f) }
            return false
        }
        return r == .unknown ? nil : out
    }

    /// - Parameter match: gets each path as a C string; true ends the pass.
    private static func scan(_ match: (UnsafeRawBufferPointer) -> Bool) -> OpenUse {
        var pids = [pid_t](repeating: 0, count: 16_384)
        let bytes = proc_listpids(UInt32(PROC_UID_ONLY), getuid(), &pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        guard bytes > 0, Int(bytes) < pids.count * MemoryLayout<pid_t>.stride else { return .unknown }
        var unknown = false
        for pid in pids.prefix(Int(bytes) / MemoryLayout<pid_t>.stride) where pid > 0 && pid != getpid() {
            switch use(pid, match) {
            case .inUse: return .inUse
            case .unknown: unknown = true
            case .none: break
            }
        }
        return unknown ? .unknown : .none
    }

    private static func below(_ raw: UnsafeRawBufferPointer, _ needle: [UInt8]) -> Bool {
        guard raw.count > needle.count, raw.prefix(needle.count).elementsEqual(needle) else { return false }
        return raw[needle.count] == 0 || raw[needle.count] == UInt8(ascii: "/")
    }

    private static func use(_ pid: pid_t, _ match: (UnsafeRawBufferPointer) -> Bool) -> OpenUse {
        func below<T>(_ path: inout T) -> Bool { withUnsafeBytes(of: &path, match) }
        /// A process that ended meanwhile (or a zombie) uses nothing.
        func failed() -> OpenUse { errno == ESRCH ? .none : .unknown }
        var cwd = proc_vnodepathinfo()
        errno = 0
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &cwd, Int32(MemoryLayout<proc_vnodepathinfo>.size)) > 0 else { return failed() }
        if below(&cwd.pvi_cdir.vip_path) || below(&cwd.pvi_rdir.vip_path) { return .inUse }

        let stride = MemoryLayout<proc_fdinfo>.stride
        var fds: [proc_fdinfo] = []
        var got = 0
        repeat {
            errno = 0
            let size = Int(proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0))
            guard size > 0 else { return failed() }
            fds = [proc_fdinfo](repeating: proc_fdinfo(), count: max(size / stride, fds.count) + 64)
            errno = 0
            got = Int(proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(fds.count * stride)))
            guard got > 0 || errno == 0 else { return failed() }
        } while got >= fds.count * stride
        for f in fds.prefix(got / stride) where f.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) {
            var info = vnode_fdinfowithpath()
            // A descriptor closed since the listing is not in use any more.
            guard proc_pidfdinfo(pid, f.proc_fd, PROC_PIDFDVNODEPATHINFO, &info, Int32(MemoryLayout<vnode_fdinfowithpath>.size)) > 0 else { continue }
            if below(&info.pvip.vip_path) { return .inUse }
        }
        return mapped(pid, flavor: regionFlavor, match) ? .inUse : .none
    }

    // MARK: Mapped files, which include the executable and every loaded library that is not in the shared cache

    /// `PROC_PIDREGIONPATHINFO2`: like `PROC_PIDREGIONPATHINFO`, but the kernel skips regions without a file, which are about 99 of
    /// 100 (D-411). It is in Apple's published kernel source, not in the SDK, so it is used only while it proves itself.
    static let fileRegions: Int32 = 22

    /// Checked once per run of the program: on Loadvian itself both flavors must name the same files. Otherwise, such as on a
    /// system without the faster one, every region is read as before. The answer never becomes less complete to be faster.
    static let regionFlavor: Int32 = {
        // Another thread may map a file in between: a second look settles that, and doubt means the slow way.
        for _ in 0..<2 {
            let slow = mappedFiles(getpid(), flavor: PROC_PIDREGIONPATHINFO)
            if !slow.isEmpty, mappedFiles(getpid(), flavor: fileRegions).isSuperset(of: slow) { return fileRegions }
        }
        return PROC_PIDREGIONPATHINFO
    }()

    static func mappedFiles(_ pid: pid_t, flavor: Int32) -> Set<String> {
        var out: Set<String> = []
        _ = mapped(pid, flavor: flavor) { raw in
            out.insert(String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self))
            return false
        }
        return out
    }

    private static func mapped(_ pid: pid_t, flavor: Int32, _ match: (UnsafeRawBufferPointer) -> Bool) -> Bool {
        var address: UInt64 = 0
        while true {
            var region = proc_regionwithpathinfo()
            guard proc_pidinfo(pid, flavor, address, &region, Int32(MemoryLayout<proc_regionwithpathinfo>.size)) > 0 else { return false }
            if region.prp_vip.vip_vi.vi_stat.vst_ino != 0, withUnsafeBytes(of: &region.prp_vip.vip_path, match) { return true }
            let next = region.prp_prinfo.pri_address &+ region.prp_prinfo.pri_size
            guard next > address else { return false }
            address = next
        }
    }
}
