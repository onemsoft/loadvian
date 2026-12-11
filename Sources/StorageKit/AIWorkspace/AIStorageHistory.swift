import Foundation
import SRMCore

// M8-C (D-178): aggregate history snapshots, comparability and growth. Pure: no filesystem access.
// A snapshot holds aggregate measurements of one provider family from one scan. It never holds per-file
// inventories, provider file or directory names, workspace hashes, conversation identifiers, paths,
// contents, credentials or process arguments.

public enum AIHistoryMethodology {
    /// Measurement methodology version: traversal semantics (hard-link and nested-root de-duplication,
    /// allocated/logical/private), age buckets (D-179) and attribution rules (D-180).
    public static let version = 1
}

public struct AIVariantObservation: Sendable, Hashable, Codable {
    public var variant: AIProviderVariant
    public var status: AIInstallStatus
    /// Exact observed versions (sorted); empty when unknown.
    public var versions: [String]
    public var runtimeVersions: [String]
    public var versionMatched: Bool
    public var inventoryStatus: AICompatibilityStatus
    public var assumedConfiguration: String
}

public struct AIRootObservation: Sendable, Hashable, Codable {
    public var id: String
    public var resolution: AIRootResolution
    public var shared: Bool
    public var completeness: ScanCompleteness.Status
}

public struct AICategorySnapshot: Sendable, Hashable, Codable {
    public var id: String
    public var artifactClass: AIArtifactClass
    public var allocatedBytes: UInt64?
    public var logicalBytes: UInt64?
    public var files: Int
    public var age: AIAgeDistribution?
}

public struct AIFamilyMeasurement: Sendable, Hashable, Codable {
    public var logicalBytes: UInt64?
    public var allocatedBytes: UInt64?
    public var privateBytes: UInt64?
    public var protectedAllocatedBytes: UInt64?
    public var unknownAllocatedBytes: UInt64?
    /// Allocated bytes of roots written by more than one variant (counted once).
    public var sharedRootAllocatedBytes: UInt64?
    public var files: Int
    public var directories: Int
}

public struct AIProjectSnapshot: Sendable, Hashable, Codable {
    public var projectID: String
    public var state: AIAttributionState
    public var amount: AIAttributionAmount
    public var newestModification: ModificationAgeBucket?
}

public struct AIAttributionSnapshot: Sendable, Hashable, Codable {
    public var evaluated: Bool
    public var registryFingerprint: String
    public var states: [AIStateAmount]
    public var projects: [AIProjectSnapshot]
}

/// One family, one scan (the persisted payload).
public struct AIFamilySnapshot: Sendable, Hashable, Codable {
    /// The only payload version this build understands (M8-F.1, D-200). A payload written by another
    /// version is never reinterpreted: readers skip it and count it as undecodable.
    public static let currentPayloadVersion = 1
    public var payloadVersion = 1
    public var scanID: String
    public var family: AIProviderFamily
    public var startedAt: Date
    public var completedAt: Date
    public var methodologyVersion: Int
    public var catalogRevision: String
    public var catalogFingerprint: String
    public var privateMeasured: Bool
    public var variants: [AIVariantObservation]
    public var roots: [AIRootObservation]
    public var completeness: ScanCompleteness
    /// `valid` only for a complete family measurement; otherwise `partial` (kept apart, never a baseline).
    public var measurementValidity: String
    public var measurement: AIFamilyMeasurement
    public var categories: [AICategorySnapshot]
    public var age: AIAgeDistribution?
    public var attribution: AIAttributionSnapshot?
    public var uncertainty: [String]

    public var isComplete: Bool { completeness.status == .complete }

    /// Key of the measurement conditions; equal keys are necessary (not sufficient) for comparability.
    public var comparabilityKey: String {
        let v = variants.map { "\($0.variant.rawValue):\($0.status.rawValue):\($0.versions.joined(separator: ","))"
            + ":\($0.runtimeVersions.joined(separator: ",")):\($0.assumedConfiguration)" }
        let r = roots.map { "\($0.id):\($0.resolution.rawValue)" }
        return AIStableHash.hex([family.rawValue, String(methodologyVersion), catalogRevision, catalogFingerprint,
                                 String(privateMeasured), v.joined(separator: ";"), r.joined(separator: ";")]
            .joined(separator: "|"))
    }
}

public enum AISnapshotBuilder {
    /// Splits one report into family snapshots. Families without any measured root are omitted.
    public static func snapshots(from report: AIStorageReport, scanID: String, startedAt: Date, completedAt: Date,
                                 privateMeasured: Bool) -> [AIFamilySnapshot] {
        report.families.compactMap { totals -> AIFamilySnapshot? in
            guard let family = totals.family, totals.measurement.completeness.status != .notScanned else { return nil }
            let variants = report.providers.filter { $0.discovery.family == family }.map { p in
                AIVariantObservation(variant: p.discovery.variant, status: p.discovery.status,
                                     versions: Array(Set(p.discovery.installations.compactMap(\.version))).sorted(),
                                     runtimeVersions: Array(Set(p.discovery.installations.flatMap(\.embeddedRuntimeVersions))).sorted(),
                                     versionMatched: p.compatibility.versionMatched,
                                     inventoryStatus: p.compatibility.status(.metadataInventory),
                                     assumedConfiguration: p.assumedConfiguration)
            }.sorted { $0.variant < $1.variant }
            let roots = report.roots.filter { $0.family == family }.map {
                AIRootObservation(id: $0.id, resolution: $0.resolution, shared: $0.shared,
                                  completeness: $0.measurement.completeness.status)
            }.sorted { $0.id < $1.id }
            var shared: UInt64? = 0
            for r in report.roots where r.family == family && r.shared && r.resolution == .resolved {
                guard let v = r.measurement.allocatedBytes.value, let s = shared else { shared = nil; break }
                shared = s.addingReportingOverflow(v).overflow ? nil : s + v
            }
            let m = totals.measurement
            let attribution = report.attribution.flatMap { a -> AIAttributionSnapshot? in
                guard let fam = a.families.first(where: { $0.family == family }) else { return nil }
                let projects = a.projects.filter { $0.families.contains(family) }.map {
                    AIProjectSnapshot(projectID: $0.projectID, state: $0.state, amount: $0.amount,
                                      newestModification: $0.newestModification)
                }
                return AIAttributionSnapshot(evaluated: a.evaluated, registryFingerprint: a.registryFingerprint,
                                             states: fam.states, projects: projects)
            }
            return AIFamilySnapshot(
                scanID: scanID, family: family, startedAt: startedAt, completedAt: completedAt,
                methodologyVersion: AIHistoryMethodology.version, catalogRevision: AIRootCatalog.revision,
                catalogFingerprint: AIRootCatalog.fingerprint(family), privateMeasured: privateMeasured,
                variants: variants, roots: roots, completeness: m.completeness,
                measurementValidity: m.completeness.status == .complete ? "valid" : "partial",
                measurement: AIFamilyMeasurement(
                    logicalBytes: m.logicalBytes.value, allocatedBytes: m.allocatedBytes.value,
                    privateBytes: m.privateBytes.value, protectedAllocatedBytes: totals.protectedAllocatedBytes.value,
                    unknownAllocatedBytes: totals.unknownAllocatedBytes.value, sharedRootAllocatedBytes: shared,
                    files: m.stats.files, directories: m.stats.directories),
                categories: report.categories.filter { $0.family == family }.map {
                    AICategorySnapshot(id: $0.id, artifactClass: $0.artifactClass,
                                       allocatedBytes: $0.measurement.allocatedBytes.value,
                                       logicalBytes: $0.measurement.logicalBytes.value,
                                       files: $0.measurement.stats.files, age: $0.age)
                },
                age: totals.age, attribution: attribution, uncertainty: report.uncertainty)
        }
    }
}

// MARK: - Comparability and growth

public enum AINonComparableReason: String, Sendable, Hashable, Codable {
    case providerMismatch = "provider_mismatch"
    case methodologyChanged = "methodology_changed"
    case rootCatalogChanged = "root_catalog_changed"
    case providerVersionChanged = "provider_version_changed"
    case runtimeVersionChanged = "embedded_runtime_changed"
    case providerInstallationChanged = "provider_installation_changed"
    case unknownProviderVersion = "unknown_provider_version"
    case configurationChanged = "configuration_changed"
    case rootCoverageChanged = "root_coverage_changed"
    case privateMeasurementChanged = "private_measurement_changed"
    case baselinePartial = "baseline_partial"
    case currentPartial = "current_partial"
    case notChronological = "not_chronological"
}

public enum AIComparability {
    /// Every reason the two family snapshots cannot be compared directly (empty: comparable).
    public static func reasons(baseline b: AIFamilySnapshot, current c: AIFamilySnapshot) -> [AINonComparableReason] {
        var out: [AINonComparableReason] = []
        if b.family != c.family { return [.providerMismatch] }
        if b.completedAt >= c.completedAt { out.append(.notChronological) }
        if b.methodologyVersion != c.methodologyVersion { out.append(.methodologyChanged) }
        if b.catalogRevision != c.catalogRevision || b.catalogFingerprint != c.catalogFingerprint {
            out.append(.rootCatalogChanged)
        }
        if b.privateMeasured != c.privateMeasured { out.append(.privateMeasurementChanged) }
        let bv = Dictionary(b.variants.map { ($0.variant, $0) }, uniquingKeysWith: { a, _ in a })
        let cv = Dictionary(c.variants.map { ($0.variant, $0) }, uniquingKeysWith: { a, _ in a })
        for variant in Set(bv.keys).union(cv.keys) {
            guard let x = bv[variant], let y = cv[variant] else { out.append(.providerInstallationChanged); continue }
            if x.status != y.status { out.append(.providerInstallationChanged) }
            if x.status == .installed, y.status == .installed, x.versions != y.versions { out.append(.providerVersionChanged) }
            if x.runtimeVersions != y.runtimeVersions { out.append(.runtimeVersionChanged) }
            // Unknown versions can never establish that the writer stayed the same.
            if (x.status == .installedVersionUnknown || y.status == .installedVersionUnknown)
                || (x.status == .installed && x.versions.isEmpty) || (y.status == .installed && y.versions.isEmpty) {
                out.append(.unknownProviderVersion)
            }
            if x.assumedConfiguration != y.assumedConfiguration { out.append(.configurationChanged) }
        }
        let br = b.roots.map { "\($0.id):\($0.resolution.rawValue)" }.sorted()
        let cr = c.roots.map { "\($0.id):\($0.resolution.rawValue)" }.sorted()
        if br != cr { out.append(.rootCoverageChanged) }
        if !b.isComplete { out.append(.baselinePartial) }
        if !c.isComplete { out.append(.currentPartial) }
        var seen = Set<AINonComparableReason>()
        return out.filter { seen.insert($0).inserted }
    }
}

public struct AIByteDelta: Sendable, Hashable, Codable {
    public var baselineBytes: UInt64?
    public var currentBytes: UInt64?
    /// Signed difference; nil when either side is unavailable or the difference does not fit.
    public var deltaBytes: Int64?
    /// Percentage of the baseline; nil when the baseline is zero or unavailable (`percentUnavailableReason`).
    public var percent: Double?
    public var percentUnavailableReason: String?

    public static func make(_ b: UInt64?, _ c: UInt64?) -> AIByteDelta {
        guard let b, let c else {
            return AIByteDelta(baselineBytes: b, currentBytes: c, deltaBytes: nil, percent: nil,
                               percentUnavailableReason: "measurement_unavailable")
        }
        let delta: Int64?
        if c >= b { delta = c - b <= UInt64(Int64.max) ? Int64(c - b) : nil } else { delta = b - c <= UInt64(Int64.max) ? -Int64(b - c) : nil }
        guard let delta else {
            return AIByteDelta(baselineBytes: b, currentBytes: c, deltaBytes: nil, percent: nil,
                               percentUnavailableReason: "overflow")
        }
        guard b > 0 else {
            return AIByteDelta(baselineBytes: b, currentBytes: c, deltaBytes: delta, percent: nil,
                               percentUnavailableReason: "zero_baseline")
        }
        return AIByteDelta(baselineBytes: b, currentBytes: c, deltaBytes: delta, percent: Double(delta) / Double(b) * 100,
                           percentUnavailableReason: nil)
    }
}

public struct AIScopeGrowth: Sendable, Hashable, Codable {
    /// `family`, `category:<id>`, `state:<state>` or `project:<id>`.
    public var scope: String
    public var allocated: AIByteDelta
    public var logical: AIByteDelta
    public var note: String?
}

public struct AIGrowthResult: Sendable, Hashable, Codable {
    public enum Status: String, Sendable, Hashable, Codable {
        case comparable
        /// Fewer than two comparable complete snapshots (a baseline alone is insufficient history).
        case insufficientHistory = "insufficient_history"
        case notComparable = "not_comparable"
    }

    public var family: AIProviderFamily
    public var status: Status
    /// Requested window in days (nil: latest against the previous comparable snapshot).
    public var windowDays: Int?
    public var baselineSnapshotID: String?
    public var currentSnapshotID: String?
    /// Actual comparison dates (scan completion). Growth is never extrapolated or averaged per day.
    public var baselineAt: Date?
    public var currentAt: Date?
    public var reasons: [AINonComparableReason]
    public var detail: String?
    public var scopes: [AIScopeGrowth]
    /// Always present: allocated-byte decreases are not verified reclaimed physical storage.
    public var caveats: [String]

    static let standardCaveats = ["allocated_delta_is_not_reclaimed_or_consumed_physical_storage",
                                  "apfs_clones_counted_per_reference", "no_extrapolation_between_snapshots"]
}

public enum AIGrowthAnalyzer {
    /// Growth of the newest complete snapshot against a comparable baseline.
    /// - snapshots: one family, any order (partial ones are ignored as baselines and as current).
    /// - windowDays: nil compares with the previous comparable complete snapshot; otherwise the baseline is
    ///   the newest comparable complete snapshot completed at least `windowDays` before the current one.
    public static func growth(family: AIProviderFamily, snapshots: [AIFamilySnapshot], windowDays: Int?) -> AIGrowthResult {
        let complete = snapshots.filter { $0.family == family && $0.isComplete }.sorted { $0.completedAt > $1.completedAt }
        var result = AIGrowthResult(family: family, status: .insufficientHistory, windowDays: windowDays,
                                    baselineSnapshotID: nil, currentSnapshotID: nil, baselineAt: nil, currentAt: nil,
                                    reasons: [], detail: nil, scopes: [], caveats: AIGrowthResult.standardCaveats)
        guard let current = complete.first else {
            result.detail = "no complete snapshot"
            return result
        }
        result.currentSnapshotID = current.scanID
        result.currentAt = current.completedAt
        let older = Array(complete.dropFirst())
        guard !older.isEmpty else {
            result.detail = "only a baseline snapshot exists"
            return result
        }
        let comparable = older.filter { AIComparability.reasons(baseline: $0, current: current).isEmpty }
        let candidates: [AIFamilySnapshot]
        if let windowDays {
            let cutoff = current.completedAt.addingTimeInterval(-Double(windowDays) * 86_400)
            candidates = comparable.filter { $0.completedAt <= cutoff }
        } else {
            candidates = comparable
        }
        guard let baseline = candidates.first else {
            if comparable.isEmpty {
                // The newest older snapshot explains why the comparability window restarted.
                result.status = .notComparable
                result.reasons = AIComparability.reasons(baseline: older[0], current: current)
                result.baselineAt = older[0].completedAt
                result.detail = "a new comparability window started with the current snapshot"
            } else {
                result.detail = "no comparable snapshot at least \(windowDays ?? 0) days old; oldest comparable is from "
                    + ISO8601DateFormatter().string(from: comparable.last!.completedAt)
            }
            return result
        }
        result.status = .comparable
        result.baselineSnapshotID = baseline.scanID
        result.baselineAt = baseline.completedAt
        result.scopes = scopes(baseline: baseline, current: current)
        return result
    }

    static func scopes(baseline b: AIFamilySnapshot, current c: AIFamilySnapshot) -> [AIScopeGrowth] {
        var out = [AIScopeGrowth(scope: "family", allocated: .make(b.measurement.allocatedBytes, c.measurement.allocatedBytes),
                                 logical: .make(b.measurement.logicalBytes, c.measurement.logicalBytes), note: nil)]
        // Both sides are complete and comparable: a category absent on one side has zero bytes there.
        let bc = Dictionary(b.categories.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let cc = Dictionary(c.categories.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for id in Set(bc.keys).union(cc.keys).sorted() {
            let x = bc[id], y = cc[id]
            out.append(AIScopeGrowth(scope: "category:" + id,
                                     allocated: .make(x.map { $0.allocatedBytes } ?? 0, y.map { $0.allocatedBytes } ?? 0),
                                     logical: .make(x.map { $0.logicalBytes } ?? 0, y.map { $0.logicalBytes } ?? 0),
                                     note: x == nil ? "appeared" : (y == nil ? "disappeared" : nil)))
        }
        if let ba = b.attribution, let ca = c.attribution, ba.evaluated, ca.evaluated {
            for s in [AIAttributionState.shared, .unattributed, .probable] {
                let x = ba.states.first { $0.state == s }?.amount, y = ca.states.first { $0.state == s }?.amount
                out.append(AIScopeGrowth(scope: "state:" + s.rawValue,
                                         allocated: .make(x?.allocatedBytes ?? 0, y?.allocatedBytes ?? 0),
                                         logical: .make(x?.logicalBytes ?? 0, y?.logicalBytes ?? 0),
                                         note: ba.registryFingerprint == ca.registryFingerprint || s == .shared ? nil
                                            : "project registry changed: split between probable and unattributed shifted"))
            }
            // Project-level growth only when the registrations behind attribution are unchanged.
            if ba.registryFingerprint == ca.registryFingerprint {
                let bp = Dictionary(ba.projects.map { ($0.projectID, $0) }, uniquingKeysWith: { a, _ in a })
                let cp = Dictionary(ca.projects.map { ($0.projectID, $0) }, uniquingKeysWith: { a, _ in a })
                for id in Set(bp.keys).union(cp.keys).sorted() {
                    out.append(AIScopeGrowth(scope: "project:" + id,
                                             allocated: .make(bp[id]?.amount.allocatedBytes ?? 0, cp[id]?.amount.allocatedBytes ?? 0),
                                             logical: .make(bp[id]?.amount.logicalBytes ?? 0, cp[id]?.amount.logicalBytes ?? 0),
                                             note: "probable attribution"))
                }
            }
        }
        return out
    }
}

// MARK: - Provider version change tracking

public struct AIVersionEvent: Sendable, Hashable, Codable {
    public enum Kind: String, Sendable, Hashable, Codable {
        case versionChanged = "version_changed"
        case runtimeChanged = "embedded_runtime_changed"
        case disappeared = "provider_disappeared"
        case reinstalled = "provider_reinstalled"
        case unknownVersion = "unknown_version"
        case multipleVersions = "multiple_versions_observed"
        case sharedRootMixedVersions = "shared_root_multiple_writer_versions"
        case catalogChanged = "root_catalog_changed"
    }

    public var kind: Kind
    public var family: AIProviderFamily
    public var variant: AIProviderVariant?
    public var at: Date
    public var from: [String]
    public var to: [String]
}

public enum AIVersionTracker {
    /// Events between consecutive snapshots of one family (oldest first), plus conditions of the newest one.
    public static func events(_ snapshots: [AIFamilySnapshot]) -> [AIVersionEvent] {
        let ordered = snapshots.sorted { $0.completedAt < $1.completedAt }
        var out: [AIVersionEvent] = []
        for (prev, next) in zip(ordered, ordered.dropFirst()) {
            if prev.catalogRevision != next.catalogRevision || prev.catalogFingerprint != next.catalogFingerprint {
                out.append(AIVersionEvent(kind: .catalogChanged, family: next.family, variant: nil, at: next.completedAt,
                                          from: [prev.catalogRevision], to: [next.catalogRevision]))
            }
            let pv = Dictionary(prev.variants.map { ($0.variant, $0) }, uniquingKeysWith: { a, _ in a })
            for v in next.variants {
                guard let p = pv[v.variant] else { continue }
                let wasInstalled = p.status != .notInstalled, isInstalled = v.status != .notInstalled
                if wasInstalled && !isInstalled {
                    out.append(AIVersionEvent(kind: .disappeared, family: v.variant.family, variant: v.variant,
                                              at: next.completedAt, from: p.versions, to: []))
                } else if !wasInstalled && isInstalled {
                    out.append(AIVersionEvent(kind: .reinstalled, family: v.variant.family, variant: v.variant,
                                              at: next.completedAt, from: [], to: v.versions))
                } else if isInstalled && p.versions != v.versions {
                    out.append(AIVersionEvent(kind: .versionChanged, family: v.variant.family, variant: v.variant,
                                              at: next.completedAt, from: p.versions, to: v.versions))
                }
                if p.runtimeVersions != v.runtimeVersions {
                    out.append(AIVersionEvent(kind: .runtimeChanged, family: v.variant.family, variant: v.variant,
                                              at: next.completedAt, from: p.runtimeVersions, to: v.runtimeVersions))
                }
            }
        }
        if let last = ordered.last {
            for v in last.variants where v.status != .notInstalled {
                if v.versions.isEmpty || v.status == .installedVersionUnknown {
                    out.append(AIVersionEvent(kind: .unknownVersion, family: last.family, variant: v.variant,
                                              at: last.completedAt, from: [], to: []))
                } else if v.versions.count > 1 {
                    out.append(AIVersionEvent(kind: .multipleVersions, family: last.family, variant: v.variant,
                                              at: last.completedAt, from: [], to: v.versions))
                }
            }
            let installedWriters = last.variants.filter { $0.status != .notInstalled }
            let writerVersions = Set(installedWriters.flatMap { $0.versions + $0.runtimeVersions })
            if last.roots.contains(where: \.shared), installedWriters.count > 1, writerVersions.count > 1 {
                out.append(AIVersionEvent(kind: .sharedRootMixedVersions, family: last.family, variant: nil,
                                          at: last.completedAt, from: [], to: writerVersions.sorted()))
            }
        }
        return out
    }
}
