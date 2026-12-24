import Foundation
import SRMCore

// M7-B: actionable, read-only cleanup review built on `CleanupPlanner`. A review explains each item and
// says what an explicitly approved operation could do; it never authorizes anything by itself.

/// Review class of one item. Nothing is ever "safe": the best class is "potentially eligible for an
/// explicitly approved operation".
public enum CleanupClass: String, Sendable, Hashable, Codable, CaseIterable, Comparable {
    case potentiallyEligible = "potentially_eligible"
    case requiresReview = "requires_review"
    case blockedByActiveWork = "blocked_by_active_work"
    case insufficientEvidence = "insufficient_evidence"
    case protected

    private var rank: Int {
        switch self {
        case .potentiallyEligible: 0
        case .requiresReview: 1
        case .insufficientEvidence: 2
        case .blockedByActiveWork: 3
        case .protected: 4
        }
    }

    public static func < (a: CleanupClass, b: CleanupClass) -> Bool { a.rank < b.rank }
}

/// The operations a review can name. Execution is a development feature (`CleanupFeatureGate`).
public enum CleanupOperation: String, Sendable, Hashable, Codable, CaseIterable {
    /// Move one DerivedData project directory to the user's Trash (recoverable until Trash is emptied).
    case trashDerivedData = "trash_derived_data"
    /// `xcrun simctl delete <UDID>` for one unavailable, shut-down, unmanaged device. Irreversible.
    case deleteUnavailableSimulator = "delete_unavailable_simulator"
    /// M10: permanently remove the `Build` folder of one DerivedData project. Xcode builds it again.
    case deleteBuildProducts = "delete_build_products"
    /// M19: the tool's own command empties its download cache.
    case cleanPackageCache = "clean_package_cache"

    /// Loadvian may run it (in development builds). The others are recommendations: active use cannot be excluded (D-242)
    /// or the loss is final (D-154).
    public var isExecutable: Bool { self == .deleteBuildProducts || self == .cleanPackageCache }

    public var reversibility: CleanupReversibility {
        switch self {
        case .trashDerivedData: .recoverableFromTrash
        case .deleteUnavailableSimulator, .deleteBuildProducts, .cleanPackageCache: .irreversible
        }
    }
}

public enum CleanupReversibility: String, Sendable, Hashable, Codable {
    /// Can be put back from Trash; frees no space until Trash is emptied (never done automatically).
    case recoverableFromTrash = "recoverable_from_trash"
    case irreversible
    /// Not an executable operation in this release.
    case notExecutable = "not_executable"
}

/// Exact identity of a reviewed item.
public enum CleanupTarget: Sendable, Hashable, Codable {
    /// A top-level DerivedData project directory (`<Name>-<hash>`), by name only.
    case derivedData(directory: String)
    /// A simulator device by canonical UDID.
    case simulator(udid: String)
    /// Any other inventory item (review only, never executable).
    case item(id: String)
    /// M10: the `Build` folder of a DerivedData project directory.
    case buildProducts(directory: String)
    /// M10: what an interrupted removal left; named by its operation.
    case buildLeftover(operationID: String, directory: String)
    /// M19: the download cache of one package tool.
    case packageCache(tool: PackageTool)

    public var key: String {
        switch self {
        case .derivedData(let d): "derived-data:" + d
        case .simulator(let u): "simulator:" + u.uppercased()
        case .item(let id): "item:" + id
        case .buildProducts(let d): "build-products:" + d
        case .buildLeftover(let id, _): "build-leftover:" + id
        case .packageCache(let t): "package-cache:" + t.rawValue
        }
    }

    /// Xcode builds read it. The cache of another package tool is none of their business; builds that Loadvian coordinates still
    /// exclude it, because it cannot know what their scripts call.
    public var isUsedByBuilds: Bool { if case .packageCache(let t) = self { t == .swiftpm } else { true } }

    /// The DerivedData project directory this target lives in. Two targets of one project overlap.
    public var projectDirectory: String? {
        switch self {
        case .derivedData(let d), .buildProducts(let d): d
        case .simulator, .item, .buildLeftover, .packageCache: nil
        }
    }
}

/// Why an item is not (or not yet) potentially eligible. Stable codes; text lives in presentation layers.
public enum CleanupBlocker: String, Sendable, Hashable, Codable, CaseIterable, Comparable {
    case pinned
    case protectedCategory = "protected_category"
    case runningSimulator = "running_simulator"
    case activeLease = "active_lease"
    case managedDevice = "managed_device"
    case managementUnknown = "management_unknown"
    case possibleActiveBuild = "possible_active_build"
    case possibleActiveTest = "possible_active_test"
    case runningWorkload = "running_workload"
    case recentActivity = "recent_activity"
    case activityUnknown = "activity_unknown"
    case notMeasured = "not_measured"
    case measurementIncomplete = "measurement_incomplete"
    case unknownOwnership = "unknown_ownership"
    case ambiguousAttribution = "ambiguous_attribution"
    case sharedCache = "shared_cache"
    case userData = "user_data"
    case availableDevice = "available_device"
    case notExecutable = "not_executable"
    /// Loadvian has the operation, but it is not released for the user's own files yet (D-410).
    case awaitingValidation = "awaiting_validation"
    case reserved

    public static func < (a: CleanupBlocker, b: CleanupBlocker) -> Bool { a.rawValue < b.rawValue }
}

/// How recently a project was used (D-291). Only positive evidence of a long pause counts as unused.
public enum ProjectUse: String, Sendable, Hashable, Codable {
    /// Used within `ProjectUse.window`.
    case recent
    case unused
    /// Xcode recorded no use, or not everything was measured. Never treated as old.
    case unknown

    public static let window: TimeInterval = 14 * 86_400

    /// - Parameters:
    ///   - lastAccessed: Xcode's own `LastAccessedDate`.
    ///   - modified: newest change of each measured part; nil where unknown.
    static func assess(lastAccessed: Date?, modified: [Date?], complete: Bool, at now: Date) -> (use: ProjectUse, last: Date?) {
        let last = (modified + [lastAccessed]).compactMap { $0 }.max()
        // A date in the future counts as now.
        if let last, now.timeIntervalSince(last) < window { return (.recent, last) }
        return (lastAccessed != nil && complete ? .unused : .unknown, last)
    }
}

/// One reviewed item. Data only.
public struct CleanupCandidate: Sendable, Hashable, Codable, Identifiable {
    public var id: String { target.key }
    public var target: CleanupTarget
    public var category: StorageCategory
    public var label: String
    /// Sanitized `~/Library/...` location; never the home directory.
    public var location: String
    public var cleanupClass: CleanupClass
    /// The operation an explicit approval could authorize; nil = review only.
    public var operation: CleanupOperation?
    public var blockers: [CleanupBlocker]
    public var reasons: [StorageReason]
    public var risk: CleanupRisk
    /// Allocated bytes of a complete measurement (nil = unknown, never zero).
    public var allocatedBytes: UInt64?
    /// Upper bound of reclaimable space; never a promise (clones, snapshots, hard links, Trash).
    public var reclaimableUpperBytes: UInt64?
    public var recreationCosts: [RecreationCost]
    public var dataLoss: Bool
    public var reversibility: CleanupReversibility
    public var measuredAt: Date?
    /// Project folders and their build output only.
    public var use: ProjectUse?
    public var lastUsed: Date?

    /// The only items that may be selected without the user picking each one (D-291).
    public var isSuggested: Bool { cleanupClass == .potentiallyEligible && operation?.isExecutable == true && use == .unused }
}

public struct CleanupReview: Sendable, Hashable, Codable {
    /// Identifier of the underlying immutable plan (inventory snapshot + rules).
    public var planID: String
    public var createdAt: Date
    public var candidates: [CleanupCandidate]

    /// Without the items that were deleted after the measurement: they are gone, whatever the older numbers say.
    public func withoutDeleted(_ results: [CleanupItemResult]) -> CleanupReview {
        let gone = Set(results.filter { [.deleted, .partiallyDeleted].contains($0.outcome) && $0.finishedAt >= createdAt }.map(\.target))
        var r = self
        r.candidates.removeAll { gone.contains($0.target) }
        return r
    }

    public func count(_ c: CleanupClass) -> Int { candidates.filter { $0.cleanupClass == c }.count }

    /// Upper bound of what the eligible items could free. A project folder contains its build output, so only the larger
    /// of the two counts.
    public var eligibleUpperBytes: UInt64 { Self.upperBytes(candidates.filter { $0.cleanupClass == .potentiallyEligible }) }

    public static func upperBytes(_ candidates: [CleanupCandidate]) -> UInt64 {
        var projects: [String: UInt64] = [:]
        var rest: [UInt64] = []
        for c in candidates {
            guard let b = c.reclaimableUpperBytes else { continue }
            if let p = c.target.projectDirectory { projects[p] = max(projects[p] ?? 0, b) } else { rest.append(b) }
        }
        return StorageInventoryBuilder.saturatingSum(rest + projects.values)
    }

    /// Items that cannot be cleaned together with `target` because one contains the other.
    public func overlapping(_ target: CleanupTarget) -> [CleanupCandidate] {
        guard let p = target.projectDirectory else { return [] }
        return candidates.filter { $0.target != target && $0.target.projectDirectory == p }
    }
}

/// What the review needs to know besides the inventory. Unknown is `nil` and blocks.
public struct CleanupReviewContext: Sendable, Hashable {
    /// Pinned simulator UDIDs (upper case).
    public var pinnedDevices: Set<String>
    /// Devices with an active lease (upper case); nil = coordination service not observed.
    public var leasedDevices: Set<String>?
    /// Devices enrolled in a managed pool (upper case); nil = not observed.
    public var managedDevices: Set<String>?
    /// Running or starting workloads; nil = not observed.
    public var runningWorkloads: Int?
    /// Current cleanup reservations (target keys).
    public var reservedTargets: Set<String>
    /// The package tools whose cache command this client may run (`CleanupFeatureGate`, D-410).
    public var cleanableTools: Set<PackageTool> = []

    public init(pinnedDevices: Set<String> = [], leasedDevices: Set<String>?, managedDevices: Set<String>?,
                runningWorkloads: Int?, reservedTargets: Set<String> = []) {
        self.pinnedDevices = Set(pinnedDevices.map { $0.uppercased() })
        self.leasedDevices = leasedDevices.map { Set($0.map { $0.uppercased() }) }
        self.managedDevices = managedDevices.map { Set($0.map { $0.uppercased() }) }
        self.runningWorkloads = runningWorkloads
        self.reservedTargets = reservedTargets
    }
}

public enum CleanupReviewBuilder {
    /// Builds the review from one inventory. Deterministic; no item is selected.
    public static func review(_ inventory: StorageInventory, context: CleanupReviewContext) -> CleanupReview {
        let plan = CleanupPlanner.plan(inventory)
        let entries = Dictionary(plan.entries.map { ($0.itemID, $0) }, uniquingKeysWith: { a, _ in a })
        let measuredAt = inventory.collectedAt.wallClock
        var out: [CleanupCandidate] = []
        var derivedGroups: [String: [StorageItem]] = [:]

        for item in inventory.items {
            guard let entry = entries[item.id] else { continue }
            if item.id.hasPrefix(StorageRoot.derivedData.id + ":") {
                let key = String(item.id.dropFirst(StorageRoot.derivedData.id.count + 1))
                let first = key.split(separator: "/").first.map(String.init) ?? ""
                if DerivedDataLayout.projectDirectory(first) != nil {
                    derivedGroups[first, default: []].append(item)
                    continue
                }
            }
            if item.category == .simulatorDeviceData, item.id.hasPrefix(StorageRoot.simulatorDevices.id + ":") {
                let udid = String(item.id.dropFirst(StorageRoot.simulatorDevices.id.count + 1))
                if UUID(uuidString: udid) != nil, let device = inventory.devices.first(where: { $0.udid.uppercased() == udid.uppercased() }) {
                    out.append(deviceCandidate(item, entry: entry, device: device, context: context, at: measuredAt))
                    continue
                }
            }
            // Listed once, with the tool that owns it.
            if item.category == .spmCache, inventory.packageCaches?.contains(where: { $0.tool == .swiftpm }) == true { continue }
            out.append(genericCandidate(item, entry: entry, at: measuredAt))
        }
        let accessed = Dictionary(inventory.derivedData.map { ($0.directoryName, $0.lastAccessed) }, uniquingKeysWith: { _, _ in nil })
        for (dir, items) in derivedGroups {
            let groupEntries = items.compactMap { entries[$0.id] }
            // The whole project counts, also for its build output: opening it changes the index, not the products.
            let use = ProjectUse.assess(lastAccessed: accessed[dir] ?? nil, modified: items.map(\.lastModified),
                                        complete: items.allSatisfy { $0.measurement.completeness.status == .complete }, at: measuredAt)
            var project = derivedDataCandidate(dir, items: items, entries: groupEntries, context: context, at: measuredAt)
            (project.use, project.lastUsed) = use
            blockIfActive(&project, at: measuredAt)
            out.append(project)
            let build = items.filter { $0.category == .derivedDataBuildProducts || $0.category == .derivedDataIntermediates }
            if !build.isEmpty {
                var c = derivedDataCandidate(dir, items: build, entries: build.compactMap { entries[$0.id] }, context: context, at: measuredAt)
                c.target = .buildProducts(directory: dir)
                (c.use, c.lastUsed) = use
                blockIfActive(&c, at: measuredAt)
                c.category = .derivedDataBuildProducts
                c.location += "/" + BuildProductsLayout.directoryName
                c.recreationCosts = Array(Set(c.recreationCosts + [.symbolicationLoss])).sorted()
                if c.operation != nil {
                    c.operation = .deleteBuildProducts
                    c.reversibility = .irreversible
                }
                out.append(c)
            }
        }
        out += (inventory.packageCaches ?? []).map { packageCandidate($0, activity: inventory.activity, context: context) }
        out = out.map { c in
            var c = c
            if context.reservedTargets.contains(c.target.key) {
                c.blockers = Array(Set(c.blockers + [.reserved])).sorted()
                if c.cleanupClass == .potentiallyEligible { c.cleanupClass = .blockedByActiveWork }
            }
            return c
        }
        out.sort { ($0.cleanupClass, -Int64(clamping: $0.allocatedBytes ?? 0), $0.id) < ($1.cleanupClass, -Int64(clamping: $1.allocatedBytes ?? 0), $1.id) }
        return CleanupReview(planID: plan.planID, createdAt: measuredAt, candidates: out)
    }

    /// The download cache of a package tool. What goes is downloaded again, so the last download decides, not the last use, which
    /// nobody records.
    static func packageCandidate(_ f: PackageCacheFinding, activity: ActivityObservation, context: CleanupReviewContext) -> CleanupCandidate {
        let tool = f.tool
        var b: [CleanupBlocker] = []
        if f.content == nil { b.append(.measurementIncomplete) }
        if let n = f.newest, f.measuredAt.timeIntervalSince(n) < PackageCacheInspector.quietPeriod { b.append(.recentActivity) }
        if tool.support == .native {
            switch context.runningWorkloads {
            case nil: b.append(.activityUnknown)
            case let n?: if n > 0 { b.append(.runningWorkload) }
            }
            if tool == .swiftpm {
                let builds = [activity.xcodeRunning, activity.xcodebuildRunning]
                if builds.contains(true) { b.append(.possibleActiveBuild) } else if builds.contains(nil) { b.append(.activityUnknown) }
            }
        }
        switch tool.support {
        case .protected: b.append(.protectedCategory)
        case .native where f.programFound: if !context.cleanableTools.contains(tool) { b.append(.awaitingValidation) }
        case .native, .command: b.append(.notExecutable)
        }
        b = Array(Set(b)).sorted()
        let cls: CleanupClass = if tool.support == .protected { .protected }
            else if b.contains(where: activeWork.contains) { .blockedByActiveWork }
            else if b.contains(.measurementIncomplete) || b.contains(.activityUnknown) { .insufficientEvidence }
            else if b.isEmpty { .potentiallyEligible } else { .requiresReview }
        let bytes = f.content?.allocatedBytes
        var c = CleanupCandidate(
            target: .packageCache(tool: tool), category: .packageCache, label: tool.name, location: tool.displayLocation, cleanupClass: cls,
            operation: cls == .potentiallyEligible ? .cleanPackageCache : nil, blockers: b,
            reasons: [StorageReason(.categoryBaseline, ["category": StorageCategory.packageCache.rawValue])],
            risk: tool.support == .protected ? .protected : .medium, allocatedBytes: bytes, reclaimableUpperBytes: f.removableBytes ?? bytes,
            recreationCosts: [.redownload], dataLoss: false, reversibility: cls == .potentiallyEligible ? .irreversible : .notExecutable,
            measuredAt: bytes == nil ? nil : f.measuredAt)
        c.lastUsed = f.newest
        c.use = f.newest.map { f.measuredAt.timeIntervalSince($0) < ProjectUse.window ? .recent : .unused } ?? .unknown
        return c
    }

    /// The one-hour protection counts for the whole project: Xcode's date and changes outside the measured part included.
    private static func blockIfActive(_ c: inout CleanupCandidate, at now: Date) {
        guard ProjectActivity.isActive(c.lastUsed, at: now) else { return }
        c.blockers = Array(Set(c.blockers + [.recentActivity])).sorted()
        if c.cleanupClass != .protected { c.cleanupClass = .blockedByActiveWork }
        c.operation = nil
        c.reversibility = .notExecutable
    }

    static func blockers(from protection: Protection) -> [CleanupBlocker] {
        protection.reasons.compactMap { r -> CleanupBlocker? in
            switch r {
            case .activeSimulator: .runningSimulator
            case .possibleActiveBuild: .possibleActiveBuild
            case .possibleActiveTest: .possibleActiveTest
            case .recentActivity: .recentActivity
            case .activityUnknown, .staleObservation: .activityUnknown
            case .unknownOwnership, .unmatchedDevice: .unknownOwnership
            case .ambiguousAttribution: .ambiguousAttribution
            case .sharedDependency, .sharedRuntime, .dyldSharedCache: .sharedCache
            case .userSimulatorData: .userData
            case .runtimeRemovalDisabled, .symbolicationData, .configuration: .protectedCategory
            case .incompleteMeasurement: .measurementIncomplete
            case .notMeasured: .notMeasured
            case .unavailableDevice: nil
            }
        }
    }

    static let activeWork: Set<CleanupBlocker> = [.runningSimulator, .activeLease, .possibleActiveBuild,
                                                   .possibleActiveTest, .runningWorkload, .recentActivity, .reserved]

    static func classify(_ disposition: PlanDisposition, blockers: [CleanupBlocker]) -> CleanupClass {
        if blockers.contains(.pinned) { return .protected }
        if blockers.contains(where: activeWork.contains) { return .blockedByActiveWork }
        switch disposition {
        case .protected: return .protected
        case .insufficientEvidence: return .insufficientEvidence
        case .requiresManualReview: return .requiresReview
        case .potentialCandidate: return blockers.isEmpty ? .potentiallyEligible : .requiresReview
        }
    }

    static func measurementBlockers(_ m: StorageMeasurement) -> [CleanupBlocker] {
        switch m.completeness.status {
        case .complete: []
        case .partial: [.measurementIncomplete]
        case .notScanned: [.notMeasured]
        }
    }

    static func genericCandidate(_ item: StorageItem, entry: PlanEntry, at: Date) -> CleanupCandidate {
        let b = Array(Set(blockers(from: item.protection) + measurementBlockers(item.measurement) + [.notExecutable])).sorted()
        var cls = classify(entry.disposition, blockers: b.filter { $0 != .notExecutable })
        if cls == .potentiallyEligible { cls = .requiresReview }
        let complete = item.measurement.completeness.status == .complete
        return CleanupCandidate(
            target: .item(id: item.id), category: item.category, label: item.label, location: item.location,
            cleanupClass: cls, operation: nil, blockers: b, reasons: entry.reasons, risk: entry.risk,
            allocatedBytes: complete ? item.measurement.allocatedBytes.value : nil,
            reclaimableUpperBytes: complete ? item.measurement.allocatedBytes.value : nil,
            recreationCosts: entry.recreationCosts, dataLoss: entry.recreationCosts.contains(.userDataLoss),
            reversibility: .notExecutable, measuredAt: complete ? at : nil)
    }

    /// One simulator device. Potentially eligible only when it is unavailable, shut down, completely measured,
    /// not pinned, not leased, not managed and the coordination service was observed. Never "safe".
    static func deviceCandidate(_ item: StorageItem, entry: PlanEntry, device: DeviceStorage,
                                context: CleanupReviewContext, at: Date) -> CleanupCandidate {
        let udid = device.udid.uppercased()
        var b = blockers(from: item.protection).filter { $0 != .userData }
        b += measurementBlockers(item.measurement)
        if context.pinnedDevices.contains(udid) { b.append(.pinned) }
        if device.state.lowercased() != "shutdown" { b.append(.runningSimulator) }
        if device.availability.lowercased() != "unavailable" { b.append(.availableDevice) }
        switch context.leasedDevices {
        case nil: b.append(.managementUnknown)
        case let leased?: if leased.contains(udid) { b.append(.activeLease) }
        }
        switch context.managedDevices {
        case nil: b.append(.managementUnknown)
        case let managed?: if managed.contains(udid) { b.append(.managedDevice) }
        }
        b = Array(Set(b)).sorted()
        let cls: CleanupClass
        if b.contains(.pinned) {
            cls = .protected
        } else if b.contains(where: activeWork.contains) {
            cls = .blockedByActiveWork
        } else if b.contains(.notMeasured) || b.contains(.measurementIncomplete) || b.contains(.managementUnknown) {
            cls = .insufficientEvidence
        } else if b.isEmpty {
            cls = .potentiallyEligible
        } else if b.contains(.managedDevice) || b.contains(.availableDevice) {
            cls = .protected
        } else {
            cls = .requiresReview
        }
        let complete = item.measurement.completeness.status == .complete
        return CleanupCandidate(
            target: .simulator(udid: udid), category: .simulatorDeviceData, label: device.name, location: item.location,
            cleanupClass: cls, operation: cls == .potentiallyEligible ? .deleteUnavailableSimulator : nil,
            blockers: b, reasons: entry.reasons, risk: max(entry.risk, .high),
            allocatedBytes: complete ? item.measurement.allocatedBytes.value : nil,
            reclaimableUpperBytes: complete ? item.measurement.allocatedBytes.value : nil,
            recreationCosts: Array(Set(entry.recreationCosts + [.userDataLoss, .recreateDevice])).sorted(), dataLoss: true,
            reversibility: cls == .potentiallyEligible ? .irreversible : .notExecutable,
            measuredAt: complete ? at : nil)
    }

    /// One DerivedData project directory, combining its sub-items. Potentially eligible only when every
    /// sub-item is a complete, unprotected potential candidate and no workload is running.
    static func derivedDataCandidate(_ dir: String, items: [StorageItem], entries: [PlanEntry],
                                     context: CleanupReviewContext, at: Date) -> CleanupCandidate {
        var b: [CleanupBlocker] = []
        for item in items {
            b += blockers(from: item.protection)
            b += measurementBlockers(item.measurement)
        }
        switch context.runningWorkloads {
        case nil: b.append(.activityUnknown)
        case let n?: if n > 0 { b.append(.runningWorkload) }
        }
        b = Array(Set(b)).sorted()
        let worst = entries.map(\.disposition).max(by: { rank($0) < rank($1) }) ?? .insufficientEvidence
        var cls = classify(entries.isEmpty ? .insufficientEvidence : worst, blockers: b)
        if cls == .potentiallyEligible, entries.contains(where: { $0.disposition != .potentialCandidate }) { cls = .requiresReview }
        let allComplete = !items.isEmpty && items.allSatisfy { $0.measurement.completeness.status == .complete }
        let sizes = items.compactMap(\.measurement.allocatedBytes.value)
        let total: UInt64? = allComplete && sizes.count == items.count ? StorageInventoryBuilder.saturatingSum(sizes) : nil
        let label = items.first.map { $0.label.split(separator: "/").first.map(String.init) ?? $0.label } ?? dir
        let costs = Array(Set(entries.flatMap(\.recreationCosts))).sorted()
        return CleanupCandidate(
            target: .derivedData(directory: dir), category: .derivedDataOther, label: label,
            location: StorageRoot.derivedData.displayLocation + "/" + dir,
            cleanupClass: cls, operation: cls == .potentiallyEligible ? .trashDerivedData : nil, blockers: b,
            reasons: Array(Set(entries.flatMap(\.reasons))).sorted(), risk: entries.map(\.risk).max() ?? .unknown,
            allocatedBytes: total, reclaimableUpperBytes: total, recreationCosts: costs.isEmpty ? [.coldBuild] : costs,
            dataLoss: false, reversibility: cls == .potentiallyEligible ? .recoverableFromTrash : .notExecutable,
            measuredAt: allComplete ? at : nil)
    }

    private static func rank(_ d: PlanDisposition) -> Int {
        switch d {
        case .potentialCandidate: 0
        case .requiresManualReview: 1
        case .insufficientEvidence: 2
        case .protected: 3
        }
    }
}
