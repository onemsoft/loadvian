import Foundation
import StorageKit

// M21-C: one answer to "how do I get this much free space". Smart Optimize stays the only thing that cleans: this plan takes
// its picks from `SpaceGoalPlanner` and adds what Loadvian cannot or must not do, with the owner's own way. Pure.

public enum RecoveryKind: String, Sendable, Hashable, Codable, CaseIterable {
    /// Loadvian can do it after an approval.
    case executable
    /// The user can do it with the tool that owns the data.
    case manual
    /// Somebody has to look at it first.
    case investigate
    case protected
    /// Not measured, not readable or not understood.
    case unknown
}

/// Where the supported way is. Text lives in the presentation layers.
public enum RecoveryRoute: String, Sendable, Hashable, Codable, CaseIterable {
    case smartOptimize = "smart_optimize"
    case xcodeComponents = "xcode_components"
    case xcodeDevices = "xcode_devices"
    case xcodeOrganizer = "xcode_organizer"
    /// The command of the tool itself, listed under "Caches of other tools".
    case ownTool = "own_tool"
    case browserSettings = "browser_settings"
    case ownApp = "own_app"
    /// One simulator runtime, with an approval of its own on the Simulators page.
    case runtimeRemoval = "runtime_removal"
    /// One folder of a project, with an approval of its own under "Folders and projects".
    case projectFolders = "project_folders"
    case finder
    case systemStorage = "system_storage"
}

public enum RecoveryLimit: String, Sendable, Hashable, Codable, CaseIterable {
    /// Clones, snapshots and open files can keep blocks.
    case upperBound = "upper_bound"
    case partialMeasurement = "partial_measurement"
    case reportedByTool = "reported_by_tool"
    case notMeasured = "not_measured"
    case sharedStorage = "shared_storage"
    case useUnknown = "use_unknown"
    case ownRules = "own_rules"
    /// Measured earlier. It has to be read again before anything can happen to it.
    case dated
}

public struct RecoveryCandidate: Sendable, Hashable, Codable, Identifiable {
    public var id: String
    public var name: String
    public var location: String
    /// Raw value of a `StorageMapGroup` or `StorageCategory`.
    public var category: String
    public var kind: RecoveryKind
    /// Allocated bytes; a lower bound with `partialMeasurement`.
    public var measuredBytes: UInt64?
    /// Upper bound of what could come back; nil when nobody knows. Never set for protected and unknown items.
    public var recoverableUpperBytes: UInt64?
    public var limits: [RecoveryLimit]
    public var use: ProjectUse?
    public var inUse: Bool
    public var recreation: [RecreationCost]
    /// Nil: not known.
    public var losesData: Bool?
    public var route: RecoveryRoute?
    /// Only what Loadvian itself does has an approval in Loadvian.
    public var needsApproval: Bool { kind == .executable }
    /// Why it has its kind: codes of the source (exclusion, runtime blocker or discovery reason).
    public var reasons: [String]
    /// Part of the plan for the goal.
    public var chosen: Bool

    public init(id: String, name: String, location: String, category: String, kind: RecoveryKind, measuredBytes: UInt64?, recoverableUpperBytes: UInt64? = nil,
                limits: [RecoveryLimit] = [], use: ProjectUse? = nil, inUse: Bool = false, recreation: [RecreationCost] = [], losesData: Bool? = nil,
                route: RecoveryRoute? = nil, reasons: [String] = [], chosen: Bool = false) {
        self.id = id
        self.name = name
        self.location = location
        self.category = category
        self.kind = kind
        self.measuredBytes = measuredBytes
        self.recoverableUpperBytes = kind == .protected || kind == .unknown ? nil : recoverableUpperBytes
        self.limits = limits
        self.use = use
        self.inUse = inUse
        self.recreation = recreation
        self.losesData = losesData
        self.route = route
        self.reasons = reasons
        self.chosen = chosen
    }
}

public struct RecoveryPlan: Sendable, Hashable, Codable {
    public enum Status: String, Sendable, Hashable, Codable, CaseIterable {
        /// The space is already there.
        case alreadyFree = "already_free"
        /// What Loadvian can clean is enough, by its upper bounds.
        case reachable
        /// Only together with steps of the user.
        case withManualSteps = "with_manual_steps"
        /// Not without touching something that is protected or not understood. The rules are never relaxed for a goal.
        case notReachable = "not_reachable"
    }

    /// Free space the user wants to have.
    public var targetBytes: UInt64
    /// Free now, without what macOS may free by itself.
    public var freeBytes: UInt64
    /// What macOS says it can free by itself. Nobody can make it do so, so it never counts for the goal.
    public var purgeableBytes: UInt64
    public var status: Status
    public var candidates: [RecoveryCandidate]
    public var executableUpperBytes: UInt64
    public var manualUpperBytes: UInt64
    /// The part of the executable bytes that Smart Optimize can take in one run.
    public var smartUpperBytes: UInt64

    public var neededBytes: UInt64 { targetBytes > freeBytes ? targetBytes - freeBytes : 0 }
    /// The goal would be met if macOS freed what it may free.
    public var purgeableWouldDo: Bool { neededBytes > 0 && purgeableBytes >= neededBytes }
    /// Missing even if everything goes as well as it can.
    public var shortfallBytes: UInt64 {
        let best = StorageInventoryBuilder.saturatingSum([executableUpperBytes, manualUpperBytes])
        return neededBytes > best ? neededBytes - best : 0
    }
    public func candidates(_ k: RecoveryKind) -> [RecoveryCandidate] { candidates.filter { $0.kind == k } }
}

public enum RecoveryPlanner {
    /// Smaller things are left out of the list, never out of a sum.
    public static let listedBytes: UInt64 = 100_000_000

    /// - Parameters:
    ///   - review: the review Smart Optimize works with; nil without a scan.
    ///   - removable: folders in projects that Loadvian has an engine and an open gate for (`ArtifactTarget.path`).
    ///   - runtimeRemoval: the gate for runtimes is open.
    ///   - dated: the parts are from an earlier look. The plan is then information only.
    ///   - now: the time of the look the review came from, for a dated plan.
    public static func plan(targetBytes: UInt64, freeBytes: UInt64, purgeableBytes: UInt64 = 0, review: CleanupReview?, map: StorageMap?, runtimes: [RuntimeAssessment],
                            discovery: DiscoveryReport?, removable: Set<String> = [], runtimeRemoval: Bool = false, dated: Bool = false, now: Date) -> RecoveryPlan {
        let need = targetBytes > freeBytes ? targetBytes - freeBytes : 0
        var all: [RecoveryCandidate] = []
        var smart: UInt64 = 0
        if let review {
            let p = SpaceGoalPlanner.plan(review, goal: .bytes(need), now: now)
            smart = p.suitableUpperBytes
            let picked = Set(p.picks.map(\.id))
            all += p.picks.map { item($0.candidate, nil, chosen: picked.contains($0.id)) } + p.excluded.map { item($0.candidate, $0.reason, chosen: false) }
        }
        let reviewed = Set(review?.candidates.map(\.location) ?? [])
        for a in map?.areas ?? [] where !a.id.hasPrefix("runtime:") {
            // Listed one by one already.
            if reviewed.contains(where: { $0 == a.location || $0.hasPrefix(a.location + "/") }) { continue }
            all.append(item(a))
        }
        all += runtimes.map { item($0, removal: runtimeRemoval) }
        if let discovery {
            all += discovery.projects.flatMap(\.dependencies).map { d in
                // The folder itself, or the build output inside a tool's folder such as `.build/out`.
                let own = d.assessment == .regenerable && removable.contains { $0 == d.path || $0.hasPrefix(d.path + "/") }
                let kind = own ? .executable : kind(d.assessment)
                return RecoveryCandidate(id: "folder:" + d.path, name: (d.path as NSString).pathComponents.suffix(2).joined(separator: "/"), location: d.path, category: "projects", kind: kind,
                                         measuredBytes: d.allocatedBytes, recoverableUpperBytes: d.ownBytes, limits: [.upperBound] + (d.complete ? [] : [.partialMeasurement]) + (d.sharedFiles > 0 ? [.sharedStorage] : []),
                                         inUse: d.reasons.contains(.projectActive), recreation: [.redownload], losesData: own || kind == .manual ? false : nil, route: own ? .projectFolders : kind == .manual ? .finder : nil,
                                         reasons: d.reasons.map(\.rawValue))
            }
            all += discovery.largeFiles.map { f in
                let kind = kind(f.assessment)
                return RecoveryCandidate(id: "file:" + f.path, name: (f.path as NSString).lastPathComponent, location: f.path, category: "projects", kind: kind, measuredBytes: f.allocatedBytes,
                                         recoverableUpperBytes: f.allocatedBytes, limits: [.upperBound], inUse: f.reasons.contains(.recentlyUsed), recreation: [.unknown], losesData: true, route: .finder,
                                         reasons: f.reasons.map(\.rawValue))
            }
        }
        // Smart Optimize first; what it cannot reach comes from the larger single items, each with its own approval.
        let single = all.indices.filter { all[$0].kind == .executable && all[$0].route != .smartOptimize }
        var open = need > smart ? need - smart : 0
        for i in single.sorted(by: { (all[$0].recoverableUpperBytes ?? 0, all[$1].id) > (all[$1].recoverableUpperBytes ?? 0, all[$0].id) }) where open > 0 {
            let b = all[i].recoverableUpperBytes ?? 0
            (all[i].chosen, open) = (b > 0, open > b ? open - b : 0)
        }
        let executable = StorageInventoryBuilder.saturatingSum([smart] + single.compactMap { all[$0].recoverableUpperBytes })
        if dated { for i in all.indices { all[i].limits.append(.dated) } }
        let manual = StorageInventoryBuilder.saturatingSum(all.filter { $0.kind == .manual }.compactMap(\.recoverableUpperBytes))
        let status: RecoveryPlan.Status = need == 0 ? .alreadyFree : executable >= need ? .reachable
            : StorageInventoryBuilder.saturatingSum([executable, manual]) >= need ? .withManualSteps : .notReachable
        let order = Dictionary(uniqueKeysWithValues: RecoveryKind.allCases.enumerated().map { ($1, $0) })
        func size(_ c: RecoveryCandidate) -> UInt64 { c.recoverableUpperBytes ?? c.measuredBytes ?? 0 }
        let listed = all.filter { $0.chosen || $0.measuredBytes == nil || size($0) >= listedBytes }
            .sorted { (order[$0.kind]!, $0.chosen ? 0 : 1, size($1), $0.id) < (order[$1.kind]!, $1.chosen ? 0 : 1, size($0), $1.id) }
        return RecoveryPlan(targetBytes: targetBytes, freeBytes: freeBytes, purgeableBytes: purgeableBytes, status: status, candidates: listed, executableUpperBytes: executable, manualUpperBytes: manual,
                            smartUpperBytes: smart)
    }

    private static func kind(_ c: DiscoveryClass) -> RecoveryKind {
        switch c {
        case .regenerable: .manual
        case .review: .investigate
        case .protected: .protected
        case .unknown: .unknown
        }
    }

    static func item(_ c: CleanupCandidate, _ why: SpaceExclusion?, chosen: Bool) -> RecoveryCandidate {
        let kind: RecoveryKind = switch why {
        case nil, .recentlyUsed, .useUnknown, .smallBenefit, .notNeeded: .executable
        case .protected, .activeWork: .protected
        // A package cache can be emptied with its own tool, also while Loadvian's way is closed.
        case .awaitingValidation, .notSupported: c.category == .packageCache || c.category == .spmCache ? .manual : .investigate
        case .requiresReview, .losesData, .staleEvidence: .investigate
        case .insufficientEvidence, .sizeUnknown: .unknown
        }
        return RecoveryCandidate(id: c.id, name: c.label, location: c.location, category: c.category.rawValue, kind: kind, measuredBytes: c.allocatedBytes, recoverableUpperBytes: c.reclaimableUpperBytes,
                                 limits: [.upperBound] + (c.use == .unknown ? [.useUnknown] : []), use: c.use, inUse: why == .activeWork, recreation: c.recreationCosts, losesData: c.dataLoss,
                                 route: kind == .executable ? .smartOptimize : kind == .manual ? .ownTool : nil, reasons: why.map { [$0.rawValue] } ?? [], chosen: chosen)
    }

    static func item(_ r: RuntimeAssessment, removal: Bool) -> RecoveryCandidate {
        let kind: RecoveryKind = switch r.use {
        case .unused: removal && r.image != nil ? .executable : .manual
        case .unavailable: .investigate
        case .inUse, .protected: .protected
        case .unknown: .unknown
        }
        return RecoveryCandidate(id: "runtime:" + r.runtimeIdentifier, name: r.runtimeIdentifier.split(separator: ".").last.map { $0.replacingOccurrences(of: "-", with: " ") } ?? r.runtimeIdentifier,
                                 location: "Xcode › Settings › Components", category: StorageCategory.simulatorRuntimes.rawValue, kind: kind, measuredBytes: r.reportedBytes, recoverableUpperBytes: r.reportedBytes,
                                 limits: [.reportedByTool], inUse: r.use == .inUse, recreation: [.redownload], losesData: false, route: kind == .executable ? .runtimeRemoval : kind == .protected || kind == .unknown ? nil : .xcodeComponents,
                                 reasons: r.blockers.map(\.rawValue))
    }

    /// Homes of tools with a documented command of their own (`GuidedCleanup`).
    static let guided: Set<String> = ["~/.npm", "~/Library/pnpm", "~/Library/Caches/pnpm", "~/Library/Caches/composer", "~/Library/Caches/pip", "~/.cache/uv", "~/Library/Caches/Homebrew", "~/Library/Caches/org.swift.swiftpm"]

    static func item(_ a: StorageMapArea) -> RecoveryCandidate {
        var kind = RecoveryKind.investigate
        var route: RecoveryRoute?
        var costs: [RecreationCost] = [.unknown]
        var loses: Bool?
        var limits: [RecoveryLimit] = [.upperBound]
        switch a.group {
        case .packages where guided.contains(a.location): (kind, route, costs, loses) = (.manual, .ownTool, [.redownload], false)
        case .browsers: (kind, route, costs, loses) = (.manual, .browserSettings, [.redownload], false)
        case .simulators where a.location.hasSuffix("CoreSimulator/Devices"): (route, costs, loses) = (.xcodeDevices, [.recreateDevice, .userDataLoss], true)
        case .xcode where a.location.hasSuffix("Xcode/Archives"): (kind, route, costs, loses) = (.protected, .xcodeOrganizer, [.symbolicationLoss], true)
        case .xcode where a.id.hasPrefix("xcode:"), .ai: (kind, loses) = (.protected, true)
        case .xcode where a.location.hasPrefix("/Library/Developer"): kind = .protected
        case .applications, .projects: (route, loses) = (.finder, true)
        case .notRead: (kind, route, limits) = (.unknown, .systemStorage, [.notMeasured])
        default: break
        }
        if a.state == .partial { limits.append(.partialMeasurement) }
        if a.state == .reported { limits.append(.reportedByTool) }
        if a.allocatedBytes == nil { (kind, limits) = (.unknown, [.notMeasured]) }
        if let p = a.privateBytes, let all = a.allocatedBytes, p < all { limits.append(.sharedStorage) }
        // The tool decides what goes; the whole size is only the ceiling.
        if kind == .manual { limits.append(.ownRules) }
        return RecoveryCandidate(id: "area:" + a.id, name: a.name, location: a.location, category: a.group.rawValue, kind: kind, measuredBytes: a.allocatedBytes, recoverableUpperBytes: a.allocatedBytes,
                                 limits: limits, recreation: costs, losesData: loses, route: route, reasons: a.reasons)
    }
}
