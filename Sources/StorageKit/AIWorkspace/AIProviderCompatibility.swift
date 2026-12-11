import Foundation

public enum AICapability: String, Sendable, Hashable, Codable, CaseIterable, Comparable {
    case rootDiscovery = "root-discovery"
    case metadataInventory = "metadata-inventory"
    case artifactClassification = "artifact-classification"
    case projectAttribution = "project-attribution"
    case cleanupPlanning = "cleanup-planning"

    public static func < (lhs: Self, rhs: Self) -> Bool {
        allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
    }
}

public enum AICompatibilityStatus: String, Sendable, Hashable, Codable {
    case verified
    case partiallyVerified
    case untestedVersion
    case unsupported
    case notInstalled
    case inaccessible
}

public struct AICapabilityEvidence: Sendable, Hashable, Codable {
    public var capability: AICapability
    public var status: AICompatibilityStatus
    public var method: String
    public var limitation: String?

    public init(_ capability: AICapability, _ status: AICompatibilityStatus, _ method: String, _ limitation: String? = nil) {
        self.capability = capability
        self.status = status
        self.method = method
        self.limitation = limitation
    }
}

/// Static evidence for exact observed versions (D-170). No range is inferred from one version.
public struct AICompatibilityEntry: Sendable, Hashable, Codable {
    public var variant: AIProviderVariant
    /// Exact application or CLI versions the evidence applies to.
    public var validatedVersions: [String]
    /// Exact embedded runtime builds observed with the validated application (Claude Desktop).
    public var validatedRuntimeVersions: [String]
    public var validationDate: String
    public var evidenceSources: [String]
    public var knownLimitations: [String]
    public var capabilities: [AICapabilityEvidence]
}

/// Effective, capability-specific status of one installed variant.
public struct AIVariantCompatibility: Sendable, Hashable, Codable {
    public var variant: AIProviderVariant
    public var installedVersions: [String]
    public var validatedVersions: [String]
    public var validationDate: String?
    public var versionMatched: Bool
    public var capabilities: [AICapabilityEvidence]
    public var knownLimitations: [String]

    public func status(_ c: AICapability) -> AICompatibilityStatus {
        capabilities.first { $0.capability == c }?.status ?? .unsupported
    }
}

public enum AICompatibilityRegistry {
    private typealias E = AICapabilityEvidence

    private static let attributionUnsupported = E(.projectAttribution, .unsupported, "not implemented",
                                                  "probable attribution at most (Q-055); verified ownership is never produced")
    private static let cleanupUnsupported = E(.cleanupPlanning, .unsupported, "not implemented",
                                              "M8-D: every repository cleanup rule is review-only; no verified candidates (D-185)")
    /// Complete native M8-B run of every root of the family on the reference Mac (exact versions only).
    private static let nativeRunComplete = "native engine, complete run, reference Mac (macOS 27.2.1), 2026-12-11"
    /// The M8-B real-host run stopped (memory pressure) before these roots completed; fixtures only.
    private static let nativeRunPartial = "native engine on synthetic fixtures; real-host run stopped before these roots completed (pressure_unsafe), 2026-12-11"

    public static let entries: [AICompatibilityEntry] = [
        AICompatibilityEntry(
            variant: .claudeCodeCLI, validatedVersions: ["2.1.337"], validatedRuntimeVersions: [],
            validationDate: "2026-12-11",
            evidenceSources: ["https://code.claude.com/docs/en/claude-directory", "local observation (M8-A)"],
            knownLimitations: ["roots of other processes using CLAUDE_CONFIG_DIR are unknown",
                               "Claude Desktop writes the same root with its own bundled builds"],
            capabilities: [
                E(.rootDiscovery, .partiallyVerified, "official documentation + local observation",
                  "default location only; other processes' environment is unknown"),
                E(.metadataInventory, .verified, nativeRunComplete),
                E(.artifactClassification, .partiallyVerified, "official documentation", "undocumented entries are PX"),
                attributionUnsupported, cleanupUnsupported,
            ]),
        AICompatibilityEntry(
            variant: .claudeDesktop, validatedVersions: ["19.9903.1"], validatedRuntimeVersions: ["2.1.341", "2.1.345"],
            validationDate: "2026-12-11",
            evidenceSources: ["https://code.claude.com/docs/en/desktop (partial)", "local observation (M8-A)"],
            knownLimitations: ["desktop data root is not documented", "vm_bundles purpose is not documented (Q-056)"],
            capabilities: [
                E(.rootDiscovery, .partiallyVerified, "local observation", "desktop data roots are undocumented"),
                E(.metadataInventory, .verified, nativeRunComplete),
                E(.artifactClassification, .partiallyVerified, "local observation", "purposes are unverified"),
                attributionUnsupported, cleanupUnsupported,
            ]),
        AICompatibilityEntry(
            variant: .cursorIDE, validatedVersions: ["3.34.8"], validatedRuntimeVersions: [],
            validationDate: "2026-12-11",
            evidenceSources: ["local observation (M8-A); vendor documentation unreachable (Q-053)"],
            knownLimitations: ["every category is derived from filesystem observation only"],
            capabilities: [
                E(.rootDiscovery, .partiallyVerified, "local observation", "no vendor documentation (Q-053)"),
                E(.metadataInventory, .partiallyVerified, nativeRunPartial),
                E(.artifactClassification, .partiallyVerified, "local observation", "filesystem observation only (Q-053)"),
                attributionUnsupported, cleanupUnsupported,
            ]),
        AICompatibilityEntry(
            variant: .codexCLI, validatedVersions: ["0.177.0-alpha.2.1"], validatedRuntimeVersions: [],
            validationDate: "2026-12-11",
            evidenceSources: ["https://learn.chatgpt.com/docs/config-file/config-basic",
                              "github.com/openai/codex codex-rs/state (main, not the installed build)",
                              "local observation (M8-A)"],
            knownLimitations: ["installed build does not match a published tag (Q-054)",
                               "database file names carry generation suffixes"],
            capabilities: [
                E(.rootDiscovery, .partiallyVerified, "official documentation + local observation",
                  "CODEX_HOME of other processes is unknown"),
                E(.metadataInventory, .partiallyVerified, nativeRunPartial),
                E(.artifactClassification, .partiallyVerified, "official documentation + vendor source (main)",
                  "layout from main, not the installed build (Q-054)"),
                attributionUnsupported, cleanupUnsupported,
            ]),
        AICompatibilityEntry(
            variant: .codexDesktop, validatedVersions: ["26.1209.21633"], validatedRuntimeVersions: [],
            validationDate: "2026-12-11",
            evidenceSources: ["local observation (M8-A)"],
            knownLimitations: ["ships inside the ChatGPT application", "desktop data roots are undocumented"],
            capabilities: [
                E(.rootDiscovery, .partiallyVerified, "local observation", "desktop data roots are undocumented"),
                E(.metadataInventory, .partiallyVerified, nativeRunPartial),
                E(.artifactClassification, .partiallyVerified, "local observation", "purposes are unverified"),
                attributionUnsupported, cleanupUnsupported,
            ]),
    ]

    /// Effective status for a discovered variant. Unknown or different versions never inherit evidence.
    public static func evaluate(_ d: AIVariantDiscovery) -> AIVariantCompatibility {
        let entry = entries.first { $0.variant == d.variant }
        let installed = d.installations.compactMap(\.version)
        let runtimes = d.installations.flatMap(\.embeddedRuntimeVersions)
        func make(_ caps: [AICapabilityEvidence], matched: Bool) -> AIVariantCompatibility {
            AIVariantCompatibility(variant: d.variant, installedVersions: Array(Set(installed)).sorted(),
                                   validatedVersions: entry?.validatedVersions ?? [], validationDate: entry?.validationDate,
                                   versionMatched: matched, capabilities: caps,
                                   knownLimitations: entry?.knownLimitations ?? [])
        }
        if d.status == .notInstalled {
            return make(AICapability.allCases.map { E($0, .notInstalled, "discovery") }, matched: false)
        }
        guard let entry else {
            return make(AICapability.allCases.map { E($0, .unsupported, "no registry entry") }, matched: false)
        }
        let versionsKnown = !installed.isEmpty && d.status == .installed
        let appMatched = versionsKnown && installed.allSatisfy { entry.validatedVersions.contains($0) }
        // A different set of embedded runtime builds means unvalidated writers of a shared root.
        let runtimesMatched = runtimes.allSatisfy { entry.validatedRuntimeVersions.contains($0) }
        let matched = appMatched && runtimesMatched
        if matched { return make(entry.capabilities, matched: true) }
        let reason = !versionsKnown ? "installed version unavailable"
            : (!appMatched ? "installed version differs from validated \(entry.validatedVersions.joined(separator: ", "))"
                           : "embedded runtime builds differ from validated \(entry.validatedRuntimeVersions.joined(separator: ", "))")
        let caps = entry.capabilities.map { e -> AICapabilityEvidence in
            switch e.capability {
            case .projectAttribution, .cleanupPlanning: return e
            default: return E(e.capability, .untestedVersion, e.method, reason)
            }
        }
        return make(caps, matched: false)
    }
}
