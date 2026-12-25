import Darwin
import Foundation

// M10 (D-241–D-245): permanent removal of one project's build output. Compiled into every build since v1.4.0 (D-290); whether
// it may act is decided by `CleanupFeatureGate`, and only development builds contain the interleaving points for tests.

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

/// What the first operation of an interrupted removal recorded about its folder and the approved entries.
public struct OriginalBuild: Sendable {
    public var build: FileIdentity
    public var root: FileIdentity
    public var manifest: BuildManifest

    public init(build: FileIdentity, root: FileIdentity, manifest: BuildManifest) {
        self.build = build
        self.root = root
        self.manifest = manifest
    }
}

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

/// Loadvian's folder around one staged `Build`: `<staging>/<token>/Build` (M10-R1, D-249).
///
/// While an operation runs it is locked (`flock`) and sealed: without search permission no process can open anything below it
/// by path, so what the scan of open files did not find cannot come into use afterwards. Loadvian works through descriptors
/// it opened before. The lock ends with the process; recovery and observation take the lock before they unseal, so they never
/// open the folder of a running operation.
final class StagingEnvelope {
    enum Opened {
        case success(StagingEnvelope)
        /// A running operation has it.
        case busy
        case failure
    }

    let fd: Int32
    private init(fd: Int32) { self.fd = fd }
    deinit { close(fd) }

    static func open(_ stagingFD: Int32, _ name: String) -> Opened {
        let fd = openat(stagingFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { return .failure }
        let e = StagingEnvelope(fd: fd)
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { return errno == EWOULDBLOCK ? .busy : .failure }
        var st = stat()
        // The name must still be this folder now that it is locked.
        guard fstat(fd, &st) == 0, st.st_uid == getuid(),
              StagingArea.isApproved(StagingArea.lookup(stagingFD, name).st, StagingArea.identity(st)),
              e.unseal() else { return .failure }
        return .success(e)
    }

    /// Readable, but nothing below it can be reached by path.
    func seal() -> Bool { fchmod(fd, 0o400) == 0 }
    func unseal() -> Bool { fchmod(fd, 0o700) == 0 }
    /// Nil when it cannot be read. Only while unsealed.
    var names: [String]? { BuildTreeInspector.names(fd) }
}

/// Removes exactly the approved `Build` folder:
///
/// 1. Pins the DerivedData root, the project folder and `Build` by descriptor and identity.
/// 2. Locks the build database, then asks again whether Xcode or a build runs.
/// 3. Compares the complete contents with the approved ones and stores the list of entries durably, before anything changes.
/// 4. Renames `Build` into a new folder of its own in Loadvian's staging folder (same volume, atomic, never overwrites) and
///    seals that folder. From here on a new build creates its own new `Build`, and nothing in the old one can be opened by path.
/// 5. Looks for processes that still use something in it, and compares the complete contents with the approved ones. Any
///    difference or doubt puts the folder back.
/// 6. Records the point of no return durably, renames the staging entry to `<token>.removing` and deletes the entries of the
///    approved list, one by one. Folders are never listed again: what is not on the list is not touched, and the folder that
///    holds it stays.
///
/// Each file is first renamed into a private folder. The rename is atomic, so the object that is then compared with the
/// approved entry is the object that is deleted, not whatever has the name later. A different one goes back and the removal
/// stops. The remaining limits are in `docs/storage-cleanup.md` §10.2.
///
/// An entry named `<token>` is therefore always complete and can be put back; one named `<token>.removing` never is.
public struct BuildProductsRemover: Sendable {
    public static let removingSuffix = ".removing"

    let area: StagingArea
    /// A stable code when a build tool runs or its state is unknown; nil when idle.
    let busy: @Sendable () -> String?
    let openUse: @Sendable (String) -> OpenUse
    /// The folder that is removed, and whether its first level must look like `Build` (M21: other build folders have their own
    /// rules, checked by `ArtifactGuard`).
    var name = BuildProductsLayout.directoryName
    var checkLayout = true
    /// Also continue with a complete folder that could not go back because a build made a new one (M21).
    var acceptsWhole = false
    var isDistribution: @Sendable (String) -> Bool = { BuildProductsLayout.isDistributionSymbols($0) }
    #if LOADVIAN_CLEANUP_DEVELOPMENT
    // Deterministic interleaving points for tests.
    var beforeStage: (@Sendable () -> Void)?
    var afterStage: (@Sendable () -> Void)?
    /// The path of `Build` in the sealed staging folder.
    var afterCommit: (@Sendable (String) -> Void)?
    /// Relative path and the descriptor of its folder, directly before an entry is taken.
    var beforeEntry: (@Sendable (String, Int32) -> Void)?
    /// The same between the first check of a file and the rename that takes it.
    var beforeTake: (@Sendable (String, Int32) -> Void)?
    #endif

    public init(rootPath: String, busy: @escaping @Sendable () -> String?,
                openUse: @escaping @Sendable (String) -> OpenUse = OpenHandleScanner.scan) {
        area = StagingArea(rootPath: rootPath)
        self.busy = busy
        self.openUse = openUse
    }

    /// - Parameters:
    ///   - token: names the staging entry (the reservation id).
    ///   - saveManifest: stores the approved list durably, before the first change; false refuses.
    ///   - commit: records durably that the deletion starts; false puts the folder back.
    public func remove(directory: String, approved: CleanupIdentity, token: String, saveManifest: (Data) -> Bool, commit: () -> Bool,
                       isCancelled: () -> Bool = { false }) -> BuildRemovalResult {
        guard case .buildProducts(_, let project, let build, let root, let content, _) = approved else { return .refused("not_build_products") }
        guard DerivedDataLayout.projectDirectory(directory) != nil, StagingArea.isComponent(directory),
              !directory.hasPrefix(".") else { return .refused("invalid_name") }
        return remove(directory: directory, project: project, build: build, root: root, content: content, token: token, interlock: { _, build in
            switch BuildDatabaseLock.acquire(build) {
            case .held(let l): .success(l)
            case .busy: .failure(.init(code: "build_database_busy"))
            case .unavailable: .failure(.init(code: "interlock_unavailable"))
            }
        }, saveManifest: saveManifest, commit: commit, isCancelled: isCancelled)
    }

    struct Refusal: Error { let code: String }

    /// The same steps for any folder that was approved with its identity and contents (M21).
    /// - Parameters:
    ///   - directory: the folder below the root that holds it, or empty when the root itself does.
    ///   - interlock: takes what keeps the build tool out and returns it; it is held until the end. Gets the descriptors of the
    ///     holding folder and of the folder itself.
    ///   - recheck: asked with the descriptor of the folder directly before it is moved (false) and again when it is sealed in
    ///     staging, directly before `commit` (true); a failure refuses or puts the folder back. The second answer is held until the end.
    func remove(directory: String, project: FileIdentity, build: FileIdentity, root: FileIdentity, content: BuildTreeSummary, token: String,
                interlock: (Int32, Int32) -> Result<AnyObject?, Refusal>, recheck: (Int32, Bool) -> Result<AnyObject?, Refusal> = { _, _ in .success(nil) }, saveManifest: (Data) -> Bool, commit: () -> Bool, isCancelled: () -> Bool) -> BuildRemovalResult {
        guard StagingArea.isComponent(token) else { return .refused("invalid_name") }
        let rootFD: Int32
        switch area.openRoot(pinned: root) {
        case .success(let fd): rootFD = fd
        case .failure(let code): return .refused(code)
        }
        defer { close(rootFD) }
        guard let projectFD = Self.open(rootFD, directory.isEmpty ? "." : directory, project) else { return .refused("identity_changed") }
        defer { close(projectFD) }
        guard let buildFD = Self.open(projectFD, name, build) else { return .refused("identity_changed") }
        defer { close(buildFD) }
        guard build.device == root.device, project.device == root.device else { return .refused("different_volume") }

        let lock: AnyObject?
        switch interlock(projectFD, buildFD) {
        case .success(let l): lock = l
        case .failure(let e): return .refused(e.code)
        }
        // Held until the folder is gone or back.
        defer { withExtendedLifetime(lock) {} }
        if let code = busy() { return .refused(code) }
        switch BuildTreeInspector.entries(buildFD, checkLayout: checkLayout, record: true, isDistribution: isDistribution, isCancelled: isCancelled) {
        case .success(let now):
            guard now.summary == content, let list = now.manifest else { return .refused("content_changed") }
            guard saveManifest(list) else { return .refused("manifest_failed") }
        case .failure(let p): return .refused(p.rawValue)
        }

        let stagingFD: Int32
        switch area.openStaging(rootFD, create: true) {
        case .success(let fd): stagingFD = fd
        case .failure(let code): return .refused(code)
        }
        defer { close(stagingFD) }
        guard mkdirat(stagingFD, token, 0o700) == 0 else { return .refused(errno == EEXIST ? "staging_conflict" : "staging_unavailable") }
        guard case .success(let envelope) = StagingEnvelope.open(stagingFD, token) else {
            _ = unlinkat(stagingFD, token, AT_REMOVEDIR)
            return .refused("staging_unavailable")
        }
        if case .failure(let e) = recheck(buildFD, false) {
            _ = unlinkat(stagingFD, token, AT_REMOVEDIR)
            return .refused(e.code)
        }
        #if LOADVIAN_CLEANUP_DEVELOPMENT
        beforeStage?()
        #endif
        if renameatx_np(projectFD, name, envelope.fd, name, UInt32(RENAME_EXCL)) != 0 {
            let e = errno
            _ = unlinkat(stagingFD, token, AT_REMOVEDIR)
            return .refused(e == ENOENT ? "target_missing" : "stage_error_\(e)")
        }
        #if LOADVIAN_CLEANUP_DEVELOPMENT
        afterStage?()
        #endif
        func putBack(_ code: String) -> BuildRemovalResult {
            if envelope.unseal(), renameatx_np(envelope.fd, name, projectFD, name, UInt32(RENAME_EXCL)) == 0 {
                _ = unlinkat(stagingFD, token, AT_REMOVEDIR)
                return .restored(code)
            }
            return .preserved(code, location: area.location + "/" + token)
        }
        let staged = StagingArea.lookup(envelope.fd, name)
        guard staged.known, StagingArea.isApproved(staged.st, build) else { return putBack("identity_changed") }
        // Sealed before the scan: a use that starts later is not possible, one that started earlier is found.
        guard envelope.seal() else { return putBack("staging_unavailable") }
        guard let stagedPath = Self.path(of: buildFD) else { return putBack("open_files_unknown") }
        switch openUse(stagedPath) {
        case .none: break
        case .inUse: return putBack("open_files")
        case .unknown: return putBack("open_files_unknown")
        }
        let entries: [BuildTreeEntry]
        switch BuildTreeInspector.entries(buildFD, checkLayout: checkLayout, isDistribution: isDistribution, isCancelled: isCancelled) {
        case .success(let now):
            guard now.summary == content else { return putBack("content_changed") }
            entries = now.entries
        case .failure(let p): return putBack(p.rawValue)
        }
        if isCancelled() { return putBack("cancelled") }
        let second: AnyObject?
        switch recheck(buildFD, true) {
        case .success(let l): second = l
        case .failure(let e): return putBack(e.code)
        }
        defer { withExtendedLifetime(second) {} }
        guard commit() else { return putBack("journal_failed") }
        let removing = token + Self.removingSuffix
        guard renameatx_np(stagingFD, token, stagingFD, removing, UInt32(RENAME_EXCL)) == 0 else { return putBack("commit_failed") }
        _ = fcntl(stagingFD, F_FULLFSYNC)
        #if LOADVIAN_CLEANUP_DEVELOPMENT
        afterCommit?(area.location + "/" + removing + "/" + name)
        #endif
        return delete(stagingFD, envelope, buildFD, removing, build, entries, keeps: false, isCancelled)
    }

    /// Continues a removal that ended early. `approved` describes what is left now and `original` is the identity recorded by
    /// the first operation; another folder with the same name is not a continuation (M10-R1, D-250). Only what is still an
    /// unchanged entry of the first approval is deleted; everything else stays (M10-R2, D-255).
    public func finishRemoving(token: String, approved: CleanupIdentity, original: OriginalBuild, commit: () -> Bool,
                               isCancelled: () -> Bool = { false }) -> BuildRemovalResult {
        guard case .buildLeftover(_, let build, let root, let content) = approved else { return .refused("not_build_products") }
        guard build == original.build, root == original.root else { return .refused("identity_changed") }
        guard StagingArea.isComponent(token) else { return .refused("invalid_name") }
        let rootFD: Int32
        switch area.openRoot(pinned: root) {
        case .success(let fd): rootFD = fd
        case .failure(let code): return .refused(code)
        }
        defer { close(rootFD) }
        guard case .success(let stagingFD) = area.openStaging(rootFD, create: false) else { return .refused("staging_unavailable") }
        defer { close(stagingFD) }
        let removing = token + Self.removingSuffix
        let name = leftoverName(stagingFD, token)
        let envelope: StagingEnvelope
        switch StagingEnvelope.open(stagingFD, name) {
        case .success(let e): envelope = e
        case .busy: return .refused("operation_running")
        case .failure: return .refused("identity_changed")
        }
        guard envelope.names == [self.name], let fd = Self.open(envelope.fd, self.name, build) else { return .refused("identity_changed") }
        defer { close(fd) }
        func refuse(_ code: String) -> BuildRemovalResult {
            _ = envelope.unseal()
            return .refused(code)
        }
        guard envelope.seal() else { return refuse("staging_unavailable") }
        guard let path = Self.path(of: fd) else { return refuse("open_files_unknown") }
        switch openUse(path) {
        case .none: break
        case .inUse: return refuse("open_files")
        case .unknown: return refuse("open_files_unknown")
        }
        let entries: [BuildTreeEntry]
        switch BuildTreeInspector.entries(fd, checkLayout: false, approved: original.manifest, isCancelled: isCancelled) {
        case .success(let now):
            guard now.summary == content else { return refuse("content_changed") }
            entries = now.entries
        case .failure(let p): return refuse(p.rawValue)
        }
        guard commit() else { return refuse("journal_failed") }
        if name != removing, renameatx_np(stagingFD, name, stagingFD, removing, UInt32(RENAME_EXCL)) != 0 { return refuse("commit_failed") }
        return delete(stagingFD, envelope, fd, removing, build, entries, keeps: content.kept != 0, isCancelled)
    }

    /// Describes what an interrupted removal left, for a new approval. Only the folder that the first operation recorded, and
    /// only the entries of its approval; how many others there are is `kept`.
    public func observeLeftover(token: String, original: OriginalBuild) -> Result<CleanupIdentity, CleanupPathProblem> {
        guard StagingArea.isComponent(token) else { return .failure(.invalidName) }
        let rootFD: Int32
        switch area.openRoot(pinned: original.root) {
        case .success(let fd): rootFD = fd
        case .failure(let code): return .failure(code == "root_changed" ? .identityChanged : .rootUnavailable)
        }
        defer { close(rootFD) }
        guard case .success(let stagingFD) = area.openStaging(rootFD, create: false) else { return .failure(.missing) }
        defer { close(stagingFD) }
        let name = leftoverName(stagingFD, token)
        let found = StagingArea.lookup(stagingFD, name)
        guard found.known else { return .failure(.unreadable) }
        guard found.st != nil else { return .failure(.missing) }
        let envelope: StagingEnvelope
        switch StagingEnvelope.open(stagingFD, name) {
        case .success(let e): envelope = e
        case .busy: return .failure(.unreadable)
        case .failure: return .failure(.identityChanged)
        }
        guard envelope.names == [self.name], let fd = Self.open(envelope.fd, self.name, original.build) else { return .failure(.identityChanged) }
        defer { close(fd) }
        return BuildTreeInspector.entries(fd, checkLayout: false, approved: original.manifest).flatMap {
            // Nothing in it may be deleted.
            if $0.summary.entries == 0, $0.summary.kept != 0 { return .failure(.unexpectedContent) }
            return .success(.buildLeftover(canonicalPath: area.location + "/" + name, build: original.build, root: original.root, content: $0.summary))
        }
    }

    /// Establishes the outcome of an interrupted operation. Puts a complete folder back; deletes nothing but Loadvian's own
    /// empty staging entry.
    /// - Parameters:
    ///   - project: the project folder the record names. Without it, or when another folder has the name now, nothing is put
    ///     back (M10-R1, D-251).
    ///   - committed: the journal says that the deletion was about to start.
    public func reconcile(directory: String, approved: FileIdentity, project: FileIdentity?, root: FileIdentity, token: String,
                          committed: Bool) -> BuildReconcileResult {
        guard directory.isEmpty || StagingArea.isComponent(directory), StagingArea.isComponent(token) else { return .unknown("invalid_name") }
        let rootFD: Int32
        switch area.openRoot(pinned: root) {
        case .success(let fd): rootFD = fd
        case .failure(let code): return .unknown(code == "root_changed" ? "root_replaced" : code)
        }
        defer { close(rootFD) }
        let projectFD = openat(rootFD, directory.isEmpty ? "." : directory, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        let projectError = errno
        defer { if projectFD >= 0 { close(projectFD) } }
        guard projectFD >= 0 || projectError == ENOENT else { return .unknown("unreadable") }
        let original: (st: stat?, known: Bool) = projectFD >= 0 ? StagingArea.lookup(projectFD, name) : (nil, true)
        guard original.known else { return .unknown("unreadable") }
        switch area.openStaging(rootFD, create: false) {
        case .failure("staging_missing"): break
        case .failure(let code): return .unknown(code)
        case .success(let stagingFD):
            defer { close(stagingFD) }
            for (entry, complete) in [(token + Self.removingSuffix, false), (token, true)] {
                let found = StagingArea.lookup(stagingFD, entry)
                guard found.known else { return .unknown("unreadable") }
                guard found.st != nil else { continue }
                let envelope: StagingEnvelope
                switch StagingEnvelope.open(stagingFD, entry) {
                case .success(let e): envelope = e
                case .busy: return .unknown("operation_running")
                case .failure: return .unknown("unexpected_staged_object")
                }
                guard let names = envelope.names else { return .unknown("unreadable") }
                if names.isEmpty {
                    // Interrupted directly before the first or after the last step.
                    guard unlinkat(stagingFD, entry, AT_REMOVEDIR) == 0 else { return .unknown("unreadable") }
                    continue
                }
                let inner = StagingArea.lookup(envelope.fd, name)
                guard names == [name], inner.known, StagingArea.isApproved(inner.st, approved) else { return .unknown("unexpected_staged_object") }
                let location = area.location + "/" + entry
                guard complete else { return .partial(location: location) }
                guard let project else { return .unknown("identity_missing") }
                guard projectFD >= 0 else { return .preserved(location: location) }
                var now = stat()
                guard fstat(projectFD, &now) == 0, StagingArea.isApproved(now, project) else { return .unknown("project_changed") }
                guard original.st == nil, renameatx_np(envelope.fd, name, projectFD, name, UInt32(RENAME_EXCL)) == 0 else {
                    return .preserved(location: location)
                }
                _ = unlinkat(stagingFD, entry, AT_REMOVEDIR)
                let back = StagingArea.lookup(projectFD, name)
                return back.known && StagingArea.isApproved(back.st, approved) ? .restored : .unknown("restore_unverified")
            }
        }
        if StagingArea.isApproved(original.st, approved) { return .notApplied }
        // Gone from both places: only the durable record says that Loadvian deleted it.
        return committed ? .completed : .unknown("object_not_found")
    }

    private func leftoverName(_ stagingFD: Int32, _ token: String) -> String {
        acceptsWhole && StagingArea.lookup(stagingFD, token).st != nil ? token : token + Self.removingSuffix
    }

    // MARK: - Descriptor helpers

    private static func open(_ parent: Int32, _ name: String, _ expected: FileIdentity) -> Int32? {
        let fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        var st = stat()
        guard fstat(fd, &st) == 0, StagingArea.isApproved(st, expected), st.st_uid == getuid() else {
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

    private static let changed = "changed_during_removal"

    private func delete(_ stagingFD: Int32, _ envelope: StagingEnvelope, _ buildFD: Int32, _ name: String, _ build: FileIdentity,
                        _ entries: [BuildTreeEntry], keeps: Bool, _ isCancelled: () -> Bool) -> BuildRemovalResult {
        let capture = BuildTreeInspector.capturePrefix + UUID().uuidString.lowercased()
        var run = EntryRemoval()
        #if LOADVIAN_CLEANUP_DEVELOPMENT
        run.beforeEntry = beforeEntry
        run.beforeTake = beforeTake
        #endif
        if mkdirat(buildFD, capture, 0o700) == 0 {
            let fd = openat(buildFD, capture, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
            if fd >= 0 {
                run.captureFD = fd
                run.empty(buildFD, entries, path: "", isCancelled)
                close(fd)
            } else {
                run.stats.failed += 1
            }
            // Fails when a changed entry could not go back; it stays there.
            _ = unlinkat(buildFD, capture, AT_REMOVEDIR)
        } else {
            run.stats.failed += 1
        }
        _ = envelope.unseal()
        if run.stats.failed == 0, run.stats.skipped == 0, !keeps {
            // `rmdir` cannot remove a folder that holds anything.
            if StagingArea.isApproved(StagingArea.lookup(envelope.fd, self.name).st, build),
               unlinkat(envelope.fd, self.name, AT_REMOVEDIR) == 0 {
                run.stats.deleted += 1
                _ = unlinkat(stagingFD, name, AT_REMOVEDIR)
            } else {
                run.stats.failed += 1
                run.stop = run.stop ?? Self.changed
            }
        }
        _ = fcntl(stagingFD, F_FULLFSYNC)
        let left = StagingArea.lookup(stagingFD, name)
        guard left.known else { return .uncertain("staging_unreadable") }
        if left.st == nil { return .removed(run.stats) }
        return .partial(run.stats, code: run.stop ?? (keeps && run.stats.failed == 0 ? "unexpected_content" : "remove_failed"), location: area.location + "/" + name)
    }

    /// Deletes the listed entries and nothing else.
    private struct EntryRemoval {
        #if LOADVIAN_CLEANUP_DEVELOPMENT
        var beforeEntry: (@Sendable (String, Int32) -> Void)?
        var beforeTake: (@Sendable (String, Int32) -> Void)?
        #endif
        var captureFD: Int32 = -1
        var stats = CleanupRemovalStats()
        /// Why nothing more is deleted.
        var stop: String?
        private var removedLinks: [UInt64: Int] = [:]
        private var taken = 0

        /// An entry that cannot be removed is counted and the rest continues; one that is not the approved one ends the removal.
        mutating func empty(_ fd: Int32, _ entries: [BuildTreeEntry], path: String, _ isCancelled: () -> Bool) {
            for e in entries {
                if stop == nil, isCancelled() { stop = "cancelled" }
                if stop != nil {
                    stats.skipped += 1
                    continue
                }
                let relative = path.isEmpty ? e.name : path + "/" + e.name
                #if LOADVIAN_CLEANUP_DEVELOPMENT
                beforeEntry?(relative, fd)
                #endif
                if e.type == S_IFDIR { folder(fd, e, relative, isCancelled) } else { file(fd, e, relative) }
            }
        }

        private mutating func changed() {
            stats.failed += 1
            stop = BuildProductsRemover.changed
        }

        private mutating func folder(_ fd: Int32, _ e: BuildTreeEntry, _ path: String, _ isCancelled: () -> Bool) {
            let child = openat(fd, e.name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
            guard child >= 0 else {
                if errno == EACCES || errno == EMFILE { stats.failed += 1 } else { changed() }
                return
            }
            defer { close(child) }
            var st = stat()
            guard fstat(child, &st) == 0, e.matches(st) else { return changed() }
            let before = (stats.failed, stats.skipped)
            empty(child, e.children, path: path, isCancelled)
            // A folder that still holds something stays; only its contents are counted as failed or skipped.
            guard before == (stats.failed, stats.skipped), !e.staysInPlace else { return }
            guard let now = StagingArea.lookup(fd, e.name).st, e.matches(now) else { return changed() }
            // The last check and `rmdir` are two steps; the worst case is that an empty folder is removed.
            if unlinkat(fd, e.name, AT_REMOVEDIR) == 0 {
                stats.deleted += 1
            } else if errno == ENOTEMPTY || errno == EEXIST {
                changed()
            } else {
                stats.failed += 1
            }
        }

        private mutating func file(_ fd: Int32, _ e: BuildTreeEntry, _ path: String) {
            let gone = e.links > 1 ? removedLinks[e.inode] ?? 0 : 0
            guard let now = StagingArea.lookup(fd, e.name).st, e.matches(now, removedLinks: gone) else { return changed() }
            #if LOADVIAN_CLEANUP_DEVELOPMENT
            beforeTake?(path, fd)
            #endif
            taken += 1
            let slot = String(taken)
            guard renameatx_np(fd, e.name, captureFD, slot, UInt32(RENAME_EXCL)) == 0 else {
                if errno == ENOENT { changed() } else { stats.failed += 1 }
                return
            }
            // What the atomic rename took, not what had the name before.
            let captured = StagingArea.lookup(captureFD, slot)
            let same = captured.st.map { e.matches($0, removedLinks: gone, moved: true) } ?? false
            guard same, unlinkat(captureFD, slot, 0) == 0 else {
                _ = renameatx_np(captureFD, slot, fd, e.name, UInt32(RENAME_EXCL))
                if same { stats.failed += 1 } else { changed() }
                return
            }
            stats.deleted += 1
            if e.links > 1 { removedLinks[e.inode, default: 0] += 1 }
            if e.type == S_IFREG, e.links == 1, let st = captured.st {
                stats.logicalBytes &+= UInt64(max(st.st_size, 0))
                stats.allocatedBytes &+= UInt64(max(st.st_blocks, 0)) * 512
            }
        }
    }
}
