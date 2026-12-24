import Foundation
import SRMCore

// Phase 03 storage model. Observation (scanner), classification (inventory builder, risk classifier)
// and planning (cleanup planner) are separate; nothing in StorageKit deletes, moves or modifies files.

/// What kind of developer storage an item is. Raw values are part of the JSON contract.
public enum StorageCategory: String, Sendable, Hashable, Codable, CaseIterable, Comparable {
    case simulatorDeviceData = "simulator-device-data"
    case simulatorRuntimes = "simulator-runtimes"
    case simulatorCaches = "simulator-caches"
    case simulatorLogs = "simulator-logs"
    case simulatorTemporary = "simulator-temporary"
    case xctestDeviceClones = "xctest-device-clones"
    case previewDevices = "preview-devices"
    case derivedDataBuildProducts = "derived-data-build-products"
    case derivedDataIntermediates = "derived-data-intermediates"
    case derivedDataIndex = "derived-data-index"
    case derivedDataLogs = "derived-data-logs"
    case derivedDataPackages = "derived-data-packages"
    case derivedDataSharedCaches = "derived-data-shared-caches"
    case derivedDataOther = "derived-data-other"
    case xctestResults = "xctest-results"
    case spmCache = "spm-cache"
    case spmConfiguration = "spm-configuration"
    case xcodeArchives = "xcode-archives"
    case deviceSupport = "device-support"
    case xcodeCaches = "xcode-caches"
    case unknownDeveloperStorage = "unknown-developer-storage"
    /// M19: download cache of a package tool.
    case packageCache = "package-cache"

    public static func < (lhs: StorageCategory, rhs: StorageCategory) -> Bool { lhs.rawValue < rhs.rawValue }

    public var label: String {
        switch self {
        case .simulatorDeviceData: "Simulator device data"
        case .simulatorRuntimes: "Simulator runtimes (shared)"
        case .simulatorCaches: "CoreSimulator caches"
        case .simulatorLogs: "Simulator logs and diagnostics"
        case .simulatorTemporary: "CoreSimulator temporary files"
        case .xctestDeviceClones: "XCTest device clones"
        case .previewDevices: "SwiftUI preview devices"
        case .derivedDataBuildProducts: "DerivedData build products"
        case .derivedDataIntermediates: "DerivedData intermediates"
        case .derivedDataIndex: "DerivedData index data"
        case .derivedDataLogs: "DerivedData logs"
        case .derivedDataPackages: "DerivedData package checkouts"
        case .derivedDataSharedCaches: "DerivedData shared caches"
        case .derivedDataOther: "DerivedData other"
        case .xctestResults: "XCTest result bundles"
        case .spmCache: "Swift Package Manager cache"
        case .spmConfiguration: "Swift Package Manager configuration"
        case .xcodeArchives: "Xcode archives"
        case .deviceSupport: "Device support files"
        case .xcodeCaches: "Xcode caches"
        case .unknownDeveloperStorage: "Unknown developer storage"
        case .packageCache: "Package download cache"
        }
    }
}

/// Who owns an item. `productOwned` requires a future ownership journal (D-019/D-021);
/// Phase 03 never assigns it, so every simulator device is reported as unmanaged.
public enum StorageOwnership: String, Sendable, Hashable, Codable {
    case user
    case xcode
    case coreSimulator = "core_simulator"
    case swiftPM = "swiftpm"
    case system
    case productOwned = "product_owned"
    case unknown
}

/// Strength of the link between an item and its owner/project/device.
public enum AttributionLevel: String, Sendable, Hashable, Codable, Comparable {
    case confirmed
    case probable
    case ambiguous
    case unknown

    private var rank: Int {
        switch self {
        case .confirmed: 0
        case .probable: 1
        case .ambiguous: 2
        case .unknown: 3
        }
    }

    public static func < (lhs: AttributionLevel, rhs: AttributionLevel) -> Bool { lhs.rank < rhs.rank }
}

public enum ProtectionStatus: String, Sendable, Hashable, Codable {
    /// Never a cleanup candidate.
    case protected
    /// Can only be considered after a person reviews it.
    case requiresReview = "requires_review"
    /// No protection rule applies. This does NOT mean the item is safe or authorized to delete.
    case unprotected
}

public enum ProtectionReason: String, Sendable, Hashable, Codable, Comparable {
    case activeSimulator = "active_simulator"
    case userSimulatorData = "user_simulator_data"
    case unknownOwnership = "unknown_ownership"
    case unmatchedDevice = "unmatched_device"
    case unavailableDevice = "unavailable_device"
    case possibleActiveBuild = "possible_active_build"
    case possibleActiveTest = "possible_active_test"
    case activityUnknown = "activity_unknown"
    case staleObservation = "stale_observation"
    case recentActivity = "recent_activity"
    case sharedRuntime = "shared_runtime"
    case runtimeRemovalDisabled = "runtime_removal_disabled"
    case symbolicationData = "symbolication_data"
    case configuration
    case dyldSharedCache = "dyld_shared_cache"
    case incompleteMeasurement = "incomplete_measurement"
    case notMeasured = "not_measured"
    case ambiguousAttribution = "ambiguous_attribution"
    case sharedDependency = "shared_dependency"

    public static func < (lhs: ProtectionReason, rhs: ProtectionReason) -> Bool { lhs.rawValue < rhs.rawValue }
}

public struct Protection: Sendable, Hashable, Codable {
    public var status: ProtectionStatus
    public var reasons: [ProtectionReason]

    public init(status: ProtectionStatus, reasons: [ProtectionReason]) {
        self.status = status
        self.reasons = Array(Set(reasons)).sorted()
    }

    public static let none = Protection(status: .unprotected, reasons: [])

    /// Combines two protections; the stricter status wins and reasons are merged.
    public func merged(with other: Protection) -> Protection {
        func rank(_ s: ProtectionStatus) -> Int { s == .protected ? 2 : s == .requiresReview ? 1 : 0 }
        let status = rank(other.status) > rank(self.status) ? other.status : self.status
        return Protection(status: status, reasons: reasons + other.reasons)
    }
}

/// What it costs to get the data back after it is gone.
public enum RecreationCost: String, Sendable, Hashable, Codable, Comparable {
    case regeneratedOnDemand = "regenerated_on_demand"
    case coldBuild = "cold_build"
    case reindex
    case redownload
    case recreateDevice = "recreate_device"
    case userDataLoss = "user_data_loss"
    case symbolicationLoss = "symbolication_loss"
    case diagnosticsLoss = "diagnostics_loss"
    case unknown

    public static func < (lhs: RecreationCost, rhs: RecreationCost) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// Whether a scan covered the whole item.
public struct ScanCompleteness: Sendable, Hashable, Codable {
    public enum Status: String, Sendable, Hashable, Codable {
        case complete
        case partial
        case notScanned = "not_scanned"
    }

    public var status: Status
    /// Machine-readable reasons, sorted (for example `entry_budget`, `pressure_unsafe`, `permission_denied`).
    public var reasons: [String]

    public init(status: Status, reasons: [String] = []) {
        self.status = status
        self.reasons = Array(Set(reasons)).sorted()
    }

    public static let notScanned = ScanCompleteness(status: .notScanned)
    public var isComplete: Bool { status == .complete }
}

/// A reclaimable-space estimate. It is a range with explicit caveats, never an exact number,
/// and it is only produced from complete measurements (storage-safety.md §1).
/// What removing an item could free, as a range (R-015, D-041 revised by D-048).
///
/// The upper bound is the item's allocated size: removing files cannot free more blocks than they
/// occupy. **No lower bound is claimed**: APFS private size is reported as a separate observation
/// but is not a guaranteed minimum, because local snapshots, clones shared with files outside the
/// item, hard links, open files and concurrent writes can all keep blocks allocated. A lower bound
/// stays `nil` until an executor can observe real free-space changes.
public struct ReclaimableEstimate: Sendable, Hashable, Codable {
    /// Always nil in the current rules (`lower_bound_not_established`); kept for schema stability.
    public var lowerBytes: UInt64?
    public var upperBytes: UInt64?
    public var validity: MeasurementValidity
    public var basis: StorageReasonCode
    public var caveats: [StorageReasonCode]

    public init(upperBytes: UInt64?, validity: MeasurementValidity, basis: StorageReasonCode,
                caveats: [StorageReasonCode] = []) {
        let valid = validity == .valid && upperBytes != nil
        self.lowerBytes = nil
        self.upperBytes = valid ? upperBytes : nil
        self.validity = valid ? .valid : (validity == .valid ? .unavailable : validity)
        self.basis = basis
        self.caveats = valid ? Array(Set(caveats + [.lowerBoundNotEstablished])).sorted() : caveats.sorted()
    }

    public static func unknown(_ basis: StorageReasonCode) -> ReclaimableEstimate {
        ReclaimableEstimate(upperBytes: nil, validity: .unavailable, basis: basis)
    }

    public static let standardCaveats: [StorageReasonCode] = [
        .lowerBoundNotEstablished, .snapshotsMayRetainBlocks, .sharedCloneBlocks, .hardLinksMayRetainBlocks,
        .openFilesMayRetainBlocks, .concurrentWrites, .purgeableSpaceNotAttributed,
    ]

    private enum CodingKeys: String, CodingKey { case lowerBytes, upperBytes, validity, basis, caveats }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(upperBytes: try c.decodeIfPresent(UInt64.self, forKey: .upperBytes),
                  validity: try c.decode(MeasurementValidity.self, forKey: .validity),
                  basis: try c.decode(StorageReasonCode.self, forKey: .basis),
                  caveats: try c.decodeIfPresent([StorageReasonCode].self, forKey: .caveats) ?? [])
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(lowerBytes, forKey: .lowerBytes)
        try c.encodeIfPresent(upperBytes, forKey: .upperBytes)
        try c.encode(validity, forKey: .validity)
        try c.encode(basis, forKey: .basis)
        try c.encode(caveats, forKey: .caveats)
    }
}

/// The five separate storage measurement fields (R-008, D-018) plus scan statistics.
public struct StorageMeasurement: Sendable, Hashable, Codable {
    /// Sum of file lengths (`st_size`). Sparse files count their full length.
    public var logicalBytes: Measured<UInt64>
    /// Allocated blocks (`st_blocks * 512`). APFS clones count fully for every reference.
    public var allocatedBytes: Measured<UInt64>
    /// APFS private size (`ATTR_CMNEXT_PRIVATESIZE`), only when every counted file reported it.
    public var privateBytes: Measured<UInt64>
    public var reclaimable: ReclaimableEstimate
    /// Observed volume free-space change. Always unavailable in Phase 03: no cleanup is executed.
    public var observedFreeDelta: Measured<Int64>
    public var stats: ScanStatistics
    public var completeness: ScanCompleteness

    public init(logicalBytes: Measured<UInt64>, allocatedBytes: Measured<UInt64>, privateBytes: Measured<UInt64>,
                reclaimable: ReclaimableEstimate, observedFreeDelta: Measured<Int64> = StorageMeasurement.noFreeDelta,
                stats: ScanStatistics, completeness: ScanCompleteness) {
        self.logicalBytes = logicalBytes
        self.allocatedBytes = allocatedBytes
        self.privateBytes = privateBytes
        self.reclaimable = reclaimable
        self.observedFreeDelta = observedFreeDelta
        self.stats = stats
        self.completeness = completeness
    }

    public static let noFreeDelta = Measured<Int64>.missing(
        unit: "bytes", source: "volume free-space delta", validity: .unsupported,
        detail: "no cleanup is executed in Phase 03; reclaimed space is never observed")

    /// A measurement that was not taken (lightweight inventory).
    public static func notMeasured(_ reason: String) -> StorageMeasurement {
        let m = Measured<UInt64>.missing(unit: "bytes", source: "not scanned", validity: .skipped, detail: reason)
        return StorageMeasurement(logicalBytes: m, allocatedBytes: m, privateBytes: m,
                                  reclaimable: .unknown(.notMeasured), stats: ScanStatistics(),
                                  completeness: .notScanned)
    }
}

/// Counters collected by the scanner. All counts are bounded integers.
public struct ScanStatistics: Sendable, Hashable, Codable {
    public var files = 0
    public var directories = 0
    public var symlinks = 0
    public var otherEntries = 0
    /// Regular files with `st_nlink > 1` (counted once per identity).
    public var hardLinkedFiles = 0
    /// Additional links to an already counted hard-linked file (not counted again).
    public var duplicateHardLinks = 0
    /// Files whose allocated size is below their logical size.
    public var sparseFiles = 0
    public var unreadableEntries = 0
    public var vanishedEntries = 0
    /// Directories replaced between `fstatat` and `openat` (device/inode mismatch).
    public var replacedEntries = 0
    /// Subdirectories on another filesystem (`st_dev` differs): not entered.
    public var skippedMountPoints = 0
    /// Directories below the depth limit: not entered.
    public var skippedDepth = 0

    public init() {}

    public mutating func add(_ o: ScanStatistics) {
        files += o.files
        directories += o.directories
        symlinks += o.symlinks
        otherEntries += o.otherEntries
        hardLinkedFiles += o.hardLinkedFiles
        duplicateHardLinks += o.duplicateHardLinks
        sparseFiles += o.sparseFiles
        unreadableEntries += o.unreadableEntries
        vanishedEntries += o.vanishedEntries
        replacedEntries += o.replacedEntries
        skippedMountPoints += o.skippedMountPoints
        skippedDepth += o.skippedDepth
    }

    public var entries: Int { files + directories + symlinks + otherEntries }
}

/// A dependency of an item on another identified thing (runtime, project, device).
public struct StorageDependency: Sendable, Hashable, Codable, Comparable {
    public enum Kind: String, Sendable, Hashable, Codable {
        case runtime
        case device
        case project
        case sharedCache = "shared_cache"
    }

    public var kind: Kind
    /// Safe identifier (runtime identifier, UDID, project label). Never a full private path.
    public var identifier: String

    public init(kind: Kind, identifier: String) {
        self.kind = kind
        self.identifier = identifier
    }

    public static func < (lhs: StorageDependency, rhs: StorageDependency) -> Bool {
        (lhs.kind.rawValue, lhs.identifier) < (rhs.kind.rawValue, rhs.identifier)
    }
}

/// One classified piece of developer storage.
public struct StorageItem: Sendable, Hashable, Codable {
    /// Stable identity: `<root-id>:<relative key>` (for example `devices:5F1C…`, `derived-data:App-abc/Build/Products`).
    public var id: String
    public var category: StorageCategory
    /// Human label (device name, project name, root name). May contain user-chosen names; never a full path.
    public var label: String
    /// Sanitized location (`~/Library/...`); the home directory is never printed.
    public var location: String
    public var ownership: StorageOwnership
    public var attribution: AttributionLevel
    public var attributionNotes: [StorageReason]
    public var measurement: StorageMeasurement
    /// Reported size from another source (for example `simctl`), kept separate from scanner fields.
    public var reportedBytes: Measured<UInt64>?
    public var lastObservedAt: MeasurementTimestamp
    /// Most recent modification time seen for the item root (not proof of activity or inactivity).
    public var lastModified: Date?
    public var protection: Protection
    public var recreationCosts: [RecreationCost]
    public var dependencies: [StorageDependency]

    public init(id: String, category: StorageCategory, label: String, location: String, ownership: StorageOwnership,
                attribution: AttributionLevel, attributionNotes: [StorageReason] = [], measurement: StorageMeasurement,
                reportedBytes: Measured<UInt64>? = nil, lastObservedAt: MeasurementTimestamp,
                lastModified: Date? = nil, protection: Protection, recreationCosts: [RecreationCost],
                dependencies: [StorageDependency] = []) {
        self.id = id
        self.category = category
        self.label = label
        self.location = location
        self.ownership = ownership
        self.attribution = attribution
        self.attributionNotes = attributionNotes
        self.measurement = measurement
        self.reportedBytes = reportedBytes
        self.lastObservedAt = lastObservedAt
        self.lastModified = lastModified
        self.protection = protection
        self.recreationCosts = Array(Set(recreationCosts)).sorted()
        self.dependencies = Array(Set(dependencies)).sorted()
    }
}
