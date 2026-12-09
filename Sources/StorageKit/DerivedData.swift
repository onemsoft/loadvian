import CryptoKit
import Darwin
import Foundation
import SRMCore

/// Maps DerivedData group keys (`<Project>-<hash>/Build/Products`, `ModuleCache.noindex`, ...) to categories.
public enum DerivedDataLayout {
    public static let categories: Set<StorageCategory> = [
        .derivedDataBuildProducts, .derivedDataIntermediates, .derivedDataIndex, .derivedDataLogs,
        .derivedDataPackages, .derivedDataSharedCaches, .derivedDataOther, .xctestResults,
    ]

    /// Top-level DerivedData entries that are shared by all projects (not attributable to one project).
    public static let sharedTopLevel: Set<String> = [
        "ModuleCache.noindex", "CompilationCache.noindex", "SDKStatCaches.noindex", "SDKExplicitPrecompiledModules",
        "SymbolCache.noindex", "ExplicitPrecompiledModules",
    ]

    /// Splits `<Name>-<28 lowercase letters>` into (name, hash).
    public static func projectDirectory(_ name: String) -> (project: String, hash: String)? {
        guard let dash = name.lastIndex(of: "-") else { return nil }
        let project = String(name[..<dash])
        let hash = String(name[name.index(after: dash)...])
        guard !project.isEmpty, hash.count == 28, hash.allSatisfy({ $0 >= "a" && $0 <= "z" }) else { return nil }
        return (project, hash)
    }

    public static func category(forGroupKey key: String) -> StorageCategory {
        let parts = key.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard let first = parts.first else { return .derivedDataOther }
        if sharedTopLevel.contains(first) { return .derivedDataSharedCaches }
        guard projectDirectory(first) != nil else { return .derivedDataOther }
        guard parts.count >= 2 else { return .derivedDataOther }
        switch parts[1] {
        case "Build":
            if parts.count >= 3 {
                switch parts[2] {
                case "Products": return .derivedDataBuildProducts
                case "Intermediates.noindex": return .derivedDataIntermediates
                default: return .derivedDataIntermediates
                }
            }
            return .derivedDataIntermediates
        case "Index.noindex", "Index": return .derivedDataIndex
        case "Logs":
            return parts.count >= 3 && parts[2] == "Test" ? .xctestResults : .derivedDataLogs
        case "TestResults": return .xctestResults
        case "SourcePackages": return .derivedDataPackages
        default: return .derivedDataOther
        }
    }
}

/// Read-only attribution of one DerivedData project directory.
public struct DerivedDataAttribution: Sendable, Hashable, Codable {
    public var directoryName: String
    public var projectLabel: String
    public var level: AttributionLevel
    public var notes: [StorageReasonCode]
    /// `LastAccessedDate` from `info.plist`, when present (Xcode bookkeeping; not proof of activity).
    public var lastAccessed: Date?
    /// Stable, non-reversible key of the workspace path (used to detect worktrees/duplicates without exposing paths).
    public var workspaceKey: String?

    public init(directoryName: String, projectLabel: String, level: AttributionLevel, notes: [StorageReasonCode],
                lastAccessed: Date?, workspaceKey: String?) {
        self.directoryName = directoryName
        self.projectLabel = projectLabel
        self.level = level
        self.notes = notes.sorted()
        self.lastAccessed = lastAccessed
        self.workspaceKey = workspaceKey
    }
}

/// Attributes DerivedData project directories to workspaces using only `info.plist`
/// (`WorkspacePath`, `LastAccessedDate`) and Xcode's directory-name hash.
///
/// Levels: `confirmed` when the directory hash equals the hash of the recorded workspace path;
/// `probable` when `info.plist` names a workspace whose file name matches but the hash does not;
/// `ambiguous` when several directories record the same workspace, or the names disagree;
/// `unknown` when `info.plist` is absent or unreadable. The workspace path is never printed, never
/// opened and never stat'ed (untrusted metadata is not followed).
public struct DerivedDataAttributor: Sendable {
    /// Maximum `info.plist` size read (bytes).
    public static let maxPlistBytes = 64 * 1024

    public init() {}

    public struct PlistFacts: Sendable, Hashable {
        public var workspacePath: String?
        public var lastAccessed: Date?
        public init(workspacePath: String?, lastAccessed: Date?) {
            self.workspacePath = workspacePath
            self.lastAccessed = lastAccessed
        }
    }

    /// Reads `<root>/<directory>/info.plist` without following symbolic links, bounded in size.
    public static func readFacts(rootPath: String, directoryName: String) -> PlistFacts? {
        guard !directoryName.contains("/"), directoryName != ".", directoryName != ".." else { return nil }
        let path = rootPath + "/" + directoryName + "/info.plist"
        let fd = open(path, O_RDONLY | O_CLOEXEC | FileTreeScanner.oNoFollowAny)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_size > 0,
              st.st_size <= off_t(maxPlistBytes) else { return nil }
        var data = Data(count: Int(st.st_size))
        let n = data.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
        guard n == Int(st.st_size) else { return nil }
        return facts(fromPlist: data)
    }

    public static func facts(fromPlist data: Data) -> PlistFacts? {
        guard let obj = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dict = obj as? [String: Any] else { return nil }
        return PlistFacts(workspacePath: dict["WorkspacePath"] as? String, lastAccessed: dict["LastAccessedDate"] as? Date)
    }

    /// Xcode's DerivedData directory hash of a workspace/project path (MD5, two 64-bit halves in base 26).
    public static func xcodeHash(ofPath path: String) -> String {
        let digest = Array(Insecure.MD5.hash(data: Data(path.utf8)))
        func half(_ bytes: ArraySlice<UInt8>) -> [Character] {
            var value = bytes.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            var out = [Character](repeating: "a", count: 14)
            for i in stride(from: 13, through: 0, by: -1) {
                out[i] = Character(UnicodeScalar(UInt8(value % 26) + 97))
                value /= 26
            }
            return out
        }
        return String(half(digest[0..<8]) + half(digest[8..<16]))
    }

    /// Short non-reversible key for grouping identical workspace paths in output.
    static func workspaceKey(_ path: String) -> String {
        String(StableHash.fnv1a64(path).prefix(12))
    }

    /// Attributes every project directory; `facts` maps directory name → plist facts (nil = no readable plist).
    public func attribute(directories: [String], facts: [String: PlistFacts?]) -> [DerivedDataAttribution] {
        var results: [DerivedDataAttribution] = []
        var byWorkspace: [String: Int] = [:]
        var byProject: [String: Set<String>] = [:]
        for name in directories {
            guard let parsed = DerivedDataLayout.projectDirectory(name) else { continue }
            let f = facts[name] ?? nil
            var notes: [StorageReasonCode] = []
            var level: AttributionLevel
            var key: String?
            if let path = f?.workspacePath, !path.isEmpty {
                key = Self.workspaceKey(path)
                byWorkspace[key!, default: 0] += 1
                byProject[parsed.project, default: []].insert(key!)
                if Self.xcodeHash(ofPath: path) == parsed.hash {
                    level = .confirmed
                    notes.append(.hashMatchesWorkspace)
                } else {
                    let base = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
                    if base == parsed.project {
                        level = .probable
                        notes.append(.hashUnverified)
                    } else {
                        level = .ambiguous
                        notes.append(.nameMismatch)
                    }
                }
            } else {
                level = .unknown
                notes.append(f == nil ? .infoPlistUnreadable : .workspacePathMissing)
            }
            results.append(DerivedDataAttribution(directoryName: name, projectLabel: parsed.project, level: level,
                                                  notes: notes, lastAccessed: f?.lastAccessed, workspaceKey: key))
        }
        // Several directories for one workspace path, or one project name across several workspaces (worktrees).
        return results.map { r in
            var r = r
            if let k = r.workspaceKey, (byWorkspace[k] ?? 0) > 1 {
                r.level = max(r.level, .ambiguous)
                r.notes = Array(Set(r.notes + [.duplicateWorkspace])).sorted()
            }
            if (byProject[r.projectLabel]?.count ?? 0) > 1 {
                r.notes = Array(Set(r.notes + [.multipleWorktreesOrCheckouts])).sorted()
            }
            return r
        }.sorted { $0.directoryName < $1.directoryName }
    }
}

/// Deterministic, dependency-free hashing for identifiers (not for security).
public enum StableHash {
    public static func fnv1a64(_ text: String) -> String {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in text.utf8 {
            h ^= UInt64(b)
            h = h &* 0x0000_0100_0000_01B3
        }
        let hex = String(h, radix: 16)
        return String(repeating: "0", count: 16 - hex.count) + hex
    }
}
