import Darwin
import Foundation
import SRMCore

// M8-F.2A (D-206): the daemon's validation of client-reported history snapshots and project roots. Pure
// except for the project-root check, which uses `realpath` and `lstat` only. A snapshot that passes is
// well-formed, bounded and consistent with this build's catalog; it is still a measurement reported by the
// Loadvian app or CLI, never one the service took itself, and it authorizes nothing (no cleanup, no
// compatibility promotion).

public enum AISnapshotValidation {
    public static let maxScanIDLength = 64
    public static let maxVariants = 8
    public static let maxRoots = 64
    public static let maxCategories = 128
    public static let maxUncertainty = 32
    public static let maxShortText = 160
    public static let maxVersions = 8
    public static let maxStates = 16
    /// Largest byte or count value accepted (2^53: exact in every JSON reader; ~9 PB).
    public static let maxMagnitude: UInt64 = 1 << 53
    /// Accepted clock skew for `completedAt` in the future.
    public static let futureSkew: TimeInterval = 300
    /// Earliest accepted measurement (before the feature existed nothing can be valid).
    public static let earliest = Date(timeIntervalSince1970: 1_767_225_600) // 2026-01-01T00:00:00Z
    /// Longest accepted scan (the traversal budget is at most 600 s; generous margin).
    public static let maxDuration: TimeInterval = 86_400

    /// Category identifiers of the compiled-in catalog for one family.
    public static func knownCategoryIDs(_ family: AIProviderFamily) -> Set<String> {
        var ids: Set<String> = []
        for spec in AIRootCatalog.all where spec.family == family {
            ids.insert(spec.defaultCategory.id)
            for r in spec.rules { ids.insert(r.category.id) }
        }
        return ids
    }

    public static func knownRootIDs(_ family: AIProviderFamily) -> Set<String> {
        Set(AIRootCatalog.all.filter { $0.family == family }.map(\.id))
    }

    static func token(_ s: String, max: Int) -> Bool {
        !s.isEmpty && s.utf8.count <= max && s.utf8.allSatisfy { c in
            (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || c == 0x2D || c == 0x2E
                || c == 0x5F || c == 0x2B || c == 0x3A
        }
    }

    static func text(_ s: String) -> Bool {
        s.utf8.count <= maxShortText && !s.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    static func magnitude(_ v: UInt64?) -> Bool { (v ?? 0) <= maxMagnitude }
    static func count(_ v: Int) -> Bool { v >= 0 && UInt64(v) <= maxMagnitude }

    /// Returns nil when the snapshot is acceptable, otherwise a short machine-readable reason.
    /// `knownProjectIDs`: every project id the registry knows (any state); attribution may name no other.
    public static func reason(_ s: AIFamilySnapshot, scanID: String, now: Date, knownProjectIDs: Set<String>) -> String? {
        guard s.payloadVersion == AIFamilySnapshot.currentPayloadVersion else { return "payload_version" }
        guard s.scanID == scanID, token(scanID, max: maxScanIDLength) else { return "scan_id" }
        guard s.methodologyVersion == AIHistoryMethodology.version else { return "methodology_version" }
        guard s.catalogRevision == AIRootCatalog.revision, s.catalogFingerprint == AIRootCatalog.fingerprint(s.family) else {
            return "catalog_revision"
        }
        guard s.startedAt >= earliest, s.completedAt >= s.startedAt, s.completedAt <= now.addingTimeInterval(futureSkew),
              s.completedAt.timeIntervalSince(s.startedAt) <= maxDuration else { return "timestamps" }
        let complete = s.completeness.status == .complete
        guard s.completeness.status != .notScanned else { return "completeness" }
        guard s.measurementValidity == (complete ? "valid" : "partial") else { return "measurement_validity" }
        guard s.completeness.reasons.count <= maxUncertainty, s.completeness.reasons.allSatisfy({ token($0, max: 64) }) else {
            return "completeness_reasons"
        }
        // Variants: known, of this family, unique, bounded strings.
        guard s.variants.count <= maxVariants, Set(s.variants.map(\.variant)).count == s.variants.count else { return "variants" }
        for v in s.variants {
            guard v.variant.family == s.family, v.versions.count <= maxVersions, v.runtimeVersions.count <= maxVersions,
                  (v.versions + v.runtimeVersions).allSatisfy({ token($0, max: 64) }), token(v.assumedConfiguration, max: 64)
            else { return "variants" }
        }
        // Roots: catalog identifiers of this family, unique.
        let rootIDs = knownRootIDs(s.family)
        guard s.roots.count <= maxRoots, Set(s.roots.map(\.id)).count == s.roots.count,
              s.roots.allSatisfy({ rootIDs.contains($0.id) }) else { return "roots" }
        // Categories: catalog identifiers of this family, unique, non-negative bounded amounts.
        let categoryIDs = knownCategoryIDs(s.family)
        guard s.categories.count <= maxCategories, Set(s.categories.map(\.id)).count == s.categories.count else {
            return "categories"
        }
        for c in s.categories {
            guard categoryIDs.contains(c.id), magnitude(c.allocatedBytes), magnitude(c.logicalBytes), count(c.files),
                  c.age.map(valid) ?? true else { return "categories" }
        }
        // Family measurement.
        let m = s.measurement
        guard [m.logicalBytes, m.allocatedBytes, m.privateBytes, m.protectedAllocatedBytes, m.unknownAllocatedBytes,
               m.sharedRootAllocatedBytes].allSatisfy(magnitude), count(m.files), count(m.directories) else {
            return "measurement"
        }
        // Shared roots are counted once inside the family total, so they can never exceed it.
        if let shared = m.sharedRootAllocatedBytes, let total = m.allocatedBytes, shared > total { return "shared_accounting" }
        guard s.age.map(valid) ?? true else { return "age" }
        guard s.uncertainty.count <= maxUncertainty, s.uncertainty.allSatisfy({ token($0, max: 64) }) else { return "uncertainty" }
        if let a = s.attribution {
            guard token(a.registryFingerprint, max: 128) || a.registryFingerprint.isEmpty, a.states.count <= maxStates,
                  a.projects.count <= 200, Set(a.projects.map(\.projectID)).count == a.projects.count else {
                return "attribution"
            }
            for st in a.states {
                guard valid(st.amount), st.roots >= 0, st.roots <= maxRoots, st.reasons.count <= maxUncertainty,
                      st.reasons.allSatisfy({ token($0, max: 64) }) else { return "attribution" }
            }
            for p in a.projects {
                // Probable at most (Q-055): a snapshot can never claim verified ownership.
                guard p.state != .verified, knownProjectIDs.contains(p.projectID), valid(p.amount) else { return "attribution" }
            }
            if a.states.contains(where: { $0.state == .verified && $0.amount.files > 0 }) { return "attribution" }
        }
        return nil
    }

    static func valid(_ a: AIAgeDistribution) -> Bool {
        a.buckets.count <= ModificationAgeBucket.allCases.count && Set(a.buckets.map(\.bucket)).count == a.buckets.count
            && a.buckets.allSatisfy { count($0.files) && magnitude($0.logicalBytes) && magnitude($0.allocatedBytes) }
    }

    static func valid(_ a: AIAttributionAmount) -> Bool {
        magnitude(a.allocatedBytes) && magnitude(a.logicalBytes) && count(a.files) && count(a.entries)
    }
}

/// M8-F.2A: validation of a project root for registration, shared by the daemon (authoritative) and the
/// clients (early feedback). `realpath` and `lstat` only: the directory is never listed, read or modified.
public enum AIProjectRootValidation {
    public enum Failure: String, Error, Sendable, Hashable {
        case notAbsolute = "root_not_absolute"
        case notADirectory = "root_not_a_directory"
        case tooBroad = "root_too_broad"
        case tooLong = "root_too_long"
    }

    public static func canonical(_ raw: String, homeDirectory: String = NSHomeDirectory()) -> Result<String, Failure> {
        guard raw.hasPrefix("/") else { return .failure(.notAbsolute) }
        guard raw.utf8.count <= 1_024 else { return .failure(.tooLong) }
        guard let canonical = realPath(raw), AIProjectRootAvailability.observe(canonical) == .available else {
            return .failure(.notADirectory)
        }
        guard canonical.utf8.count <= 1_024 else { return .failure(.tooLong) }
        let home = realPath(homeDirectory) ?? homeDirectory
        if canonical == "/" || canonical == home || home.hasPrefix(canonical + "/") { return .failure(.tooBroad) }
        return .success(canonical)
    }

    static func realPath(_ p: String) -> String? {
        guard let r = realpath(p, nil) else { return nil }
        defer { free(r) }
        return String(cString: r)
    }
}
