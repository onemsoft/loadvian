import CryptoKit
import Darwin
import Foundation

/// The complete list of entries the user approved for one removal (M10-R2, D-255).
///
/// The stored bytes are exactly the ones the approved digest was computed from. The digest in the operation's record
/// therefore proves that the list is complete and unchanged; a list that does not match it is not used at all.
/// It is written before the first change on the disk and is the only proof of membership when a removal is continued.
public struct BuildManifest: Sendable {
    /// Larger folders are refused before anything is changed.
    public static let maxBytes = 256 * 1024 * 1024

    struct Item: Sendable, Equatable {
        var type: mode_t
        var inode: UInt64
        var size: Int64
        var modified: Stamp
        var changed: Stamp
        var mode: mode_t
        var links: Int
    }

    struct Stamp: Sendable, Equatable, Comparable {
        var seconds: Int
        var nanoseconds: Int
        init(_ t: timespec) { (seconds, nanoseconds) = (t.tv_sec, t.tv_nsec) }
        init?(_ text: Substring) {
            let p = text.split(separator: ".", omittingEmptySubsequences: false)
            guard p.count == 2, let s = Int(p[0]), let n = Int(p[1]) else { return nil }
            (seconds, nanoseconds) = (s, n)
        }
        static func < (a: Stamp, b: Stamp) -> Bool { (a.seconds, a.nanoseconds) < (b.seconds, b.nanoseconds) }
    }

    private let items: [String: Item]
    /// Files and links only.
    private let byInode: [UInt64: Item]

    public static func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    /// One entry as it is hashed and stored. A name cannot contain a zero byte, and the last field holds digits only.
    static func line(_ path: String, _ st: stat) -> Data {
        Data("\(path)\0\(st.st_mode & S_IFMT)\0\(st.st_ino)\0\(st.st_size)\0\(st.st_mtimespec.tv_sec).\(st.st_mtimespec.tv_nsec)\0\(st.st_ctimespec.tv_sec).\(st.st_ctimespec.tv_nsec)\0\(st.st_mode)\0\(st.st_nlink)\n".utf8)
    }

    /// Nil unless the bytes are the ones that were approved.
    public init?(_ data: Data, digest: String) {
        guard !digest.isEmpty, data.count <= Self.maxBytes, Self.digest(data) == digest else { return nil }
        var items: [String: Item] = [:]
        var byInode: [UInt64: Item] = [:]
        var rest = data[...]
        while !rest.isEmpty {
            var fields: [Substring] = []
            for n in 0..<8 {
                guard let end = rest.firstIndex(of: n < 7 ? 0 : 10), let s = String(bytes: rest[..<end], encoding: .utf8) else { return nil }
                fields.append(s[...])
                rest = rest[rest.index(after: end)...]
            }
            guard let type = mode_t(fields[1]), let inode = UInt64(fields[2]), let size = Int64(fields[3]), let modified = Stamp(fields[4]),
                  let changed = Stamp(fields[5]), let mode = mode_t(fields[6]), let links = Int(fields[7]) else { return nil }
            let item = Item(type: type, inode: inode, size: size, modified: modified, changed: changed, mode: mode, links: links)
            guard items.updateValue(item, forKey: String(fields[0])) == nil else { return nil }
            if type != S_IFDIR { byInode[inode] = item }
        }
        self.items = items
        self.byInode = byInode
    }

    /// The approved entry, still under its approved path and unchanged. Of a folder only the object and its mode: its times
    /// change while it is emptied, and its contents are judged one by one.
    func contains(_ path: String, _ st: stat) -> Bool {
        guard let i = items[path], i.inode == UInt64(st.st_ino), i.mode == st.st_mode else { return false }
        return i.type == S_IFDIR || (Self.same(i, st) && i.changed == Stamp(st.st_ctimespec))
    }

    /// An approved entry that Loadvian had already taken into its private folder when it was interrupted. The rename set the
    /// change time of the entry first and the modification time of that folder afterwards, so a later change of the entry has
    /// a later change time than the folder.
    func containsCaptured(_ st: stat, folder: stat) -> Bool {
        guard st.st_mode & S_IFMT != S_IFDIR, let i = byInode[UInt64(st.st_ino)], i.mode == st.st_mode, Self.same(i, st) else { return false }
        let changed = Stamp(st.st_ctimespec)
        return i.changed <= changed && changed <= Stamp(folder.st_mtimespec)
    }

    private static func same(_ i: Item, _ st: stat) -> Bool {
        i.size == Int64(st.st_size) && i.modified == Stamp(st.st_mtimespec) && i.links == Int(st.st_nlink)
    }
}
