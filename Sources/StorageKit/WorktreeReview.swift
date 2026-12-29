import Darwin
import Foundation

// D-449: what the user should know before they give a linked worktree back with git's own command. Loadvian reads files only and
// never runs git; the command goes without `--force`, so git itself refuses a folder with changed or new files.

public struct WorktreeReview: Sendable, Hashable, Codable, Identifiable {
    public enum Reason: String, Sendable, Hashable, Codable, CaseIterable {
        case locked
        /// Commits of a worktree without a branch can be lost with it.
        case noBranch = "no_branch"
        /// A merge, rebase or similar has not ended.
        case operationRunning = "operation_running"
        case inUse = "in_use"
        /// Files that git does not know and that no build tool writes again. Git removes the ones it ignores without a word.
        case ownFiles = "own_files"
        case unreadable
    }

    public var id: String { worktree.id }
    public var worktree: GitWorktree
    public var reasons: [Reason]
    /// Files and folders that git does not know, relative to the folder; at most `maxNames`.
    public var unknownToGit: [String]
    public var unknownCount: Int
    /// What the files take; clones and hard links count in full.
    public var allocatedBytes: UInt64?

    /// Nil while a reason speaks against it. A worktree is given back only when the user knows that its work is finished: Loadvian does not.
    public var command: String? {
        guard reasons.isEmpty else { return nil }
        let git = "git -C " + Self.quoted(worktree.repository) + " worktree "
        return worktree.exists ? git + "remove " + Self.quoted(worktree.path) : git + "prune"
    }
    /// For an entry whose folder is gone: names every entry that `prune` would remove.
    public var previewCommand: String? { worktree.exists || !reasons.isEmpty ? nil : "git -C " + Self.quoted(worktree.repository) + " worktree prune --dry-run -v" }

    public static let maxNames = 5
    static let maxEntries = 300_000
    /// Written again by the tool that made them.
    static let rebuilt: Set<String> = ["node_modules", ".build", ".next", "DerivedData", ".DS_Store", "__pycache__"]
    static let operations = ["MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "BISECT_LOG", "rebase-merge", "rebase-apply", "sequencer"]

    static func quoted(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// The repositories the folders belong to, themselves or by a folder above them.
    public static func repositories(of folders: [String]) -> [String] {
        var out = Set<String>()
        for f in folders {
            var up = f
            while up.count > 1 {
                if access(up + "/.git/HEAD", F_OK) == 0 {
                    out.insert(up)
                    break
                }
                up = (up as NSString).deletingLastPathComponent
            }
        }
        return out.sorted()
    }

    public static func review(_ w: GitWorktree) -> WorktreeReview { review(w, use: OpenHandleScanner.scan(under:)) }

    static func review(_ w: GitWorktree, use: (String) -> OpenUse) -> WorktreeReview {
        var r = WorktreeReview(worktree: w, reasons: [], unknownToGit: [], unknownCount: 0, allocatedBytes: nil)
        var reasons = Set<Reason>()
        let admin = w.repository + "/.git/worktrees/" + w.name
        if w.locked { reasons.insert(.locked) }
        guard w.exists else {
            // A disk that is not connected looks the same as a folder that is gone. Only a place on the disk of the repository, whose
            // folder above is still there, says that it is gone.
            var (above, home) = (stat(), stat())
            if lstat((w.path as NSString).deletingLastPathComponent, &above) != 0 || above.st_mode & S_IFMT != S_IFDIR
                || lstat(w.repository, &home) != 0 || above.st_dev != home.st_dev { reasons.insert(.unreadable) }
            r.reasons = reasons.sorted { $0.rawValue < $1.rawValue }
            return r
        }
        if w.branch == nil { reasons.insert(.noBranch) }
        if operations.contains(where: { access(admin + "/" + $0, F_OK) == 0 }) { reasons.insert(.operationRunning) }
        if let index = PrivateFile.read(URL(fileURLWithPath: admin + "/index"), maxBytes: 64_000_000), let known = GitIndex.paths([UInt8](index)), let look = look(w.path, known) {
            (r.allocatedBytes, r.unknownCount, r.unknownToGit) = (look.bytes, look.unknown.count, Array(look.unknown.sorted().prefix(maxNames)))
            if look.release || look.unknown.contains(where: { !rebuilt.contains(($0 as NSString).lastPathComponent) }) { reasons.insert(.ownFiles) }
        } else { reasons.insert(.unreadable) }
        if reasons.isEmpty {
            switch use(w.path) {
            case .none: break
            case .inUse: reasons.insert(.inUse)
            case .unknown: reasons.insert(.unreadable)
            }
        }
        r.reasons = reasons.sorted { $0.rawValue < $1.rawValue }
        return r
    }

    /// Sizes, and the highest files and folders that hold nothing git knows. Nil when something could not be read.
    private static func look(_ root: String, _ known: (files: Set<[UInt8]>, folders: Set<[UInt8]>)) -> (bytes: UInt64, unknown: [String], release: Bool)? {
        var (bytes, entries, unknown, release) = (UInt64(0), 0, [String](), false)
        /// - Parameter counted: a folder above is already in `unknown`.
        func walk(_ relative: String, counted: Bool) -> Bool {
            guard let names = ArtifactRecognizer.names(relative.isEmpty ? root : root + "/" + relative) else { return false }
            for n in names where !(relative.isEmpty && n == ".git") {
                entries += 1
                let path = relative.isEmpty ? n : relative + "/" + n
                var st = stat()
                guard entries <= maxEntries, lstat(root + "/" + path, &st) == 0 else { return false }
                bytes &+= UInt64(max(st.st_blocks, 0)) &* 512
                release = release || holdsReleaseSymbols(path)
                let key = counted ? [] : GitIndex.folded(path)
                if st.st_mode & S_IFMT == S_IFDIR {
                    // A folder that is an entry itself is a submodule; git refuses to remove those.
                    let foreign = !counted && !known.folders.contains(key) && !known.files.contains(key)
                    if foreign { unknown.append(path) }
                    guard walk(path, counted: counted || foreign || known.files.contains(key)) else { return false }
                } else if !counted, !known.files.contains(key) { unknown.append(path) }
            }
            return true
        }
        return walk("", counted: false) ? (bytes, unknown, release) : nil
    }

    /// Symbols of a release build of SwiftPM, which nothing makes again for a program that was shipped.
    static func holdsReleaseSymbols(_ path: String) -> Bool {
        let parts = path.split(separator: "/")
        guard let i = parts.firstIndex(of: ".build"), parts.count > i + 2 else { return false }
        return BuildProductsLayout.isSwiftPackageDistributionSymbols(parts[(i + 2)...].joined(separator: "/"))
    }
}

/// D-450: folders where AI tools keep temporary work. Loadvian measures them and looks for build output in them; it never offers the folders
/// themselves, because nothing in them proves that a session has ended or that its files exist elsewhere.
public enum AITemporaryWork {
    public static func folder(in root: String = "/private/tmp") -> String? {
        let path = root + "/claude-\(getuid())"
        var st = stat()
        return lstat(path, &st) == 0 && st.st_mode & S_IFMT == S_IFDIR && st.st_uid == getuid() ? path : nil
    }
}
