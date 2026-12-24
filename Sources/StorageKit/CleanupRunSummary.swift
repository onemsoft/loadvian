import Foundation

/// What one run of approved cleanups came to (v1.4.0 M15-C). Four separate numbers that are never put in place of each other:
/// the estimate before, what was removed, what the disk shows, and the goal.
public struct CleanupRunSummary: Sendable, Hashable, Codable {
    /// How the change of the free space relates to what was removed.
    public enum Gain: String, Sendable, Hashable, Codable, CaseIterable {
        case nothingRemoved = "nothing_removed"
        /// Not measured on the same volume before and after every removal.
        case unavailable
        case consistent
        /// Snapshots or clones still hold the data, or something else wrote meanwhile.
        case less
        /// Something else freed space meanwhile.
        case more
    }

    public var items: Int
    /// Upper bounds of all approved items; nil when one is unknown.
    public var plannedUpperBytes: UInt64?
    /// Counted while removing, on disk. An upper bound of what the volume gets back.
    public var removedBytes: UInt64
    public var removedLogicalBytes: UInt64
    /// Change of the free space of the volume around the removals. It includes everything else that happened.
    public var observedFreeDelta: Int64?
    public var gain: Gain
    public var goalBytes: UInt64?

    public var deleted: Int
    public var partial: Int
    /// Refused or cancelled before anything was changed.
    public var untouched: Int
    /// Failed, uncertain or preserved: the outcome needs attention.
    public var unsettled: Int
    /// Stable codes of everything that kept an item from being cleaned completely.
    public var reasons: [String]
    /// A rest is in Loadvian's staging folder or an outcome is open.
    public var needsRecovery: Bool

    /// The free space of the disk, not the removed size, decides. Nil without a goal or a measurement.
    public var goalReached: Bool? {
        guard let goal = goalBytes, let d = observedFreeDelta else { return nil }
        return d >= 0 && UInt64(d) >= goal
    }

    /// Whether the goal was reached is a separate question from whether the cleanup completed.
    public enum GoalOutcome: String, Sendable, Hashable, CaseIterable {
        case reached
        case missed
        case unknown
    }

    /// Nil without a goal. A run that removed nothing missed it, also without a measurement.
    public var goalOutcome: GoalOutcome? {
        guard goalBytes != nil else { return nil }
        if gain == .nothingRemoved { return .missed }
        return goalReached.map { $0 ? .reached : .missed } ?? .unknown
    }

    public init(_ results: [CleanupItemResult], goalBytes: UInt64? = nil) {
        items = results.count
        self.goalBytes = goalBytes
        plannedUpperBytes = results.contains { $0.estimatedBytes == nil } ? nil
            : StorageInventoryBuilder.saturatingSum(results.compactMap(\.estimatedBytes))
        let removed = results.filter { [.deleted, .partiallyDeleted].contains($0.outcome) }
        removedBytes = StorageInventoryBuilder.saturatingSum(removed.compactMap(\.removal?.allocatedBytes))
        removedLogicalBytes = StorageInventoryBuilder.saturatingSum(removed.compactMap(\.removal?.logicalBytes))
        let deltas = removed.map(\.observedFreeDelta)
        observedFreeDelta = removed.isEmpty || deltas.contains(nil) ? nil
            : deltas.compactMap { $0 }.reduce(0) { a, b in
                let (s, o) = a.addingReportingOverflow(b)
                return o ? (b > 0 ? .max : .min) : s
            }
        deleted = results.filter { $0.outcome == .deleted }.count
        partial = results.filter { $0.outcome == .partiallyDeleted }.count
        untouched = results.filter { [.refused, .cancelled].contains($0.outcome) }.count
        unsettled = results.filter { [.failed, .uncertain, .preserved].contains($0.outcome) }.count
        reasons = Array(Set(results.filter { $0.outcome != .deleted }.flatMap { r in r.failures.isEmpty ? [r.errorCode].compactMap { $0 } : r.failures.map(\.rawValue) })).sorted()
        needsRecovery = results.contains(where: \.needsRecovery)
        gain = if removed.isEmpty { .nothingRemoved } else if let d = observedFreeDelta {
            // A tenth of difference is ordinary bookkeeping of the file system.
            switch Double(d) - Double(removedBytes) {
            case ..<(-0.1 * Double(removedBytes)): .less
            case (0.1 * Double(removedBytes)).nextUp...: .more
            default: .consistent
            }
        } else { .unavailable }
    }
}
