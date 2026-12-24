import Foundation
import SRMCore

/// What is known about development activity when storage is classified. Built by the caller from host
/// observations (process names only; no process arguments are read, Q-021). `nil` means unknown.
public struct ActivityObservation: Sendable, Hashable, Codable {
    public var observedAt: MeasurementTimestamp?
    public var xcodeRunning: Bool?
    public var xcodebuildRunning: Bool?
    public var xctestRunning: Bool?
    public var simulatorAppRunning: Bool?
    /// Booted/booting simulator devices according to the simulator inventory.
    public var bootedDeviceCount: Int?
    public var source: String

    public init(observedAt: MeasurementTimestamp?, xcodeRunning: Bool?, xcodebuildRunning: Bool?, xctestRunning: Bool?,
                simulatorAppRunning: Bool?, bootedDeviceCount: Int?, source: String) {
        self.observedAt = observedAt
        self.xcodeRunning = xcodeRunning
        self.xcodebuildRunning = xcodebuildRunning
        self.xctestRunning = xctestRunning
        self.simulatorAppRunning = simulatorAppRunning
        self.bootedDeviceCount = bootedDeviceCount
        self.source = source
    }

    public static let unknown = ActivityObservation(observedAt: nil, xcodeRunning: nil, xcodebuildRunning: nil,
                                                    xctestRunning: nil, simulatorAppRunning: nil,
                                                    bootedDeviceCount: nil, source: "not observed")

    /// Observations older than this are stale and protect everything they would have cleared.
    public static let maxAgeSeconds: Double = 120

    public func isFresh(now: MeasurementTimestamp) -> Bool {
        guard let t = observedAt else { return false }
        guard now.monotonicNanoseconds >= t.monotonicNanoseconds else { return false }
        return Double(now.monotonicNanoseconds - t.monotonicNanoseconds) / 1e9 <= Self.maxAgeSeconds
    }
}

/// Inputs of the protection rules for one item.
public struct ProtectionContext: Sendable {
    public var activity: ActivityObservation
    public var now: MeasurementTimestamp
    /// Items modified more recently than this are protected as recently active.
    public var recentActivitySeconds: Double

    public init(activity: ActivityObservation, now: MeasurementTimestamp, recentActivitySeconds: Double = 3_600) {
        self.activity = activity
        self.now = now
        self.recentActivitySeconds = recentActivitySeconds
    }
}

/// Fail-safe protection rules (storage-safety.md §5, cleanup-planning.md §3). When activity cannot be
/// established the result is at least `requires_review`; uncertain data is never `unprotected`.
public enum ProtectionRules {
    /// Protection that depends on a "may be in use" signal: true → protected, nil/stale → review.
    static func activity(_ signals: [Bool?], fresh: Bool, activeReason: ProtectionReason) -> Protection {
        if signals.contains(where: { $0 == true }) { return Protection(status: .protected, reasons: [activeReason]) }
        if !fresh { return Protection(status: .requiresReview, reasons: [.staleObservation]) }
        if signals.contains(where: { $0 == nil }) { return Protection(status: .requiresReview, reasons: [.activityUnknown]) }
        return .none
    }

    public static func recent(_ lastModified: Date?, context: ProtectionContext) -> Protection {
        guard let m = lastModified else { return .none }
        let age = context.now.wallClock.timeIntervalSince(m)
        return age < context.recentActivitySeconds ? Protection(status: .protected, reasons: [.recentActivity]) : .none
    }

    public static func forCategory(_ category: StorageCategory, attribution: AttributionLevel, ownership: StorageOwnership,
                                   lastModified: Date?, context: ProtectionContext) -> Protection {
        let a = context.activity
        let fresh = a.isFresh(now: context.now)
        var p: Protection
        switch category {
        case .simulatorDeviceData:
            p = Protection(status: .protected, reasons: [.userSimulatorData])
        case .simulatorRuntimes:
            p = Protection(status: .protected, reasons: [.runtimeRemovalDisabled, .sharedRuntime])
        case .simulatorCaches:
            p = Protection(status: .protected, reasons: [.dyldSharedCache])
        case .xcodeArchives:
            p = Protection(status: .protected, reasons: [.symbolicationData])
        case .spmConfiguration:
            p = Protection(status: .protected, reasons: [.configuration])
        case .unknownDeveloperStorage:
            p = Protection(status: .requiresReview, reasons: [.unknownOwnership])
        case .simulatorTemporary:
            let booted: Bool? = a.bootedDeviceCount.map { $0 > 0 }
            p = activity([booted, a.simulatorAppRunning], fresh: fresh, activeReason: .activeSimulator)
        case .simulatorLogs:
            p = .none
        case .xctestDeviceClones:
            p = activity([a.xcodebuildRunning, a.xctestRunning, a.xcodeRunning], fresh: fresh, activeReason: .possibleActiveTest)
        case .previewDevices, .xcodeCaches:
            p = activity([a.xcodeRunning], fresh: fresh, activeReason: .possibleActiveBuild)
        case .derivedDataBuildProducts, .derivedDataIntermediates, .derivedDataIndex, .derivedDataLogs,
             .derivedDataPackages, .derivedDataOther, .xctestResults:
            // Without process arguments (Q-021) a running build cannot be tied to one project:
            // any Xcode/xcodebuild activity protects every project's DerivedData.
            p = activity([a.xcodeRunning, a.xcodebuildRunning, a.xctestRunning], fresh: fresh,
                         activeReason: .possibleActiveBuild)
        case .derivedDataSharedCaches:
            p = activity([a.xcodeRunning, a.xcodebuildRunning], fresh: fresh, activeReason: .possibleActiveBuild)
                .merged(with: Protection(status: .unprotected, reasons: [.sharedDependency]))
        case .spmCache, .packageCache:
            p = activity([a.xcodeRunning, a.xcodebuildRunning], fresh: fresh, activeReason: .possibleActiveBuild)
        case .deviceSupport:
            p = .none
        }
        switch attribution {
        case .unknown:
            p = p.merged(with: Protection(status: .requiresReview, reasons: [.unknownOwnership]))
        case .ambiguous:
            p = p.merged(with: Protection(status: .requiresReview, reasons: [.ambiguousAttribution]))
        case .confirmed, .probable:
            break
        }
        if ownership == .unknown {
            p = p.merged(with: Protection(status: .requiresReview, reasons: [.unknownOwnership]))
        }
        return p.merged(with: recent(lastModified, context: context))
    }

    /// Protection of one simulator device directory.
    public static func forDevice(_ device: SimulatorDevice) -> Protection {
        var p = Protection(status: .protected, reasons: [.userSimulatorData])
        switch device.state {
        case .shutdown:
            if case .unavailable = device.availability {
                // Unavailable is not "safe to delete": it still holds user data. Only a person can decide.
                p = Protection(status: .requiresReview, reasons: [.userSimulatorData, .unavailableDevice])
            }
        default:
            p = p.merged(with: Protection(status: .protected, reasons: [.activeSimulator]))
        }
        return p
    }

    /// A directory under the device set that no inventory device claims.
    public static let unmatchedDevice = Protection(status: .requiresReview, reasons: [.unmatchedDevice, .unknownOwnership])
}

/// Cleanup risk. `low` never means "authorized".
public enum CleanupRisk: String, Sendable, Hashable, Codable, Comparable {
    case low
    case medium
    case high
    case protected
    case unknown

    private var rank: Int {
        switch self {
        case .low: 0
        case .medium: 1
        case .high: 2
        case .protected: 3
        case .unknown: 4
        }
    }

    public static func < (lhs: CleanupRisk, rhs: CleanupRisk) -> Bool { lhs.rank < rhs.rank }
}

public struct RiskAssessment: Sendable, Hashable, Codable {
    public var risk: CleanupRisk
    /// Stable codes with typed arguments (R-016); English text lives in the presentation layer.
    public var reasons: [StorageReason]
    public var reversible: Bool
    public var recreationCosts: [RecreationCost]
}

/// Conservative, deterministic risk model (cleanup-planning.md §2).
public enum StorageRiskClassifier {
    /// Base risk and what it costs to recreate the data, per category.
    public static func baseline(_ category: StorageCategory) -> (risk: CleanupRisk, costs: [RecreationCost]) {
        switch category {
        case .simulatorLogs: (.low, [.diagnosticsLoss])
        case .simulatorTemporary: (.low, [.regeneratedOnDemand])
        case .xcodeCaches: (.low, [.regeneratedOnDemand])
        case .derivedDataIndex: (.low, [.reindex])
        case .derivedDataLogs: (.low, [.diagnosticsLoss])
        case .xctestDeviceClones: (.low, [.recreateDevice])
        case .previewDevices: (.low, [.recreateDevice])
        case .derivedDataSharedCaches: (.medium, [.coldBuild])
        case .derivedDataIntermediates: (.medium, [.coldBuild])
        case .derivedDataBuildProducts: (.medium, [.coldBuild])
        case .derivedDataOther: (.medium, [.coldBuild])
        case .derivedDataPackages: (.medium, [.redownload, .coldBuild])
        case .spmCache, .packageCache: (.medium, [.redownload])
        case .xctestResults: (.medium, [.diagnosticsLoss])
        case .deviceSupport: (.medium, [.redownload, .symbolicationLoss])
        case .simulatorDeviceData: (.high, [.userDataLoss, .recreateDevice])
        case .simulatorCaches: (.protected, [.regeneratedOnDemand])
        case .simulatorRuntimes: (.protected, [.redownload])
        case .xcodeArchives: (.protected, [.symbolicationLoss])
        case .spmConfiguration: (.protected, [.unknown])
        case .unknownDeveloperStorage: (.unknown, [.unknown])
        }
    }

    public static func assess(_ item: StorageItem) -> RiskAssessment {
        let base = baseline(item.category)
        var reasons = [StorageReason(.categoryBaseline, ["category": item.category.rawValue])]
        var risk = base.risk
        func protections() -> String { item.protection.reasons.map(\.rawValue).joined(separator: ",") }
        if item.protection.status == .protected {
            risk = .protected
            reasons.append(StorageReason(.protected, ["protections": protections()]))
        } else if item.measurement.completeness.status != .complete {
            risk = .unknown
            reasons.append(item.measurement.completeness.status == .notScanned
                           ? StorageReason(.notMeasured)
                           : StorageReason(.measurementIncomplete,
                                           ["reasons": item.measurement.completeness.reasons.joined(separator: ",")]))
        } else if item.attribution == .unknown || item.ownership == .unknown {
            risk = .unknown
            reasons.append(StorageReason(.attributionUnknown))
        } else if item.protection.status == .requiresReview {
            risk = max(risk, .medium)
            reasons.append(StorageReason(.requiresReview, ["protections": protections()]))
        }
        if item.attribution == .ambiguous {
            risk = max(risk, .high)
            reasons.append(StorageReason(.attributionAmbiguous))
        }
        // R-018: the Xcode DerivedData hash is a version-dependent heuristic. A match explains the
        // attribution; it never authorizes anything.
        if item.attributionNotes.contains(where: { $0.code == .hashMatchesWorkspace }) {
            reasons.append(StorageReason(.attributionHeuristic, ["method": "xcode_derived_data_hash"]))
        }
        // No cleanup in this product is reversible once executed: Trash does not reclaim space and simctl
        // operations are irreversible (storage-safety.md §2).
        return RiskAssessment(risk: risk, reasons: reasons, reversible: false,
                              recreationCosts: Array(Set(base.costs + item.recreationCosts)).sorted())
    }
}
