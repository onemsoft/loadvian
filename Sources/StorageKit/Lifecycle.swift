import Darwin
import Foundation

// M21-G: what finished work leaves behind. Everything here only reads and shows; `docs/milestone-closing.md` says who removes
// what and how. Git itself is never run.

/// One linked worktree as the repository's own files describe it.
public struct GitWorktree: Sendable, Hashable, Codable, Identifiable {
    /// A copied repository names the same worktrees as the original.
    public var id: String { repository + "\0" + name }
    public var repository: String
    public var name: String
    public var path: String
    /// Branch, or nil for a detached commit.
    public var branch: String?
    public var locked: Bool
    /// The folder is there. Without it only the entry in the repository is left.
    public var exists: Bool

    /// The worktrees of one repository; nil when they cannot be read.
    public static func read(repository: String) -> [GitWorktree]? {
        let base = repository + "/.git/worktrees"
        var st = stat()
        guard lstat(repository + "/.git/HEAD", &st) == 0 else { return nil }
        if lstat(base, &st) != 0 { return errno == ENOENT ? [] : nil }
        guard let names = ArtifactRecognizer.names(base) else { return nil }
        func line(_ p: String) -> String? {
            PrivateFile.read(URL(fileURLWithPath: p), maxBytes: 65_536).map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        return names.compactMap { n in
            guard let link = line(base + "/" + n + "/gitdir"), link.hasPrefix("/"), link.hasSuffix("/.git") else { return nil }
            let path = String(link.dropLast(5))
            var s = stat()
            let head = line(base + "/" + n + "/HEAD")
            return GitWorktree(repository: repository, name: n, path: path, branch: head.flatMap { $0.hasPrefix("ref: refs/heads/") ? String($0.dropFirst(16)) : nil },
                               locked: access(base + "/" + n + "/locked", F_OK) == 0, exists: lstat(path, &s) == 0 && s.st_mode & S_IFMT == S_IFDIR)
        }
    }
}

/// A copy of a source tree that a script made and marked, so that it can be told from anything else in a shared folder.
public struct BuildCopy: Sendable, Hashable, Codable, Identifiable {
    public static let marker = ".loadvian-build-copy"
    public var id: String { path }
    public var path: String
    public var source: String
    public var commit: String?
    public var createdBy: String

    struct Marker: Codable {
        var version: Int
        var source: String
        var commit: String?
        var createdBy: String
        /// The folder the script wrote the marker into. A marker that was copied somewhere else proves nothing there.
        var path: String
    }

    public static func read(_ path: String) -> BuildCopy? {
        var st = stat()
        guard lstat(path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR, st.st_uid == getuid(),
              let data = PrivateFile.read(URL(fileURLWithPath: path + "/" + marker), maxBytes: 65_536),
              let m = try? JSONDecoder().decode(Marker.self, from: data), m.version == 1, m.path == path, m.source.hasPrefix("/") else { return nil }
        return BuildCopy(path: path, source: m.source, commit: m.commit, createdBy: m.createdBy)
    }

    /// Marked copies in the shared temporary folder, at most three levels down. Folders without a marker are not reported.
    public static func find(in root: String = "/private/tmp", depth: Int = 3) -> [BuildCopy] {
        guard depth >= 0, let names = ArtifactRecognizer.names(root), names.count <= 5_000 else { return [] }
        if names.contains(marker), let c = read(root) { return [c] }
        guard depth > 0 else { return [] }
        return names.flatMap { n -> [BuildCopy] in
            var st = stat()
            guard lstat(root + "/" + n, &st) == 0, st.st_mode & S_IFMT == S_IFDIR, st.st_uid == getuid() else { return [] }
            return find(in: root + "/" + n, depth: depth - 1)
        }
    }
}
