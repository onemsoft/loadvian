import Foundation
import SRMCore

/// How a plan treats one inventory item.
public enum PlanDisposition: String, Sendable, Hashable, Codable, Comparable {
    /// Could be proposed for a future, separately authorized cleanup. Not authorized by this plan.
    case potentialCandidate = "potential_candidate"
    /// Only a person can decide (unavailable devices, ambiguous ownership, uncertain activity).
    case requiresManualReview = "requires_manual_review"
    /// Never proposed.
    case protected
    /// Not enough evidence (not measured, incomplete measurement, unknown risk).
    case insufficientEvidence = "insufficient_evidence"

    public static func < (lhs: PlanDisposition, rhs: PlanDisposition) -> Bool { lhs.rawValue < rhs.rawValue }
}

public struct PlanEntry: Sendable, Hashable, Codable {
    public var itemID: String
    public var category: StorageCategory
    public var label: String
    public var location: String
    public var disposition: PlanDisposition
    public var risk: CleanupRisk
    public var reasons: [StorageReason]
    public var protectionReasons: [ProtectionReason]
    public var allocatedBytes: Measured<UInt64>
    public var reclaimable: ReclaimableEstimate
    public var reversible: Bool
    public var reversibility: StorageReasonCode
    public var recreationCosts: [RecreationCost]
    /// What a future execution would require. Plans carry no authority themselves.
    public var requiredAuthorization: StorageReasonCode
}

public struct PlanTotals: Sendable, Hashable, Codable {
    public var candidateCount: Int
    public var reviewCount: Int
    public var protectedCount: Int
    public var insufficientEvidenceCount: Int
    /// Sum over potential candidates; valid only when every candidate has a complete measurement.
    public var candidateAllocatedBytes: Measured<UInt64>
    public var candidateReclaimable: ReclaimableEstimate
}

/// A read-only, deterministic cleanup preview. It is data, not a command: it contains no shell
/// commands, no approval tokens and cannot be executed by anything in this product.
public struct CleanupPlan: Sendable, Hashable, Codable {
    /// 2 = reason codes instead of English sentences (R-016), no reclaimable lower bound (R-015).
    public static let currentSchemaVersion = 2
    public static let rulesVersion = "phase03-rules-2"

    public var schemaVersion: Int
    public var planID: String
    public var rulesVersion: String
    public var createdAt: MeasurementTimestamp
    public var inventorySnapshotID: String
    public var filter: [StorageCategory]
    /// Always false. There is no apply command; execution needs the future trusted approval surface (D-017).
    public let executable: Bool
    public var entries: [PlanEntry]
    public var totals: PlanTotals
    public var notes: [StorageReasonCode]

    init(planID: String, createdAt: MeasurementTimestamp, inventorySnapshotID: String, filter: [StorageCategory],
         entries: [PlanEntry], totals: PlanTotals, notes: [StorageReasonCode]) {
        self.schemaVersion = Self.currentSchemaVersion
        self.planID = planID
        self.rulesVersion = Self.rulesVersion
        self.createdAt = createdAt
        self.inventorySnapshotID = inventorySnapshotID
        self.filter = filter
        self.executable = false
        self.entries = entries
        self.totals = totals
        self.notes = notes
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, planID, rulesVersion, createdAt, inventorySnapshotID, filter, executable, entries, totals, notes
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
        guard schemaVersion == Self.currentSchemaVersion else {
            throw DecodingError.dataCorruptedError(forKey: .schemaVersion, in: c,
                                                   debugDescription: "unsupported cleanup plan schema \(schemaVersion)")
        }
        planID = try c.decode(String.self, forKey: .planID)
        rulesVersion = try c.decode(String.self, forKey: .rulesVersion)
        createdAt = try c.decode(MeasurementTimestamp.self, forKey: .createdAt)
        inventorySnapshotID = try c.decode(String.self, forKey: .inventorySnapshotID)
        filter = try c.decode([StorageCategory].self, forKey: .filter)
        // A decoded plan can never become executable.
        executable = false
        entries = try c.decode([PlanEntry].self, forKey: .entries)
        totals = try c.decode(PlanTotals.self, forKey: .totals)
        notes = try c.decode([StorageReasonCode].self, forKey: .notes)
    }
}

/// Builds cleanup previews from an inventory. Pure and deterministic: the same inventory and filter
/// always give the same plan (including its identifier).
public enum CleanupPlanner {
    /// A future trusted approval surface with single-use approval tokens (D-017); not available yet.
    public static let requiredAuthorization = StorageReasonCode.singleUseApprovalRequired

    public static func plan(_ inventory: StorageInventory, categories: Set<StorageCategory> = []) -> CleanupPlan {
        let selected = inventory.items.filter { categories.isEmpty || categories.contains($0.category) }
        let entries = selected.map(entry).sorted {
            ($0.disposition, $0.category, $0.itemID) < ($1.disposition, $1.category, $1.itemID)
        }
        let candidates = entries.filter { $0.disposition == .potentialCandidate }
        let allocated = candidates.compactMap(\.allocatedBytes.value)
        let allocatedTotal: Measured<UInt64> = allocated.count == candidates.count
            ? .valid(StorageInventoryBuilder.saturatingSum(allocated), unit: "bytes", source: "sum of candidate allocated sizes",
                     derivation: .derived, confidence: .medium)
            : .missing(unit: "bytes", source: "sum of candidate allocated sizes", validity: .unavailable)
        let reclaimable: ReclaimableEstimate
        let ranges = candidates.map(\.reclaimable)
        if !ranges.isEmpty, ranges.allSatisfy({ $0.validity == .valid }) {
            let uppers = ranges.compactMap(\.upperBytes)
            reclaimable = ReclaimableEstimate(
                upperBytes: StorageInventoryBuilder.saturatingSum(uppers), validity: .valid, basis: .candidateUpperBoundSum,
                caveats: ReclaimableEstimate.standardCaveats + [.cloneDoubleCountAcrossItems])
        } else {
            reclaimable = .unknown(ranges.isEmpty ? .noCandidates : .candidatesIncomplete)
        }
        let totals = PlanTotals(
            candidateCount: candidates.count,
            reviewCount: entries.filter { $0.disposition == .requiresManualReview }.count,
            protectedCount: entries.filter { $0.disposition == .protected }.count,
            insufficientEvidenceCount: entries.filter { $0.disposition == .insufficientEvidence }.count,
            candidateAllocatedBytes: allocatedTotal, candidateReclaimable: reclaimable)
        let filter = categories.sorted()
        let idText = inventory.snapshotID + "|" + filter.map(\.rawValue).joined(separator: ",") + "|" + CleanupPlan.rulesVersion
            + "|" + entries.map { "\($0.itemID)=\($0.disposition.rawValue)" }.joined(separator: ";")
        var notes: [StorageReasonCode] = [.previewOnly, .candidatesNotAuthorized, .trashDoesNotReclaim]
        if inventory.scans.isEmpty { notes.append(.inventoryNotMeasured) }
        if !inventory.activity.isFresh(now: inventory.collectedAt) { notes.append(.activityStale) }
        return CleanupPlan(planID: "plan-" + StableHash.fnv1a64(idText), createdAt: inventory.collectedAt,
                           inventorySnapshotID: inventory.snapshotID, filter: filter, entries: entries,
                           totals: totals, notes: notes)
    }

    static func entry(_ item: StorageItem) -> PlanEntry {
        let assessment = StorageRiskClassifier.assess(item)
        let disposition: PlanDisposition
        if item.protection.status == .protected {
            disposition = .protected
        } else if item.measurement.completeness.status != .complete || assessment.risk == .unknown {
            disposition = .insufficientEvidence
        } else if item.protection.status == .requiresReview || item.attribution == .ambiguous
                    || item.attribution == .unknown || assessment.risk == .high {
            disposition = .requiresManualReview
        } else {
            disposition = .potentialCandidate
        }
        return PlanEntry(
            itemID: item.id, category: item.category, label: item.label, location: item.location,
            disposition: disposition, risk: disposition == .protected ? .protected : assessment.risk,
            reasons: assessment.reasons, protectionReasons: item.protection.reasons,
            allocatedBytes: item.measurement.allocatedBytes,
            reclaimable: disposition == .potentialCandidate ? item.measurement.reclaimable
                                                            : .unknown(.notACandidate),
            reversible: false,
            reversibility: .irreversibleOnceExecuted,
            recreationCosts: assessment.recreationCosts, requiredAuthorization: requiredAuthorization)
    }
}
