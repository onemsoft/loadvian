import Foundation
import StorageKit

// v1.4.0 M15-C, Smart Optimize (D-295): which of the items a cleanup review already allows fit a goal, and why the others
// do not. Pure: no files, no clock, no authority. A plan never deletes and never replaces an approval.

public enum SpaceGoal: Sendable, Hashable {
    /// Everything that is worth it: safe, cheap to get back, and not tiny.
    case recommended
    /// This much space, with as little to rebuild as possible.
    case bytes(UInt64)
}

/// Why an item is not picked. Stable codes; text lives in the presentation layers.
public enum SpaceExclusion: String, Sendable, Hashable, Codable, CaseIterable {
    case protected
    case activeWork = "active_work"
    case insufficientEvidence = "insufficient_evidence"
    case requiresReview = "requires_review"
    /// Loadvian has no verified way to clean this kind of item.
    case notSupported = "not_supported"
    /// The way exists but is not released for the user's own files yet (D-410).
    case awaitingValidation = "awaiting_validation"
    /// Getting it back is not possible or not known.
    case losesData = "loses_data"
    case sizeUnknown = "size_unknown"
    case recentlyUsed = "recently_used"
    case useUnknown = "use_unknown"
    case staleEvidence = "stale_evidence"
    case smallBenefit = "small_benefit"
    /// Suitable, but the goal is reached without it.
    case notNeeded = "not_needed"

    /// The user may still pick it, with the warnings and checks of every manual choice. The others stay out.
    public var allowsManualChoice: Bool {
        switch self {
        case .recentlyUsed, .useUnknown, .staleEvidence, .smallBenefit, .notNeeded: true
        default: false
        }
    }
}

public struct SpacePlan: Sendable, Hashable {
    public enum Status: String, Sendable, Hashable, Codable {
        /// The picks reach the goal, by their upper bounds. In the recommended mode: there are picks.
        case ready
        /// Every suitable item is picked and it is not enough. The rules are never relaxed for a goal.
        case belowGoal = "below_goal"
        /// Nothing can be picked automatically.
        case nothingSuitable = "nothing_suitable"
        /// The scan is too old to pick anything from it.
        case staleEvidence = "stale_evidence"
    }

    public struct Pick: Sendable, Hashable, Identifiable {
        public var id: String { candidate.id }
        /// 1 is the first to be cleaned.
        public var priority: Int
        public var candidate: CleanupCandidate
    }

    public struct Excluded: Sendable, Hashable, Identifiable {
        public var id: String { candidate.id }
        public var candidate: CleanupCandidate
        public var reason: SpaceExclusion
    }

    public var goal: SpaceGoal
    public var status: Status
    public var picks: [Pick]
    /// Manual choices first, then the rest; larger first.
    public var excluded: [Excluded]
    /// Upper bounds, never a promise: snapshots, clones and other activity change what the disk gets back.
    public var pickedUpperBytes: UInt64
    /// All suitable items together.
    public var suitableUpperBytes: UInt64

    public var goalBytes: UInt64? { if case .bytes(let b) = goal { b } else { nil } }
    public var manualChoices: [Excluded] { excluded.filter(\.reason.allowsManualChoice) }
    /// One item alone is far larger than the goal and nothing smaller reaches it.
    public var exceedsGoal: Bool { goalBytes.map { $0 > 0 && status == .ready && pickedUpperBytes / 2 >= $0 } ?? false }
}

public enum SpaceGoalPlanner {
    /// Same limit as the recommendations (`AdvisorLimits.storageSeconds`).
    public static let evidenceSeconds: TimeInterval = 6 * 3_600
    /// Below this a full rebuild is not worth recommending.
    public static let minimumBenefit: UInt64 = 100_000_000

    /// How much it takes to get an item back; nil: never without the user's own choice.
    static func rank(_ costs: [RecreationCost]) -> Int? {
        var worst = 0
        for c in costs {
            switch c {
            case .regeneratedOnDemand: break
            // Every build output carries the note on symbols. The next build makes them again; only builds already given away
            // need the old ones, which the approval says (D-242, D-295).
            case .coldBuild, .symbolicationLoss: worst = max(worst, 1)
            case .reindex: worst = max(worst, 2)
            case .redownload: worst = max(worst, 3)
            case .recreateDevice, .userDataLoss, .diagnosticsLoss, .unknown: return nil
            }
        }
        return costs.isEmpty ? nil : worst
    }

    static func exclusion(_ c: CleanupCandidate, goal: SpaceGoal, now: Date) -> SpaceExclusion? {
        switch c.cleanupClass {
        case .protected: return .protected
        case .blockedByActiveWork: return .activeWork
        case .insufficientEvidence: return .insufficientEvidence
        case .requiresReview: return c.blockers == [.notExecutable] ? .notSupported : c.blockers == [.awaitingValidation] ? .awaitingValidation : .requiresReview
        case .potentiallyEligible: break
        }
        guard c.blockers.isEmpty, c.operation?.isExecutable == true else { return .notSupported }
        guard !c.dataLoss, rank(c.recreationCosts) != nil else { return .losesData }
        guard let bytes = c.reclaimableUpperBytes, bytes > 0 else { return .sizeUnknown }
        switch c.use {
        case .unused: break
        case .recent: return .recentlyUsed
        case .unknown, nil: return .useUnknown
        }
        // A date in the future says nothing about the age.
        guard let at = c.measuredAt, (0...evidenceSeconds).contains(now.timeIntervalSince(at)) else { return .staleEvidence }
        if goal == .recommended, bytes < minimumBenefit { return .smallBenefit }
        return nil
    }

    public static func plan(_ review: CleanupReview, goal: SpaceGoal, now: Date) -> SpacePlan {
        // A project folder contains its build output: only the output is listed, so that nothing counts twice.
        let withOutput = Set(review.candidates.compactMap { c in if case .buildProducts(let d) = c.target { d } else { nil } })
        var suitable: [CleanupCandidate] = []
        var excluded: [SpacePlan.Excluded] = []
        for c in review.candidates {
            if case .derivedData(let d) = c.target, withOutput.contains(d) { continue }
            // Empty folders take no space, so there is nothing to explain.
            if c.allocatedBytes == 0 { continue }
            if let reason = exclusion(c, goal: goal, now: now) { excluded.append(.init(candidate: c, reason: reason)) } else { suitable.append(c) }
        }
        suitable.sort(by: before)
        let picked: [CleanupCandidate]
        switch goal {
        case .recommended: picked = suitable
        case .bytes(let need): picked = cover(need, suitable)
        }
        let ids = Set(picked.map(\.id))
        excluded += suitable.filter { !ids.contains($0.id) }.map { .init(candidate: $0, reason: .notNeeded) }
        excluded.sort {
            ($0.reason.allowsManualChoice ? 0 : 1, bytes($1.candidate), $0.id) < ($1.reason.allowsManualChoice ? 0 : 1, bytes($0.candidate), $1.id)
        }
        let sum = CleanupReview.upperBytes(picked)
        let all = CleanupReview.upperBytes(suitable)
        let status: SpacePlan.Status = if picked.isEmpty {
            excluded.contains { $0.reason == .staleEvidence } ? .staleEvidence : .nothingSuitable
        } else if case .bytes(let need) = goal, sum < need { .belowGoal } else { .ready }
        return SpacePlan(goal: goal, status: status, picks: picked.enumerated().map { .init(priority: $0.offset + 1, candidate: $0.element) },
                         excluded: excluded, pickedUpperBytes: sum, suitableUpperBytes: all)
    }

    private static func bytes(_ c: CleanupCandidate) -> UInt64 { c.reclaimableUpperBytes ?? c.allocatedBytes ?? 0 }

    /// Cheapest to get back first, then the longest unused, then the larger one, then by name: the same input always gives
    /// the same order.
    static func before(_ a: CleanupCandidate, _ b: CleanupCandidate) -> Bool {
        let (x, y) = (rank(a.recreationCosts) ?? .max, rank(b.recreationCosts) ?? .max)
        if x != y { return x < y }
        let (u, v) = (a.lastUsed ?? .distantFuture, b.lastUsed ?? .distantFuture)
        if u != v { return u < v }
        if bytes(a) != bytes(b) { return bytes(a) > bytes(b) }
        return a.id < b.id
    }

    /// Reaches `need` without removing more than necessary. Cheaper cost classes are used up before a more expensive one is
    /// touched. Inside the last class the choice is the smaller of two: items below the remaining need, longest unused first
    /// (together less than twice the need), or the smallest single item that is enough.
    static func cover(_ need: UInt64, _ sorted: [CleanupCandidate]) -> [CleanupCandidate] {
        guard need > 0 else { return [] }
        var out: [CleanupCandidate] = []
        var left = need
        for r in Set(sorted.compactMap { rank($0.recreationCosts) }).sorted() {
            let group = sorted.filter { rank($0.recreationCosts) == r }
            guard sum(group) >= left else {
                out += group
                left -= sum(group)
                continue
            }
            let single = group.filter { bytes($0) >= left }.min { (bytes($0), $0.id) < (bytes($1), $1.id) }
            var several: [CleanupCandidate] = []
            for c in group where bytes(c) < left && sum(several) < left { several.append(c) }
            let enough = sum(several) >= left
            if enough { several = trimmed(several, left) }
            if let single, !enough || bytes(single) <= sum(several) { several = [single] }
            // The last step can make something cheaper unnecessary.
            return trimmed(out + several, need)
        }
        return out
    }

    /// Without what turned out not to be needed; the least urgent ones go first.
    private static func trimmed(_ picks: [CleanupCandidate], _ need: UInt64) -> [CleanupCandidate] {
        var kept = picks
        for c in picks.reversed() where sum(kept) - bytes(c) >= need { kept.removeAll { $0.id == c.id } }
        return kept
    }

    private static func sum(_ c: [CleanupCandidate]) -> UInt64 { StorageInventoryBuilder.saturatingSum(c.map(bytes)) }
}
