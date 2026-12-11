import Darwin
import Foundation
import SRMCore

// M8-D (D-186, D-187): runtime build observations, non-executable AI cleanup plan previews and the synthetic
// before/after verification model. Nothing here moves, deletes, trashes or executes anything.

// MARK: - Runtime builds

/// Observes runtime builds by directory listing and `lstat` only. Builds are never executed or opened.
public enum AIRuntimeInventory {
    static let maxEntries = 1_000

    public static func observe(homeDirectory: String, discoveries: [AIVariantDiscovery], reference: Date,
                               thresholdDays: Int) -> [AIRuntimeObservation] {
        let byVariant = Dictionary(discoveries.map { ($0.variant, $0) }, uniquingKeysWith: { a, _ in a })
        var out: [AIRuntimeObservation] = []
        let ref = reference.timeIntervalSince1970

        // Claude Code CLI native installer builds.
        let cli = byVariant[.claudeCodeCLI]
        let launcherTarget = cli?.installations.first { $0.kind == .nativeLauncher }?.version
        let cliEntries = list(homeDirectory + "/.local/share/claude/versions")
        let newestTwo = Set(cliEntries.map(\.name).sorted { $0.compare($1, options: .numeric) == .orderedDescending }.prefix(2))
        for e in cliEntries {
            var findings: [String] = []
            var reasons: [String] = []
            let older = e.modification.map { AIAgeThreshold.compare(modification: $0, reference: ref, days: thresholdDays) }
            if older == .older { findings.append("not_modified_within_selected_interval") }
            let disposition: AIReviewDisposition
            if e.type != "file" {
                disposition = .unknown
                reasons.append("unexpected_entry_type")
            } else if e.name == launcherTarget {
                disposition = .protected
                reasons.append("runtime_launcher_target")
            } else {
                disposition = .reviewRequired
                findings.append("historical_runtime_observed")
                if !newestTwo.contains(e.name) { findings.append("potentially_unreferenced_runtime") }
                reasons += ["runtime_reference_unresolved", "running_sessions_not_observable",
                            "provider_manages_retention"]
                if launcherTarget == nil { reasons.append("launcher_target_unknown") }
                if cli?.status == .notInstalled { findings.append("provider_installation_not_detected") }
            }
            if older == .older, disposition == .reviewRequired { reasons.append("age_alone_is_insufficient") }
            out.append(AIRuntimeObservation(variant: .claudeCodeCLI, location: "cli-native-versions", version: e.name,
                                            entryType: e.type, logicalBytes: e.logical, allocatedBytes: e.allocated,
                                            modificationAge: e.modification.map { ModificationAgeBucket.bucket(modification: $0, reference: ref) },
                                            olderThanThreshold: older.map { $0 == .older }, findings: findings.sorted(),
                                            reasons: Array(Set(reasons)).sorted(), disposition: disposition))
        }

        // Claude Desktop embedded builds (shared ~/.claude writers; their references are not observable).
        let desktop = byVariant[.claudeDesktop]
        for (rel, label) in [("Library/Application Support/Claude/claude-code", "desktop-embedded"),
                             ("Library/Application Support/Claude/claude-code-vm", "desktop-embedded-vm")] {
            for e in list(homeDirectory + "/" + rel) {
                var findings = ["embedded_runtime_observed"]
                if e.name != launcherTarget { findings.append("differs_from_cli_launcher_target") }
                if desktop?.status == .notInstalled { findings.append("provider_installation_not_detected") }
                let older = e.modification.map { AIAgeThreshold.compare(modification: $0, reference: ref, days: thresholdDays) }
                if older == .older { findings.append("not_modified_within_selected_interval") }
                out.append(AIRuntimeObservation(
                    variant: .claudeDesktop, location: label, version: e.name, entryType: e.type,
                    // Directories are not traversed here; their bytes are in the desktop category totals.
                    logicalBytes: e.type == "file" ? e.logical : nil, allocatedBytes: e.type == "file" ? e.allocated : nil,
                    modificationAge: e.modification.map { ModificationAgeBucket.bucket(modification: $0, reference: ref) },
                    olderThanThreshold: older.map { $0 == .older }, findings: findings.sorted(),
                    reasons: ["desktop_runtime_references_unresolved", "no_documented_removal_semantics",
                              "running_sessions_not_observable"],
                    disposition: .reviewRequired))
            }
        }
        return out
    }

    struct Entry { var name: String; var type: String; var logical: UInt64?; var allocated: UInt64?; var modification: Double? }

    /// Version-named children of one directory (never followed through symbolic links).
    static func list(_ path: String) -> [Entry] {
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | FileTreeScanner.oNoFollowAny)
        guard fd >= 0 else { return [] }
        guard let dir = fdopendir(fd) else { close(fd); return [] }
        defer { closedir(dir) }
        var out: [Entry] = []
        var n = 0
        while let e = readdir(dir), n < maxEntries {
            n += 1
            let p = UnsafeMutableRawPointer(e).advanced(by: MemoryLayout<dirent>.offset(of: \dirent.d_name)!)
                .assumingMemoryBound(to: CChar.self)
            let name = String(cString: p)
            guard AIProviderDiscovery.isVersion(name) else { continue }
            var st = stat()
            guard fstatat(dirfd(dir), name, &st, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
            let t: String
            switch st.st_mode & S_IFMT {
            case S_IFREG: t = "file"
            case S_IFDIR: t = "directory"
            case S_IFLNK: t = "symbolic_link"
            default: t = "other"
            }
            out.append(Entry(name: name, type: t, logical: UInt64(max(st.st_size, 0)),
                             allocated: UInt64(max(st.st_blocks, 0)) &* 512,
                             modification: st.st_mtimespec.tv_sec > 0 ? Double(st.st_mtimespec.tv_sec) : nil))
        }
        return out.sorted { $0.name.compare($1.name, options: .numeric) == .orderedAscending }
    }
}

// MARK: - Non-executable plan preview

public struct AIPlanEntry: Sendable, Hashable, Codable {
    public var observationID: String
    public var ruleID: String
    public var family: AIProviderFamily
    public var variants: [AIProviderVariant]
    public var observedVersions: [String: [String]]
    public var rootID: String
    public var rootLocation: String
    public var scope: [String]
    public var categoryID: String
    public var files: Int
    public var logicalBytes: UInt64?
    public var allocatedBytes: UInt64?
    public var privateBytes: UInt64?
    public var rootDevice: Int32?
    public var rootInode: UInt64?
    public var regenerability: AIRegenerability
    public var evidenceSources: [String]
    public var synthetic: Bool
}

/// Why a plan may no longer be used even as a preview.
public enum AIPlanStaleReason: String, Sendable, Hashable, Codable {
    case expired
    case ruleCatalogChanged = "rule_catalog_changed"
    case rootCatalogChanged = "root_catalog_changed"
    case writerVersionsChanged = "writer_versions_changed"
}

/// A read-only AI cleanup preview (D-186). It is a separate type from `CleanupPlan`, carries no
/// `CleanupOperation` or `CleanupTarget`, and cannot be converted into an approval: no executor accepts it.
public struct AICleanupPlanPreview: Sendable, Hashable, Codable {
    public static let currentSchemaVersion = 1
    public static let validitySeconds: TimeInterval = 15 * 60

    public var schemaVersion: Int
    public var kind: String
    public var planID: String
    public var createdAt: Date
    public var expiresAt: Date
    /// Always false; a decoded plan is forced back to false.
    public let executable: Bool
    /// Always `disabled`.
    public var executionCapability: String
    public var executionRefusal: String
    /// `candidates_present`, `no_eligible_candidates`, `unsupported`, `partial`, `not_evaluated`.
    public var status: String
    public var thresholdDays: Int
    public var ruleCatalogRevision: String
    public var ruleCatalogFingerprint: String
    public var rootCatalogRevision: String
    public var writerVersionsFingerprint: String
    public var entries: [AIPlanEntry]
    public var candidateCount: Int
    public var logicalBytes: Measured<UInt64>
    public var allocatedBytes: Measured<UInt64>
    public var privateBytes: Measured<UInt64>
    /// Observations left out, by disposition (review-required, protected, unknown are never planned).
    public var exclusions: AIReviewCounts
    public var protectionReasons: [String]
    public var estimatedEffects: [String]
    public var measurementUncertainty: [String]
    public var synthetic: Bool

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, kind, planID, createdAt, expiresAt, executable, executionCapability, executionRefusal, status,
             thresholdDays, ruleCatalogRevision, ruleCatalogFingerprint, rootCatalogRevision, writerVersionsFingerprint,
             entries, candidateCount, logicalBytes, allocatedBytes, privateBytes, exclusions, protectionReasons,
             estimatedEffects, measurementUncertainty, synthetic
    }

    init(planID: String, createdAt: Date, status: String, thresholdDays: Int, ruleCatalogRevision: String,
         ruleCatalogFingerprint: String, writerVersionsFingerprint: String, entries: [AIPlanEntry],
         estimate: AICandidateEstimate, exclusions: AIReviewCounts, protectionReasons: [String], synthetic: Bool) {
        schemaVersion = Self.currentSchemaVersion
        kind = "ai-cleanup-preview"
        self.planID = planID
        self.createdAt = createdAt
        expiresAt = createdAt.addingTimeInterval(Self.validitySeconds)
        executable = false
        executionCapability = "disabled"
        executionRefusal = "ai_cleanup_execution_not_authorized"
        self.status = status
        self.thresholdDays = thresholdDays
        self.ruleCatalogRevision = ruleCatalogRevision
        self.ruleCatalogFingerprint = ruleCatalogFingerprint
        rootCatalogRevision = AIRootCatalog.revision
        self.writerVersionsFingerprint = writerVersionsFingerprint
        self.entries = entries
        candidateCount = entries.count
        logicalBytes = estimate.logicalBytes
        allocatedBytes = estimate.allocatedBytes
        privateBytes = estimate.privateBytes
        self.exclusions = exclusions
        self.protectionReasons = protectionReasons
        estimatedEffects = ["no_operation_is_performed", "allocated_is_not_guaranteed_reclaim",
                            "trash_frees_no_space_until_emptied", "apfs_clones_and_snapshots_may_retain_space"]
        measurementUncertainty = ["concurrent_provider_writes", "hard_link_and_clone_sharing_unknowable",
                                  "volume_free_space_is_not_attributable"]
        self.synthetic = synthetic
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
        guard schemaVersion == Self.currentSchemaVersion else {
            throw DecodingError.dataCorruptedError(forKey: .schemaVersion, in: c,
                                                   debugDescription: "unsupported AI cleanup plan schema \(schemaVersion)")
        }
        kind = try c.decode(String.self, forKey: .kind)
        planID = try c.decode(String.self, forKey: .planID)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        expiresAt = try c.decode(Date.self, forKey: .expiresAt)
        executable = false
        executionCapability = "disabled"
        executionRefusal = "ai_cleanup_execution_not_authorized"
        status = try c.decode(String.self, forKey: .status)
        thresholdDays = try c.decode(Int.self, forKey: .thresholdDays)
        ruleCatalogRevision = try c.decode(String.self, forKey: .ruleCatalogRevision)
        ruleCatalogFingerprint = try c.decode(String.self, forKey: .ruleCatalogFingerprint)
        rootCatalogRevision = try c.decode(String.self, forKey: .rootCatalogRevision)
        writerVersionsFingerprint = try c.decode(String.self, forKey: .writerVersionsFingerprint)
        entries = try c.decode([AIPlanEntry].self, forKey: .entries)
        candidateCount = entries.count
        logicalBytes = try c.decode(Measured<UInt64>.self, forKey: .logicalBytes)
        allocatedBytes = try c.decode(Measured<UInt64>.self, forKey: .allocatedBytes)
        privateBytes = try c.decode(Measured<UInt64>.self, forKey: .privateBytes)
        exclusions = try c.decode(AIReviewCounts.self, forKey: .exclusions)
        protectionReasons = try c.decode([String].self, forKey: .protectionReasons)
        estimatedEffects = try c.decode([String].self, forKey: .estimatedEffects)
        measurementUncertainty = try c.decode([String].self, forKey: .measurementUncertainty)
        synthetic = try c.decode(Bool.self, forKey: .synthetic)
    }

    /// Every reason the preview is stale (empty = still current). Revalidation before any future execution
    /// is a separate, later contract (docs §14.8); this only says a preview must be regenerated.
    public func staleness(now: Date, ruleCatalogFingerprint current: String,
                          writerVersionsFingerprint writers: String) -> [AIPlanStaleReason] {
        var r: [AIPlanStaleReason] = []
        if now >= expiresAt || now < createdAt { r.append(.expired) }
        if current != ruleCatalogFingerprint { r.append(.ruleCatalogChanged) }
        if rootCatalogRevision != AIRootCatalog.revision { r.append(.rootCatalogChanged) }
        if writers != writerVersionsFingerprint { r.append(.writerVersionsChanged) }
        return r
    }
}

public enum AICleanupPlanner {
    /// Fingerprint of every writer version of the reviewed providers (a change invalidates a preview).
    public static func writerVersionsFingerprint(_ discoveries: [AIVariantDiscovery]) -> String {
        AIStableHash.hex(discoveries.sorted { $0.variant < $1.variant }
            .map { "\($0.variant.rawValue)=\($0.status.rawValue):\($0.writerVersions.joined(separator: ","))" }
            .joined(separator: "\n"))
    }

    /// Builds the preview from verified candidates only. Review-required, protected and unknown findings are
    /// counted as exclusions and never become entries.
    public static func plan(_ review: AICleanupReviewReport, rules: [AICleanupRule],
                            discoveries: [AIVariantDiscovery]) -> AICleanupPlanPreview {
        let candidates = review.artifacts.filter { $0.disposition == .verifiedCleanupCandidate }
        let ruleByID = Dictionary(rules.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let entries = candidates.compactMap { c -> AIPlanEntry? in
            guard let id = c.ruleID, let rule = ruleByID[id], case .candidate = rule.eligibility else { return nil }
            return AIPlanEntry(observationID: c.id, ruleID: id, family: c.family, variants: c.variants,
                               observedVersions: c.observedVersions, rootID: c.rootID, rootLocation: c.rootLocation,
                               scope: rule.scope, categoryID: c.categoryID, files: c.files, logicalBytes: c.logicalBytes,
                               allocatedBytes: c.allocatedBytes, privateBytes: c.privateBytes, rootDevice: c.rootDevice,
                               rootInode: c.rootInode, regenerability: rule.regenerability,
                               evidenceSources: rule.evidence.map(\.source), synthetic: rule.origin == .syntheticFixture)
        }
        var exclusions = review.counts
        exclusions.verifiedCandidates = 0
        let status: String
        switch review.estimate.status {
        case "evaluated": status = entries.isEmpty ? "no_eligible_candidates" : "candidates_present"
        default: status = review.estimate.status
        }
        let protectionReasons = Array(Set(review.artifacts.filter { $0.disposition != .verifiedCleanupCandidate }
            .flatMap(\.reasons))).sorted()
        let writers = writerVersionsFingerprint(discoveries.filter { review.families.contains($0.family) })
        let identity = [String(review.thresholdDays), review.reference.map { String($0.timeIntervalSince1970) } ?? "-",
                        review.ruleCatalogFingerprint, writers]
            + entries.map { "\($0.observationID)=\($0.allocatedBytes.map(String.init) ?? "-")" }
        return AICleanupPlanPreview(
            planID: "aiplan_" + AIStableHash.hex(identity.joined(separator: "\n")), createdAt: review.generatedAt,
            status: status, thresholdDays: review.thresholdDays, ruleCatalogRevision: review.ruleCatalogRevision,
            ruleCatalogFingerprint: review.ruleCatalogFingerprint, writerVersionsFingerprint: writers, entries: entries,
            estimate: review.estimate, exclusions: exclusions, protectionReasons: protectionReasons,
            synthetic: review.synthetic || entries.contains(where: \.synthetic))
    }
}

// MARK: - Before/after verification (synthetic fixtures only in M8-D)

public struct AIScopeMeasurement: Sendable, Hashable, Codable {
    public var takenAt: Date
    public var logicalBytes: UInt64?
    public var allocatedBytes: UInt64?
    public var volumeAvailableBytes: UInt64?
    public var complete: Bool

    public init(takenAt: Date, logicalBytes: UInt64?, allocatedBytes: UInt64?, volumeAvailableBytes: UInt64?, complete: Bool) {
        self.takenAt = takenAt
        self.logicalBytes = logicalBytes
        self.allocatedBytes = allocatedBytes
        self.volumeAvailableBytes = volumeAvailableBytes
        self.complete = complete
    }
}

public enum AIRemovalMode: String, Sendable, Hashable, Codable {
    case trash
    case permanent
}

/// Observed before/after effect of one hypothetical operation on a plan's scope. It never claims reclaimed
/// physical space: a Trash move frees nothing until the Trash is emptied, and the volume delta includes every
/// other writer on the volume.
public struct AICleanupVerification: Sendable, Hashable, Codable {
    public var planID: String
    public var mode: AIRemovalMode
    public var before: AIScopeMeasurement
    public var after: AIScopeMeasurement
    public var logicalDelta: AIByteDelta
    public var allocatedDelta: AIByteDelta
    public var volumeAvailableDelta: AIByteDelta
    /// `scope_reduced`, `scope_reduced_space_pending_trash`, `no_change`, `scope_grew`, `not_verifiable`.
    public var outcome: String
    public var reclaimedPhysicalSpace: String
    public var uncertainty: [String]
    public var synthetic: Bool

    public static func verify(planID: String, mode: AIRemovalMode, before: AIScopeMeasurement, after: AIScopeMeasurement,
                              concurrentActivity: Bool?, synthetic: Bool) -> AICleanupVerification {
        let logical = AIByteDelta.make(before.logicalBytes, after.logicalBytes)
        let allocated = AIByteDelta.make(before.allocatedBytes, after.allocatedBytes)
        let volume = AIByteDelta.make(before.volumeAvailableBytes, after.volumeAvailableBytes)
        var uncertainty = ["allocated_is_not_physical_reclaim", "apfs_clones_and_snapshots"]
        if concurrentActivity != false { uncertainty.append("concurrent_disk_activity_possible") }
        if mode == .trash { uncertainty.append("trash_retains_space_until_emptied") }
        let outcome: String
        if !before.complete || !after.complete || after.takenAt < before.takenAt || allocated.deltaBytes == nil {
            outcome = "not_verifiable"
            uncertainty.append("measurement_incomplete")
        } else if let d = allocated.deltaBytes, d < 0 {
            outcome = mode == .trash ? "scope_reduced_space_pending_trash" : "scope_reduced"
        } else if allocated.deltaBytes == 0 {
            outcome = "no_change"
        } else {
            outcome = "scope_grew"
        }
        // Physical reclaim is never claimed from these numbers.
        let reclaimed = mode == .trash ? "none_until_trash_emptied" : "not_established"
        return AICleanupVerification(planID: planID, mode: mode, before: before, after: after, logicalDelta: logical,
                                     allocatedDelta: allocated, volumeAvailableDelta: volume, outcome: outcome,
                                     reclaimedPhysicalSpace: reclaimed, uncertainty: uncertainty.sorted(),
                                     synthetic: synthetic)
    }
}
