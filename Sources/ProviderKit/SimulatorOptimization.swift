import Foundation
import SRMCore

// M9 (D-215–D-217, D-231): the pure model of simulator optimization. "Optimizing" a running simulator means stopping an
// explicit set of its background services until its next start. Nothing is stored in the simulator. Everything here is
// data and set arithmetic; `SessionOptimizer` runs the commands and `SimulatorOptimizationService` (SRMCLI) owns the
// approval, hold, journal and verification sequence.

/// One group of background services that can be stopped, with what stops working.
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
    public var categories: [OptimizationCategory]

    public var providerVersion: String { tool.version }

    public init(tool: OptimizationToolIdentity, categories: [OptimizationCategory]) {
        self.tool = tool
        self.categories = categories
    }

    /// Every service that may be stopped.
    public var labels: Set<String> { Set(categories.flatMap(\.labels)) }

    /// Services stopped when `kept` categories stay on. A service shared with a kept category stays on.
    public func disabled(keeping kept: Set<String>) -> Set<String> {
        labels.subtracting(categories.filter { kept.contains($0.id) }.flatMap(\.labels))
    }
}

/// Profiles a user can choose. "Standard" (nothing stopped) is reached by restoring, never by a profile.
public enum OptimizationProfile: String, Sendable, Hashable, Codable, CaseIterable {
    /// Keeps what apps commonly use: push, StoreKit, iCloud/Keychain, contacts, photos, universal links, search.
    case balanced
    /// Stops every category Loadvian reviewed.
    case maximum

    /// Categories reviewed in the tested SimSlim version. A category that is not listed here is never stopped.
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

    /// Services this profile stops, given the catalog and the categories the user chose to keep as well.
    public func target(in catalog: OptimizationCatalog, alsoKeeping extra: Set<String> = []) -> Set<String> {
        let unreviewed = Set(catalog.categories.map(\.id)).subtracting(Self.reviewedCategories)
        return catalog.disabled(keeping: keptCategories.union(extra).union(unreviewed))
    }
}

/// The simulator's stored launchd settings: services turned off, and services with an explicit "enabled". Loadvian only
/// reads them; they decide what starts at the next boot.
public struct ServiceOverrides: Sendable, Hashable, Codable {
    public var off: Set<String>
    public var on: Set<String>

    public init(off: Set<String> = [], on: Set<String> = []) {
        self.off = off
        self.on = on
    }

    /// Number of services whose stored setting differs.
    public func differences(_ o: ServiceOverrides) -> Int { off.symmetricDifference(o.off).union(on.symmetricDifference(o.on)).count }
}

/// What was read from a simulator at one moment.
public struct OptimizationObservation: Sendable, Hashable {
    /// Nil when it is shut down.
    public var session: SimulatorBootSession?
    /// Which of the services asked for are loaded, whether or not they have a process right now.
    public var loaded: Set<String>
    public var overrides: ServiceOverrides

    public init(session: SimulatorBootSession?, loaded: Set<String>, overrides: ServiceOverrides = ServiceOverrides()) {
        self.session = session
        self.loaded = loaded
        self.overrides = overrides
    }
}

/// Where stopping and restarting was measured on a real simulator (D-236). Only these combinations may be changed; every
/// other one stays readable. The table is part of Loadvian: no network and no file outside the app can widen it. A new
/// row needs a passed physical check of exactly that system build and device family, and a Loadvian update.
public enum OptimizationCompatibility {
    public struct Entry: Sendable, Hashable, Codable {
        public var platform: String
        public var version: String
        public var build: String
        public var deviceFamily: String
        /// The physical checks behind this row.
        public var evidence: String
        public var verifiedOn: String
    }

    /// Raised with every change of `entries`.
    public static let revision = 2

    public static let entries = [
        Entry(platform: "iOS", version: "26.5", build: "23F73", deviceFamily: "iPhone", evidence: "V-2501, V-2504", verifiedOn: "2026-12-23"),
        Entry(platform: "iOS", version: "27.2", build: "24B8117", deviceFamily: "iPhone", evidence: "V-2505", verifiedOn: "2026-12-25"),
        Entry(platform: "iOS", version: "27.2", build: "24B8117", deviceFamily: "iPad", evidence: "V-2505", verifiedOn: "2026-12-25"),
    ]

    /// Runtime builds without which this function would have nothing to work on (M21).
    public static var requiredBuilds: Set<String> { Set(entries.map(\.build)) }

    /// Exact match of all four; anything unknown is not verified.
    public static func isVerified(platform: String?, version: String?, build: String?, deviceFamily: String?) -> Bool {
        entries.contains { $0.platform == platform && $0.version == version && $0.build == build && $0.deviceFamily == deviceFamily }
    }

    public static var scope: String { entries.map { "\($0.platform) \($0.version) (\($0.build)), \($0.deviceFamily)" }.joined(separator: "; ") }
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

    /// Services are still starting before this window, and have grown with use after it. The upper limit does not matter
    /// for two readings of the same start of a simulator.
    public static let comparableUptime = 30.0...600.0
    public static let maximumUptimeDifference = 300.0
    public static let minimumReadings = 3

    public static func obstacles(before: SimulatorFootprint?, after: SimulatorFootprint?) -> [Obstacle] {
        guard let before, let after, (before.medianBytes ?? 0) > 0, (after.medianBytes ?? 0) > 0 else { return [.notMeasured] }
        var out: [Obstacle] = []
        if !before.complete || !after.complete { out.append(.incomplete) }
        if min(before.systemBytes.count, after.systemBytes.count) < minimumReadings { out.append(.fewReadings) }
        if !comparableTimes(before, after) { out.append(.differentUptime) }
        // One same value in every reading of both sides.
        if Set(before.appProcessCounts + after.appProcessCounts).count != 1 { out.append(.differentWorkload) }
        return out
    }

    private static func comparableTimes(_ before: SimulatorFootprint, _ after: SimulatorFootprint) -> Bool {
        guard let b = before.secondsSinceBoot, let a = after.secondsSinceBoot, abs(b - a) <= maximumUptimeDifference,
              min(a, b) >= comparableUptime.lowerBound else { return false }
        let sameStart = abs(before.takenAt.addingTimeInterval(-b).timeIntervalSince(after.takenAt.addingTimeInterval(-a))) < 5
        return sameStart || max(a, b) <= comparableUptime.upperBound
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
