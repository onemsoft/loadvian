import Darwin
import Foundation

// M7-B.1 (H4, D-152): descriptor-based, same-volume staging for the one reversible cleanup operation
// (DerivedData project directory → Trash). Compiled only into builds that contain cleanup execution
// (debug builds); release builds keep read-only planning and contain none of the mover (the result types
// below are plain data and exist everywhere).

/// What happened to one approved DerivedData directory.
public enum DerivedDataStagingResult: Sendable, Hashable {
    /// Nothing was changed (stable code).
    case refused(String)
    /// The approved object reached the Trash; `resultPath` was verified to be that same object.
    case trashed(resultPath: String)
    /// Something was moved and then put back exactly where it was (stable code). Nothing is lost.
    case restored(String)
    /// An object could not be put back and is kept in Loadvian's staging folder (never deleted).
    case preserved(String, location: String)
    /// The outcome could not be established (stable code). The coordination hold stays.
    case uncertain(String)
}

/// Reconciliation of an earlier, possibly interrupted operation from the observed filesystem state, always
/// against the identity persisted with the operation (M7-B.2, D-157).
public enum DerivedDataReconcileResult: Sendable, Hashable {
    /// The approved object (same `st_dev`/`st_ino`) was found in the Trash and nothing is left in staging.
    case completed
    /// The approved object is still at its location; staging holds nothing of it.
    case notApplied
    /// The staged approved object was put back at its original name.
    case restored
    /// The staged approved object is kept in the staging folder (its original name is occupied).
    case preserved(location: String)
    /// The outcome cannot be established (stable code: `root_replaced`, `unexpected_staged_object`,
    /// `object_not_found`, `trash_unreadable`, …). Nothing was changed; the coordination hold stays.
    case unknown(String)
}

/// Where the approved object is, looked up in the user's Trash by identity (M7-B.2).
public enum TrashLookup: Sendable, Hashable {
    case found(path: String)
    case notFound
    /// The Trash could not be read (for example without Full Disk Access) or is too large to scan.
    case unknown
}

#if LOADVIAN_CLEANUP_EXECUTION

/// Moves exactly the approved directory object to the Trash:
///
/// 1. Opens the DerivedData root with `O_NOFOLLOW_ANY` (no symbolic link in any component) and pins it by
///    `st_dev`/`st_ino` against the identity recorded when the user approved (ancestor substitution fails).
/// 2. Renames the entry, relative to the pinned root descriptor, into a private staging folder inside the
///    same root (`renameatx_np(..., RENAME_EXCL)`: same volume, atomic, never overwrites, never follows a
///    link). Whatever object held the name at that instant is what moved.
/// 3. Checks the staged object's identity. A different object (directory replaced, symbolic link, file) is
///    renamed back exclusively; if its name was taken meanwhile it is kept in staging, never deleted.
/// 4. Hands the staged object, now under a name only Loadvian uses, to `trashItem` and verifies that the
///    resulting Trash item is the approved object (`st_dev`/`st_ino`), not only that the source vanished.
///
/// Boundary: between steps 3 and 4 the staged object is addressed by path. Only Loadvian uses the staging
/// folder (mode 0700); other processes running as the same user could still interfere, which is outside the
/// same-user threat model (`docs/security-model.md`). Interference is detected by step 4's identity check.
public struct DerivedDataStager: Sendable {
    public static let stagingName = ".loadvian-cleanup"

    enum Opened: Equatable {
        case success(Int32)
        case failure(String)
    }

    /// Canonical absolute DerivedData root (no symbolic links in any component).
    public let rootPath: String
    /// Delivers a staged item to the Trash and returns the resulting item path. Live: `FileManager.trashItem`;
    /// tests: a rename into a disposable directory.
    public let deliver: @Sendable (String) throws -> String
    /// Deterministic interleaving points for tests (substitution right before / after the staging rename).
    var beforeStage: (@Sendable () -> Void)?
    var afterStage: (@Sendable () -> Void)?
    /// Finds the approved object in the Trash by identity (recovery evidence for `completed`).
    public let locate: @Sendable (FileIdentity) -> TrashLookup

    public init(rootPath: String, deliver: @escaping @Sendable (String) throws -> String = DerivedDataStager.systemTrash,
                locate: @escaping @Sendable (FileIdentity) -> TrashLookup = DerivedDataStager.systemTrashLookup) {
        self.rootPath = rootPath
        self.deliver = deliver
        self.locate = locate
    }

    /// Top-level entries of the user's Trash only, at most 10,000, compared by `st_dev`/`st_ino` (`lstat`).
    public static let systemTrashLookup: @Sendable (FileIdentity) -> TrashLookup = { id in
        guard let trash = FileManager.default.urls(for: .trashDirectory, in: .userDomainMask).first?.path else { return .unknown }
        return lookup(in: trash, id, limit: 10_000)
    }

    /// Scans one directory's top-level entries for an object with the given identity.
    public static func lookup(in directory: String, _ id: FileIdentity, limit: Int) -> TrashLookup {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory), names.count <= limit else {
            return .unknown
        }
        for name in names {
            var st = stat()
            let path = directory + "/" + name
            if lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR, identity(st) == id { return .found(path: path) }
        }
        return .notFound
    }

    public static let systemTrash: @Sendable (String) throws -> String = { path in
        var out: NSURL?
        try FileManager.default.trashItem(at: URL(fileURLWithPath: path, isDirectory: true), resultingItemURL: &out)
        guard let result = out?.path else { throw CocoaError(.fileNoSuchFile) }
        return result
    }

    public var stagingLocation: String { rootPath + "/" + Self.stagingName }

    static func isComponent(_ s: String) -> Bool {
        !s.isEmpty && s.utf8.count <= 255 && !s.contains("/") && !s.contains("\0") && s != "." && s != ".."
    }

    static func identity(_ st: stat) -> FileIdentity {
        FileIdentity(device: UInt64(bitPattern: Int64(st.st_dev)), inode: UInt64(st.st_ino))
    }

    /// Opens the root and checks it is the pinned directory object (nil pin: any directory at the path).
    func openRoot(pinned: FileIdentity?) -> Opened {
        let fd = open(rootPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { return .failure("root_unavailable") }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else {
            close(fd)
            return .failure("root_unavailable")
        }
        if let pinned, Self.identity(st) != pinned {
            close(fd)
            return .failure("root_changed")
        }
        return .success(fd)
    }

    /// Opens (creating if needed) the private staging folder inside the root.
    func openStaging(_ rootFD: Int32, create: Bool) -> Opened {
        if create, mkdirat(rootFD, Self.stagingName, 0o700) != 0, errno != EEXIST { return .failure("staging_unavailable") }
        let fd = openat(rootFD, Self.stagingName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { return .failure(errno == ENOENT ? "staging_missing" : "staging_unavailable") }
        var st = stat()
        var rootSt = stat()
        guard fstat(fd, &st) == 0, fstat(rootFD, &rootSt) == 0, (st.st_mode & S_IFMT) == S_IFDIR, st.st_uid == getuid(),
              st.st_dev == rootSt.st_dev, (st.st_mode & 0o077) == 0 else {
            close(fd)
            return .failure("staging_unsafe")
        }
        return .success(fd)
    }

    /// `nil` = absent; throws nothing: other errors read as "unknown" through `known`.
    static func lookup(_ dirFD: Int32, _ name: String) -> (st: stat?, known: Bool) {
        var st = stat()
        if fstatat(dirFD, name, &st, AT_SYMLINK_NOFOLLOW) == 0 { return (st, true) }
        return (nil, errno == ENOENT)
    }

    static func isApproved(_ st: stat?, _ approved: FileIdentity) -> Bool {
        guard let st else { return false }
        return (st.st_mode & S_IFMT) == S_IFDIR && identity(st) == approved
    }

    /// Moves one approved directory to the Trash. `token` names its staging entry (the coordination
    /// reservation id), so an interrupted operation can be reconciled later.
    public func trash(directory name: String, approved: CleanupIdentity, token: String) -> DerivedDataStagingResult {
        guard case .directory(_, let objectID, let rootID) = approved else { return .refused("not_a_directory_target") }
        guard Self.isComponent(name), !name.hasPrefix("."), Self.isComponent(token) else { return .refused("invalid_name") }
        let rootFD: Int32
        switch openRoot(pinned: rootID) {
        case .success(let fd): rootFD = fd
        case .failure(let code): return .refused(code)
        }
        defer { close(rootFD) }
        let before = Self.lookup(rootFD, name)
        guard before.known, let st = before.st else { return .refused("target_missing") }
        guard Self.isApproved(st, objectID), objectID.device == rootID.device else { return .refused("identity_changed") }
        let stagingFD: Int32
        switch openStaging(rootFD, create: true) {
        case .success(let fd): stagingFD = fd
        case .failure(let code): return .refused(code)
        }
        defer { close(stagingFD) }
        beforeStage?()
        // Exclusive, link-preserving, same-volume move of whatever holds the name right now.
        if renameatx_np(rootFD, name, stagingFD, token, UInt32(RENAME_EXCL)) != 0 {
            switch errno {
            case EEXIST: return .refused("staging_conflict")
            case ENOENT: return .refused("target_missing")
            default: return .refused("stage_error_\(errno)")
            }
        }
        afterStage?()
        let staged = Self.lookup(stagingFD, token)
        guard staged.known, Self.isApproved(staged.st, objectID) else {
            return putBack(rootFD, stagingFD, name: name, token: token, reason: "identity_changed")
        }
        let stagedPath = stagingLocation + "/" + token
        let resultPath: String
        do {
            resultPath = try deliver(stagedPath)
        } catch {
            let still = Self.lookup(stagingFD, token)
            if still.known, Self.isApproved(still.st, objectID) {
                return putBack(rootFD, stagingFD, name: name, token: token, reason: "trash_failed")
            }
            return .uncertain("trash_failed_state_unknown")
        }
        var result = stat()
        guard lstat(resultPath, &result) == 0, Self.isApproved(result, objectID) else {
            return .uncertain("trash_identity_unverified")
        }
        let left = Self.lookup(stagingFD, token)
        guard left.known, left.st == nil else { return .uncertain("staging_not_empty") }
        return .trashed(resultPath: resultPath)
    }

    /// Exclusive rename back to the original name; kept in staging (never deleted) if that fails.
    private func putBack(_ rootFD: Int32, _ stagingFD: Int32, name: String, token: String,
                         reason: String) -> DerivedDataStagingResult {
        if renameatx_np(stagingFD, token, rootFD, name, UInt32(RENAME_EXCL)) == 0 { return .restored(reason) }
        return .preserved(reason, location: stagingLocation + "/" + token)
    }

    /// Establishes the outcome of an earlier operation (crash, timeout, daemon restart) from what is on
    /// disk, against the identity persisted at `begin` (M7-B.2). Never deletes and never retries the Trash
    /// move. Only the verified approved object is ever put back; a replaced root, an unexpected staged object
    /// or an object found nowhere leaves everything untouched and the hold in place.
    public func reconcile(directory name: String, approved: FileIdentity, root pinned: FileIdentity,
                          token: String) -> DerivedDataReconcileResult {
        guard Self.isComponent(name), Self.isComponent(token) else { return .unknown("invalid_name") }
        let rootFD: Int32
        switch openRoot(pinned: pinned) {
        case .success(let fd): rootFD = fd
        case .failure("root_changed"): return .unknown("root_replaced")
        case .failure(let code): return .unknown(code)
        }
        defer { close(rootFD) }
        let original = Self.lookup(rootFD, name)
        guard original.known else { return .unknown("unreadable") }
        switch openStaging(rootFD, create: false) {
        case .failure("staging_missing"):
            break
        case .failure(let code):
            return .unknown(code)
        case .success(let stagingFD):
            defer { close(stagingFD) }
            let staged = Self.lookup(stagingFD, token)
            guard staged.known else { return .unknown("unreadable") }
            if staged.st != nil {
                // Not the approved object: not ours to move. Left exactly where it is.
                guard Self.isApproved(staged.st, approved) else { return .unknown("unexpected_staged_object") }
                if original.st == nil, renameatx_np(stagingFD, token, rootFD, name, UInt32(RENAME_EXCL)) == 0 {
                    // Verify what is now at the original name (the rename moved exactly the verified entry).
                    let back = Self.lookup(rootFD, name)
                    return back.known && Self.isApproved(back.st, approved) ? .restored : .unknown("restore_unverified")
                }
                return .preserved(location: stagingLocation + "/" + token)
            }
        }
        if Self.isApproved(original.st, approved) { return .notApplied }
        // Absent from its location and from staging: completed only with positive evidence (the same object
        // in the Trash), never merely because both paths are empty.
        switch locate(approved) {
        case .found: return .completed
        case .notFound: return .unknown("object_not_found")
        case .unknown: return .unknown("trash_unreadable")
        }
    }
}

#endif
