import Darwin
import Foundation
import SRMCore

// M8-D (D-183): deterministic, read-only review of AI provider storage. Detection, review, planning and
// execution stay separate: a review never authorizes anything, old age alone never makes a candidate, and
// unknown or review-required findings never enter a plan.

/// Final review disposition. Stronger protection sorts first.
public enum AIReviewDisposition: String, Sendable, Hashable, Codable, CaseIterable, Comparable {
    case protected
    case unknown
    case reviewRequired = "review_required"
    /// Every requirement of D-185 is met. Still non-executable in M8-D.
    case verifiedCleanupCandidate = "verified_cleanup_candidate"

    public static func < (lhs: Self, rhs: Self) -> Bool {
        allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
    }
}

/// Age evidence of one scope at the requested threshold (regular files, modification time only).
public struct AIAgeEvidence: Sendable, Hashable, Codable {
    public var thresholdDays: Int
    public var olderFiles: Int
    public var olderAllocatedBytes: UInt64
    public var notOlderFiles: Int
    /// Missing, invalid or future-dated modification times: never old, never recent.
    public var uncertainFiles: Int
    public var futureDatedFiles: Int
    /// Newest modification of any entry in the scope (directories included), as an age bucket.
    public var newestModification: ModificationAgeBucket?
    public var entirelyOlder: Bool
    /// Always `modification-time`.
    public var basis: String

    static func make(_ tally: GroupTally, thresholdDays: Int, reference: Double?) -> AIAgeEvidence? {
        guard let h = tally.age, let t = h.threshold, t.days == thresholdDays, !t.mismatched else { return nil }
        let newestBucket = reference.flatMap { ref in tally.newestModification.map {
            ModificationAgeBucket.bucket(modification: $0, reference: ref) } }
        var newestOlder = false
        if let ref = reference, let m = tally.newestModification {
            newestOlder = AIAgeThreshold.compare(modification: m, reference: ref, days: thresholdDays) == .older
        }
        return AIAgeEvidence(thresholdDays: thresholdDays, olderFiles: t.older.files, olderAllocatedBytes: t.older.allocatedBytes,
                             notOlderFiles: t.notOlder.files, uncertainFiles: t.unknown.files,
                             futureDatedFiles: h.futureDatedFiles, newestModification: newestBucket,
                             entirelyOlder: t.entirelyOlder && newestOlder, basis: "modification-time")
    }
}

/// One reviewed artifact scope: a category within one root (aggregated; raw names are never reported).
public struct AIArtifactObservation: Sendable, Hashable, Codable {
    public var id: String
    public var family: AIProviderFamily
    public var variants: [AIProviderVariant]
    /// Versions observed for every writer of the root (unknown versions are listed as `unknown`).
    public var observedVersions: [String: [String]]
    public var rootID: String
    public var rootLocation: String
    public var categoryID: String
    public var artifactClass: AIArtifactClass
    public var purpose: String
    public var groupCount: Int
    public var files: Int
    public var logicalBytes: UInt64?
    public var allocatedBytes: UInt64?
    public var privateBytes: UInt64?
    public var measurementComplete: Bool
    public var age: AIAgeEvidence?
    public var classificationEvidence: AIEvidenceSource
    public var conservativeClassification: Bool
    /// `single_writer`, `shared_writers`, `writer_not_installed`, `writer_version_unknown`.
    public var ownership: String
    public var regenerability: AIRegenerability
    /// `unverifiable`, `quiescent_by_rule`, `not_evaluated`.
    public var activeUse: String
    public var ruleID: String?
    /// Descriptive evidence only (for example `not_modified_within_selected_interval`). Never authorization.
    public var findings: [String]
    /// Stable codes explaining the disposition.
    public var reasons: [String]
    public var disposition: AIReviewDisposition
    public var synthetic: Bool
    /// Filesystem identity of the root (for later revalidation; never a path).
    public var rootDevice: Int32?
    public var rootInode: UInt64?
    /// Exact documented scope paths (from the rule) for candidates.
    public var scope: [String]
}

/// One installed or leftover runtime build.
public struct AIRuntimeObservation: Sendable, Hashable, Codable {
    public var variant: AIProviderVariant
    /// `cli-native-versions`, `desktop-embedded`, `desktop-embedded-vm`.
    public var location: String
    public var version: String
    public var entryType: String
    public var logicalBytes: UInt64?
    public var allocatedBytes: UInt64?
    public var modificationAge: ModificationAgeBucket?
    public var olderThanThreshold: Bool?
    public var findings: [String]
    public var reasons: [String]
    public var disposition: AIReviewDisposition
}

/// Installation versus data presence of one variant (a missing bundle is never proof of uninstallation).
public struct AIProviderPresence: Sendable, Hashable, Codable {
    public var variant: AIProviderVariant
    /// `installed`, `installed_version_unknown`, `installation_not_detected`.
    public var installation: String
    public var dataPresent: Bool
    public var dataRoots: [String]
    /// Roots this variant shares with another variant that is installed.
    public var sharedWithInstalled: [AIProviderVariant]
    public var allocatedBytes: UInt64?
    public var findings: [String]
    public var reasons: [String]
    public var disposition: AIReviewDisposition
}

/// Workspace-level evidence reused from M8-C attribution. Always review-only (D-188).
public struct AIWorkspaceReview: Sendable, Hashable, Codable {
    /// `registered-project` or `unattributed`.
    public var kind: String
    public var projectID: String?
    public var displayName: String?
    public var family: AIProviderFamily?
    public var attribution: AIAttributionState
    public var allocatedBytes: UInt64
    public var entries: Int
    public var findings: [String]
    public var reasons: [String]
    public var disposition: AIReviewDisposition
}

/// Candidate size estimate. Bytes exist only for verified candidates (`status == evaluated`).
public struct AICandidateEstimate: Sendable, Hashable, Codable {
    /// `evaluated`, `partial`, `not_evaluated`, `unsupported`.
    public var status: String
    public var candidateCount: Int
    public var logicalBytes: Measured<UInt64>
    public var allocatedBytes: Measured<UInt64>
    public var privateBytes: Measured<UInt64>
    public var detail: String
    public var notes: [String]
}

public struct AIReviewCounts: Sendable, Hashable, Codable {
    public var verifiedCandidates = 0
    public var reviewRequired = 0
    public var protected = 0
    public var unknown = 0

    mutating func count(_ d: AIReviewDisposition) {
        switch d {
        case .verifiedCleanupCandidate: verifiedCandidates += 1
        case .reviewRequired: reviewRequired += 1
        case .protected: protected += 1
        case .unknown: unknown += 1
        }
    }
}

public struct AICleanupReviewReport: Sendable, Hashable, Codable {
    /// Always `read_only_review`.
    public var mode: String
    public var generatedAt: Date
    public var reference: Date?
    public var thresholdDays: Int
    public var thresholdPreset: Bool
    public var families: [AIProviderFamily]
    public var scanPerformed: Bool
    public var scanCompleteness: ScanCompleteness
    public var refusal: String?
    public var ruleCatalogRevision: String
    public var ruleCatalogFingerprint: String
    public var rootCatalogRevision: String
    public var artifacts: [AIArtifactObservation]
    public var runtimes: [AIRuntimeObservation]
    public var providers: [AIProviderPresence]
    public var workspaces: [AIWorkspaceReview]
    public var counts: AIReviewCounts
    public var estimate: AICandidateEstimate
    public var truncated: Bool
    public var maxObservations: Int
    /// True when any rule or observation came from a synthetic fixture.
    public var synthetic: Bool
    public var limitations: [String]

    public static let standardLimitations = [
        "modification_age_is_not_last_use", "age_alone_never_authorizes_cleanup",
        "missing_path_is_not_abandonment", "installation_detection_is_location_based",
        "attribution_is_probable_at_most", "allocated_is_not_reclaimable", "execution_not_authorized_m8d",
    ]
}

/// Builds the review from the same discovery, resolution and scan data as `AIStorageReportBuilder`.
public enum AICleanupReviewBuilder {
    public static let maxObservations = 512

    public struct Input: Sendable {
        public var report: AIStorageReportBuilder.Input
        public var thresholdDays: Int
        public var rules: [AICleanupRule]
        public var runtimes: [AIRuntimeObservation]

        public init(report: AIStorageReportBuilder.Input, thresholdDays: Int,
                    rules: [AICleanupRule] = AICleanupRuleCatalog.repository, runtimes: [AIRuntimeObservation] = []) {
            self.report = report
            self.thresholdDays = thresholdDays
            self.rules = rules
            self.runtimes = runtimes
        }
    }

    public static func review(_ input: Input) -> AICleanupReviewReport {
        let base = input.report
        let wanted = base.families.isEmpty ? Set(AIProviderFamily.allCases) : base.families
        let discoveries = base.discoveries.filter { wanted.contains($0.family) }
        let byVariant = Dictionary(discoveries.map { ($0.variant, $0) }, uniquingKeysWith: { a, _ in a })
        let compat = byVariant.mapValues { AICompatibilityRegistry.evaluate($0) }
        let reference = base.ageReference?.timeIntervalSince1970
        let scans = Dictionary((base.scans ?? []).map { ($0.rootID, $0.result) }, uniquingKeysWith: { a, _ in a })
        let roots = base.roots.filter { wanted.contains($0.spec.family) }
        let privateMeasured = base.budget.measurePrivateSize

        // MARK: Artifacts
        var artifacts: [AIArtifactObservation] = []
        for root in roots where root.resolution == .resolved {
            guard let r = scans[root.spec.id] else { continue }
            let cons = root.owners.contains { v in
                guard let c = compat[v] else { return false }
                let s = c.status(.artifactClassification)
                return s != .verified && s != .partiallyVerified
            }
            let rootComplete = StorageInventoryBuilder.completeness(of: r).status == .complete
            let groupsTruncated = r.groups.keys.contains(TreeScanResult.otherGroupKey())
            struct Acc { var category: AIArtifactCategory; var tally = GroupTally(); var groups = 0; var protectedDescendant = false }
            var byCategory: [String: Acc] = [:]
            for (key, tally) in r.groups {
                let cat = AIArtifactClassifier.category(for: key, in: root.spec, conservative: cons)
                var acc = byCategory[cat.id + "|" + cat.artifactClass.rawValue] ?? Acc(category: cat)
                acc.tally.merge(tally)
                acc.groups += 1
                if hasStrongerDescendantRule(key: key, than: cat.artifactClass, in: root.spec) { acc.protectedDescendant = true }
                byCategory[cat.id + "|" + cat.artifactClass.rawValue] = acc
            }
            for acc in byCategory.values {
                artifacts.append(evaluate(root: root, category: acc.category, tally: acc.tally, groups: acc.groups,
                                          protectedDescendant: acc.protectedDescendant, conservative: cons,
                                          rootComplete: rootComplete, groupsTruncated: groupsTruncated,
                                          byVariant: byVariant, rules: input.rules, threshold: input.thresholdDays,
                                          reference: reference, privateMeasured: privateMeasured))
            }
        }
        artifacts.sort { ($0.family, $0.rootID, $0.disposition, $0.categoryID) < ($1.family, $1.rootID, $1.disposition, $1.categoryID) }

        // MARK: Providers (installation versus data)
        let installed = Set(discoveries.filter { $0.status != .notInstalled }.map(\.variant))
        let providers = discoveries.sorted { $0.variant < $1.variant }.map { d -> AIProviderPresence in
            let own = roots.filter { $0.spec.owners.contains(d.variant) && $0.resolution != .missing }
            let present = own.filter { $0.resolution == .resolved || $0.resolution == .duplicate }
            let shared = Set(own.flatMap(\.owners)).subtracting([d.variant]).intersection(installed).sorted()
            var bytes: UInt64? = 0
            for root in present where root.resolution == .resolved {
                guard let b = bytes, let t = scans[root.spec.id], StorageInventoryBuilder.completeness(of: t).status == .complete
                else { bytes = nil; continue }
                bytes = b.addingReportingOverflow(t.total.allocatedBytes).overflow ? nil : b + t.total.allocatedBytes
            }
            if present.isEmpty { bytes = nil }
            let classes = artifacts.filter { a in present.contains { $0.spec.id == a.rootID } }.map(\.artifactClass)
            var findings: [String] = []
            var reasons: [String] = []
            let installation: String
            switch d.status {
            case .installed: installation = "installed"
            case .installedVersionUnknown: installation = "installed_version_unknown"
            case .notInstalled: installation = "installation_not_detected"
            }
            if d.status == .notInstalled && !present.isEmpty {
                findings.append("provider_data_without_detected_installation")
                reasons.append("absence_is_not_deletion_authorization")
                if !d.notes.isEmpty || d.variant == .claudeCodeCLI || d.variant == .codexCLI {
                    reasons.append("installation_detection_limited")
                }
            }
            if !shared.isEmpty { findings.append("shared_with_installed_variant") }
            if d.status == .installedVersionUnknown { findings.append("installed_version_unknown") }
            let disposition: AIReviewDisposition
            if present.isEmpty {
                disposition = .reviewRequired
                reasons.append("no_data_present")
            } else if classes.contains(where: { $0 <= .p3 }) {
                disposition = .protected
                reasons.append("contains_protected_classes")
            } else if classes.contains(.px) || classes.isEmpty {
                disposition = .unknown
                reasons.append("contains_unknown_artifacts")
            } else {
                disposition = .reviewRequired
            }
            return AIProviderPresence(variant: d.variant, installation: installation, dataPresent: !present.isEmpty,
                                      dataRoots: present.map(\.spec.id).sorted(), sharedWithInstalled: shared,
                                      allocatedBytes: bytes, findings: findings, reasons: Array(Set(reasons)).sorted(),
                                      disposition: disposition)
        }

        // MARK: Workspaces (M8-C attribution at the requested interval)
        var workspaces: [AIWorkspaceReview] = []
        if base.scans != nil {
            let familyComplete = Dictionary(wanted.map { f in
                (f, roots.filter { $0.spec.family == f && $0.resolution == .resolved }.allSatisfy { root in
                    scans[root.spec.id].map { StorageInventoryBuilder.completeness(of: $0).status == .complete } ?? false })
            }, uniquingKeysWith: { a, _ in a })
            let attribution = AIAttributionEngine.attribute(roots: roots, scans: scans, families: wanted.sorted(),
                                                            familyComplete: familyComplete, projects: base.projects,
                                                            reference: base.ageReference ?? base.now,
                                                            inactivityRangeDays: input.thresholdDays)
            for p in attribution.projects {
                var findings = p.observations.map(\.rawValue)
                if let i = findings.firstIndex(of: AIWorkspaceObservation.notModifiedWithinRange.rawValue) {
                    findings[i] = "not_modified_within_selected_interval"
                }
                var reasons = ["attribution_is_probable_at_most", "workspace_findings_are_review_only"]
                if p.rootAvailability != .available { reasons.append("missing_path_is_not_abandonment") }
                if p.observations.contains(.ambiguousOwnership) { reasons.append("encoding_collision") }
                workspaces.append(AIWorkspaceReview(kind: "registered-project", projectID: p.projectID, displayName: p.displayName,
                                                    family: nil, attribution: p.state, allocatedBytes: p.amount.allocatedBytes,
                                                    entries: p.amount.entries, findings: findings.sorted(),
                                                    reasons: reasons.sorted(), disposition: .reviewRequired))
            }
            for f in attribution.families {
                guard let s = f.states.first(where: { $0.state == .unattributed }), s.amount.entries > 0 else { continue }
                workspaces.append(AIWorkspaceReview(kind: "unattributed", projectID: nil, displayName: nil, family: f.family,
                                                    attribution: .unattributed, allocatedBytes: s.amount.allocatedBytes,
                                                    entries: s.amount.entries, findings: ["unattributed_workspace_data"],
                                                    reasons: ["unattributed_is_not_orphaned", "workspace_findings_are_review_only"]
                                                        + (f.complete ? [] : ["measurement_incomplete"]),
                                                    disposition: .reviewRequired))
            }
        }

        // MARK: Bounds, counts, estimate
        let runtimes = input.runtimes.filter { wanted.contains($0.variant.family) }
        let total = artifacts.count + runtimes.count + providers.count + workspaces.count
        var truncated = false
        if total > maxObservations {
            truncated = true
            artifacts = Array(artifacts.prefix(maxObservations))
        }
        var counts = AIReviewCounts()
        for d in artifacts.map(\.disposition) + runtimes.map(\.disposition) + providers.map(\.disposition)
            + workspaces.map(\.disposition) { counts.count(d) }

        let synthetic = input.rules.contains { $0.origin == .syntheticFixture }
        let scanCompleteness: ScanCompleteness = base.scans == nil ? .notScanned : {
            let reasons = roots.filter { $0.resolution == .resolved }.flatMap { root -> [String] in
                guard let r = scans[root.spec.id] else { return ["root_not_scanned"] }
                let c = StorageInventoryBuilder.completeness(of: r)
                return c.status == .complete ? [] : (c.reasons.isEmpty ? ["partial"] : c.reasons)
            }
            return ScanCompleteness(status: reasons.isEmpty ? .complete : .partial, reasons: reasons)
        }()
        let estimate = estimateCandidates(artifacts: artifacts, rules: input.rules, roots: roots, scans: scans,
                                          scanPerformed: base.scans != nil, truncated: truncated)
        return AICleanupReviewReport(
            mode: "read_only_review", generatedAt: base.now, reference: base.ageReference, thresholdDays: input.thresholdDays,
            thresholdPreset: AIAgeThreshold.presets.contains(input.thresholdDays), families: wanted.sorted(),
            scanPerformed: base.scans != nil, scanCompleteness: scanCompleteness, refusal: base.refusal,
            ruleCatalogRevision: synthetic ? AICleanupRuleCatalog.revision + "+synthetic" : AICleanupRuleCatalog.revision,
            ruleCatalogFingerprint: AICleanupRuleCatalog.fingerprint(input.rules), rootCatalogRevision: AIRootCatalog.revision,
            artifacts: artifacts, runtimes: runtimes, providers: providers, workspaces: workspaces, counts: counts,
            estimate: estimate, truncated: truncated, maxObservations: maxObservations, synthetic: synthetic,
            limitations: AICleanupReviewReport.standardLimitations)
    }

    // MARK: - Evaluation

    /// A rule of the root matches a path strictly below `key` with a stronger (or unknown) class: the group
    /// holds protected or unknown descendants, so it can never be a candidate as a whole.
    static func hasStrongerDescendantRule(key: String, than cls: AIArtifactClass, in spec: AIStorageRootSpec) -> Bool {
        guard !key.isEmpty else { return spec.rules.contains { $0.category.artifactClass < cls } }
        return spec.rules.contains { rule in
            rule.category.artifactClass < cls && rule.matches.contains { m in
                if case .path(let p) = m { return AIRootPolicy.isSameOrDescendant(p, of: key) && p != key }
                return false
            }
        }
    }

    static func evaluate(root: AIResolvedRoot, category: AIArtifactCategory, tally: GroupTally, groups: Int,
                         protectedDescendant: Bool, conservative: Bool, rootComplete: Bool, groupsTruncated: Bool,
                         byVariant: [AIProviderVariant: AIVariantDiscovery], rules: [AICleanupRule], threshold: Int,
                         reference: Double?, privateMeasured: Bool) -> AIArtifactObservation {
        let complete = rootComplete && !tally.overflow
        let age = AIAgeEvidence.make(tally, thresholdDays: threshold, reference: reference)
        var findings: [String] = []
        if let age {
            if age.entirelyOlder { findings.append("not_modified_within_selected_interval") }
            else if age.olderFiles > 0 { findings.append("partly_not_modified_within_selected_interval") }
            if age.uncertainFiles > 0 { findings.append("uncertain_timestamps") }
        }

        // Ownership
        var observedVersions: [String: [String]] = [:]
        var ownership = root.owners.count > 1 ? "shared_writers" : "single_writer"
        var versionReasons: [String] = []
        for v in root.owners {
            guard let d = byVariant[v] else {
                observedVersions[v.rawValue] = ["unknown"]
                versionReasons.append("provider_version_unknown")
                continue
            }
            observedVersions[v.rawValue] = d.writerVersions.isEmpty ? ["unknown"] : d.writerVersions
            switch d.status {
            case .notInstalled:
                ownership = "writer_not_installed"
                versionReasons.append("provider_installation_not_detected")
            case .installedVersionUnknown:
                if ownership != "writer_not_installed" { ownership = "writer_version_unknown" }
                versionReasons.append("provider_version_unknown")
            case .installed:
                if d.installations.contains(where: { $0.version == nil }) { versionReasons.append("provider_version_unknown") }
            }
        }

        let rule = rules.first { $0.rootID == root.spec.id && $0.categoryID == category.id }
        var reasons: [String] = []
        var disposition: AIReviewDisposition
        var activeUse = "not_evaluated"
        switch category.artifactClass {
        case .p0, .p1, .p2, .p3:
            disposition = .protected
            reasons.append("protected_class_" + category.artifactClass.rawValue.lowercased())
        case .px:
            disposition = .unknown
            reasons.append("unknown_artifact_class")
            if conservative { reasons.append("conservative_classification_untested_version") }
        case .p4, .p5, .p6:
            disposition = .reviewRequired
            if protectedDescendant {
                disposition = .protected
                reasons.append("protected_descendant")
            }
            guard let rule else {
                reasons.append("no_cleanup_rule")
                break
            }
            if rule.origin == .syntheticFixture { reasons.append("synthetic_fixture_rule") }
            switch rule.activeUse {
            case .unverifiable: activeUse = "unverifiable"
            case .modificationQuiescence: activeUse = "quiescent_by_rule"
            }
            if case .reviewOnly(let why) = rule.eligibility {
                reasons.append("rule_review_only")
                reasons += why
                break
            }
            // Candidate rule: every requirement must hold; each failure is reported.
            var failures = versionReasons
            for v in root.owners {
                let validated = rule.validatedWriterVersions[v] ?? []
                guard let d = byVariant[v], d.status == .installed else { continue }
                let writers = d.writerVersions
                if writers.isEmpty || !writers.allSatisfy(validated.contains) {
                    failures.append(root.owners.count > 1 ? "shared_root_writer_not_validated" : "provider_version_not_validated")
                }
            }
            if conservative { failures.append("conservative_classification_untested_version") }
            if !root.nestedIn.isEmpty { failures.append("nested_root") }
            if root.device == nil || root.inode == nil { failures.append("filesystem_identity_unavailable") }
            if !complete { failures.append("measurement_incomplete") }
            if groupsTruncated { failures.append("groups_truncated") }
            let s = tally.stats
            if s.symlinks > 0 { failures.append("symlinks_present") }
            if s.hardLinkedFiles > 0 || s.duplicateHardLinks > 0 { failures.append("hard_links_present") }
            if s.skippedMountPoints > 0 { failures.append("mount_boundary") }
            if s.unreadableEntries > 0 || s.vanishedEntries > 0 || s.replacedEntries > 0 || s.otherEntries > 0 {
                failures.append("entries_unverified")
            }
            if privateMeasured && tally.privateUnknownFiles > 0 { failures.append("private_size_unknown") }
            switch age {
            case nil: failures.append("age_not_collected")
            case let a?:
                if threshold < rule.minimumAgeDays { failures.append("below_rule_minimum_age") }
                if a.uncertainFiles > 0 { failures.append("uncertain_timestamps") }
                if !a.entirelyOlder { failures.append("recent_modification") }
            }
            switch rule.activeUse {
            case .unverifiable: failures.append("active_use_unverified")
            case .modificationQuiescence(let days): if threshold < days { failures.append("active_use_unverified") }
            }
            if rule.regenerability == .undocumented { failures.append("regenerability_undocumented") }
            if protectedDescendant { failures.append("protected_descendant") }
            if failures.isEmpty {
                disposition = .verifiedCleanupCandidate
                reasons.append("all_requirements_met")
            } else {
                reasons += failures
            }
        }
        if disposition == .reviewRequired, findings.contains("not_modified_within_selected_interval") {
            reasons.append("age_alone_is_insufficient")
        }

        let m = AIStorageMeasurement.from(tally, completeness: ScanCompleteness(status: complete ? .complete : .partial,
                                                                                 reasons: complete ? [] : ["partial"]),
                                          privateMeasured: privateMeasured)
        return AIArtifactObservation(
            id: root.spec.id + ":" + category.id, family: root.spec.family, variants: root.owners,
            observedVersions: observedVersions, rootID: root.spec.id, rootLocation: root.spec.displayLocation,
            categoryID: category.id, artifactClass: category.artifactClass, purpose: category.purpose, groupCount: groups,
            files: tally.stats.files, logicalBytes: m.logicalBytes.value, allocatedBytes: m.allocatedBytes.value,
            privateBytes: m.privateBytes.value, measurementComplete: complete, age: age,
            classificationEvidence: category.evidence, conservativeClassification: conservative, ownership: ownership,
            regenerability: rule?.regenerability ?? .undocumented, activeUse: activeUse, ruleID: rule?.id,
            findings: findings.sorted(), reasons: Array(Set(reasons)).sorted(), disposition: disposition,
            synthetic: rule?.origin == .syntheticFixture, rootDevice: root.device, rootInode: root.inode,
            scope: disposition == .verifiedCleanupCandidate ? (rule?.scope ?? []) : [])
    }

    static func estimateCandidates(artifacts: [AIArtifactObservation], rules: [AICleanupRule], roots: [AIResolvedRoot],
                                   scans: [String: TreeScanResult], scanPerformed: Bool, truncated: Bool) -> AICandidateEstimate {
        func missing(_ v: MeasurementValidity, _ d: String) -> Measured<UInt64> {
            .missing(unit: "bytes", source: "ai cleanup review", validity: v, detail: d)
        }
        guard scanPerformed else {
            return AICandidateEstimate(status: "not_evaluated", candidateCount: 0, logicalBytes: missing(.skipped, "no scan"),
                                       allocatedBytes: missing(.skipped, "no scan"), privateBytes: missing(.skipped, "no scan"),
                                       detail: "not evaluated: no scan was performed", notes: [])
        }
        let rootIDs = Set(roots.map(\.spec.id))
        let candidateRules = rules.filter { r in
            if case .candidate = r.eligibility { return rootIDs.contains(r.rootID) }
            return false
        }
        guard !candidateRules.isEmpty else {
            return AICandidateEstimate(status: "unsupported", candidateCount: 0,
                                       logicalBytes: missing(.unsupported, "no category has sufficient evidence"),
                                       allocatedBytes: missing(.unsupported, "no category has sufficient evidence"),
                                       privateBytes: missing(.unsupported, "no category has sufficient evidence"),
                                       detail: "unsupported: every rule for these providers is review-only",
                                       notes: ["review_findings_have_no_candidate_bytes"])
        }
        // Candidate rules exist: evaluation is complete only when their roots were completely measured.
        let relevantComplete = candidateRules.allSatisfy { r in
            guard let root = roots.first(where: { $0.spec.id == r.rootID }) else { return true }
            if root.resolution == .missing { return true }
            guard root.resolution == .resolved, let s = scans[r.rootID] else { return false }
            return StorageInventoryBuilder.completeness(of: s).status == .complete
        } && !truncated
        let candidates = artifacts.filter { $0.disposition == .verifiedCleanupCandidate }
        guard relevantComplete else {
            return AICandidateEstimate(status: "partial", candidateCount: candidates.count,
                                       logicalBytes: missing(.unavailable, "evaluation incomplete"),
                                       allocatedBytes: missing(.unavailable, "evaluation incomplete"),
                                       privateBytes: missing(.unavailable, "evaluation incomplete"),
                                       detail: "partial: a root with candidate rules was not completely measured", notes: [])
        }
        func sum(_ k: KeyPath<AIArtifactObservation, UInt64?>, _ what: String) -> Measured<UInt64> {
            var t: UInt64 = 0
            for c in candidates {
                guard let v = c[keyPath: k] else { return missing(.unavailable, "a candidate has no \(what) measurement") }
                let (r, o) = t.addingReportingOverflow(v)
                if o { return missing(.invalidOutput, "overflow") }
                t = r
            }
            return .valid(t, unit: "bytes", source: "verified candidates", derivation: .derived, detail: what)
        }
        return AICandidateEstimate(
            status: "evaluated", candidateCount: candidates.count, logicalBytes: sum(\.logicalBytes, "logical"),
            allocatedBytes: sum(\.allocatedBytes, "allocated"), privateBytes: sum(\.privateBytes, "private"),
            detail: candidates.isEmpty ? "evaluated: no eligible candidates" : "evaluated",
            notes: ["allocated_is_not_guaranteed_reclaim", "trash_frees_no_space_until_emptied", "apfs_clones_and_snapshots"])
    }
}
