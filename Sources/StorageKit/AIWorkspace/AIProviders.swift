import Foundation

// M8-B AI Storage Intelligence (D-167–D-170, docs/ai-workspace-intelligence.md).
// Read-only, metadata-only. Nothing in this directory reads file contents of provider data, opens
// provider databases, reads process information or produces cleanup candidates.

/// AI development tool family. Only the three families validated in M8-A are supported.
public enum AIProviderFamily: String, Sendable, Hashable, Codable, CaseIterable, Comparable {
    case claude
    case cursor
    case codex

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    public var label: String {
        switch self {
        case .claude: "Claude"
        case .cursor: "Cursor / Grok Build"
        case .codex: "Codex"
        }
    }
}

/// One product variant of a family. Standalone CLIs and desktop builds are different variants even when
/// they share a data root.
public enum AIProviderVariant: String, Sendable, Hashable, Codable, CaseIterable, Comparable {
    case claudeCodeCLI = "claude-code-cli"
    case claudeDesktop = "claude-desktop"
    case cursorIDE = "cursor-ide"
    case codexCLI = "codex-cli"
    case codexDesktop = "codex-desktop"

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    public var family: AIProviderFamily {
        switch self {
        case .claudeCodeCLI, .claudeDesktop: .claude
        case .cursorIDE: .cursor
        case .codexCLI, .codexDesktop: .codex
        }
    }

    public var label: String {
        switch self {
        case .claudeCodeCLI: "Claude Code CLI"
        case .claudeDesktop: "Claude Desktop"
        case .cursorIDE: "Cursor / Grok Build"
        case .codexCLI: "Codex CLI"
        case .codexDesktop: "Codex Desktop"
        }
    }
}

/// Operations a root may be used for. AI provider roots authorize metadata inventory only (D-168,
/// restricted approval): never cleanup planning, execution, moves or content reads.
public enum AIRootOperation: String, Sendable, Hashable, Codable, CaseIterable {
    case metadataInventory = "metadata-inventory"
    case contentRead = "content-read"
    case cleanupPlanning = "cleanup-planning"
    case cleanupExecution = "cleanup-execution"
    case move
}

public enum AIRootKind: String, Sendable, Hashable, Codable {
    case directory
    case file
}

/// One fixed, home-relative AI provider root. Roots are compiled in; no command accepts a path.
public struct AIStorageRootSpec: Sendable, Hashable, Codable {
    public var id: String
    /// Path relative to the home directory (no `.`/`..`, never absolute).
    public var homeRelativePath: String
    public var kind: AIRootKind
    /// Variants that write this root. More than one means shared storage (counted once).
    public var owners: [AIProviderVariant]
    /// Path components below the root that form one aggregation group (0: whole root is one group).
    public var groupDepth: Int
    /// Class and category used for the root itself and for anything no rule matches.
    public var defaultCategory: AIArtifactCategory
    /// Rules matched against group keys (relative path prefixes). The strongest matching class wins.
    public var rules: [AIClassificationRule]
    /// Environment variable that can relocate this root for the provider (reported, never trusted).
    public var overrideVariable: String?

    public init(id: String, homeRelativePath: String, kind: AIRootKind, owners: [AIProviderVariant], groupDepth: Int,
                defaultCategory: AIArtifactCategory, rules: [AIClassificationRule] = [], overrideVariable: String? = nil) {
        self.id = id
        self.homeRelativePath = homeRelativePath
        self.kind = kind
        self.owners = owners.sorted()
        self.groupDepth = groupDepth
        self.defaultCategory = defaultCategory
        self.rules = rules
        self.overrideVariable = overrideVariable
    }

    public var family: AIProviderFamily { owners.first?.family ?? .claude }
    public var displayLocation: String { "~/" + homeRelativePath }

    /// Operation-specific authorization: metadata inventory only.
    public func authorizes(_ operation: AIRootOperation) -> Bool { operation == .metadataInventory }
}
