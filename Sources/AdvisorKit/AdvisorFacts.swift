import Foundation
import HostIntelKit
import PolicyKit
import ProviderKit
import SRMCore
import StorageKit

// What the advisor looks at: small, already collected facts with their time. The reducers below turn existing results
// into facts once; the engine itself reads nothing and starts nothing. A missing fact is `nil` and is never replaced.

public struct HostFacts: Sendable, Hashable {
    public var observedAt: Date
    public var pressure: MemoryPressureState
    public var swapUsedBytes: UInt64?
    /// Time covered by the readings below (at most about a minute).
    public var windowSeconds: TimeInterval
    public var swapOutBytesPerSecond: [Double]
    public var cpuBusyPercent: [Double]

    public init(observedAt: Date, pressure: MemoryPressureState, swapUsedBytes: UInt64? = nil,
                windowSeconds: TimeInterval = 0, swapOutBytesPerSecond: [Double] = [], cpuBusyPercent: [Double] = []) {
        self.observedAt = observedAt
        self.pressure = pressure
        self.swapUsedBytes = swapUsedBytes
        self.windowSeconds = windowSeconds
        self.swapOutBytesPerSecond = swapOutBytesPerSecond
        self.cpuBusyPercent = cpuBusyPercent
    }
}

public struct VolumeFacts: Sendable, Hashable {
    public var observedAt: Date
    public var freeBytes: UInt64?

    public init(observedAt: Date, freeBytes: UInt64?) {
        self.observedAt = observedAt
        self.freeBytes = freeBytes
    }
}

/// The application groups with the largest use, from an existing process attribution.
public struct ProcessFacts: Sendable, Hashable {
    public var observedAt: Date
    public var memoryGroup: String?
    public var memoryBytes: UInt64?
    /// The memory of every process was read and assigned. Otherwise `memoryGroup` leads only among the measured ones.
    public var memoryComplete: Bool
    public var cpuGroup: String?

    public init(observedAt: Date, memoryGroup: String?, memoryBytes: UInt64?, memoryComplete: Bool, cpuGroup: String?) {
        self.observedAt = observedAt
        self.memoryGroup = memoryGroup
        self.memoryBytes = memoryBytes
        self.memoryComplete = memoryComplete
        self.cpuGroup = cpuGroup
    }

    public static func make(_ scan: AttributionScan) -> ProcessFacts {
        // Groups without one clear owner would name the wrong program.
        let named = scan.groups.filter { $0.confidence == .high || $0.confidence == .partial }
        let memory = named.filter(\.footprintBytes.isValid)
            .max { ($0.footprintBytes.value ?? 0, $1.id) < ($1.footprintBytes.value ?? 0, $0.id) }
        let cpu = named.filter(\.cpuPercent.isValid).max { ($0.cpuPercent.value ?? 0, $1.id) < ($1.cpuPercent.value ?? 0, $0.id) }
        // One unread process anywhere can change the order, not only one of the leading group.
        let complete = scan.deniedBasicInfo == 0 && named.count == scan.groups.count
            && scan.groups.allSatisfy { $0.footprintUnreadableCount == 0 && $0.footprintBytes.isValid }
        return ProcessFacts(observedAt: scan.collectedAt.wallClock, memoryGroup: memory?.label, memoryBytes: memory?.footprintBytes.value,
                            memoryComplete: complete, cpuGroup: cpu?.label)
    }
}

/// State of the coordination service from one read. Without a connection the whole value is nil; a single answer that is
/// missing is nil here, never an empty list or zero.
public struct AdvisorCoordination: Sendable, Hashable {
    public var observedAt: Date
    public var recovery: Bool
    public var constrained: Bool?
    /// Admitted or running work.
    public var activeWorkloads: Int?
    public var queuedWorkloads: Int?
    /// Blocking reasons of the first waiting workload.
    public var waitReasons: [PolicyReasonCode]
    public var pendingApprovals: Int?
    public var quarantinedDevices: Int?
    public var leasedDevices: Set<String>?
    public var managedDevices: Set<String>?

    /// Reservations and running work are known, so a simulator can be called free.
    public var useIsKnown: Bool { leasedDevices != nil && managedDevices != nil && activeWorkloads != nil }
    public var partial: Bool {
        !useIsKnown || constrained == nil || queuedWorkloads == nil || pendingApprovals == nil || quarantinedDevices == nil
    }

    public init(observedAt: Date, recovery: Bool = false, constrained: Bool? = false, activeWorkloads: Int? = 0, queuedWorkloads: Int? = 0,
                waitReasons: [PolicyReasonCode] = [], pendingApprovals: Int? = 0, quarantinedDevices: Int? = 0,
                leasedDevices: Set<String>? = [], managedDevices: Set<String>? = []) {
        self.observedAt = observedAt
        self.recovery = recovery
        self.constrained = constrained
        self.activeWorkloads = activeWorkloads
        self.queuedWorkloads = queuedWorkloads
        self.waitReasons = waitReasons
        self.pendingApprovals = pendingApprovals
        self.quarantinedDevices = quarantinedDevices
        self.leasedDevices = leasedDevices.map { Set($0.map { $0.uppercased() }) }
        self.managedDevices = managedDevices.map { Set($0.map { $0.uppercased() }) }
    }
}

/// What the optimization service said about one simulator, when it was asked.
public struct OptimizationFact: Sendable, Hashable {
    public var alreadyChanged: Bool
    public var needsRecovery: Bool
    /// Why a preview is impossible (stable code).
    public var refusal: String?

    public init(alreadyChanged: Bool, needsRecovery: Bool, refusal: String?) {
        self.alreadyChanged = alreadyChanged
        self.needsRecovery = needsRecovery
        self.refusal = refusal
    }
}

public struct SimulatorFact: Sendable, Hashable {
    public var udid: String
    public var name: String
    public var state: DeviceState
    public var available: Bool?
    /// Nil when simctl did not name one.
    public var runtimeID: String?
    public var runtimeName: String
    /// Optimizing was verified on exactly this system build and device family.
    public var optimizationVerified: Bool
    public var lastUsedAt: Date?
    public var reportedBytes: UInt64?
    public var pinned: Bool
    public var optimization: OptimizationFact?

    public init(udid: String, name: String, state: DeviceState, available: Bool?, runtimeID: String? = nil, runtimeName: String = "", optimizationVerified: Bool = false,
                lastUsedAt: Date? = nil, reportedBytes: UInt64? = nil, pinned: Bool = false, optimization: OptimizationFact? = nil) {
        self.udid = udid.uppercased()
        self.name = name
        self.state = state
        self.available = available
        self.runtimeID = runtimeID
        self.runtimeName = runtimeName
        self.optimizationVerified = optimizationVerified
        self.lastUsedAt = lastUsedAt
        self.reportedBytes = reportedBytes
        self.pinned = pinned
        self.optimization = optimization
    }
}

public struct SimulatorFacts: Sendable, Hashable {
    public var observedAt: Date
    public var partial: Bool
    public var devices: [SimulatorFact]
    /// Runtimes in the same list as the devices.
    public var runtimeIDs: Set<String>

    public init(observedAt: Date, partial: Bool = false, devices: [SimulatorFact], runtimeIDs: Set<String> = []) {
        self.runtimeIDs = runtimeIDs
        self.observedAt = observedAt
        self.partial = partial
        self.devices = devices
    }

    public static func make(_ inv: SimulatorInventory, pinned: Set<String> = [], optimization: [String: OptimizationFact] = [:]) -> SimulatorFacts {
        let runtimes = Dictionary(inv.runtimes.map { ($0.identifier, $0) }, uniquingKeysWith: { a, _ in a })
        let families = Dictionary(inv.deviceTypes.map { ($0.identifier, $0.productFamily) }, uniquingKeysWith: { a, _ in a })
        let pins = Set(pinned.map { $0.uppercased() })
        return SimulatorFacts(observedAt: inv.collectedAt.wallClock, partial: inv.isPartial, devices: inv.devices.map { d in
            let r = runtimes[d.runtimeIdentifier]
            let available: Bool? = switch d.availability {
            case .available: true
            case .unavailable: false
            case .unknown: nil
            }
            return SimulatorFact(
                udid: d.udid, name: d.name, state: d.state, available: available,
                runtimeID: d.runtimeIdentifier.isEmpty ? nil : d.runtimeIdentifier, runtimeName: r?.name ?? d.runtimeIdentifier,
                optimizationVerified: OptimizationCompatibility.isVerified(platform: r?.platform, version: r?.version, build: r?.buildVersion,
                                                                           deviceFamily: d.deviceTypeIdentifier.flatMap { families[$0] ?? nil }),
                lastUsedAt: d.lastUsedAt.flatMap(date), reportedBytes: d.reportedDataSizeBytes.flatMap { $0 >= 0 ? UInt64($0) : nil },
                pinned: pins.contains(d.udid.uppercased()), optimization: optimization[d.udid] ?? optimization[d.udid.uppercased()])
        }, runtimeIDs: Set(runtimes.keys))
    }

    /// The format is not guaranteed by simctl; anything else is unknown.
    static func date(_ s: String) -> Date? {
        (try? Date(s, strategy: .iso8601)) ?? (try? Date(s, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
    }
}

/// Runtimes that no discovered simulator uses, from a complete device list.
public struct RuntimeFacts: Sendable, Hashable {
    public struct Runtime: Sendable, Hashable {
        public var id: String
        public var name: String
        public var reportedBytes: UInt64?

        public init(id: String, name: String, reportedBytes: UInt64?) {
            self.id = id
            self.name = name
            self.reportedBytes = reportedBytes
        }
    }

    public var observedAt: Date
    public var withoutDevice: [Runtime]

    public init(observedAt: Date, withoutDevice: [Runtime]) {
        self.observedAt = observedAt
        self.withoutDevice = withoutDevice
    }

    public static func make(_ m: RuntimeDependencyModel, at: Date) -> RuntimeFacts {
        RuntimeFacts(observedAt: at, withoutDevice: m.runtimes.filter { $0.dependency == .noDiscoveredReference }.map {
            Runtime(id: $0.runtimeIdentifier, name: ($0.name ?? $0.runtimeIdentifier) + ($0.build.map { " (\($0))" } ?? ""),
                    reportedBytes: $0.reportedBytes.isValid ? $0.reportedBytes.value : nil)
        })
    }
}

/// The optional optimization tool.
public struct OptimizerFacts: Sendable, Hashable {
    public var name: String
    public var version: String?
    public var availability: ProviderAvailability
    public var compatibility: VersionCompatibility

    public init(name: String, version: String?, availability: ProviderAvailability, compatibility: VersionCompatibility) {
        self.name = name
        self.version = version
        self.availability = availability
        self.compatibility = compatibility
    }

    public static func make(_ s: ProviderStatus) -> OptimizerFacts {
        OptimizerFacts(name: s.displayName, version: s.version, availability: s.availability, compatibility: s.compatibility)
    }
}

/// Result of one detailed developer storage scan and its cleanup review.
public struct StorageFacts: Sendable, Hashable {
    public struct Candidate: Sendable, Hashable {
        /// DerivedData project folder.
        public var id: String
        public var name: String
        public var upperBytes: UInt64?
        /// Loadvian has an operation for it (its build output); the gate decides separately.
        public var executable: Bool

        public init(id: String, name: String, upperBytes: UInt64?, executable: Bool) {
            self.id = id
            self.name = name
            self.upperBytes = upperBytes
            self.executable = executable
        }
    }

    public struct Item: Sendable, Hashable {
        public var id: String
        public var name: String
        public var bytes: UInt64
        public var lastModified: Date

        public init(id: String, name: String, bytes: UInt64, lastModified: Date) {
            self.id = id
            self.name = name
            self.bytes = bytes
            self.lastModified = lastModified
        }
    }

    public var observedAt: Date
    /// A detailed scan ran. The lightweight summary has no sizes and supports no storage statement.
    public var scanned: Bool
    public var partial: Bool
    /// Only when every DerivedData item was measured completely.
    public var derivedDataBytes: UInt64?
    public var derivedDataProjects: Int
    /// Largest completely measured category (raw value).
    public var largestCategory: String?
    public var largestCategoryBytes: UInt64?
    public var candidates: [Candidate]
    /// Unprotected, completely measured items that need a manual review.
    public var reviewItems: [Item]

    public init(observedAt: Date, scanned: Bool = true, partial: Bool = false, derivedDataBytes: UInt64? = nil, derivedDataProjects: Int = 0,
                largestCategory: String? = nil, largestCategoryBytes: UInt64? = nil, candidates: [Candidate] = [], reviewItems: [Item] = []) {
        self.observedAt = observedAt
        self.scanned = scanned
        self.partial = partial
        self.derivedDataBytes = derivedDataBytes
        self.derivedDataProjects = derivedDataProjects
        self.largestCategory = largestCategory
        self.largestCategoryBytes = largestCategoryBytes
        self.candidates = candidates
        self.reviewItems = reviewItems
    }

    public static func make(_ inv: StorageInventory, review: CleanupReview) -> StorageFacts {
        let derived = inv.items.filter { $0.id.hasPrefix(StorageRoot.derivedData.id + ":") }
        let complete = derived.allSatisfy { $0.measurement.completeness.status == .complete && $0.measurement.allocatedBytes.isValid }
        let projects = Set(derived.compactMap { i -> String? in
            let key = i.id.dropFirst(StorageRoot.derivedData.id.count + 1).split(separator: "/").first.map(String.init)
            return key.flatMap { DerivedDataLayout.projectDirectory($0) == nil ? nil : $0 }
        })
        let largest = inv.categories.filter(\.allocatedBytes.isValid)
            .max { ($0.allocatedBytes.value ?? 0, $1.category.rawValue) < ($1.allocatedBytes.value ?? 0, $0.category.rawValue) }
        // The folder of a project contains its build output: one entry per project, the executable part first.
        var candidates: [String: Candidate] = [:]
        for c in review.candidates where c.cleanupClass == .potentiallyEligible {
            guard let dir = c.target.projectDirectory, let op = c.operation else { continue }
            if candidates[dir]?.executable == true { continue }
            candidates[dir] = Candidate(id: dir, name: c.label, upperBytes: c.reclaimableUpperBytes, executable: op.isExecutable)
        }
        let modified = Dictionary(inv.items.map { ($0.id, $0.lastModified) }, uniquingKeysWith: { a, _ in a })
        let review = review.candidates.compactMap { c -> Item? in
            guard c.cleanupClass == .requiresReview, case .item(let id) = c.target, let bytes = c.allocatedBytes,
                  let at = modified[id] ?? nil else { return nil }
            return Item(id: id, name: c.label, bytes: bytes, lastModified: at)
        }
        return StorageFacts(
            observedAt: inv.collectedAt.wallClock, scanned: !inv.scans.isEmpty,
            partial: inv.scans.contains { $0.stopReason != nil || !$0.incompleteReasons.isEmpty || $0.rootError != nil },
            derivedDataBytes: complete && !derived.isEmpty ? StorageInventoryBuilder.saturatingSum(derived.compactMap(\.measurement.allocatedBytes.value)) : nil,
            derivedDataProjects: projects.count, largestCategory: largest?.category.rawValue, largestCategoryBytes: largest?.allocatedBytes.value,
            candidates: candidates.values.sorted { ($0.upperBytes ?? 0, $1.id) > ($1.upperBytes ?? 0, $0.id) }, reviewItems: review)
    }
}

/// AI tool storage. Everything in it is protected; nothing here can become a cleanup candidate.
public struct AIFacts: Sendable, Hashable {
    public struct Family: Sendable, Hashable {
        public var name: String
        /// Nil when the family was not measured completely.
        public var bytes: UInt64?
        public var protectedBytes: UInt64?

        public init(name: String, bytes: UInt64?, protectedBytes: UInt64? = nil) {
            self.name = name
            self.bytes = bytes
            self.protectedBytes = protectedBytes
        }
    }

    public struct Project: Sendable, Hashable {
        public var id: String
        public var name: String
        public var bytes: UInt64
        public var verified: Bool

        public init(id: String, name: String, bytes: UInt64, verified: Bool) {
            self.id = id
            self.name = name
            self.bytes = bytes
            self.verified = verified
        }
    }

    public struct Growth: Sendable, Hashable {
        public var family: String
        /// Nil when the two snapshots cannot be compared.
        public var baselineBytes: UInt64?
        public var currentBytes: UInt64?
        public var baselineAt: Date?
        public var currentAt: Date?

        public init(family: String, baselineBytes: UInt64?, currentBytes: UInt64?, baselineAt: Date?, currentAt: Date?) {
            self.family = family
            self.baselineBytes = baselineBytes
            self.currentBytes = currentBytes
            self.baselineAt = baselineAt
            self.currentAt = currentAt
        }
    }

    public struct Provider: Sendable, Hashable {
        public var id: String
        public var name: String
        public var version: String?
        public var status: AICompatibilityStatus

        public init(id: String, name: String, version: String?, status: AICompatibilityStatus) {
            self.id = id
            self.name = name
            self.version = version
            self.status = status
        }
    }

    /// Time of the measurement behind sizes, projects and age; nil when only the installed tools are known.
    public var measuredAt: Date?
    public var families: [Family]
    public var projects: [Project]
    /// Regenerable, unprotected artifacts whose files are all older than `oldDays`.
    public var oldScopes: Int
    public var oldBytes: UInt64?
    public var oldDays: Int
    public var growth: [Growth]
    public var providersAt: Date?
    public var providers: [Provider]

    public init(measuredAt: Date? = nil, families: [Family] = [], projects: [Project] = [], oldScopes: Int = 0, oldBytes: UInt64? = nil,
                oldDays: Int = 90, growth: [Growth] = [], providersAt: Date? = nil, providers: [Provider] = []) {
        self.measuredAt = measuredAt
        self.families = families
        self.projects = projects
        self.oldScopes = oldScopes
        self.oldBytes = oldBytes
        self.oldDays = oldDays
        self.growth = growth
        self.providersAt = providersAt
        self.providers = providers
    }

    /// `report`: the last scan or only a discovery; `review` belongs to the same scan. Saved snapshots stand in for a scan
    /// that this process did not make. `growth`: the comparison with the previous comparable snapshot per family.
    public static func make(report: AIStorageReport?, review: AICleanupReviewReport?, snapshots: [AIFamilySnapshot],
                            projects registered: [AIRegisteredProject], growth: [AIGrowthResult]) -> AIFacts? {
        var f = AIFacts()
        if let report {
            f.providersAt = report.generatedAt
            f.providers = report.providers.filter { $0.discovery.status != .notInstalled }.map {
                Provider(id: $0.discovery.variant.rawValue, name: $0.discovery.variant.label, version: $0.compatibility.installedVersions.first,
                         status: $0.compatibility.status(.metadataInventory))
            }
        }
        if let report, report.scan.performed {
            f.measuredAt = report.generatedAt
            f.families = report.families.compactMap { t in
                guard let family = t.family, t.measurement.completeness.status != .notScanned else { return nil }
                let done = t.measurement.completeness.status == .complete
                return Family(name: family.label, bytes: done ? t.measurement.allocatedBytes.value : nil,
                              protectedBytes: done ? t.protectedAllocatedBytes.value : nil)
            }
            if let a = report.attribution, a.evaluated {
                f.projects = a.projects.filter { $0.state == .verified || $0.state == .probable }.map {
                    Project(id: $0.projectID, name: $0.displayName, bytes: $0.amount.allocatedBytes, verified: $0.state == .verified)
                }
            }
            if let review, review.scanPerformed {
                let old = review.artifacts.filter { $0.disposition == .reviewRequired && $0.measurementComplete && $0.age?.entirelyOlder == true }
                f.oldScopes = old.count
                f.oldDays = review.thresholdDays
                let sizes = old.compactMap(\.allocatedBytes)
                f.oldBytes = sizes.count == old.count ? StorageInventoryBuilder.saturatingSum(sizes) : nil
            }
        } else {
            let newest = Dictionary(grouping: snapshots, by: \.family).compactMapValues { $0.max { $0.completedAt < $1.completedAt } }
                .values.sorted { $0.family < $1.family }
            f.measuredAt = newest.map(\.completedAt).min()
            f.families = newest.map {
                Family(name: $0.family.label, bytes: $0.isComplete ? $0.measurement.allocatedBytes : nil,
                       protectedBytes: $0.isComplete ? $0.measurement.protectedAllocatedBytes : nil)
            }
            var amounts: [String: Project] = [:]
            for s in newest where s.isComplete {
                for p in s.attribution?.projects ?? [] where p.state == .verified || p.state == .probable {
                    let name = registered.first { $0.id == p.projectID }?.displayName ?? p.projectID
                    var x = amounts[p.projectID] ?? Project(id: p.projectID, name: name, bytes: 0, verified: true)
                    x.bytes = StorageInventoryBuilder.saturatingSum([x.bytes, p.amount.allocatedBytes])
                    x.verified = x.verified && p.state == .verified
                    amounts[p.projectID] = x
                }
            }
            f.projects = Array(amounts.values)
        }
        f.growth = growth.compactMap { g in
            switch g.status {
            case .insufficientHistory: return nil
            case .notComparable:
                return Growth(family: g.family.label, baselineBytes: nil, currentBytes: nil, baselineAt: g.baselineAt, currentAt: g.currentAt)
            case .comparable:
                let a = g.scopes.first { $0.scope == "family" }?.allocated
                return Growth(family: g.family.label, baselineBytes: a?.baselineBytes, currentBytes: a?.currentBytes,
                              baselineAt: g.baselineAt, currentAt: g.currentAt)
            }
        }
        return f == AIFacts() ? nil : f
    }
}

public struct AdvisorInput: Sendable, Hashable {
    public var now: Date
    public var demo = false
    public var thresholds = PolicyConfiguration.standard
    public var host: HostFacts?
    public var volume: VolumeFacts?
    public var processes: ProcessFacts?
    public var coordination: AdvisorCoordination?
    public var simulators: SimulatorFacts?
    public var runtimes: RuntimeFacts?
    public var optimizer: OptimizerFacts?
    public var storage: StorageFacts?
    /// This program can remove build output here (development build with a marked test home). False in every release.
    public var cleanupExecutable = false
    /// Interrupted removals, or operations without an established result.
    public var unfinishedCleanups = 0
    public var ai: AIFacts?

    public init(now: Date) { self.now = now }
}
