import Foundation

/// Protection class of an AI provider artifact (D-169). Purpose classification only: it never authorizes
/// cleanup. Lower rank = stronger protection; when several rules match, the strongest class wins.
public enum AIArtifactClass: String, Sendable, Hashable, Codable, CaseIterable, Comparable {
    /// Credentials and security-sensitive artifacts (tokens, cookies, account state, configs that may hold secrets).
    case p0 = "P0"
    /// User data and AI sessions (transcripts, session databases, prompt history, user-generated outputs).
    case p1 = "P1"
    /// Recovery data, checkpoints and history.
    case p2 = "P2"
    /// Application state and configuration (extensions, bundled runtimes, VM images).
    case p3 = "P3"
    /// Verified regenerable cache. No M8-B rule assigns it: regenerability is not verified for any version.
    case p4 = "P4"
    /// Logs.
    case p5 = "P5"
    /// Temporary runtime artifacts.
    case p6 = "P6"
    /// Unknown or unverified.
    case px = "PX"

    var rank: Int {
        switch self {
        case .p0: 0
        case .p1: 1
        case .p2: 2
        case .p3: 3
        case .px: 4
        case .p5: 5
        case .p6: 6
        case .p4: 7
        }
    }

    /// Stronger protection sorts first.
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rank < rhs.rank }

    public var label: String {
        switch self {
        case .p0: "Credentials and security-sensitive"
        case .p1: "User data and AI sessions"
        case .p2: "Recovery data, checkpoints and history"
        case .p3: "Application state and configuration"
        case .p4: "Verified regenerable cache"
        case .p5: "Logs"
        case .p6: "Temporary runtime artifacts"
        case .px: "Unknown or unverified"
        }
    }
}

/// Where the purpose of a category comes from.
public enum AIEvidenceSource: String, Sendable, Hashable, Codable, Comparable {
    case officialDocumentation = "official-documentation"
    case vendorSource = "vendor-source"
    /// Filesystem layout observed on the reference Mac only (no vendor statement).
    case localObservation = "local-observation"

    var rank: Int {
        switch self {
        case .officialDocumentation: 0
        case .vendorSource: 1
        case .localObservation: 2
        }
    }

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rank < rhs.rank }
}

/// A stable, privacy-safe category (identifier, class and purpose). Raw provider file names never leave
/// the classifier; only category identifiers are reported.
public struct AIArtifactCategory: Sendable, Hashable, Codable {
    public var id: String
    public var artifactClass: AIArtifactClass
    public var purpose: String
    public var evidence: AIEvidenceSource

    public init(_ id: String, _ artifactClass: AIArtifactClass, _ purpose: String, _ evidence: AIEvidenceSource) {
        self.id = id
        self.artifactClass = artifactClass
        self.purpose = purpose
        self.evidence = evidence
    }
}

/// How a rule matches the first component(s) of a group key.
public enum AINameMatch: Sendable, Hashable, Codable {
    /// Exact relative path (one or more components, `/`-separated); also matches anything below it.
    case path(String)
    /// First component starts with the prefix.
    case prefix(String)
    /// First component ends with the suffix.
    case suffix(String)

    func matches(_ key: String) -> Bool {
        let first = key.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? key
        switch self {
        case .path(let p): return AIRootPolicy.isSameOrDescendant(key, of: p)
        case .prefix(let p): return first.hasPrefix(p)
        case .suffix(let s): return first.hasSuffix(s)
        }
    }
}

public struct AIClassificationRule: Sendable, Hashable, Codable {
    public var matches: [AINameMatch]
    public var category: AIArtifactCategory

    public init(_ matches: [AINameMatch], _ category: AIArtifactCategory) {
        self.matches = matches
        self.category = category
    }
}

/// M8-B disposition. There is no other value: every AI artifact is protected.
public enum AIArtifactDisposition: String, Sendable, Hashable, Codable {
    case protected
}

/// Deterministic classifier. Input is a group key (relative path prefix) of one root; output is one
/// category. It never looks at file contents, sizes or ages.
public enum AIArtifactClassifier {
    /// - conservative: set when a writer of the root has an unknown or untested version. Classes weaker than
    ///   P3 (logs, temporary artifacts) are then reported as PX; P0–P3 are kept, so protection never weakens.
    public static func category(for key: String, in root: AIStorageRootSpec, conservative: Bool) -> AIArtifactCategory {
        var chosen: AIArtifactCategory?
        if !key.isEmpty {
            for rule in root.rules where rule.matches.contains(where: { $0.matches(key) }) {
                if let c = chosen, c.artifactClass <= rule.category.artifactClass { continue }
                chosen = rule.category
            }
        }
        var result = chosen ?? root.defaultCategory
        // The default category of a root is an upper bound of protection for unmatched entries:
        // a rule may only strengthen it, never weaken it (for example credentials roots).
        if root.defaultCategory.artifactClass < result.artifactClass, root.defaultCategory.artifactClass != .px {
            result = root.defaultCategory
        }
        if conservative, result.artifactClass > .p3 && result.artifactClass != .px {
            result = AIArtifactCategory(result.id, .px,
                                        result.purpose + " (untested provider version: classified conservatively)",
                                        result.evidence)
        }
        return result
    }

    /// Every disposition is protected in M8-B, whatever the class.
    public static func disposition(for _: AIArtifactCategory) -> AIArtifactDisposition { .protected }
}
