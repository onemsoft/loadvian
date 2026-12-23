import Darwin
import Foundation

// M10 (D-241–D-245): permanent removal of one project's build output. The result types are plain data and exist in every
// build; the remover itself is compiled into development builds only.

public enum BuildRemovalResult: Sendable, Hashable {
    /// Nothing was changed (stable code).
    case refused(String)
    /// The folder was moved aside and put back exactly where it was (stable code).
    case restored(String)
    /// The folder could not be put back, because something else has its name now. Nothing was deleted.
    case preserved(String, location: String)
    case removed(CleanupRemovalStats)
    /// The removal started and something is left in staging, out of the way of builds.
    case partial(CleanupRemovalStats, code: String, location: String)
    case uncertain(String)
}

public enum BuildReconcileResult: Sendable, Hashable {
    case notApplied
    case restored
    case preserved(location: String)
    case completed
    case partial(location: String)
    case unknown(String)
}

#if LOADVIAN_CLEANUP_EXECUTION

/// Holds the write lock of the build database (`XCBuildData/build.db`), as SQLite itself takes it. While it is held no
/// build can use this folder, and it cannot be taken while a build uses it (verified with Xcode 27.3, 27C47).
/// Nothing is written to the database.
final class BuildDatabaseLock {
    enum Attempt {
        case held(BuildDatabaseLock)
        case busy
        case unavailable
    }

    // SQLite's lock bytes: pending, reserved and the shared range.
    static let start: off_t = 0x4000_0000
    static let length: off_t = 512

    private let fd: Int32
    private init(fd: Int32) { self.fd = fd }
    deinit { close(fd) }

    static func acquire(_ buildFD: Int32) -> Attempt {
        let fd = openat(buildFD, BuildProductsLayout.databasePath, O_RDWR | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { return .unavailable }
        guard BuildProductsGuard.isRollbackJournalDatabase(fd) else {
            close(fd)
            return .unavailable
        }
        var l = flock()
        l.l_start = start
        l.l_len = length
        l.l_type = Int16(F_WRLCK)
        l.l_whence = Int16(SEEK_SET)
        guard fcntl(fd, F_SETLK, &l) == 0 else {
            let e = errno
            close(fd)
            return e == EAGAIN || e == EACCES ? .busy : .unavailable
        }
        // The locked file must still be the one a build would open.
        var held = stat()
        var named = stat()
        guard fstat(fd, &held) == 0, fstatat(buildFD, BuildProductsLayout.databasePath, &named, AT_SYMLINK_NOFOLLOW) == 0,
              held.st_ino == named.st_ino, held.st_dev == named.st_dev else {
            close(fd)
            return .busy
        }
        return .held(BuildDatabaseLock(fd: fd))
    }
}

/// Removes exactly the approved `Build` folder:
///
/// 1. Pins the DerivedData root, the project folder and `Build` by descriptor and identity.
/// 2. Locks the build database, then asks again whether Xcode or a build runs.
/// 3. Renames `Build` into Loadvian's staging folder (same volume, atomic, never overwrites). From here on a new build
///    creates its own new `Build`.
/// 4. Looks for processes that still use something in it, and compares the complete contents with the approved ones. Any
///    difference or doubt puts the folder back.
/// 5. Records the point of no return durably, renames the folder to `<token>.removing` and deletes it, relative to
///    descriptors, without following links or leaving the volume.
///
/// An entry named `<token>` is therefore always complete and can be put back; one named `<token>.removing` never is.
public struct BuildProductsRemover: Sendable {
    public static let removingSuffix = ".removing"

    let stager: DerivedDataStager
    /// A stable code when a build tool runs or its state is unknown; nil when idle.
    let busy: @Sendable () -> String?
    let openUse: @Sendable (String) -> OpenUse
    // Deterministic interleaving points for tests.
    var beforeStage: (@Sendable () -> Void)?
    var afterStage: (@Sendable () -> Void)?
    var afterCommit: (@Sendable (String) -> Void)?

    public init(rootPath: String, busy: @escaping @Sendable () -> String?,
                openUse: @escaping @Sendable (String) -> OpenUse = OpenHandleScanner.scan) {
        stager = DerivedDataStager(rootPath: rootPath)
        self.busy = busy
        self.openUse = openUse
    }

    /// - Parameters:
    ///   - token: names the staging entry (the reservation id).
    ///   - commit: records durably that the deletion starts; false puts the folder back.
    public func remove(directory: String, approved: CleanupIdentity, token: String, commit: () -> Bool,
                       isCancelled: () -> Bool = { false }) -> BuildRemovalResult {
        guard case .buildProducts(_, let project, let build, let root, let content, _) = approved else { return .refused("not_build_products") }
        guard DerivedDataLayout.projectDirectory(directory) != nil, DerivedDataStager.isComponent(directory),
              !directory.hasPrefix("."), DerivedDataStager.isComponent(token) else { return .refused("invalid_name") }
        let rootFD: Int32
        switch stager.openRoot(pinned: root) {
        case .success(let fd): rootFD = fd
        case .failure(let code): return .refused(code)
        }
        defer { close(rootFD) }
        guard let projectFD = Self.open(rootFD, directory, project) else { return .refused("identity_changed") }
        defer { close(projectFD) }
        let name = BuildProductsLayout.directoryName
        guard let buildFD = Self.open(projectFD, name, build) else { return .refused("identity_changed") }
        defer { close(buildFD) }
        guard build.device == root.device, project.device == root.device else { return .refused("different_volume") }

        let lock: BuildDatabaseLock
        switch BuildDatabaseLock.acquire(buildFD) {
        case .held(let l): lock = l
        case .busy: return .refused("build_database_busy")
        case .unavailable: return .refused("interlock_unavailable")
        }
        // Held until the folder is gone or back.
        defer { withExtendedLifetime(lock) {} }
        if let code = busy() { return .refused(code) }

        let stagingFD: Int32
        switch stager.openStaging(rootFD, create: true) {
        case .success(let fd): stagingFD = fd
        case .failure(let code): return .refused(code)
        }
        defer { close(stagingFD) }
        beforeStage?()
        if renameatx_np(projectFD, name, stagingFD, token, UInt32(RENAME_EXCL)) != 0 {
            return .refused(errno == EEXIST ? "staging_conflict" : errno == ENOENT ? "target_missing" : "stage_error_\(errno)")
        }
        afterStage?()
        func putBack(_ code: String) -> BuildRemovalResult {
            if renameatx_np(stagingFD, token, projectFD, name, UInt32(RENAME_EXCL)) == 0 { return .restored(code) }
            return .preserved(code, location: stager.stagingLocation + "/" + token)
        }
        let staged = DerivedDataStager.lookup(stagingFD, token)
        guard staged.known, DerivedDataStager.isApproved(staged.st, build) else { return putBack("identity_changed") }
        guard let stagedPath = Self.path(of: buildFD) else { return putBack("open_files_unknown") }
        switch openUse(stagedPath) {
        case .none: break
        case .inUse: return putBack("open_files")
        case .unknown: return putBack("open_files_unknown")
        }
        switch BuildTreeInspector.inspect(buildFD, isCancelled: isCancelled) {
        case .success(let now): if now != content { return putBack("content_changed") }
        case .failure(let p): return putBack(p.rawValue)
        }
        if isCancelled() { return putBack("cancelled") }
        guard commit() else { return putBack("journal_failed") }
        let removing = token + Self.removingSuffix
        guard renameatx_np(stagingFD, token, stagingFD, removing, UInt32(RENAME_EXCL)) == 0 else { return putBack("commit_failed") }
        _ = fcntl(stagingFD, F_FULLFSYNC)
        afterCommit?(stagedPath + Self.removingSuffix)
        return delete(stagingFD, removing, build, isCancelled)
    }

    /// Continues a removal that ended early. `approved` describes what is left now.
    public func finishRemoving(token: String, approved: CleanupIdentity, isCancelled: () -> Bool = { false }) -> BuildRemovalResult {
        guard case .buildLeftover(_, let build, let root, let content) = approved else { return .refused("not_build_products") }
        guard DerivedDataStager.isComponent(token) else { return .refused("invalid_name") }
        let rootFD: Int32
        switch stager.openRoot(pinned: root) {
        case .success(let fd): rootFD = fd
        case .failure(let code): return .refused(code)
        }
        defer { close(rootFD) }
        guard case .success(let stagingFD) = stager.openStaging(rootFD, create: false) else { return .refused("staging_unavailable") }
        defer { close(stagingFD) }
        let name = token + Self.removingSuffix
        guard let fd = Self.open(stagingFD, name, build) else { return .refused("identity_changed") }
        defer { close(fd) }
        guard let path = Self.path(of: fd), openUse(path) == .none else { return .refused("open_files") }
        switch BuildTreeInspector.inspect(fd, checkLayout: false, isCancelled: isCancelled) {
        case .success(let now): if now != content { return .refused("content_changed") }
        case .failure(let p): return .refused(p.rawValue)
        }
        return delete(stagingFD, name, build, isCancelled)
    }

    /// Describes what an interrupted removal left, for a new approval.
    public func observeLeftover(token: String) -> Result<CleanupIdentity, CleanupPathProblem> {
        guard DerivedDataStager.isComponent(token) else { return .failure(.invalidName) }
        guard case .success(let rootFD) = stager.openRoot(pinned: nil) else { return .failure(.rootUnavailable) }
        defer { close(rootFD) }
        guard case .success(let stagingFD) = stager.openStaging(rootFD, create: false) else { return .failure(.missing) }
        defer { close(stagingFD) }
        let name = token + Self.removingSuffix
        var st = stat()
        var rootStat = stat()
        guard fstat(rootFD, &rootStat) == 0, let found = DerivedDataStager.lookup(stagingFD, name).st else { return .failure(.missing) }
        guard let fd = Self.open(stagingFD, name, DerivedDataStager.identity(found)) else { return .failure(.notDirectory) }
        defer { close(fd) }
        guard fstat(fd, &st) == 0 else { return .failure(.unreadable) }
        return BuildTreeInspector.inspect(fd, checkLayout: false).map {
            .buildLeftover(canonicalPath: stager.stagingLocation + "/" + name, build: DerivedDataStager.identity(st),
                           root: DerivedDataStager.identity(rootStat), content: $0)
        }
    }

    /// Establishes the outcome of an interrupted operation. Puts a complete folder back; never deletes anything.
    /// - Parameter committed: the journal says that the deletion was about to start.
    public func reconcile(directory: String, approved: FileIdentity, root: FileIdentity, token: String, committed: Bool) -> BuildReconcileResult {
        guard DerivedDataStager.isComponent(directory), DerivedDataStager.isComponent(token) else { return .unknown("invalid_name") }
        let rootFD: Int32
        switch stager.openRoot(pinned: root) {
        case .success(let fd): rootFD = fd
        case .failure(let code): return .unknown(code == "root_changed" ? "root_replaced" : code)
        }
        defer { close(rootFD) }
        let name = BuildProductsLayout.directoryName
        let projectFD = openat(rootFD, directory, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        let projectError = errno
        defer { if projectFD >= 0 { close(projectFD) } }
        guard projectFD >= 0 || projectError == ENOENT else { return .unknown("unreadable") }
        let original: (st: stat?, known: Bool) = projectFD >= 0 ? DerivedDataStager.lookup(projectFD, name) : (nil, true)
        guard original.known else { return .unknown("unreadable") }
        switch stager.openStaging(rootFD, create: false) {
        case .failure("staging_missing"): break
        case .failure(let code): return .unknown(code)
        case .success(let stagingFD):
            defer { close(stagingFD) }
            let left = DerivedDataStager.lookup(stagingFD, token + Self.removingSuffix)
            let staged = DerivedDataStager.lookup(stagingFD, token)
            guard left.known, staged.known else { return .unknown("unreadable") }
            if left.st != nil {
                return DerivedDataStager.isApproved(left.st, approved)
                    ? .partial(location: stager.stagingLocation + "/" + token + Self.removingSuffix) : .unknown("unexpected_staged_object")
            }
            if staged.st != nil {
                guard DerivedDataStager.isApproved(staged.st, approved) else { return .unknown("unexpected_staged_object") }
                if projectFD >= 0, original.st == nil, renameatx_np(stagingFD, token, projectFD, name, UInt32(RENAME_EXCL)) == 0 {
                    let back = DerivedDataStager.lookup(projectFD, name)
                    return back.known && DerivedDataStager.isApproved(back.st, approved) ? .restored : .unknown("restore_unverified")
                }
                return .preserved(location: stager.stagingLocation + "/" + token)
            }
        }
        if DerivedDataStager.isApproved(original.st, approved) { return .notApplied }
        // Gone from both places: only the durable record says that Loadvian deleted it.
        return committed ? .completed : .unknown("object_not_found")
    }

    // MARK: - Descriptor helpers

    private static func open(_ parent: Int32, _ name: String, _ expected: FileIdentity) -> Int32? {
        let fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        var st = stat()
        guard fstat(fd, &st) == 0, DerivedDataStager.isApproved(st, expected), st.st_uid == getuid() else {
            close(fd)
            return nil
        }
        return fd
    }

    /// The current path of an open directory, as the kernel reports it for other processes too.
    private static func path(of fd: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(fd, F_GETPATH, &buffer) == 0 else { return nil }
        return String(decoding: buffer.prefix(while: { $0 != 0 }).map(UInt8.init(bitPattern:)), as: UTF8.self)
    }

    private func delete(_ stagingFD: Int32, _ name: String, _ build: FileIdentity, _ isCancelled: () -> Bool) -> BuildRemovalResult {
        var stats = CleanupRemovalStats()
        guard let fd = Self.open(stagingFD, name, build) else { return .uncertain("identity_changed") }
        Self.empty(fd, device: build.device, depth: 0, &stats, isCancelled)
        close(fd)
        if stats.failed == 0, stats.skipped == 0 {
            if unlinkat(stagingFD, name, AT_REMOVEDIR) == 0 { stats.deleted += 1 } else { stats.failed += 1 }
        }
        _ = fcntl(stagingFD, F_FULLFSYNC)
        let left = DerivedDataStager.lookup(stagingFD, name)
        guard left.known else { return .uncertain("staging_unreadable") }
        if left.st == nil { return .removed(stats) }
        return .partial(stats, code: isCancelled() ? "cancelled" : "remove_failed", location: stager.stagingLocation + "/" + name)
    }

    /// Deletes everything below an open directory. An entry that cannot be removed is counted and the rest continues.
    private static func empty(_ fd: Int32, device: UInt64, depth: Int, _ stats: inout CleanupRemovalStats, _ isCancelled: () -> Bool) {
        guard depth <= BuildTreeInspector.maxDepth, let names = BuildTreeInspector.names(fd) else {
            stats.failed += 1
            return
        }
        for name in names {
            if isCancelled() {
                stats.skipped += 1
                continue
            }
            var st = stat()
            guard fstatat(fd, name, &st, AT_SYMLINK_NOFOLLOW) == 0, DerivedDataStager.identity(st).device == device else {
                stats.failed += 1
                continue
            }
            if (st.st_mode & S_IFMT) == S_IFDIR {
                guard let child = open(fd, name, DerivedDataStager.identity(st)) else {
                    stats.failed += 1
                    continue
                }
                let before = (stats.failed, stats.skipped)
                empty(child, device: device, depth: depth + 1, &stats, isCancelled)
                close(child)
                // A folder that still holds something stays; only its contents are counted as failed or skipped.
                guard before == (stats.failed, stats.skipped) else { continue }
                if unlinkat(fd, name, AT_REMOVEDIR) == 0 { stats.deleted += 1 } else { stats.failed += 1 }
            } else if unlinkat(fd, name, 0) == 0 {
                stats.deleted += 1
                if (st.st_mode & S_IFMT) == S_IFREG, st.st_nlink == 1 {
                    stats.logicalBytes &+= UInt64(max(st.st_size, 0))
                    stats.allocatedBytes &+= UInt64(max(st.st_blocks, 0)) * 512
                }
            } else {
                stats.failed += 1
            }
        }
    }
}

#endif
