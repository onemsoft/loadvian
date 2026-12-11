import Foundation
import IPCKit
import LeaseKit
import SRMCore
import StorageKit

// M7-A Simulator Intelligence & Everyday Usability (D-134, D-135).
// Pure presentation logic for the Simulators page: filtering, search, sorting, summary, cached
// per-device storage, lease presentation and read-only cleanup preparation. No I/O except the
// explicit UserDefaults load/save helpers; nothing here can mutate a simulator.

// MARK: - Query

/// Main filter. Boot state (running/shutdown), runtime availability (unavailable) and management
/// state (managed) are separate dimensions; one filter selects one of them, never a merged status.
public enum SimulatorFilter: String, Sendable, Hashable, Codable, CaseIterable {
    case all, running, shutdown, managed, unavailable
}

public enum SimulatorSortKey: String, Sendable, Hashable, Codable, CaseIterable {
    case name, runtime, state, storage
}

/// Persisted user query (search text is transient and not persisted).
public struct SimulatorQuery: Sendable, Hashable, Codable {
    /// Running on first use (PO M7-A §4).
    public var filter: SimulatorFilter = .running
    /// Runtime identifier, nil = every runtime.
    public var runtime: String?
    /// Device type identifier, nil = every device type.
    public var deviceType: String?
    public var sort: SimulatorSortKey = .state
    public var ascending = true
    /// M7-C secondary filter (optional; older saved queries decode without it).
    public var refinement: SimulatorRefinement?

    public init(filter: SimulatorFilter = .running, runtime: String? = nil, deviceType: String? = nil,
                sort: SimulatorSortKey = .state, ascending: Bool = true, refinement: SimulatorRefinement? = nil) {
        self.filter = filter
        self.refinement = refinement
        self.runtime = runtime
        self.deviceType = deviceType
        self.sort = sort
        self.ascending = ascending
    }

    static let key = "loadvian.simulators.query"

    public static func load(_ d: UserDefaults = .standard) -> SimulatorQuery {
        guard let data = d.data(forKey: key), let q = try? JSONDecoder().decode(SimulatorQuery.self, from: data) else {
            return SimulatorQuery()
        }
        return q
    }

    public func save(_ d: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { d.set(data, forKey: Self.key) }
    }
}

// MARK: - Management and lease

/// Management state from the background service. `unknown` when the service was not observed:
/// never presented as unmanaged.
public enum ManagementState: Sendable, Hashable {
    case managed(DeviceAvailability)
    case unmanaged
    case unknown

    public var isManaged: Bool { if case .managed = self { return true } else { return false } }
}

/// Active lease on a device as reported by the daemon. The session label and client kind are
/// descriptive and unauthenticated; they are never inferred from process names.
public struct DeviceLeaseInfo: Sendable, Hashable {
    public var leaseId: String
    public var sessionId: String
    public var project: String
    public var expiresAt: Date
    public var renewedAt: Date?
    public var clientKind: String?
    public var sessionLabel: String?
}

// MARK: - Storage cache

/// One device's cached measurement from a bounded per-device scan.
public struct DeviceStorageRecord: Sendable, Hashable, Codable {
    /// `st_blocks * 512`; APFS clones count fully for every reference.
    public var allocatedBytes: UInt64?
    /// Sum of `st_size`; sparse files count their full length.
    public var logicalBytes: UInt64?
    /// APFS private size (not shared with clones); not exact reclaimable space.
    public var privateBytes: UInt64?
    public var complete: Bool
    public var incompleteReasons: [String]
    /// When this device was measured (each device keeps its own time).
    public var measuredAt: Date

    public init(allocatedBytes: UInt64?, logicalBytes: UInt64?, privateBytes: UInt64?, complete: Bool,
                incompleteReasons: [String], measuredAt: Date) {
        self.allocatedBytes = allocatedBytes
        self.logicalBytes = logicalBytes
        self.privateBytes = privateBytes
        self.complete = complete
        self.incompleteReasons = incompleteReasons
        self.measuredAt = measuredAt
    }

    /// Only a complete measurement carries values (a partial total is never reported as a total).
    public static func from(_ m: StorageMeasurement, at: Date) -> DeviceStorageRecord {
        let complete = m.completeness.status == .complete && m.allocatedBytes.isValid
        return DeviceStorageRecord(
            allocatedBytes: complete ? m.allocatedBytes.value : nil,
            logicalBytes: complete ? m.logicalBytes.value : nil,
            privateBytes: complete && m.privateBytes.isValid ? m.privateBytes.value : nil,
            complete: complete, incompleteReasons: complete ? [] : m.completeness.reasons, measuredAt: at)
    }
}

/// Cached per-device storage. Reused across views and launches; refreshed only on request.
public struct DeviceStorageCache: Sendable, Hashable, Codable {
    /// Time of the last measurement run (complete, partial or cancelled with results).
    public var lastRunAt: Date
    /// Keyed by upper-case UDID.
    public var devices: [String: DeviceStorageRecord]
    /// Stop reason of the last run (cancelled, time/entry budget, pressure), if it stopped early.
    public var stopReason: String?
    /// Product default (D-135): a measurement older than 6 hours is shown as stale. Simulator data changes
    /// with builds, tests and app installs, but rarely by gigabytes within an hour; 6 h keeps a morning
    /// measurement useful through a work session while marking it old by the next one. There is no
    /// automatic re-measurement; stale values stay visible with their age.
    public static let staleAfter: TimeInterval = 6 * 3600
    /// Upper bound on persisted records.
    public static let maxRecords = 2_000

    public init(lastRunAt: Date, devices: [String: DeviceStorageRecord], stopReason: String?) {
        self.lastRunAt = lastRunAt
        self.devices = devices
        self.stopReason = stopReason
    }

    public static func isStale(_ measuredAt: Date, now: Date) -> Bool { now.timeIntervalSince(measuredAt) >= staleAfter }

    /// Merges a run into the cache. A new complete measurement replaces the old one; a new incomplete
    /// result never replaces an earlier complete one (that keeps its own, older timestamp). Devices that
    /// were not started keep their previous record.
    public func merging(_ measurements: [String: StorageMeasurement], at: Date, stopReason: String?) -> DeviceStorageCache {
        var out = devices
        for (udid, m) in measurements {
            let key = udid.uppercased()
            let r = DeviceStorageRecord.from(m, at: at)
            if r.complete || !(out[key]?.complete ?? false) { out[key] = r }
        }
        if out.count > Self.maxRecords {
            out = Dictionary(uniqueKeysWithValues: out.sorted { $0.value.measuredAt > $1.value.measuredAt }
                .prefix(Self.maxRecords).map { ($0.key, $0.value) })
        }
        return DeviceStorageCache(lastRunAt: at, devices: out, stopReason: stopReason)
    }

    public static func empty(at: Date) -> DeviceStorageCache { DeviceStorageCache(lastRunAt: at, devices: [:], stopReason: nil) }

    static let key = "loadvian.simulators.deviceStorage.v2"

    public static func load(_ d: UserDefaults = .standard) -> DeviceStorageCache? {
        d.data(forKey: key).flatMap { try? JSONDecoder().decode(DeviceStorageCache.self, from: $0) }
    }

    public func save(_ d: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { d.set(data, forKey: Self.key) }
    }
}

/// Why a device measurement may not start (checked before any filesystem access).
public enum DeviceMeasurementGate: String, Sendable, Hashable {
    /// Demo mode never scans the real file system.
    case demo
    /// Host condition warning/critical or a constrained resource policy.
    case constrained

    public static func refusal(isDemo: Bool, hostCondition: HostCondition, policyConstrained: Bool?) -> DeviceMeasurementGate? {
        if isDemo { return .demo }
        if [.warning, .critical, .policyConstrained].contains(hostCondition) || policyConstrained == true { return .constrained }
        return nil
    }
}

/// What the app can say about one device's storage. Unknown is never zero.
public enum DeviceStorageValue: Sendable, Hashable {
    /// Complete bounded scan: allocated (and logical/private) bytes.
    case measured(allocated: UInt64, logical: UInt64?, privateBytes: UInt64?, at: Date, stale: Bool)
    /// The device was scanned but the scan did not complete for it; the partial value is not shown.
    case incomplete(at: Date, reasons: [String])
    /// Not measured; simctl reports `dataPathSize` (logical size, not disk usage).
    case reported(logical: UInt64)
    case unknown

    /// Sort value: measured allocated, else reported logical; nil sorts last.
    public var sortBytes: UInt64? {
        switch self {
        case .measured(let a, _, _, _, _): a
        case .reported(let l): l
        case .incomplete, .unknown: nil
        }
    }

    /// Estimated reclaimable space: an upper bound only (R-015). Deleting a device can free less because
    /// APFS clones, snapshots and hard links share blocks; Trash frees nothing until it is emptied.
    public var reclaimableUpperBound: UInt64? {
        if case .measured(let a, _, _, _, _) = self { return a }
        return nil
    }

    public static func make(device: SimulatorDevice, cache: DeviceStorageCache?, now: Date) -> DeviceStorageValue {
        if let r = cache?.devices[device.udid.uppercased()] {
            if r.complete, let a = r.allocatedBytes {
                return .measured(allocated: a, logical: r.logicalBytes, privateBytes: r.privateBytes, at: r.measuredAt,
                                 stale: DeviceStorageCache.isStale(r.measuredAt, now: now))
            }
            return .incomplete(at: r.measuredAt, reasons: r.incompleteReasons)
        }
        if let b = device.reportedDataSizeBytes, b >= 0 { return .reported(logical: UInt64(b)) }
        return .unknown
    }
}

/// simctl `lastUsedAt` as a date (ISO 8601 with or without fractional seconds); nil when absent or in an
/// unknown format. Never derived from file times, and never evidence of a restart by itself.
public enum SimctlDate {
    public static func parse(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        let f = ISO8601DateFormatter()
        if let d = f.date(from: raw) { return d }
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: raw)
    }
}

// MARK: - Row

public struct SimulatorRow: Identifiable, Sendable, Hashable {
    public var id: String { udid }
    public var udid: String
    public var name: String
    public var deviceTypeIdentifier: String?
    public var deviceTypeName: String?
    public var runtimeIdentifier: String
    public var runtimeName: String
    public var runtimeVersion: String?
    public var state: DeviceState
    public var availability: AvailabilityState
    public var management: ManagementState
    public var storage: DeviceStorageValue
    public var lease: DeviceLeaseInfo?
    /// `lastUsedAt` as reported by simctl (verbatim); nil = unknown. Never derived from file times.
    public var lastUsedAt: String?
    /// Parsed `lastUsedAt`; nil when absent or not ISO 8601 (shown as Unknown).
    public var lastUsedDate: Date? { SimctlDate.parse(lastUsedAt) }
    /// Storage protection rule of the device directory (StorageKit); restricts only.
    public var protection: Protection
    /// M7-C: installed-app presence from the lightweight probe; unknown until probed (never empty).
    public var apps: AppPresence = .unknown("not_probed")

    /// Boot state, not runtime availability.
    public var isRunning: Bool { Self.isRunning(state) }
    public var isAvailable: Bool { if case .available = availability { return true } else { return false } }
    public var isUnavailable: Bool { if case .unavailable = availability { return true } else { return false } }

    public static func isRunning(_ s: DeviceState) -> Bool { s == .booted || s == .booting || s == .shuttingDown }

    /// 0 running, 1 shut down, 2 creating, 3 unrecognized.
    var stateRank: Int {
        switch state {
        case .booted: 0
        case .booting, .shuttingDown: 1
        case .shutdown: 2
        case .creating: 3
        case .unrecognized: 4
        }
    }
}

// MARK: - Browser

public enum SimulatorBrowser {
    /// Builds one row per simctl device. `pool` and `leases` come from the daemon; when the daemon was
    /// not observed (`daemonObserved == false`) management is `unknown`, never `unmanaged`.
    public static func rows(inventory: SimulatorInventory, pool: [PoolDeviceView], daemonObserved: Bool,
                            leases: [LeaseRecord], sessions: [SessionRecord], cache: DeviceStorageCache?,
                            now: Date, appPresence: [String: AppPresence] = [:]) -> [SimulatorRow] {
        let runtimes = Dictionary(inventory.runtimes.map { ($0.identifier, $0) }, uniquingKeysWith: { a, _ in a })
        let types = Dictionary(inventory.deviceTypes.map { ($0.identifier, $0.name) }, uniquingKeysWith: { a, _ in a })
        let managed = Dictionary(pool.map { ($0.device.id.uppercased(), $0.effectiveAvailability) },
                                 uniquingKeysWith: { a, _ in a })
        let sessionsByID = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let activeLeases = Dictionary(leases.filter { $0.state == .active }.map { ($0.deviceId.uppercased(), $0) },
                                      uniquingKeysWith: { a, b in a.createdAt >= b.createdAt ? a : b })
        return inventory.devices.map { d in
            let key = d.udid.uppercased()
            let rt = runtimes[d.runtimeIdentifier]
            let management: ManagementState = !daemonObserved ? .unknown : managed[key].map { .managed($0) } ?? .unmanaged
            let lease = activeLeases[key].map { l in
                DeviceLeaseInfo(leaseId: l.id, sessionId: l.sessionId, project: l.project, expiresAt: l.expiresAt,
                                renewedAt: l.renewedAt, clientKind: sessionsByID[l.sessionId]?.clientKind,
                                sessionLabel: sessionsByID[l.sessionId]?.label)
            }
            return SimulatorRow(
                udid: d.udid, name: d.name, deviceTypeIdentifier: d.deviceTypeIdentifier,
                deviceTypeName: d.deviceTypeIdentifier.flatMap { types[$0] ?? nil },
                runtimeIdentifier: d.runtimeIdentifier, runtimeName: rt?.name ?? d.runtimeIdentifier,
                runtimeVersion: rt?.version, state: d.state, availability: d.availability, management: management,
                storage: DeviceStorageValue.make(device: d, cache: cache, now: now), lease: lease,
                lastUsedAt: d.lastUsedAt, protection: ProtectionRules.forDevice(d),
                apps: AppLayoutSupport.qualified(appPresence[key] ?? .unknown("not_probed"),
                                                 runtimeIdentifier: d.runtimeIdentifier))
        }
    }

    public static func matches(_ row: SimulatorRow, filter: SimulatorFilter) -> Bool {
        switch filter {
        case .all: true
        case .running: row.isRunning
        case .shutdown: row.state == .shutdown
        case .managed: row.management.isManaged
        case .unavailable: row.isUnavailable
        }
    }

    /// Case- and diacritic-insensitive name search (Turkish dotless/dotted i fold to i); a UDID fragment also matches.
    public static func matches(_ row: SimulatorRow, search: String) -> Bool {
        let q = fold(search.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !q.isEmpty else { return true }
        return fold(row.name).contains(q) || row.udid.range(of: q, options: .caseInsensitive) != nil
    }

    static func fold(_ s: String) -> String {
        s.replacingOccurrences(of: "ı", with: "i").replacingOccurrences(of: "İ", with: "i")
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    public static func apply(_ query: SimulatorQuery, search: String, to rows: [SimulatorRow],
                             now: Date = Date()) -> [SimulatorRow] {
        rows.filter {
            matches($0, filter: query.filter) && matches($0, search: search)
                && matches($0, refinement: query.refinement, now: now)
                && (query.runtime == nil || $0.runtimeIdentifier == query.runtime)
                && (query.deviceType == nil || $0.deviceTypeIdentifier == query.deviceType)
        }
        .sorted { a, b in
            if query.sort == .storage, (a.storage.sortBytes == nil) != (b.storage.sortBytes == nil) {
                return a.storage.sortBytes != nil   // unknown sizes last in both directions
            }
            let o = order(a, b, query.sort)
            if o != .orderedSame { return query.ascending ? o == .orderedAscending : o == .orderedDescending }
            return tieBreak(a, b)
        }
    }

    static func tieBreak(_ a: SimulatorRow, _ b: SimulatorRow) -> Bool {
        let n = a.name.localizedStandardCompare(b.name)
        return n != .orderedSame ? n == .orderedAscending : a.udid < b.udid
    }

    static func order(_ a: SimulatorRow, _ b: SimulatorRow, _ key: SimulatorSortKey) -> ComparisonResult {
        switch key {
        case .name:
            return a.name.localizedStandardCompare(b.name)
        case .runtime:
            let n = a.runtimeName.localizedStandardCompare(b.runtimeName)
            return n
        case .state:
            if a.stateRank != b.stateRank { return a.stateRank < b.stateRank ? .orderedAscending : .orderedDescending }
            if a.isAvailable != b.isAvailable { return a.isAvailable ? .orderedAscending : .orderedDescending }
            return .orderedSame
        case .storage:
            switch (a.storage.sortBytes, b.storage.sortBytes) {
            case let (x?, y?): return x == y ? .orderedSame : (x < y ? .orderedAscending : .orderedDescending)
            case (.some, nil): return .orderedAscending
            case (nil, .some): return .orderedDescending
            case (nil, nil): return .orderedSame
            }
        }
    }

    /// Runtimes and device types that occur in the inventory, for the filter menus.
    public static func runtimeOptions(_ rows: [SimulatorRow]) -> [(id: String, name: String)] {
        var seen: [String: String] = [:]
        for r in rows { seen[r.runtimeIdentifier] = r.runtimeName }
        return seen.map { ($0.key, $0.value) }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public static func deviceTypeOptions(_ rows: [SimulatorRow]) -> [(id: String, name: String)] {
        var seen: [String: String] = [:]
        for r in rows { if let t = r.deviceTypeIdentifier { seen[t] = r.deviceTypeName ?? t } }
        return seen.map { ($0.key, $0.value) }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

// MARK: - Summary

public struct SimulatorSummary: Sendable, Hashable {
    public var total: Int
    public var running: Int
    /// nil when the background service was not observed (never shown as zero).
    public var managed: Int?
    public var unavailable: Int
    /// Sum of complete per-device allocated measurements; nil when none was measured.
    public var deviceAllocatedBytes: UInt64?
    public var measuredDevices: Int
    /// Oldest measurement included in the device total.
    public var deviceStorageAt: Date?
    /// True when any included measurement is stale.
    public var deviceStorageStale: Bool
    /// Sum of simctl-reported runtime image sizes, each runtime counted once; nil when unavailable.
    public var runtimeReportedBytes: UInt64?
    public var runtimesWithSize: Int
    public var runtimeCount: Int

    public static func make(rows: [SimulatorRow], daemonObserved: Bool, runtimes: RuntimeDependencyModel?) -> SimulatorSummary {
        var sum: UInt64 = 0
        var measured = 0
        var oldest: Date?
        var stale = false
        for r in rows {
            if case .measured(let a, _, _, let at, let st) = r.storage {
                sum = sum.addingReportingOverflow(a).overflow ? .max : sum + a
                measured += 1
                oldest = min(oldest ?? at, at)
                stale = stale || st
            }
        }
        var rtSum: UInt64 = 0
        var rtSized = 0
        for rt in runtimes?.runtimes ?? [] {
            if let v = rt.reportedBytes.value, rt.reportedBytes.isValid {
                rtSum = rtSum.addingReportingOverflow(v).overflow ? .max : rtSum + v
                rtSized += 1
            }
        }
        return SimulatorSummary(
            total: rows.count, running: rows.filter(\.isRunning).count,
            managed: daemonObserved ? rows.filter { $0.management.isManaged }.count : nil,
            unavailable: rows.filter(\.isUnavailable).count,
            deviceAllocatedBytes: measured > 0 ? sum : nil, measuredDevices: measured,
            deviceStorageAt: oldest, deviceStorageStale: stale,
            runtimeReportedBytes: rtSized > 0 ? rtSum : nil, runtimesWithSize: rtSized,
            runtimeCount: runtimes?.runtimes.count ?? 0)
    }
}

// MARK: - Cleanup preparation (read-only, M7-B input)

/// Observations that a future cleanup review (M7-B) could use. None of them makes a device eligible.
public enum CleanupSignal: String, Sendable, Hashable, CaseIterable {
    /// simctl reports the device unavailable (usually its runtime is missing).
    case unavailableDevice = "unavailable_device"
    /// Shut down and a complete measurement at or above the significance threshold.
    case largeShutdownDevice = "large_shutdown_device"
}

/// Conditions that exclude a device from any cleanup consideration today.
public enum CleanupConstraint: String, Sendable, Hashable, CaseIterable {
    case running
    case leased
    case managed
    case managementUnknown = "management_unknown"
    case protectedStorage = "protected_storage"
    case notMeasured = "not_measured"
}

/// Safety conditions Loadvian cannot establish yet.
public enum CleanupUnknown: String, Sendable, Hashable, CaseIterable {
    /// Whether the device holds data the user still needs (app data, test fixtures).
    case userDataValue = "user_data_value"
    /// Whether Xcode schemes, test plans, scripts or other tools reference this device.
    case externalReferences = "external_references"
    /// simctl does not report a last-use time for this device.
    case lastUse = "last_use"
    /// No trusted approval surface for removal exists yet (Q-016).
    case approvalSurface = "approval_surface"
}

public struct CleanupReadiness: Sendable, Hashable {
    public var signals: [CleanupSignal]
    public var constraints: [CleanupConstraint]
    public var unknowns: [CleanupUnknown]
    /// Always false in M7-A: eligibility is not evaluated and nothing is a candidate.
    public let evaluated = false

    /// "Significant" storage for the read-only signal (1 GB allocated).
    public static let significantBytes: UInt64 = 1_000_000_000

    public static func observe(_ r: SimulatorRow) -> CleanupReadiness {
        var s: [CleanupSignal] = []
        if r.isUnavailable { s.append(.unavailableDevice) }
        if r.state == .shutdown, case .measured(let a, _, _, _, _) = r.storage, a >= significantBytes {
            s.append(.largeShutdownDevice)
        }
        var c: [CleanupConstraint] = []
        if r.isRunning || !r.state.isRecognized { c.append(.running) }
        if r.lease != nil { c.append(.leased) }
        switch r.management {
        case .managed: c.append(.managed)
        case .unknown: c.append(.managementUnknown)
        case .unmanaged: break
        }
        if r.protection.status == .protected { c.append(.protectedStorage) }
        if case .measured = r.storage {} else { c.append(.notMeasured) }
        var u: [CleanupUnknown] = [.userDataValue, .externalReferences]
        if r.lastUsedAt == nil { u.append(.lastUse) }
        u.append(.approvalSurface)
        return CleanupReadiness(signals: s, constraints: c, unknowns: u)
    }
}
