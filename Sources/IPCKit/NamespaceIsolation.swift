import Darwin
import Foundation

// Moved from SRMDaemon in M8-C (D-177) so that offline store access by the CLI reuses the same
// test/production separation. Behaviour unchanged.
/// Physical separation of test and production authority state (F-05). A test namespace must use
/// explicit state and runtime directories that are neither a production default location, nor
/// inside one, nor containing one, after canonicalisation (symlinks, `.`/`..`, trailing slashes) and,
/// on case-insensitive volumes, case folding (C-002).
/// The namespace label stored in SQLite and the client handshake check remain as further layers.
public enum NamespaceIsolation {
    public struct ProductionPaths: Sendable, Hashable {
        public var stateDirectory: String
        public var runtimeDirectory: String
        /// Further production territory: the pre-rename state, product and runtime folders (D-115).
        public var additionalDirectories: [String]

        public init(stateDirectory: String, runtimeDirectory: String, additionalDirectories: [String] = []) {
            self.stateDirectory = stateDirectory
            self.runtimeDirectory = runtimeDirectory
            self.additionalDirectories = additionalDirectories
        }

        public static var system: ProductionPaths {
            let legacyState = LegacyPaths.stateDirectory()
            return ProductionPaths(stateDirectory: SRMPaths.defaultStateDirectory(),
                                   runtimeDirectory: SRMPaths.defaultRuntimeDirectory(),
                                   additionalDirectories: [legacyState, (legacyState as NSString).deletingLastPathComponent,
                                                           LegacyPaths.runtimeDirectory()])
        }
    }

    public enum Rejection: Error, Sendable, Hashable, CustomStringConvertible {
        case relativePath(String)
        case overlapsProduction(which: String)
        case stateRuntimeOverlap
        case unresolvablePath(String)

        public var description: String {
            switch self {
            case .relativePath: "test namespace directories must be absolute paths"
            case .overlapsProduction(let w): "test namespace \(w) directory overlaps a production location"
            case .stateRuntimeOverlap: "test namespace state and runtime directories must not contain each other"
            case .unresolvablePath: "test namespace path contains a component that cannot be resolved (dangling symlink?)"
            }
        }
    }

    /// Canonical form: the deepest existing ancestor is resolved with `realpath` (symlinks such as
    /// /tmp → /private/tmp), the remaining components are appended; `.`/`..` are normalised.
    /// Returns nil if a component exists but cannot be resolved (for example a dangling symlink,
    /// which could later be pointed at a production location).
    public static func canonical(_ path: String) -> String? {
        let standardized = (path as NSString).standardizingPath
        var head = standardized
        var tail: [String] = []
        while !head.isEmpty, head != "/" {
            if let resolved = realpath(head, nil) {
                defer { free(resolved) }
                let base = String(cString: resolved)
                return tail.isEmpty ? base : base + "/" + tail.reversed().joined(separator: "/")
            }
            var st = stat()
            if lstat(head, &st) == 0 { return nil } // exists but does not resolve
            tail.append((head as NSString).lastPathComponent)
            head = (head as NSString).deletingLastPathComponent
        }
        return "/" + tail.reversed().joined(separator: "/")
    }

    /// Whether the volume holding `path` (its deepest existing ancestor) compares names case-sensitively.
    /// Anything that cannot be determined counts as case-insensitive (fail closed: more overlaps).
    public static func isCaseSensitive(_ path: String) -> Bool {
        var head = (path as NSString).standardizingPath
        while true {
            var st = stat()
            if lstat(head, &st) == 0 { return pathconf(head, _PC_CASE_SENSITIVE) == 1 }
            guard !head.isEmpty, head != "/" else { return false }
            head = (head as NSString).deletingLastPathComponent
        }
    }

    /// Comparison key for a canonical path (C-002). APFS and HFS+ treat Unicode-equivalent names as the
    /// same name, and on a case-insensitive volume also differently capitalised names, including
    /// components that do not exist yet (they are created on the volume of their existing ancestor).
    public static func comparisonKey(_ path: String, foldCase: Bool) -> String {
        let normalized = path.decomposedStringWithCanonicalMapping
        return foldCase ? normalized.folding(options: [.caseInsensitive], locale: nil) : normalized
    }

    /// Containment in either direction (or equality). Case is folded unless both paths live on
    /// case-sensitive volumes.
    public static func overlaps(_ a: String, _ b: String) -> Bool {
        let fold = !(isCaseSensitive(a) && isCaseSensitive(b))
        let x = comparisonKey(a, foldCase: fold)
        let y = comparisonKey(b, foldCase: fold)
        return x == y || x.hasPrefix(y.hasSuffix("/") ? y : y + "/") || y.hasPrefix(x.hasSuffix("/") ? x : x + "/")
    }

    /// `runtimeDirectory` nil checks the state directory only (`loadviand recover`).
    public static func validateTest(stateDirectory: String, runtimeDirectory: String?,
                                    production: ProductionPaths) throws(Rejection) {
        for p in [stateDirectory] + [runtimeDirectory].compactMap({ $0 }) where !p.hasPrefix("/") {
            throw .relativePath(p)
        }
        func resolve(_ p: String) throws(Rejection) -> String {
            guard let c = canonical(p) else { throw .unresolvablePath(p) }
            return c
        }
        let state = try resolve(stateDirectory)
        var runtime: String?
        if let r = runtimeDirectory { runtime = try resolve(r) }
        // Production locations that cannot be resolved are compared in their standardised form.
        let prod = ([production.stateDirectory, production.runtimeDirectory,
                    // The whole product folder under Application Support is production territory.
                    (production.stateDirectory as NSString).deletingLastPathComponent] + production.additionalDirectories).map {
            canonical($0) ?? ($0 as NSString).standardizingPath
        }
        for p in prod {
            if overlaps(state, p) { throw .overlapsProduction(which: "state") }
            if let runtime, overlaps(runtime, p) { throw .overlapsProduction(which: "runtime") }
        }
        if let runtime, overlaps(state, runtime) { throw .stateRuntimeOverlap }
    }
}
