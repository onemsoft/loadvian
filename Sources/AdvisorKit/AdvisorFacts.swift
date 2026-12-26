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

/// What the processes of one running simulator did over the last minutes.
public struct SimulatorLoad: Sendable, Hashable {
    public var observedAt: Date
    public var windowSeconds: TimeInterval
    /// Percent of one core, one value for each reading; only gap-free readings of the same start.
    public var cpuPercent: [Double]
    public var footprintBytes: UInt64?

    public init(observedAt: Date, windowSeconds: TimeInterval, cpuPercent: [Double], footprintBytes: UInt64?) {
        self.observedAt = observedAt
        self.windowSeconds = windowSeconds
        self.cpuPercent = cpuPercent
        self.footprintBytes = footprintBytes
    }
}

/// Collects `SimulatorLoad` from process attributions that ran anyway; starts nothing itself.
public struct SimulatorLoadHistory: Sendable, Hashable {
    private struct Reading: Sendable, Hashable {
        var at: Date
        var pid: Int32
        var cpu: Double
        var footprint: UInt64?
    }

    static let keptSeconds: TimeInterval = 300
    /// A longer pause between two readings (page closed, Mac asleep) starts over: what happened in between is unknown.
    static let largestGapSeconds: TimeInterval = 90
    private var readings: [String: [Reading]] = [:]

    public init() {}

    public mutating func add(_ scan: AttributionScan) {
        let at = scan.collectedAt.wallClock
        // A build or test run of Xcode may drive any simulator between two quiet moments, with or without Loadvian (the
        // app's scan does not read which one). While one runs, nothing is collected and every series starts over.
        guard !scan.groups.contains(where: { $0.kind == .xcodebuild || $0.kind == .xctest }) else {
            readings = [:]
            return
        }
        var next: [String: [Reading]] = [:]
        for d in scan.simulatorDevices {
            // A reading with a hole ends the series; so does another start of the simulator.
            guard let pid = d.launchdSimPID, d.cpuPercent.isValid, let cpu = d.cpuPercent.value, cpu.isFinite, cpu >= 0 else { continue }
            let id = d.udid.uppercased()
            let old = (readings[id] ?? []).filter { $0.pid == pid && at.timeIntervalSince($0.at) <= Self.keptSeconds }
            let follows = old.last.map { (0...Self.largestGapSeconds).contains(at.timeIntervalSince($0.at)) } ?? false
            next[id] = (follows ? old : []) + [Reading(at: at, pid: pid, cpu: cpu, footprint: d.footprintBytes.isValid ? d.footprintBytes.value : nil)]
        }
        readings = next
    }

    public var loads: [String: SimulatorLoad] {
        readings.compactMapValues { r in
            guard let first = r.first, let last = r.last else { return nil }
            return SimulatorLoad(observedAt: last.at, windowSeconds: last.at.timeIntervalSince(first.at), cpuPercent: r.map(\.cpu), footprintBytes: last.footprint)
        }
    }
}

/// An application whose processes kept the processor busy in every reading of a longer time.
public struct BusyApp: Sendable, Hashable {
    public var id: String
    public var name: String
    public var observedAt: Date
    public var seconds: TimeInterval
    /// The lowest reading, in percent of one core.
    public var lowestPercent: Double

    public init(id: String, name: String, observedAt: Date, seconds: TimeInterval, lowestPercent: Double) {
        (self.id, self.name, self.observedAt, self.seconds, self.lowestPercent) = (id, name, observedAt, seconds, lowestPercent)
    }
}

/// Collects the load of applications from process attributions that ran anyway; starts nothing itself. Builds, tests and
/// simulators are work somebody started and are left out, like everything whose owner is not known.
public struct AppLoadHistory: Sendable, Hashable {
    private struct Series: Sendable, Hashable {
        var name: String
        var since: Date
        var last: Date
        var count: Int
        var lowest: Double
    }

    /// Starting values, not calibrated.
    public static let percent = 80.0
    public static let seconds: TimeInterval = 300
    static let readings = 5
    static let kinds: Set<ApplicationKind> = [.claudeCodeCLI, .claudeDesktop, .codex, .cursor, .chrome, .brave, .otherApplication]
    private var series: [String: Series] = [:]

    public init() {}

    public mutating func add(_ scan: AttributionScan) {
        let at = scan.collectedAt.wallClock
        var next: [String: Series] = [:]
        for g in scan.groups where Self.kinds.contains(g.kind) && (g.confidence == .high || g.confidence == .partial) {
            guard g.cpuPercent.isValid, let cpu = g.cpuPercent.value, cpu.isFinite, cpu >= Self.percent else { continue }
            var s = Series(name: g.label, since: at, last: at, count: 1, lowest: cpu)
            if let old = series[g.id], (0...SimulatorLoadHistory.largestGapSeconds).contains(at.timeIntervalSince(old.last)) {
                (s.since, s.count, s.lowest) = (old.since, old.count + 1, min(old.lowest, cpu))
            }
            next[g.id] = s
        }
        series = next
    }

    /// The busiest first.
    public var busy: [BusyApp] {
        series.filter { $0.value.count >= Self.readings && $0.value.last.timeIntervalSince($0.value.since) >= Self.seconds }
            .map { BusyApp(id: $0.key, name: $0.value.name, observedAt: $0.value.last, seconds: $0.value.last.timeIntervalSince($0.value.since), lowestPercent: $0.value.lowest) }
            .sorted { ($0.lowestPercent, $1.id) > ($1.lowestPercent, $0.id) }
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
    /// Nil when it was not measured.
    public var load: SimulatorLoad?

    public init(udid: String, name: String, state: DeviceState, available: Bool?, runtimeID: String? = nil, runtimeName: String = "", optimizationVerified: Bool = false,
                lastUsedAt: Date? = nil, reportedBytes: UInt64? = nil, pinned: Bool = false, optimization: OptimizationFact? = nil, load: SimulatorLoad? = nil) {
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
        self.load = load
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

    /// - Parameter unfinished: simulators whose last optimization did not end. They count as needing a check even when
    ///   nobody asked for their status yet, so nothing recommends optimizing them (S-3007).
    public static func make(_ inv: SimulatorInventory, pinned: Set<String> = [], optimization: [String: OptimizationFact] = [:],
                            unfinished: Set<String> = [], loads: [String: SimulatorLoad] = [:]) -> SimulatorFacts {
        let open = Set(unfinished.map { $0.uppercased() })
        func fact(_ udid: String) -> OptimizationFact? {
            let asked = optimization[udid] ?? optimization[udid.uppercased()]
            guard open.contains(udid.uppercased()) else { return asked }
            return OptimizationFact(alreadyChanged: asked?.alreadyChanged ?? true, needsRecovery: true, refusal: asked?.refusal)
        }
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
                pinned: pins.contains(d.udid.uppercased()), optimization: fact(d.udid),
                load: loads[d.udid.uppercased()])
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

    /// A runtime that Loadvian needs itself is left out: Loadvian would refuse to remove it.
    public static func make(_ m: RuntimeDependencyModel, at: Date) -> RuntimeFacts {
        let needed = OptimizationCompatibility.requiredBuilds
        return RuntimeFacts(observedAt: at, withoutDevice: m.runtimes.filter { $0.dependency == .noDiscoveredReference && $0.build.map(needed.contains) != true }.map {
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
/// From the last map of the disk (D-445): dated, and never a right to clean anything.
public struct MapFacts: Sendable, Hashable {
    public var measuredAt: Date
    /// The folder where Claude Code keeps temporary work.
    public var aiTemporaryBytes: UInt64?
    public var grownID: String?
    public var grownName: String?
    public var before: UInt64?
    public var after: UInt64?
    public var since: Date?

    public init(measuredAt: Date, aiTemporaryBytes: UInt64? = nil, grownID: String? = nil, grownName: String? = nil, before: UInt64? = nil, after: UInt64? = nil, since: Date? = nil) {
        (self.measuredAt, self.aiTemporaryBytes, self.grownID, self.grownName) = (measuredAt, aiTemporaryBytes, grownID, grownName)
        (self.before, self.after, self.since) = (before, after, since)
    }

    public static func make(_ s: StorageSnapshot?) -> MapFacts? {
        guard let s, let m = s.map else { return nil }
        var f = MapFacts(measuredAt: m.collectedAt, aiTemporaryBytes: m.areas.first { $0.id == "ai-temporary:claude" }?.allocatedBytes)
        if let g = s.largestGrowth { (f.grownID, f.grownName, f.before, f.after, f.since) = (g.area.id, g.area.name, g.before, g.area.allocatedBytes, g.since) }
        return f
    }
}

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

    /// `report`: the last scan or only a discovery; `review` belongs to the same scan. The saved totals stand in for a scan
    /// that this process did not make, and give the growth.
    public static func make(report: AIStorageReport?, review: AICleanupReviewReport?, history: AIHistorySummary?) -> AIFacts? {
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
            let saved = (history?.families ?? []).filter { $0.measuredAt != nil }
            f.measuredAt = saved.compactMap(\.measuredAt).min()
            f.families = saved.map { Family(name: $0.family.label, bytes: $0.allocatedBytes, protectedBytes: $0.protectedBytes) }
            f.projects = (history?.projects ?? []).compactMap { p in
                p.allocatedBytes.map { Project(id: p.id, name: p.name, bytes: $0, verified: p.attribution == .verified) }
            }
        }
        f.growth = (history?.families ?? []).compactMap { h in
            guard let g = h.growth.first(where: { $0.windowDays == nil }), g.status != .insufficientHistory else { return nil }
            return Growth(family: h.family.label, baselineBytes: g.baselineBytes, currentBytes: g.currentBytes, baselineAt: g.baselineAt, currentAt: g.currentAt)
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
    public var busyApps: [BusyApp] = []
    public var map: MapFacts?
    public var coordination: AdvisorCoordination?
    public var simulators: SimulatorFacts?
    public var runtimes: RuntimeFacts?
    public var optimizer: OptimizerFacts?
    public var storage: StorageFacts?
    /// This program can remove build output here (development build with a marked test home). False in every release.
    public var cleanupExecutable = false
    /// The user can shut down an idle simulator here (D-448).
    public var simulatorShutdown = false
    /// The same for removing a simulator runtime.
    public var runtimeRemovable = false
    /// Interrupted removals, or operations without an established result.
    public var unfinishedCleanups = 0
    public var ai: AIFacts?

    public init(now: Date) { self.now = now }
}
