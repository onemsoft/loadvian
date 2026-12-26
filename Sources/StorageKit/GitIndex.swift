import CryptoKit
import Foundation

/// The paths in git's own index file, versions 2 and 3 with SHA-1. Git is never run: a repository's configuration can start programs.
enum GitIndex {
    /// The SHA-1 that git writes at the end, when it belongs to what stands before it. Nil for a damaged or cut file, and for one
    /// written without it (`index.skipHash` leaves zeros): nothing then shows that the file is whole (D-436).
    static func checksum(_ b: [UInt8]) -> String? {
        guard b.count >= 32, b.suffix(20).elementsEqual(Insecure.SHA1.hash(data: b.dropLast(20))) else { return nil }
        return b.suffix(20).map { String(format: "%02x", $0) }.joined()
    }

    /// Nil when the checksum does not match or any entry is not understood: version 4 shortens the paths, a SHA-256 repository has longer entries.
    ///
    /// Git stores names composed (NFC), the file system keeps them as they were made, and APFS ignores case. So names are compared
    /// in one form; a pair that differs only in this counts as the same.
    static func tracks(_ relative: String, index: [UInt8]) -> Bool? {
        let wanted = folded(relative)
        guard !wanted.isEmpty else { return nil }
        return walk(index) { related($0, wanted) }
    }

    /// Every path in it, folded, and every folder above one. Nil like `tracks`.
    static func paths(_ index: [UInt8]) -> (files: Set<[UInt8]>, folders: Set<[UInt8]>)? {
        var (files, folders) = (Set<[UInt8]>(), Set<[UInt8]>())
        let done = walk(index) { name in
            guard let text = String(validating: name, as: UTF8.self) else { return nil }
            var f = folded(text)
            files.insert(f)
            while let slash = f.lastIndex(of: UInt8(ascii: "/")) {
                f = Array(f[..<slash])
                if !folders.insert(f).inserted { break }
            }
            return false
        }
        return done == nil ? nil : (files, folders)
    }

    /// Calls `visit` with each path until it says true (found) or nil (not understood).
    private static func walk(_ index: [UInt8], _ visit: (ArraySlice<UInt8>) -> Bool?) -> Bool? {
        guard checksum(index) != nil else { return nil }
        let b = Array(index.dropLast(20))
        guard b[0..<4].elementsEqual("DIRC".utf8), b[4] == 0, b[5] == 0, b[6] == 0, b[7] == 2 || b[7] == 3 else { return nil }
        let count = b[8..<12].reduce(0) { $0 << 8 | Int($1) }
        var at = 12
        for _ in 0..<count {
            // Times, device, inode, mode, owner, size: 40 bytes; hash: 20; flags: 2.
            guard at + 62 < b.count else { return nil }
            let mode = b[at + 24..<at + 28].reduce(0) { $0 << 8 | Int($1) }
            guard [0o100644, 0o100755, 0o120000, 0o160000, 0o040000].contains(mode) else { return nil }
            let flags = Int(b[at + 60]) << 8 | Int(b[at + 61])
            var start = at + 62
            if flags & 0x4000 != 0 {
                guard b[7] == 3 else { return nil }
                start += 2
            }
            guard start < b.count, let end = b[start...].firstIndex(of: 0), end > start, flags & 0xFFF == min(end - start, 0xFFF) else { return nil }
            // One to eight zero bytes fill the entry up to a multiple of eight.
            let next = at + (end - at) / 8 * 8 + 8
            guard next <= b.count, b[end..<next].allSatisfy({ $0 == 0 }) else { return nil }
            var name = b[start..<end]
            // A folder of a sparse index stands for everything in it.
            if name.last == UInt8(ascii: "/") { name = name.dropLast() }
            guard let found = visit(name) else { return nil }
            if found { return true }
            at = next
        }
        return extensionsAreKnown(b[at...]) ? false : nil
    }

    /// What follows the entries: a name of four letters, a length, the data. Git ignores one it does not know when the name begins
    /// with a capital letter; any other changes the meaning of the entries. Of these only `sdir` (sparse index) is understood here;
    /// `link` (split index) says that most entries are in another file.
    private static func extensionsAreKnown(_ rest: ArraySlice<UInt8>) -> Bool {
        var r = rest
        while !r.isEmpty {
            guard r.count >= 8, let first = r.first else { return false }
            guard UInt8(ascii: "A")...UInt8(ascii: "Z") ~= first || r.prefix(4).elementsEqual("sdir".utf8) else { return false }
            let length = r.dropFirst(4).prefix(4).reduce(0) { $0 << 8 | Int($1) }
            guard length <= r.count - 8 else { return false }
            r = r.dropFirst(8 + length)
        }
        return true
    }

    /// One is the other or lies in it. A tracked folder is an entry of its own only as a submodule or in a sparse index.
    private static func related(_ name: ArraySlice<UInt8>, _ wanted: [UInt8]) -> Bool? {
        if name.allSatisfy({ $0 < 0x80 }) {
            return contains(name.lazy.map { $0 >= 0x41 && $0 <= 0x5A ? $0 | 0x20 : $0 }, name.count, wanted)
        }
        guard let text = String(validating: name, as: UTF8.self) else { return nil }
        let f = folded(text)
        return contains(f, f.count, wanted)
    }

    private static func contains(_ name: some Sequence<UInt8>, _ count: Int, _ wanted: [UInt8]) -> Bool {
        let slash = UInt8(ascii: "/")
        var n = 0
        for c in name {
            if n == wanted.count { return c == slash }
            guard c == wanted[n] else { return false }
            n += 1
        }
        return n == wanted.count || wanted[n] == slash
    }

    static func folded(_ s: String) -> [UInt8] {
        Array(s.decomposedStringWithCanonicalMapping.folding(options: .caseInsensitive, locale: nil).precomposedStringWithCanonicalMapping.utf8)
    }
}
