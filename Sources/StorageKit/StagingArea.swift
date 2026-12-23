import Darwin
import Foundation

/// Loadvian's private folder inside the DerivedData root and the descriptor helpers around it. It holds what an operation
/// moved aside, on the same volume, under the name of the operation.
struct StagingArea: Sendable {
    static let name = ".loadvian-cleanup"

    enum Opened: Equatable {
        case success(Int32)
        case failure(String)
    }

    /// Canonical absolute DerivedData root (no symbolic links in any component).
    let rootPath: String

    var location: String { rootPath + "/" + Self.name }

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
        if create, mkdirat(rootFD, Self.name, 0o700) != 0, errno != EEXIST { return .failure("staging_unavailable") }
        let fd = openat(rootFD, Self.name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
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
}
