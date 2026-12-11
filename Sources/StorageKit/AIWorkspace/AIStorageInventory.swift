import Darwin
import Foundation
import SRMCore

/// Metadata measurement of AI provider storage. Unlike `StorageMeasurement` it has no reclaimable estimate:
/// AI artifacts are never cleanup candidates, so neither allocated nor private bytes imply reclaimable space.
public struct AIStorageMeasurement: Sendable, Hashable, Codable {
    public var logicalBytes: Measured<UInt64>
    public var allocatedBytes: Measured<UInt64>
    public var privateBytes: Measured<UInt64>
    public var stats: ScanStatistics
    public var completeness: ScanCompleteness

    static func from(_ tally: GroupTally, completeness: ScanCompleteness, privateMeasured: Bool) -> AIStorageMeasurement {
        let m = StorageInventoryBuilder.measurement(tally, completeness: completeness, privateMeasured: privateMeasured)
        return AIStorageMeasurement(logicalBytes: m.logicalBytes, allocatedBytes: m.allocatedBytes,
                                    privateBytes: m.privateBytes, stats: m.stats, completeness: m.completeness)
    }

    public static func notMeasured(_ reason: String) -> AIStorageMeasurement {
        let m = Measured<UInt64>.missing(unit: "bytes", source: "not scanned", validity: .skipped, detail: reason)
        return AIStorageMeasurement(logicalBytes: m, allocatedBytes: m, privateBytes: m, stats: ScanStatistics(),
                                    completeness: .notScanned)
    }
}

/// Raw result of one root.
public struct AIRootScan: Sendable, Hashable {
    public var rootID: String
    public var result: TreeScanResult
}

/// Runs the metadata inventory: one traversal at a time per host user (shared `ScanAdmission`, in-process
/// flag plus cross-process `flock`, D-190), normal memory
/// pressure at admission and during the scan, one shared entry/time budget, cooperative cancellation.
/// Reuses `FileTreeScanner` (descriptor-relative, no symlink following, no mount crossing, no content reads).
public actor AIStorageInventoryScanner {
    private let pressure: @Sendable () -> MemoryPressureState
    private let monotonicNanoseconds: @Sendable () -> UInt64
    private let walker = FileTreeScanner()
    public private(set) var excludedNestedEntries = 0
    public private(set) var hardLinkTableFull = false
    private let admission: ScanAdmission

    public init(pressure: @escaping @Sendable () -> MemoryPressureState,
                monotonicNanoseconds: @escaping @Sendable () -> UInt64 = { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) },
                admission: ScanAdmission = .shared) {
        self.pressure = pressure
        self.monotonicNanoseconds = monotonicNanoseconds
        self.admission = admission
    }

    /// - ageReference: M8-C (D-179) fixed reference for the modification-age histogram, collected in this
    ///   same traversal (nil: no age data).
    public func scan(_ roots: [AIResolvedRoot], budget: ScanBudget,
                     progress: (@Sendable (ScanProgress) -> Void)? = nil,
                     ageReference: Date? = nil,
                     ageThresholdDays: Int? = nil) throws(DiagnosticError) -> [AIRootScan] {
        if let refusal = ScanPolicy.detailedScanRefusal(pressure()) { throw refusal }
        try admission.acquire()
        defer { admission.release() }
        // Re-checked after admission (D-198).
        if let refusal = ScanPolicy.detailedScanRefusal(pressure()) { throw refusal }

        let scannable = roots.filter { $0.resolution == .resolved && $0.path != nil && $0.spec.authorizes(.metadataInventory) }
        let identities = ScanIdentityContext()
        let start = monotonicNanoseconds()
        var used = 0
        var stopped: ScanStopReason?
        var out: [AIRootScan] = []
        for root in scannable {
            guard let path = root.path else { continue }
            if let stop = stopped {
                out.append(AIRootScan(rootID: root.spec.id, result: Self.empty(root.spec.id, stop: stop, reason: "not_started")))
                continue
            }
            identities.setExcluded(scannable.filter { $0.spec.id != root.spec.id }
                .compactMap { r in r.device.flatMap { d in r.inode.map { (device: d, inode: $0) } } })
            let rootStart = monotonicNanoseconds()
            var r: TreeScanResult
            switch root.spec.kind {
            case .directory:
                r = walker.scan(rootID: root.spec.id, rootPath: path, groupDepth: root.spec.groupDepth, budget: budget,
                                entriesAlreadyUsed: used, startNanoseconds: start,
                                monotonicNanoseconds: monotonicNanoseconds,
                                shouldStop: {
                                    if Task.isCancelled { return .cancelled }
                                    return ScanPolicy.detailedScanRefusal(self.pressure()) == nil ? nil : .pressureUnsafe
                                },
                                progress: progress, identities: identities, rootFilesAsGroups: true,
                                expandedGroupKeys: AIAttributionCatalog.expandedGroupKeys(rootID: root.spec.id),
                                ageReference: ageReference?.timeIntervalSince1970,
                                ageThresholdDays: ageThresholdDays)
            case .file:
                r = Self.measureFile(rootID: root.spec.id, path: path, budget: budget, identities: identities,
                                     ageReference: ageReference?.timeIntervalSince1970, ageThresholdDays: ageThresholdDays)
            }
            // FileTreeScanner measures from the shared start (for the budget); report this root's own time.
            let rootEnd = monotonicNanoseconds()
            r.durationSeconds = rootEnd >= rootStart ? Double(rootEnd - rootStart) / 1e9 : 0
            used += max(r.total.stats.entries, 1)
            stopped = r.stopReason
            out.append(AIRootScan(rootID: root.spec.id, result: r))
        }
        excludedNestedEntries = identities.excludedEntries
        hardLinkTableFull = identities.hardLinkTableFull
        return out
    }

    static func empty(_ id: String, stop: ScanStopReason?, reason: String) -> TreeScanResult {
        TreeScanResult(rootID: id, groups: [:], total: GroupTally(), stopReason: stop, incompleteReasons: [reason],
                       rootError: nil, durationSeconds: 0, peakOpenDirectories: 0, hardLinkIdentitiesRetained: 0)
    }

    /// Single-file root: `lstat` metadata only (the file is never opened).
    static func measureFile(rootID: String, path: String, budget: ScanBudget, identities: ScanIdentityContext,
                            ageReference: Double? = nil, ageThresholdDays: Int? = nil) -> TreeScanResult {
        var r = empty(rootID, stop: nil, reason: "")
        r.incompleteReasons = []
        var st = stat()
        guard lstat(path, &st) == 0 else {
            r.rootError = FileTreeScanner.errnoLabel(errno)
            return r
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            r.rootError = "root_not_file"
            return r
        }
        var t = GroupTally()
        let logical = UInt64(max(st.st_size, 0))
        let allocated = UInt64(max(st.st_blocks, 0)) &* 512
        if st.st_nlink > 1 {
            let (seen, full) = identities.recordHardLink(device: st.st_dev, inode: st.st_ino,
                                                         capacity: budget.maxHardLinkIdentities)
            if seen {
                t.stats.duplicateHardLinks = 1
                r.groups[""] = t
                return r
            }
            if full { r.incompleteReasons = ["hardlink_table_full"] }
            t.stats.hardLinkedFiles = 1
            t.privateUnknownFiles = 1
        } else if budget.measurePrivateSize, let p = PrivateSize.read(directoryFD: AT_FDCWD, name: path) {
            t.addPrivate(p)
        } else {
            t.privateUnknownFiles = 1
        }
        t.stats.files = 1
        if allocated < logical { t.stats.sparseFiles = 1 }
        t.addLogical(logical)
        t.addAllocated(allocated)
        t.noteModification(Double(st.st_mtimespec.tv_sec))
        t.noteAge(modification: st.st_mtimespec.tv_sec > 0 ? Double(st.st_mtimespec.tv_sec) : nil, reference: ageReference,
                  logical: logical, allocated: allocated, thresholdDays: ageThresholdDays)
        r.groups[""] = t
        r.total = t
        return r
    }
}

// MARK: - Report

public struct AIProviderReport: Sendable, Hashable, Codable {
    public var discovery: AIVariantDiscovery
    public var compatibility: AIVariantCompatibility
    /// Data-location variables of Loadvian's own environment (values are never reported).
    public var overrides: [AIEnvironmentOverride]
    /// The storage configuration the inventory *assumes*: `assumed_default` when every relevant variable is unset
    /// or names the default root in Loadvian's own process, otherwise `unknown`. It is never a verified statement
    /// about running provider processes, whose environment and launch configuration are not read.
    public var assumedConfiguration: String
    /// Always `loadvian-process-environment-only`: where the override evidence comes from.
    public var configurationEvidence: String
    /// Always `not_verified`: the effective configuration of external provider processes is unknown.
    public var runningProviderConfiguration: String
}

public struct AIRootReport: Sendable, Hashable, Codable {
    public var id: String
    public var location: String
    public var kind: AIRootKind
    public var family: AIProviderFamily
    public var owners: [AIProviderVariant]
    public var shared: Bool
    public var resolution: AIRootResolution
    public var duplicateOf: String?
    public var nestedIn: [String]
    public var authorizedOperations: [AIRootOperation]
    public var measurement: AIStorageMeasurement
    public var durationSeconds: Double?
}

public struct AICategoryReport: Sendable, Hashable, Codable {
    public var id: String
    public var family: AIProviderFamily
    public var artifactClass: AIArtifactClass
    public var classLabel: String
    public var purpose: String
    public var evidence: AIEvidenceSource
    public var owners: [AIProviderVariant]
    public var disposition: AIArtifactDisposition
    public var conservative: Bool
    /// Number of aggregated groups (names are never reported).
    public var groupCount: Int
    public var measurement: AIStorageMeasurement
    /// M8-C: modification-age distribution (nil when the scan collected none).
    public var age: AIAgeDistribution?
}

public struct AITotals: Sendable, Hashable, Codable {
    /// Family, or nil for the overall total.
    public var family: AIProviderFamily?
    public var measurement: AIStorageMeasurement
    /// Allocated bytes whose final disposition is protected (derived from dispositions, not category names).
    public var protectedAllocatedBytes: Measured<UInt64>
    /// Allocated bytes classified PX.
    public var unknownAllocatedBytes: Measured<UInt64>
    public var candidateBytes: Measured<UInt64>
    /// M8-C: modification-age distribution (nil when the scan collected none).
    public var age: AIAgeDistribution?
}

public struct AICleanupStatus: Sendable, Hashable, Codable {
    public var capability: String
    public var evaluation: String
    public var detail: String

    public static let unsupported = AICleanupStatus(
        capability: "unsupported", evaluation: "not_evaluated",
        detail: "AI cleanup planning is unsupported in this version; every AI artifact is protected")
}

public struct AIScanSummary: Sendable, Hashable, Codable {
    public var performed: Bool
    public var refusal: String?
    public var maxDurationSeconds: Double
    public var maxEntries: Int
    public var entries: Int
    public var durationSeconds: Double?
    public var stopReason: ScanStopReason?
    public var excludedNestedEntries: Int
    public var completeness: ScanCompleteness
}

public struct AIStorageReport: Sendable, Hashable, Codable {
    public var generatedAt: Date
    public var scan: AIScanSummary
    public var providers: [AIProviderReport]
    public var roots: [AIRootReport]
    public var categories: [AICategoryReport]
    public var families: [AITotals]
    public var totals: AITotals
    public var cleanup: AICleanupStatus
    /// Standing caveats (machine-readable codes).
    public var uncertainty: [String]
    /// M8-C: measurement methodology and root catalog revision of this report.
    public var methodology: AIReportMethodology
    /// M8-C: conservative project attribution (nil when not evaluated).
    public var attribution: AIAttributionReport?
    /// M8-C: whether `storage ai scan` saved aggregate snapshots (set by the CLI; nil elsewhere).
    public var history: AIHistorySaveStatus?
}

/// Saved-or-not status of a scan's aggregate snapshots (inventory and history are distinct, D-177).
public struct AIHistorySaveStatus: Sendable, Hashable, Codable {
    public var saved: Bool
    public var snapshotIDs: [String]
    public var prunedSnapshots: Int
    public var detail: String

    public init(saved: Bool, snapshotIDs: [String], prunedSnapshots: Int, detail: String) {
        self.saved = saved
        self.snapshotIDs = snapshotIDs
        self.prunedSnapshots = prunedSnapshots
        self.detail = detail
    }
}

public struct AIReportMethodology: Sendable, Hashable, Codable {
    public var version: Int
    public var catalogRevision: String
    /// Fixed reference of the age distribution (scan start); nil when no age data was collected.
    public var ageReference: Date?
    /// Known locations deliberately outside the catalog (never measured; D-181).
    public var pendingRootCoverage: [String]
}

/// Pure assembly of the report from discovery, resolution and scan results.
public enum AIStorageReportBuilder {
    public struct Input: Sendable {
        public var now: Date
        public var families: Set<AIProviderFamily>
        public var discoveries: [AIVariantDiscovery]
        public var overrides: [String: AIEnvironmentOverride]
        public var roots: [AIResolvedRoot]
        /// Nil when no scan was performed (`refusal` says why).
        public var scans: [AIRootScan]?
        public var refusal: String?
        public var budget: ScanBudget
        public var excludedNestedEntries: Int
        public var hardLinkTableFull: Bool
        /// M8-C: the age reference the scan used (nil: no age data).
        public var ageReference: Date?
        /// M8-C: registered projects for attribution (nil: attribution not evaluated).
        public var projects: [AIRegisteredProject]?

        public init(now: Date, families: Set<AIProviderFamily>, discoveries: [AIVariantDiscovery],
                    overrides: [String: AIEnvironmentOverride], roots: [AIResolvedRoot], scans: [AIRootScan]?,
                    refusal: String?, budget: ScanBudget, excludedNestedEntries: Int = 0, hardLinkTableFull: Bool = false,
                    ageReference: Date? = nil, projects: [AIRegisteredProject]? = nil) {
            self.ageReference = ageReference
            self.projects = projects
            self.now = now
            self.families = families
            self.discoveries = discoveries
            self.overrides = overrides
            self.roots = roots
            self.scans = scans
            self.refusal = refusal
            self.budget = budget
            self.excludedNestedEntries = excludedNestedEntries
            self.hardLinkTableFull = hardLinkTableFull
        }
    }

    public static func build(_ input: Input) -> AIStorageReport {
        let privateMeasured = input.budget.measurePrivateSize
        let wanted = input.families.isEmpty ? Set(AIProviderFamily.allCases) : input.families
        let discoveries = input.discoveries.filter { wanted.contains($0.family) }
        let compat = Dictionary(discoveries.map { ($0.variant, AICompatibilityRegistry.evaluate($0)) },
                                uniquingKeysWith: { a, _ in a })

        // Providers
        let providers = discoveries.map { d -> AIProviderReport in
            let vars = Array(Set(AIRootCatalog.all.filter { $0.owners.contains(d.variant) }.compactMap(\.overrideVariable))).sorted()
            let ov = vars.map { input.overrides[$0] ?? AIEnvironmentOverride(variable: $0, status: .notSet) }
            let assumed = ov.allSatisfy { $0.status == .notSet || $0.status == .matchesDefault } ? "assumed_default" : "unknown"
            return AIProviderReport(discovery: d, compatibility: compat[d.variant]!, overrides: ov,
                                    assumedConfiguration: assumed,
                                    configurationEvidence: "loadvian-process-environment-only",
                                    runningProviderConfiguration: "not_verified")
        }

        let scans = Dictionary((input.scans ?? []).map { ($0.rootID, $0.result) }, uniquingKeysWith: { a, _ in a })
        let roots = input.roots.filter { wanted.contains($0.spec.family) }

        // Classification is conservative when any writer of the root has an untested or unknown version.
        // A variant that is not installed but left data behind also has an unknown version. Variants without a
        // discovery entry (provider filter, pure unit use) do not influence the decision.
        func conservative(_ root: AIResolvedRoot) -> Bool {
            root.owners.contains { v in
                guard let c = compat[v] else { return false }
                let s = c.status(.artifactClassification)
                return s != .verified && s != .partiallyVerified
            }
        }

        var rootReports: [AIRootReport] = []
        struct CategoryKey: Hashable { let id: String; let cls: AIArtifactClass }
        struct CategoryAcc { var category: AIArtifactCategory; var family: AIProviderFamily; var owners: Set<AIProviderVariant>
            var tally = GroupTally(); var groups = 0; var reasons: [String] = []; var partial = false; var conservative = false }
        var categories: [CategoryKey: CategoryAcc] = [:]
        var familyTally: [AIProviderFamily: GroupTally] = [:]
        var familyReasons: [AIProviderFamily: [String]] = [:]
        var familyScanned: Set<AIProviderFamily> = []

        for root in roots {
            let fam = root.spec.family
            var measurement: AIStorageMeasurement
            var duration: Double?
            switch root.resolution {
            case .resolved:
                if let r = scans[root.spec.id] {
                    let completeness = StorageInventoryBuilder.completeness(of: r)
                    measurement = AIStorageMeasurement.from(r.total, completeness: completeness, privateMeasured: privateMeasured)
                    duration = r.durationSeconds
                    familyScanned.insert(fam)
                    familyTally[fam, default: GroupTally()].merge(r.total)
                    if measurement.completeness.status != .complete {
                        familyReasons[fam, default: []] += measurement.completeness.reasons
                        if measurement.completeness.reasons.isEmpty { familyReasons[fam, default: []].append("partial") }
                    }
                    let cons = conservative(root)
                    for (key, tally) in r.groups {
                        let cat = AIArtifactClassifier.category(for: key, in: root.spec, conservative: cons)
                        let k = CategoryKey(id: cat.id, cls: cat.artifactClass)
                        var acc = categories[k] ?? CategoryAcc(category: cat, family: fam, owners: [])
                        acc.owners.formUnion(root.owners)
                        acc.tally.merge(tally)
                        acc.groups += 1
                        acc.conservative = acc.conservative || cons
                        if completeness.status != .complete {
                            acc.partial = true
                            acc.reasons += completeness.reasons
                        }
                        categories[k] = acc
                    }
                } else {
                    measurement = .notMeasured(input.scans == nil ? "scan not performed" : "not scanned")
                    if input.scans != nil { familyReasons[fam, default: []].append("root_not_scanned") }
                }
            case .duplicate:
                measurement = .notMeasured("same filesystem object as \(root.duplicateOf ?? "another root"); counted once there")
            case .missing:
                measurement = .notMeasured("root not present")
            case .symbolicLink, .notCanonical, .unexpectedType, .inaccessible:
                measurement = .notMeasured("root \(root.resolution.rawValue); not scanned")
                familyReasons[fam, default: []].append("root_" + root.resolution.rawValue)
            }
            rootReports.append(AIRootReport(
                id: root.spec.id, location: root.spec.displayLocation, kind: root.spec.kind, family: fam,
                owners: root.owners, shared: root.owners.count > 1, resolution: root.resolution,
                duplicateOf: root.duplicateOf, nestedIn: root.nestedIn,
                authorizedOperations: AIRootOperation.allCases.filter { root.spec.authorizes($0) },
                measurement: measurement, durationSeconds: duration))
        }

        let categoryReports = categories.values.map { acc -> AICategoryReport in
            let completeness = ScanCompleteness(status: acc.partial ? .partial : .complete, reasons: acc.reasons)
            return AICategoryReport(
                id: acc.category.id, family: acc.family, artifactClass: acc.category.artifactClass,
                classLabel: acc.category.artifactClass.label, purpose: acc.category.purpose, evidence: acc.category.evidence,
                owners: acc.owners.sorted(), disposition: AIArtifactClassifier.disposition(for: acc.category),
                conservative: acc.conservative, groupCount: acc.groups,
                measurement: .from(acc.tally, completeness: completeness, privateMeasured: privateMeasured),
                age: input.ageReference.flatMap { ref in acc.tally.age.map {
                    AIAgeDistribution($0, reference: ref, complete: completeness.status == .complete) } })
        }.sorted { ($0.family, $0.artifactClass, $0.id) < ($1.family, $1.artifactClass, $1.id) }

        func sum(_ cats: [AICategoryReport], _ include: (AICategoryReport) -> Bool, _ what: String,
                 whole: AIStorageMeasurement) -> Measured<UInt64> {
            // A subtotal is never more certain than the total it belongs to: an incomplete family or scan has no
            // known protected/unknown bytes, even when the categories seen so far are complete (or absent).
            guard whole.allocatedBytes.value != nil else {
                return .missing(unit: "bytes", source: "category dispositions", validity: .unavailable,
                                detail: "the scanned total is incomplete")
            }
            var total: UInt64 = 0
            for c in cats where include(c) {
                guard let v = c.measurement.allocatedBytes.value else {
                    return .missing(unit: "bytes", source: "category dispositions", validity: .unavailable,
                                    detail: "a contributing category is incomplete")
                }
                let (r, o) = total.addingReportingOverflow(v)
                if o { return .missing(unit: "bytes", source: "category dispositions", validity: .invalidOutput, detail: "overflow") }
                total = r
            }
            return .valid(total, unit: "bytes", source: "category dispositions", derivation: .derived, detail: what)
        }
        let candidate = Measured<UInt64>.missing(unit: "bytes", source: "cleanup evaluation", validity: .unsupported,
                                                 detail: "not evaluated: AI cleanup planning is unsupported")

        func totals(_ family: AIProviderFamily?, tally: GroupTally, reasons: [String], scanned: Bool) -> AITotals {
            let cats = categoryReports.filter { family == nil || $0.family == family }
            let measurement: AIStorageMeasurement = scanned
                ? .from(tally, completeness: ScanCompleteness(status: reasons.isEmpty ? .complete : .partial, reasons: reasons),
                        privateMeasured: privateMeasured)
                : .notMeasured(input.scans == nil ? "scan not performed" : "no roots present")
            return AITotals(family: family, measurement: measurement,
                            protectedAllocatedBytes: scanned
                                ? sum(cats, { $0.disposition == .protected }, "disposition protected", whole: measurement)
                                : measurement.allocatedBytes,
                            unknownAllocatedBytes: scanned
                                ? sum(cats, { $0.artifactClass == .px }, "class PX", whole: measurement)
                                : measurement.allocatedBytes,
                            candidateBytes: candidate,
                            age: scanned ? input.ageReference.flatMap { ref in tally.age.map {
                                AIAgeDistribution($0, reference: ref, complete: measurement.completeness.status == .complete) } }
                                : nil)
        }
        let familyTotals = wanted.sorted().map { f in
            totals(f, tally: familyTally[f] ?? GroupTally(), reasons: familyReasons[f] ?? [], scanned: familyScanned.contains(f))
        }
        var all = GroupTally()
        for t in familyTally.values { all.merge(t) }
        let allReasons = wanted.sorted().flatMap { familyReasons[$0] ?? [] }
        let overall = totals(nil, tally: all, reasons: allReasons, scanned: !familyScanned.isEmpty)

        let entries = (input.scans ?? []).reduce(0) { $0 + $1.result.total.stats.entries }
        let stop = (input.scans ?? []).compactMap(\.result.stopReason).first
        let duration = input.scans.map { s in s.reduce(0.0) { $0 + $1.result.durationSeconds } }
        var uncertainty = ["apfs_clones_counted_per_reference", "allocated_is_not_reclaimable",
                           "unique_physical_usage_unknowable", "complete_traversal_does_not_prove_all_locations_known",
                           "other_process_environment_unknown"]
        if input.hardLinkTableFull { uncertainty.append("hardlink_table_full") }
        if rootReports.contains(where: \.shared) { uncertainty.append("shared_roots_counted_once") }
        if providers.contains(where: { $0.assumedConfiguration != "assumed_default" }) { uncertainty.append("environment_override_present") }

        return AIStorageReport(
            generatedAt: input.now,
            scan: AIScanSummary(performed: input.scans != nil, refusal: input.refusal,
                                maxDurationSeconds: input.budget.maxDurationSeconds, maxEntries: input.budget.maxEntries,
                                entries: entries, durationSeconds: duration, stopReason: stop,
                                excludedNestedEntries: input.excludedNestedEntries,
                                completeness: input.scans == nil ? .notScanned : overall.measurement.completeness),
            providers: providers, roots: rootReports, categories: categoryReports, families: familyTotals,
            totals: overall, cleanup: .unsupported, uncertainty: uncertainty,
            methodology: AIReportMethodology(version: AIHistoryMethodology.version, catalogRevision: AIRootCatalog.revision,
                                             ageReference: input.ageReference,
                                             pendingRootCoverage: AIRootCatalog.pendingCoverage
                                                .filter { wanted.contains($0.family) }.map(\.location)),
            attribution: input.scans == nil ? nil : AIAttributionEngine.attribute(
                roots: roots, scans: scans, families: wanted.sorted(),
                familyComplete: Dictionary(familyTotals.compactMap { t in t.family.map { ($0, t.measurement.completeness.status == .complete) } },
                                           uniquingKeysWith: { a, _ in a }),
                projects: input.projects, reference: input.ageReference ?? input.now))
    }
}
