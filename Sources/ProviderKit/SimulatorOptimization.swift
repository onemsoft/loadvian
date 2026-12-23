import Foundation
import SRMCore

// M9 (D-215–D-217): the pure model of simulator optimization. "Optimizing" a simulator means disabling an explicit
// set of its background services with launchd disable overrides, through the optional SimSlim tool. Everything
// here is data and set arithmetic; `SimSlimOptimizer` runs the tool and `SimulatorOptimizationService` (SRMCLI)
// owns the approval, hold, journal and verification sequence.

/// One group of background services the tool can disable, with what stops working.
public struct OptimizationCategory: Sendable, Hashable, Codable {
    public var id: String
    public var name: String
    /// Upstream description of what stops working (English). The app shows its own localized text by `id`.
    public var downside: String
    /// Upstream idle estimate; not additive and dependent on the runtime.
    public var approxMemoryMB: Int?
    public var labels: [String]

    public init(id: String, name: String, downside: String, approxMemoryMB: Int?, labels: [String]) {
        self.id = id
        self.name = name
        self.downside = downside
        self.approxMemoryMB = approxMemoryMB
        self.labels = labels
    }
}

public struct OptimizationCatalog: Sendable, Hashable, Codable {
    /// The exact verified tool build this catalog was read from.
    public var tool: OptimizationToolIdentity
    /// The installed tool is no longer that build: Loadvian's private copy may restore, not optimize.
    public var restoreOnly: Bool
    public var categories: [OptimizationCategory]
    /// Services the tool always turns on again, whatever was selected.
    public var alwaysEnabled: [String]

    public var providerVersion: String { tool.version }

    public init(tool: OptimizationToolIdentity, restoreOnly: Bool = false, categories: [OptimizationCategory], alwaysEnabled: [String]) {
        self.tool = tool
        self.restoreOnly = restoreOnly
        self.categories = categories
        self.alwaysEnabled = alwaysEnabled
    }

    /// Every service the tool may disable.
    public var labels: Set<String> { Set(categories.flatMap(\.labels)) }

    /// Services disabled when `kept` categories stay on. A service shared with a kept category stays on.
    public func disabled(keeping kept: Set<String>) -> Set<String> {
        labels.subtracting(categories.filter { kept.contains($0.id) }.flatMap(\.labels))
    }
}

/// Profiles a user can choose. "Standard" (nothing disabled) is reached by restoring, never by a profile.
public enum OptimizationProfile: String, Sendable, Hashable, Codable, CaseIterable {
    /// Keeps what apps commonly use: push, StoreKit, iCloud/Keychain, contacts, photos, universal links, search.
    case balanced
    /// Disables every category Loadvian reviewed.
    case maximum

    /// Categories reviewed in the tested SimSlim version. A category that is not listed here is never disabled.
    public static let reviewedCategories: Set<String> = [
        "widgets", "siri", "search", "icloud", "store", "pim", "web", "family", "health", "photos", "apps", "messaging",
        "connectivity", "telemetry", "mdm", "other",
    ]

    public var keptCategories: Set<String> {
        switch self {
        case .balanced: ["search", "icloud", "store", "pim", "web", "photos"]
        case .maximum: []
        }
    }

    /// Services this profile disables, given the catalog and the categories the user chose to keep as well.
    public func target(in catalog: OptimizationCatalog, alsoKeeping extra: Set<String> = []) -> Set<String> {
        let unreviewed = Set(catalog.categories.map(\.id)).subtracting(Self.reviewedCategories)
        return catalog.disabled(keeping: keptCategories.union(extra).union(unreviewed))
    }
}

/// Which service overrides a simulator has right now: every stored override, not only those the tool manages. An
/// override that says "enabled" is not the same as none (M9-R2, D-227): the simulator's store differs.
public struct OptimizationObservation: Sendable, Hashable, Codable {
    /// Disabled services the tool manages.
    public var disabled: Set<String>
    /// Disabled services the tool would always turn on again: such a state cannot be restored exactly.
    public var disabledAlwaysEnabled: Set<String>
    /// Disabled services the tool never touches.
    public var disabledOther: Set<String>
    /// Services the tool can touch that carry an explicit "enabled" override.
    public var explicitlyEnabled: Set<String>
    /// Services the tool never touches that carry an explicit "enabled" override.
    public var enabledOther: Set<String>
    public var booted: Bool

    public init(disabled: Set<String>, disabledAlwaysEnabled: Set<String> = [], disabledOther: Set<String> = [],
                explicitlyEnabled: Set<String> = [], enabledOther: Set<String> = [], booted: Bool) {
        self.disabled = disabled
        self.disabledAlwaysEnabled = disabledAlwaysEnabled
        self.disabledOther = disabledOther
        self.explicitlyEnabled = explicitlyEnabled
        self.enabledOther = enabledOther
        self.booted = booted
    }

    /// Every service an operation can affect that is off now.
    public var affectedDisabled: Set<String> { disabled.union(disabledAlwaysEnabled) }
}

/// Runtimes Loadvian lets the tool change. Anything else is refused.
public enum OptimizationRuntimeGate {
    /// iOS/iPadOS 18.5 up to (not including) 28.0: persistent overrides per the reviewed upstream source, whose
    /// published measurements include iOS 26.5 and 27.3. Upper bound: a new major version needs a new review.
    public static let minimum = (major: 18, minor: 5)
    public static let nextUnreviewedMajor = 28
    public static let range = "iOS 18.5 – 27.x"

    public static func isSupported(platform: String?, version: String?) -> Bool {
        guard platform == "iOS", let version else { return false }
        let parts = version.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard (2...3).contains(parts.count), !parts.contains(nil), let major = parts[0], let minor = parts[1] else { return false }
        return (major, minor) >= (minimum.major, minimum.minor) && major < nextUnreviewedMajor
    }
}

/// Several memory readings of one booted simulator.
public struct SimulatorFootprint: Sendable, Hashable, Codable {
    /// Sum of `phys_footprint` of the simulator's own processes, without installed apps, one value per reading.
    public var systemBytes: [UInt64]
    /// Installed (user) apps running in the simulator at the last reading; excluded from the comparison.
    public var appBytes: UInt64
    /// Apps (installed or system apps) that were running, one value per reading: they keep services busy.
    public var appProcessCounts: [Int]
    public var processCount: Int
    /// How long the simulator had been running at the last reading.
    public var secondsSinceBoot: Double?
    /// Every reading succeeded and every process of the simulator could be read in each of them.
    public var complete: Bool
    public var takenAt: Date

    public init(systemBytes: [UInt64], appBytes: UInt64, appProcessCounts: [Int], processCount: Int, secondsSinceBoot: Double?, complete: Bool,
                takenAt: Date) {
        self.systemBytes = systemBytes
        self.appBytes = appBytes
        self.appProcessCounts = appProcessCounts
        self.processCount = processCount
        self.secondsSinceBoot = secondsSinceBoot
        self.complete = complete
        self.takenAt = takenAt
    }

    public var medianBytes: UInt64? {
        let s = systemBytes.sorted()
        guard !s.isEmpty else { return nil }
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] / 2 + s[s.count / 2] / 2)
    }

    /// Half of the observed range: the visible part of the uncertainty.
    public var halfRangeBytes: UInt64 {
        guard let lo = systemBytes.min(), let hi = systemBytes.max() else { return 0 }
        return (hi - lo) / 2
    }
}

/// Before/after result with its uncertainty. A difference is never presented as exact, and there is none at all when
/// the two sides were not measured under comparable conditions (M9-R1, D-225).
public struct FootprintComparison: Sendable, Hashable, Codable {
    public enum Quality: String, Sendable, Hashable, Codable {
        /// Both sides were read completely, at a similar time after a boot, with the same app activity, and were stable.
        case comparable
        /// Comparable conditions, but the readings themselves limit what the difference says.
        case indicative
    }

    public enum Caveat: String, Sendable, Hashable, Codable, CaseIterable {
        case unstable
        case withinUncertainty = "within_uncertainty"
    }

    /// Why there is no difference: a number would mislead.
    public enum Obstacle: String, Sendable, Hashable, Codable, CaseIterable {
        case notMeasured = "not_measured"
        case incomplete
        case fewReadings = "few_readings"
        /// One side was running for a materially different (or unknown) time: caches and services grow with time.
        case differentUptime = "different_uptime"
        /// Other apps were running on one side.
        case differentWorkload = "different_workload"
    }

    /// before − after; negative when memory use grew.
    public var differenceBytes: Int64
    public var uncertaintyBytes: UInt64
    public var percent: Double
    public var quality: Quality
    public var caveats: [Caveat]

    /// Services are still starting before, and have grown with use after this window.
    public static let comparableUptime = 30.0...600.0
    public static let maximumUptimeDifference = 300.0
    public static let minimumReadings = 3

    public static func obstacles(before: SimulatorFootprint?, after: SimulatorFootprint?) -> [Obstacle] {
        guard let before, let after, (before.medianBytes ?? 0) > 0, (after.medianBytes ?? 0) > 0 else { return [.notMeasured] }
        var out: [Obstacle] = []
        if !before.complete || !after.complete { out.append(.incomplete) }
        if min(before.systemBytes.count, after.systemBytes.count) < minimumReadings { out.append(.fewReadings) }
        if let b = before.secondsSinceBoot, let a = after.secondsSinceBoot, comparableUptime.contains(b), comparableUptime.contains(a),
           abs(b - a) <= maximumUptimeDifference {} else { out.append(.differentUptime) }
        // One same value in every reading of both sides.
        if Set(before.appProcessCounts + after.appProcessCounts).count != 1 { out.append(.differentWorkload) }
        return out
    }

    public static func compare(before: SimulatorFootprint?, after: SimulatorFootprint?) -> FootprintComparison? {
        guard obstacles(before: before, after: after).isEmpty, let before, let after,
              let b = before.medianBytes, let a = after.medianBytes else { return nil }
        let difference = Int64(clamping: b) - Int64(clamping: a)
        let uncertainty = before.halfRangeBytes + after.halfRangeBytes
        var caveats: [Caveat] = []
        if [before, after].contains(where: { Double($0.halfRangeBytes) > Double($0.medianBytes ?? 0) * 0.05 }) {
            caveats.append(.unstable)
        }
        let quality: Quality = caveats.isEmpty ? .comparable : .indicative
        if difference.magnitude <= uncertainty { caveats.append(.withinUncertainty) }
        return FootprintComparison(differenceBytes: difference, uncertaintyBytes: uncertainty,
                                   percent: Double(difference) / Double(b) * 100, quality: quality, caveats: caveats)
    }
}
