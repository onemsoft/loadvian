import Darwin
import Foundation

/// Resolution state of one AI root.
public enum AIRootResolution: String, Sendable, Hashable, Codable {
    case resolved
    case missing
    /// The root itself is a symbolic link: never followed, not scanned.
    case symbolicLink = "symbolic_link"
    /// The root exists with another type (a file where a directory is expected, or the reverse).
    case unexpectedType = "unexpected_type"
    /// A component of the path is a symbolic link or the path is otherwise not canonical.
    case notCanonical = "not_canonical"
    case inaccessible
    /// Same filesystem object as an earlier root (counted once, by that root).
    case duplicate
}

/// A resolved root ready for metadata inventory. `path` is absolute and canonical.
public struct AIResolvedRoot: Sendable, Hashable {
    public var spec: AIStorageRootSpec
    public var resolution: AIRootResolution
    public var path: String?
    public var device: Int32?
    public var inode: UInt64?
    /// Variants of every spec that resolved to this same object (shared storage).
    public var owners: [AIProviderVariant]
    /// Root id this one duplicates (`resolution == .duplicate`).
    public var duplicateOf: String?
    /// Root ids of other roots that contain this one (component-aware path containment).
    public var nestedIn: [String]
}

/// Outcome of evaluating a data-location environment variable of Loadvian's own process.
public enum AIOverrideStatus: String, Sendable, Hashable, Codable {
    case notSet = "not_set"
    /// Points at the default root itself: the default is the effective root for Loadvian's environment.
    case matchesDefault = "matches_default"
    /// A plausible location outside the supported root policy: reported, never scanned.
    case unsupported
    /// Unsafe (root, home, system path, other volume, relative, `..`, broad parent): rejected, never scanned.
    case rejectedUnsafe = "rejected_unsafe"
    /// Could not be resolved (missing or unreadable): never scanned.
    case unresolved
}

public struct AIEnvironmentOverride: Sendable, Hashable, Codable {
    public var variable: String
    public var status: AIOverrideStatus
    /// Machine-readable reason for `rejectedUnsafe` / `unsupported` / `unresolved`. The value itself is never reported.
    public var reason: String?

    public init(variable: String, status: AIOverrideStatus, reason: String? = nil) {
        self.variable = variable
        self.status = status
        self.reason = reason
    }
}

/// Root policy for AI provider storage (D-168, restricted): fixed roots, operation-specific authorization,
/// symlink-free canonical resolution, identity-based de-duplication and nesting detection.
public enum AIRootPolicy {
    /// Component-aware containment: `/a/bc` is not inside `/a/b`.
    public static func isSameOrDescendant(_ path: String, of ancestor: String) -> Bool {
        if path == ancestor { return true }
        let base = ancestor.hasSuffix("/") ? ancestor : ancestor + "/"
        return path.hasPrefix(base)
    }

    /// Resolves every spec below `homeDirectory` (canonical), then de-duplicates by `(st_dev, st_ino)` and
    /// records nesting. A root is never resolved through a symbolic link.
    public static func resolve(_ specs: [AIStorageRootSpec], homeDirectory: String) -> [AIResolvedRoot] {
        var out: [AIResolvedRoot] = []
        var firstByIdentity: [String: Int] = [:]
        for spec in specs {
            precondition(spec.authorizes(.metadataInventory))
            var r = AIResolvedRoot(spec: spec, resolution: .missing, path: nil, device: nil, inode: nil,
                                   owners: spec.owners, duplicateOf: nil, nestedIn: [])
            let (resolution, path, st) = resolveOne(spec, homeDirectory: homeDirectory)
            r.resolution = resolution
            if resolution == .resolved, let path, let st {
                r.path = path
                r.device = st.st_dev
                r.inode = st.st_ino
                let key = "\(st.st_dev):\(st.st_ino)"
                if let first = firstByIdentity[key] {
                    r.resolution = .duplicate
                    r.duplicateOf = out[first].spec.id
                    out[first].owners = Array(Set(out[first].owners + spec.owners)).sorted()
                } else {
                    firstByIdentity[key] = out.count
                }
            }
            out.append(r)
        }
        // Nesting among distinct resolved roots.
        let scannable = out.indices.filter { out[$0].resolution == .resolved }
        for i in scannable {
            for j in scannable where i != j {
                if let pi = out[i].path, let pj = out[j].path, pi != pj, isSameOrDescendant(pi, of: pj) {
                    out[i].nestedIn.append(out[j].spec.id)
                }
            }
            out[i].nestedIn.sort()
        }
        return out
    }

    static func resolveOne(_ spec: AIStorageRootSpec, homeDirectory: String) -> (AIRootResolution, String?, stat?) {
        let rel = spec.homeRelativePath
        guard !rel.isEmpty, !rel.hasPrefix("/"),
              !rel.split(separator: "/", omittingEmptySubsequences: false)
                  .contains(where: { $0 == ".." || $0 == "." || $0.isEmpty }) else {
            return (.notCanonical, nil, nil)
        }
        let expected = homeDirectory + "/" + rel
        var st = stat()
        if lstat(expected, &st) != 0 {
            switch errno {
            case ENOENT: return (.missing, nil, nil)
            case ENOTDIR: return (.notCanonical, nil, nil)
            default: return (.inaccessible, nil, nil)
            }
        }
        let type = st.st_mode & S_IFMT
        if type == S_IFLNK { return (.symbolicLink, nil, nil) }
        switch spec.kind {
        case .directory where type != S_IFDIR: return (.unexpectedType, nil, nil)
        case .file where type != S_IFREG: return (.unexpectedType, nil, nil)
        default: break
        }
        guard let r = realpath(expected, nil) else { return (.inaccessible, nil, nil) }
        defer { free(r) }
        return String(cString: r) == expected ? (.resolved, expected, st) : (.notCanonical, nil, nil)
    }

    /// System locations an override may never point into.
    static let systemPrefixes = ["/System", "/usr", "/bin", "/sbin", "/private", "/Library", "/Applications",
                                 "/Volumes", "/opt", "/etc", "/var", "/tmp", "/dev", "/cores", "/Network", "/Users/Shared"]

    /// Evaluates one environment variable of Loadvian's own process. An override never grants permission
    /// to scan anything: only the default root is ever scanned, and only when the override is absent or
    /// names that same root. The value is never reported.
    public static func evaluateOverride(variable: String, value: String?, defaultRelativePath: String,
                                        homeDirectory: String) -> AIEnvironmentOverride {
        guard let value else { return AIEnvironmentOverride(variable: variable, status: .notSet) }
        func reject(_ reason: String) -> AIEnvironmentOverride {
            AIEnvironmentOverride(variable: variable, status: .rejectedUnsafe, reason: reason)
        }
        let trimmed = value.hasSuffix("/") && value.count > 1 ? String(value.dropLast()) : value
        guard !trimmed.isEmpty else { return reject("empty") }
        guard trimmed.hasPrefix("/") else { return reject("not_absolute") }
        if trimmed == "/" { return reject("filesystem_root") }
        let parts = trimmed.split(separator: "/", omittingEmptySubsequences: false).dropFirst()
        if parts.contains(where: { $0 == "." || $0 == ".." || $0.isEmpty }) { return reject("not_canonical") }
        if isSameOrDescendant(homeDirectory, of: trimmed) { return reject("home_or_parent_of_home") }
        guard isSameOrDescendant(trimmed, of: homeDirectory) else {
            return reject(systemPrefixes.contains(where: { isSameOrDescendant(trimmed, of: $0) })
                          ? "system_location" : "outside_home")
        }
        let expected = homeDirectory + "/" + defaultRelativePath
        guard let r = realpath(trimmed, nil) else {
            return AIEnvironmentOverride(variable: variable, status: .unresolved, reason: "not_resolvable")
        }
        let canonical = String(cString: r)
        free(r)
        if canonical != trimmed { return reject("symbolic_link_in_path") }
        if canonical == expected { return AIEnvironmentOverride(variable: variable, status: .matchesDefault) }
        var st = stat()
        var home = stat()
        if lstat(canonical, &st) == 0, lstat(homeDirectory, &home) == 0, st.st_dev != home.st_dev {
            return reject("other_volume")
        }
        return AIEnvironmentOverride(variable: variable, status: .unsupported, reason: "outside_supported_roots")
    }
}
