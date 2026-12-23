import Foundation

// M12 (D-269): what the saved AI storage measurements say, without the measurements themselves. The app, the CLI and the
// service build it with the same code, so every surface shows the same numbers. It holds no path, no file or directory
// name and no provider version; a project appears with the name the user gave it.

public struct AIHistorySummary: Sendable, Hashable, Codable {
    public struct Growth: Sendable, Hashable, Codable {
        /// Nil: against the previous comparable measurement.
        public var windowDays: Int?
        public var status: AIGrowthResult.Status
        public var reasons: [AINonComparableReason]
        public var baselineAt: Date?
        public var currentAt: Date?
        public var baselineBytes: UInt64?
        public var currentBytes: UInt64?
        /// Allocated bytes; nil when it cannot be calculated. Never extrapolated.
        public var deltaBytes: Int64?

        public init(_ r: AIGrowthResult) {
            let a = r.scopes.first { $0.scope == "family" }?.allocated
            windowDays = r.windowDays
            status = r.status
            reasons = r.reasons
            baselineAt = r.baselineAt
            currentAt = r.currentAt
            baselineBytes = a?.baselineBytes
            currentBytes = a?.currentBytes
            deltaBytes = a?.deltaBytes
        }
    }

    public struct Family: Sendable, Hashable, Codable {
        public var family: AIProviderFamily
        public var snapshots: Int
        /// The newest measurement, complete or not.
        public var measuredAt: Date?
        public var complete: Bool
        /// Nil unless the newest measurement is complete.
        public var allocatedBytes: UInt64?
        public var protectedBytes: UInt64?
        public var growth: [Growth]
    }

    public struct Project: Sendable, Hashable, Codable {
        public var id: String
        public var name: String
        /// `probable` at most (Q-055); `unattributed` without a usable measurement.
        public var attribution: AIAttributionState
        /// Nil: no complete measurement with the current project list assigned anything to it.
        public var allocatedBytes: UInt64?
        public var families: [AIProviderFamily]
    }

    public static let growthWindows: [Int?] = [nil, 7, 30]

    public var families: [Family]
    public var projects: [Project]
    /// Saved in a form this build does not understand; part of what a reset deletes.
    public var undecodable: Int

    /// Everything a reset deletes.
    public var snapshotCount: Int { families.reduce(undecodable) { $0 + $1.snapshots } }

    public static func make(snapshots: [AIFamilySnapshot], projects registered: [AIRegisteredProject], undecodable: Int = 0) -> AIHistorySummary {
        let fingerprint = AIAttributionEngine.registryFingerprint(registered)
        var families: [Family] = []
        var amounts: [String: (bytes: UInt64, families: [AIProviderFamily])] = [:]
        for f in AIProviderFamily.allCases {
            let list = snapshots.filter { $0.family == f }.sorted { $0.completedAt > $1.completedAt }
            let newest = list.first, complete = newest?.isComplete ?? false
            families.append(Family(
                family: f, snapshots: list.count, measuredAt: newest?.completedAt, complete: complete,
                allocatedBytes: complete ? newest?.measurement.allocatedBytes : nil,
                protectedBytes: complete ? newest?.measurement.protectedAllocatedBytes : nil,
                growth: growthWindows.map { Growth(AIGrowthAnalyzer.growth(family: f, snapshots: list, windowDays: $0)) }))
            // Only a complete measurement that was made with today's project list says something about a project.
            let usable = list.first { $0.isComplete && $0.attribution?.evaluated == true && $0.attribution?.registryFingerprint == fingerprint }
            for p in usable?.attribution?.projects ?? [] where p.state == .probable || p.state == .verified {
                let x = amounts[p.projectID] ?? (0, [])
                amounts[p.projectID] = (StorageInventoryBuilder.saturatingSum([x.bytes, p.amount.allocatedBytes]), x.families + [f])
            }
        }
        let projects = registered.sorted { $0.id < $1.id }.map { r in
            let x = amounts[r.id]
            return Project(id: r.id, name: r.displayName, attribution: x == nil ? .unattributed : .probable, allocatedBytes: x?.bytes,
                           families: x?.families ?? [])
        }
        return AIHistorySummary(families: families, projects: projects, undecodable: undecodable)
    }
}
