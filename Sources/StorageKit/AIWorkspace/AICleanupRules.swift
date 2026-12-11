import Foundation

// M8-D Safe Cleanup Intelligence (D-183–D-188, docs/ai-workspace-intelligence.md §14).
// Native, auditable cleanup-planning rules compiled into the repository. Rules are never downloaded and
// never run vendor scripts. A rule only *describes* evidence; AI roots still authorize metadata inventory
// only (`AIStorageRootSpec.authorizes`), and nothing here can reach a cleanup executor.

/// Where a rule comes from. Synthetic rules exist only for tests and are always labelled in output.
public enum AIRuleOrigin: String, Sendable, Hashable, Codable {
    case repository
    case syntheticFixture = "synthetic-fixture"
}

/// What the vendor documents about removing the scope.
public enum AIRegenerability: String, Sendable, Hashable, Codable {
    /// Documented: removal loses nothing user-facing (logs, snapshots, legacy data).
    case documentedDisposable = "documented-disposable"
    /// Documented: the provider re-creates the data (re-fetched, refreshed).
    case documentedRegenerated = "documented-regenerated"
    /// The provider deletes the data itself on its own schedule.
    case providerManagedRetention = "provider-managed-retention"
    /// No documentation: a name such as cache, logs or tmp is never evidence.
    case undocumented
}

/// How a rule establishes that the scope is not in active use.
public enum AIActiveUseEvidence: Sendable, Hashable, Codable {
    /// Documented that the provider writes the scope only while it is in use, so no modification for at least
    /// `days` completed days is accepted as quiescence (synthetic fixtures only in M8-D).
    case modificationQuiescence(days: Int)
    /// Active use cannot be established with permitted evidence (no process or command-line inspection).
    case unverifiable(reason: String)
}

public struct AIRuleEvidence: Sendable, Hashable, Codable {
    public var source: String
    public var accessed: String
    public var appliesTo: String
    public var behavior: String
    public var regenerationGuaranteed: Bool
    public var possibleDataLoss: String
    public var activeUseRestriction: String
    public var limitation: String

    public init(source: String, accessed: String, appliesTo: String, behavior: String, regenerationGuaranteed: Bool,
                possibleDataLoss: String, activeUseRestriction: String, limitation: String) {
        self.source = source
        self.accessed = accessed
        self.appliesTo = appliesTo
        self.behavior = behavior
        self.regenerationGuaranteed = regenerationGuaranteed
        self.possibleDataLoss = possibleDataLoss
        self.activeUseRestriction = activeUseRestriction
        self.limitation = limitation
    }
}

/// Whether a rule can ever produce a verified planning candidate.
public enum AIRuleEligibility: Sendable, Hashable, Codable {
    /// Evidence is sufficient in principle; every requirement is still checked per observation.
    case candidate
    /// Documented, but not sufficient: findings stay review-only. Reasons are stable codes.
    case reviewOnly(reasons: [String])
}

/// One planning rule for exactly one (root, category) with an exact, documented scope.
public struct AICleanupRule: Sendable, Hashable, Codable {
    public var id: String
    public var origin: AIRuleOrigin
    public var rootID: String
    public var categoryID: String
    /// Exact relative paths below the root (documented names, never user data names).
    public var scope: [String]
    public var eligibility: AIRuleEligibility
    /// Exact writer versions the evidence applies to, for every variant that writes the root.
    public var validatedWriterVersions: [AIProviderVariant: [String]]
    public var minimumAgeDays: Int
    public var regenerability: AIRegenerability
    public var activeUse: AIActiveUseEvidence
    public var evidence: [AIRuleEvidence]

    public init(id: String, origin: AIRuleOrigin, rootID: String, categoryID: String, scope: [String],
                eligibility: AIRuleEligibility, validatedWriterVersions: [AIProviderVariant: [String]],
                minimumAgeDays: Int, regenerability: AIRegenerability, activeUse: AIActiveUseEvidence,
                evidence: [AIRuleEvidence]) {
        self.id = id
        self.origin = origin
        self.rootID = rootID
        self.categoryID = categoryID
        self.scope = scope
        self.eligibility = eligibility
        self.validatedWriterVersions = validatedWriterVersions
        self.minimumAgeDays = minimumAgeDays
        self.regenerability = regenerability
        self.activeUse = activeUse
        self.evidence = evidence
    }
}

/// The repository rule catalog. M8-D result: no real category has sufficient evidence, so every repository
/// rule is review-only (D-185). Rules record *why*, so a later milestone can revisit each one.
public enum AICleanupRuleCatalog {
    public static let revision = "m8d-2026-12-11"

    private static let claudeDirectory = "https://code.claude.com/docs/en/claude-directory"
    private static let claudeSetup = "https://code.claude.com/docs/en/setup"
    private static let accessed = "2026-12-11"
    private static let sharedWriters = "shared_root_writer_not_validated"
    private static let activeUnverifiable = AIActiveUseEvidence.unverifiable(
        reason: "a running session may write the scope; process inspection is not permitted")

    public static let repository: [AICleanupRule] = [
        AICleanupRule(
            id: "claude.debug-logs.v1", origin: .repository, rootID: "claude-home", categoryID: "claude.debug-logs",
            scope: ["debug"],
            eligibility: .reviewOnly(reasons: ["provider_manages_retention", sharedWriters, "active_use_unverified",
                                               "cleanup_planning_not_validated"]),
            validatedWriterVersions: [:], minimumAgeDays: 30, regenerability: .documentedDisposable,
            activeUse: activeUnverifiable,
            evidence: [AIRuleEvidence(
                source: claudeDirectory, accessed: accessed, appliesTo: "current documentation; no exact version stated",
                behavior: "per-session debug logs; deleting them loses nothing user-facing; swept automatically after cleanupPeriodDays (default 30)",
                regenerationGuaranteed: false, possibleDataLoss: "debug output of past sessions",
                activeUseRestriction: "written while a session with debug logging runs",
                limitation: "~/.claude is also written by Claude Desktop with its own bundled builds; the provider already removes old logs")]),
        AICleanupRule(
            id: "claude.shell-snapshots.v1", origin: .repository, rootID: "claude-home",
            categoryID: "claude.shell-snapshots", scope: ["shell-snapshots"],
            eligibility: .reviewOnly(reasons: ["provider_manages_retention", sharedWriters, "active_use_unverified",
                                               "cleanup_planning_not_validated"]),
            validatedWriterVersions: [:], minimumAgeDays: 30, regenerability: .documentedDisposable,
            activeUse: activeUnverifiable,
            evidence: [AIRuleEvidence(
                source: claudeDirectory, accessed: accessed, appliesTo: "current documentation; no exact version stated",
                behavior: "removed on clean exit; the sweep clears leftovers after a crash; nothing user-facing",
                regenerationGuaranteed: false, possibleDataLoss: "none documented",
                activeUseRestriction: "used by running sessions",
                limitation: "a snapshot of a running session cannot be told apart without process inspection")]),
        AICleanupRule(
            id: "claude.cache.v1", origin: .repository, rootID: "claude-home", categoryID: "claude.cache",
            scope: ["cache", "stats-cache.json"],
            eligibility: .reviewOnly(reasons: ["scope_not_fully_documented", sharedWriters,
                                               "cleanup_planning_not_validated"]),
            validatedWriterVersions: [:], minimumAgeDays: 30, regenerability: .undocumented,
            activeUse: activeUnverifiable,
            evidence: [AIRuleEvidence(
                source: claudeDirectory, accessed: accessed, appliesTo: "current documentation; no exact version stated",
                behavior: "only cache/changelog.md is documented (refreshed in the background); stats-cache.json holds /usage totals",
                regenerationGuaranteed: false, possibleDataLoss: "historical /usage totals (stats-cache.json)",
                activeUseRestriction: "not documented",
                limitation: "the cache directory as a whole is not described")]),
        AICleanupRule(
            id: "claude.cli-versions.v1", origin: .repository, rootID: "claude-cli-install",
            categoryID: "claude.cli-binaries", scope: ["versions"],
            eligibility: .reviewOnly(reasons: ["provider_manages_retention", "runtime_reference_unresolved",
                                               "cleanup_planning_not_validated"]),
            validatedWriterVersions: [:], minimumAgeDays: 30, regenerability: .providerManagedRetention,
            activeUse: .unverifiable(reason: "a running session may use an older build; process inspection is not permitted"),
            evidence: [AIRuleEvidence(
                source: claudeSetup, accessed: accessed, appliesTo: "native installer; no exact version stated",
                behavior: "the installer deletes old versions itself, keeping the two newest, the launcher target and any version a running session uses",
                regenerationGuaranteed: false, possibleDataLoss: "an older build a session or custom launcher still uses",
                activeUseRestriction: "versions of running sessions are kept by the installer",
                limitation: "with a custom launcher every version is kept; running sessions are not observable here")]),
    ]

    /// Stable fingerprint (rule identity, scope and eligibility) for plan staleness checks.
    public static func fingerprint(_ rules: [AICleanupRule]) -> String {
        AIStableHash.hex(rules.sorted { $0.id < $1.id }.map { r in
            let e: String
            switch r.eligibility {
            case .candidate: e = "candidate"
            case .reviewOnly(let reasons): e = "review:" + reasons.joined(separator: ",")
            }
            let v = r.validatedWriterVersions.keys.sorted().map { "\($0.rawValue)=\(r.validatedWriterVersions[$0]!.sorted().joined(separator: ","))" }
            return [r.id, r.origin.rawValue, r.rootID, r.categoryID, r.scope.joined(separator: ","), e,
                    v.joined(separator: ";"), String(r.minimumAgeDays)].joined(separator: "|")
        }.joined(separator: "\n"))
    }
}
