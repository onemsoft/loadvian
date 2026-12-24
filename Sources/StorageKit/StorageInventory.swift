import Foundation
import SRMCore

/// Per-simulator storage view (`loadvian storage devices`).
public struct DeviceStorage: Sendable, Hashable, Codable {
    public var udid: String
    public var name: String
    public var deviceTypeIdentifier: String?
    public var runtimeIdentifier: String
    public var runtimeVersion: String?
    public var state: String
    public var availability: String
    /// Sanitized location; the home directory is never printed.
    public var location: String
    /// Whether the device directory exists in the default device set (nil when not listed).
    public var directoryPresent: Bool?
    /// Every device is unmanaged in Phase 03: there is no ownership journal yet (D-019).
    public var management: String
    public var reportedBytes: Measured<UInt64>
    public var measurement: StorageMeasurement
    public var protection: Protection
    /// Device-specific storage only. The runtime it uses is reported once under runtimes, never per device.
    /// Always contains `runtime_reported_once`.
    public var notes: [StorageReason]
}

public struct ScanSummary: Sendable, Hashable, Codable {
    public var rootID: String
    public var durationSeconds: Double
    public var entries: Int
    public var stopReason: ScanStopReason?
    public var incompleteReasons: [String]
    public var rootError: String?
    public var peakOpenDirectories: Int
    public var hardLinkIdentitiesRetained: Int
}

public struct CategorySummary: Sendable, Hashable, Codable {
    public var category: StorageCategory
    public var label: String
    public var itemCount: Int
    /// Sum of allocated bytes; valid only when every item of the category was measured completely.
    public var allocatedBytes: Measured<UInt64>
    /// Sum of sizes reported by other sources (simctl), kept separate from scanner measurements.
    public var reportedBytes: Measured<UInt64>
    public var protectedCount: Int
    public var reviewCount: Int
}

/// A point-in-time storage inventory. Immutable data; identical inputs give an identical snapshot id.
public struct StorageInventory: Sendable, Hashable, Codable {
    public var snapshotID: String
    public var collectedAt: MeasurementTimestamp
    public var pressure: String
    public var level: ObservationLevel
    public var volume: StorageVolume?
    public var roots: [RootObservation]
    public var items: [StorageItem]
    public var devices: [DeviceStorage]
    public var runtimes: RuntimeDependencyModel
    public var derivedData: [DerivedDataAttribution]
    public var scans: [ScanSummary]
    public var categories: [CategorySummary]
    public var activity: ActivityObservation
    public var issues: [DiagnosticError]
    public var notes: [StorageReason]
    /// Inventory JSON schema. 2 = reason codes instead of English notes (R-016), no reclaimable lower bound (R-015).
    public var schemaVersion: Int = StorageInventory.currentSchemaVersion
    public static let currentSchemaVersion = 2
    /// M19: download caches of package tools. Nil when they were not measured (also: inventories before M19).
    public var packageCaches: [PackageCacheFinding]?

    /// True when any requested source or measurement is missing or incomplete.
    public var isPartial: Bool {
        !issues.isEmpty || scans.contains { $0.stopReason != nil || !$0.incompleteReasons.isEmpty || $0.rootError != nil }
    }
}

/// Everything the builder needs. All of it is observed by the caller; the builder does no I/O.
public struct InventoryInputs: Sendable {
    public var now: MeasurementTimestamp
    public var pressure: MemoryPressureState
    public var simulators: SimulatorInventory?
    public var runtimeImages: [RuntimeImage]?
    public var volume: StorageVolume?
    public var roots: [RootObservation]
    /// Immediate children of the device set directory (nil when not listed).
    public var deviceDirectories: [String]?
    /// Immediate children of DerivedData (nil when not listed).
    public var derivedDataDirectories: [String]?
    public var derivedDataAttribution: [DerivedDataAttribution]
    public var scans: [TreeScanResult]
    public var activity: ActivityObservation
    public var issues: [DiagnosticError]

    public init(now: MeasurementTimestamp, pressure: MemoryPressureState, simulators: SimulatorInventory?,
                runtimeImages: [RuntimeImage]?, volume: StorageVolume?, roots: [RootObservation],
                deviceDirectories: [String]?, derivedDataDirectories: [String]?,
                derivedDataAttribution: [DerivedDataAttribution], scans: [TreeScanResult] = [],
                activity: ActivityObservation, issues: [DiagnosticError] = []) {
        self.now = now
        self.pressure = pressure
        self.simulators = simulators
        self.runtimeImages = runtimeImages
        self.volume = volume
        self.roots = roots
        self.deviceDirectories = deviceDirectories
        self.derivedDataDirectories = derivedDataDirectories
        self.derivedDataAttribution = derivedDataAttribution
        self.scans = scans
        self.activity = activity
        self.issues = issues
    }
}

public enum StorageInventoryBuilder {
    public static func isUUIDLike(_ s: String) -> Bool {
        let chars = Array(s.utf8)
        guard chars.count == 36 else { return false }
        for (i, c) in chars.enumerated() {
            if [8, 13, 18, 23].contains(i) {
                if c != UInt8(ascii: "-") { return false }
            } else if !((c >= 48 && c <= 57) || (c >= 65 && c <= 70) || (c >= 97 && c <= 102)) {
                return false
            }
        }
        return true
    }

    /// Converts one scanner tally into the five measurement fields.
    public static func measurement(_ t: GroupTally, completeness: ScanCompleteness, privateMeasured: Bool) -> StorageMeasurement {
        let src = "bounded scan (fstatat, st_size / st_blocks)"
        var reasons = completeness.reasons
        if t.stats.unreadableEntries > 0 { reasons.append("permission_denied") }
        if t.stats.vanishedEntries > 0 { reasons.append("vanished") }
        if t.stats.replacedEntries > 0 { reasons.append("replaced") }
        if t.stats.skippedMountPoints > 0 { reasons.append("mount_boundary") }
        if t.stats.skippedDepth > 0 { reasons.append("depth_limit") }
        if t.overflow { reasons.append("overflow") }
        let complete = completeness.status == .complete && reasons.isEmpty
        let c = ScanCompleteness(status: complete ? .complete : .partial, reasons: reasons)
        func sized(_ v: UInt64, _ detail: String) -> Measured<UInt64> {
            if t.overflow { return .missing(unit: "bytes", source: src, validity: .invalidOutput, detail: "overflow") }
            if complete { return .valid(v, unit: "bytes", source: src, confidence: .high, detail: detail) }
            return .missing(unit: "bytes", source: src, validity: .unavailable,
                            detail: "incomplete scan (\(c.reasons.joined(separator: ", "))); partial value \(v) not reported as total")
        }
        let logical = sized(t.logicalBytes, "sum of st_size; sparse files count their full length")
        let allocated = sized(t.allocatedBytes, "st_blocks*512; APFS clones count fully for every reference")
        let privateBytes: Measured<UInt64>
        if !privateMeasured {
            privateBytes = .missing(unit: "bytes", source: "getattrlistat(ATTR_CMNEXT_PRIVATESIZE)", validity: .skipped,
                                    detail: "private size not requested")
        } else if complete && t.privateUnknownFiles == 0 && !t.overflow {
            privateBytes = .valid(t.privateBytes, unit: "bytes", source: "getattrlistat(ATTR_CMNEXT_PRIVATESIZE)",
                                  derivation: .derived, confidence: .medium,
                                  detail: "bytes not shared with other files (clones, snapshots excluded); not exact reclaimable space")
        } else {
            privateBytes = .missing(unit: "bytes", source: "getattrlistat(ATTR_CMNEXT_PRIVATESIZE)", validity: .unavailable,
                                    detail: complete ? "\(t.privateUnknownFiles) files without private size (hard links or unsupported)"
                                                     : "incomplete scan")
        }
        let reclaimable: ReclaimableEstimate
        if complete && !t.overflow {
            // R-015: private size is a separate observation, never a guaranteed minimum.
            reclaimable = ReclaimableEstimate(upperBytes: t.allocatedBytes, validity: .valid, basis: .allocatedUpperBound,
                                              caveats: ReclaimableEstimate.standardCaveats)
        } else {
            reclaimable = .unknown(t.overflow ? .measurementOverflow : .measurementIncomplete)
        }
        return StorageMeasurement(logicalBytes: logical, allocatedBytes: allocated, privateBytes: privateBytes,
                                  reclaimable: reclaimable, stats: t.stats, completeness: c)
    }

    /// Completeness of one scan result (root error, stop reason and incomplete reasons).
    public static func completeness(of r: TreeScanResult) -> ScanCompleteness { rootCompleteness(r) }

    static func rootCompleteness(_ r: TreeScanResult) -> ScanCompleteness {
        var reasons = r.incompleteReasons
        if let s = r.stopReason { reasons.append(s.rawValue) }
        if let e = r.rootError { reasons.append("root_" + e) }
        return ScanCompleteness(status: reasons.isEmpty ? .complete : .partial, reasons: reasons)
    }

    public static func build(_ input: InventoryInputs, privateMeasured: Bool = true) -> StorageInventory {
        let context = ProtectionContext(activity: input.activity, now: input.now)
        let runtimeModel = RuntimeDependencyResolver.resolve(inventory: input.simulators, images: input.runtimeImages)
        let attributionByDir = Dictionary(input.derivedDataAttribution.map { ($0.directoryName, $0) },
                                          uniquingKeysWith: { a, _ in a })
        let devicesByUDID = Dictionary((input.simulators?.devices ?? []).map { ($0.udid.uppercased(), $0) },
                                       uniquingKeysWith: { a, _ in a })
        let runtimeVersion = Dictionary((input.simulators?.runtimes ?? []).map { ($0.identifier, $0.version) },
                                        uniquingKeysWith: { a, _ in a })
        let scansByRoot = Dictionary(input.scans.map { ($0.rootID, $0) }, uniquingKeysWith: { a, _ in a })
        let rootsByID = Dictionary(StorageRoot.all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let observed = Dictionary(input.roots.map { ($0.rootID, $0) }, uniquingKeysWith: { a, _ in a })
        var items: [StorageItem] = []
        var deviceMeasurements: [String: StorageMeasurement] = [:]

        // Scanned roots: one item per aggregation group.
        for scan in input.scans {
            guard let root = rootsByID[scan.rootID] else { continue }
            let rootC = rootCompleteness(scan)
            for (key, tally) in scan.groups {
                let m = measurement(tally, completeness: rootC, privateMeasured: privateMeasured)
                let lastModified = tally.newestModification.map { Date(timeIntervalSince1970: $0) }
                let location = key.isEmpty || key == TreeScanResult.otherGroupKey()
                    ? root.displayLocation : root.displayLocation + "/" + key
                let id = root.id + ":" + key
                if root.id == StorageRoot.simulatorDevices.id {
                    if key.isEmpty {
                        items.append(StorageItem(id: id, category: .simulatorDeviceData, label: "device set metadata",
                                                 location: location, ownership: .coreSimulator, attribution: .confirmed,
                                                 measurement: m, lastObservedAt: input.now, lastModified: lastModified,
                                                 protection: Protection(status: .protected, reasons: [.configuration]),
                                                 recreationCosts: [.unknown]))
                    } else if let device = devicesByUDID[key.uppercased()] {
                        deviceMeasurements[device.udid] = m
                        items.append(deviceItem(device, measurement: m, reported: reportedSize(device),
                                                runtimeVersion: runtimeVersion[device.runtimeIdentifier] ?? nil,
                                                lastModified: lastModified, now: input.now))
                    } else {
                        items.append(orphanItem(key, location: location, measurement: m, lastModified: lastModified,
                                                now: input.now, uuidLike: isUUIDLike(key)))
                    }
                    continue
                }
                var category = root.category
                var label = key.isEmpty ? root.category.label : key
                var attribution: AttributionLevel = root.ownership == .unknown ? .unknown : .confirmed
                var notes: [StorageReason] = []
                var dependencies: [StorageDependency] = []
                if root.id == StorageRoot.derivedData.id {
                    category = DerivedDataLayout.category(forGroupKey: key)
                    let first = key.split(separator: "/").first.map(String.init) ?? ""
                    if let a = attributionByDir[first] {
                        attribution = a.level
                        notes = a.notes.map { StorageReason($0) }
                        label = a.projectLabel + String(key.dropFirst(first.count))
                        dependencies.append(StorageDependency(kind: .project, identifier: a.projectLabel))
                    } else if category == .derivedDataSharedCaches {
                        attribution = .confirmed
                        notes = [StorageReason(.sharedByAllProjects)]
                        dependencies.append(StorageDependency(kind: .sharedCache, identifier: first))
                    } else if !key.isEmpty {
                        attribution = .unknown
                    }
                }
                let protection = ProtectionRules.forCategory(category, attribution: attribution, ownership: root.ownership,
                                                             lastModified: lastModified, context: context)
                items.append(StorageItem(id: id, category: category, label: label, location: location,
                                         ownership: root.ownership, attribution: attribution, attributionNotes: notes,
                                         measurement: m, lastObservedAt: input.now, lastModified: lastModified,
                                         protection: protection,
                                         recreationCosts: StorageRiskClassifier.baseline(category).costs,
                                         dependencies: dependencies))
            }
        }

        // Lightweight items for roots that were not scanned.
        for root in StorageRoot.all where scansByRoot[root.id] == nil {
            guard let obs = observed[root.id], obs.exists, obs.problem == nil || root.id == StorageRoot.simulatorDevices.id else { continue }
            let notMeasured = StorageMeasurement.notMeasured("lightweight inventory; run 'storage scan' when pressure is normal")
            if root.id == StorageRoot.simulatorDevices.id {
                let present = Set((input.deviceDirectories ?? []).map { $0.uppercased() })
                for d in input.simulators?.devices ?? [] {
                    var item = deviceItem(d, measurement: notMeasured, reported: reportedSize(d),
                                          runtimeVersion: runtimeVersion[d.runtimeIdentifier] ?? nil, lastModified: nil,
                                          now: input.now)
                    if input.deviceDirectories != nil && !present.contains(d.udid.uppercased()) {
                        item.attributionNotes.append(StorageReason(.deviceDirectoryMissing))
                    }
                    items.append(item)
                }
                for name in input.deviceDirectories ?? [] where isUUIDLike(name) && devicesByUDID[name.uppercased()] == nil {
                    items.append(orphanItem(name, location: root.displayLocation + "/" + name, measurement: notMeasured,
                                            lastModified: nil, now: input.now, uuidLike: true))
                }
                continue
            }
            if root.id == StorageRoot.derivedData.id, let names = input.derivedDataDirectories {
                for name in names where !name.hasPrefix(".") {
                    var category = StorageCategory.derivedDataOther
                    var attribution = AttributionLevel.unknown
                    var notes: [StorageReason] = []
                    var label = name
                    var deps: [StorageDependency] = []
                    if let a = attributionByDir[name] {
                        attribution = a.level
                        notes = a.notes.map { StorageReason($0) }
                        label = a.projectLabel
                        deps = [StorageDependency(kind: .project, identifier: a.projectLabel)]
                    } else if DerivedDataLayout.sharedTopLevel.contains(name) {
                        category = .derivedDataSharedCaches
                        attribution = .confirmed
                        notes = [StorageReason(.sharedByAllProjects)]
                        deps = [StorageDependency(kind: .sharedCache, identifier: name)]
                    }
                    let lastAccessed = attributionByDir[name]?.lastAccessed
                    let protection = ProtectionRules.forCategory(category, attribution: attribution, ownership: .xcode,
                                                                 lastModified: lastAccessed, context: context)
                    items.append(StorageItem(id: root.id + ":" + name, category: category, label: label,
                                             location: root.displayLocation + "/" + name, ownership: .xcode,
                                             attribution: attribution, attributionNotes: notes, measurement: notMeasured,
                                             lastObservedAt: input.now, lastModified: lastAccessed, protection: protection,
                                             recreationCosts: StorageRiskClassifier.baseline(category).costs,
                                             dependencies: deps))
                }
                continue
            }
            let attribution: AttributionLevel = root.ownership == .unknown ? .unknown : .confirmed
            let protection = ProtectionRules.forCategory(root.category, attribution: attribution, ownership: root.ownership,
                                                         lastModified: obs.lastModified, context: context)
            items.append(StorageItem(id: root.id + ":", category: root.category, label: root.category.label,
                                     location: root.displayLocation, ownership: root.ownership, attribution: attribution,
                                     attributionNotes: obs.entryCount.map { [StorageReason(.topLevelEntries, ["count": String($0)])] } ?? [],
                                     measurement: notMeasured, lastObservedAt: input.now, lastModified: obs.lastModified,
                                     protection: protection,
                                     recreationCosts: StorageRiskClassifier.baseline(root.category).costs))
        }

        // Runtimes: reported once each, never per device.
        for r in runtimeModel.runtimes {
            var m = StorageMeasurement.notMeasured("runtime images live outside the allowlisted roots; size is reported by simctl")
            m.reclaimable = .unknown(.runtimeRemovalDisabled)
            items.append(StorageItem(
                id: "runtimes:" + r.runtimeIdentifier, category: .simulatorRuntimes,
                label: r.name ?? r.runtimeIdentifier,
                location: "simctl runtime list", ownership: .system, attribution: .confirmed,
                attributionNotes: [StorageReason(.runtimeDependency, ["state": r.dependency.rawValue]),
                                   StorageReason(.deviceCount, ["count": String(r.deviceCount)])],
                measurement: m, reportedBytes: r.reportedBytes, lastObservedAt: input.now, protection: r.protection,
                recreationCosts: [.redownload],
                dependencies: []))
        }

        items.sort { $0.id < $1.id }
        let devices = deviceViews(input, measurements: deviceMeasurements, runtimeVersion: runtimeVersion)
        let scans = input.scans.map {
            ScanSummary(rootID: $0.rootID, durationSeconds: $0.durationSeconds, entries: $0.total.stats.entries,
                        stopReason: $0.stopReason, incompleteReasons: $0.incompleteReasons, rootError: $0.rootError,
                        peakOpenDirectories: $0.peakOpenDirectories, hardLinkIdentitiesRetained: $0.hardLinkIdentitiesRetained)
        }.sorted { $0.rootID < $1.rootID }
        var notes: [StorageReason] = [
            StorageReason(.decimalUnitsInHumanOutput), StorageReason(.allocatedIsNotReclaimable),
            StorageReason(.runtimeReportedOnce), StorageReason(.noFileModified),
        ]
        if input.scans.isEmpty { notes.append(StorageReason(.lightweightNotMeasured)) }
        let level: ObservationLevel = input.scans.isEmpty ? ScanPolicy.level(for: input.pressure).capped(at: .lightweight) : .detailed
        var inventory = StorageInventory(
            snapshotID: "", collectedAt: input.now, pressure: input.pressure.label, level: level, volume: input.volume,
            roots: input.roots.sorted { $0.rootID < $1.rootID }, items: items, devices: devices, runtimes: runtimeModel,
            derivedData: input.derivedDataAttribution, scans: scans, categories: categorySummaries(items),
            activity: input.activity, issues: input.issues, notes: notes)
        inventory.snapshotID = snapshotID(inventory)
        return inventory
    }

    static func reportedSize(_ d: SimulatorDevice) -> Measured<UInt64> {
        if let b = d.reportedDataSizeBytes, b >= 0 {
            return .valid(UInt64(b), unit: "bytes", source: "simctl list (dataPathSize)", confidence: .medium,
                          detail: "reported by simctl; logical size, not allocated or reclaimable")
        }
        return .missing(unit: "bytes", source: "simctl list (dataPathSize)", validity: .unavailable)
    }

    static func deviceItem(_ d: SimulatorDevice, measurement: StorageMeasurement, reported: Measured<UInt64>,
                           runtimeVersion: String?, lastModified: Date?, now: MeasurementTimestamp) -> StorageItem {
        StorageItem(id: "devices:" + d.udid, category: .simulatorDeviceData, label: d.name,
                    location: StorageRoot.simulatorDevices.displayLocation + "/" + d.udid, ownership: .user,
                    attribution: .confirmed,
                    attributionNotes: [StorageReason(.unmanagedNoOwnershipJournal),
                                       StorageReason(.deviceState, ["state": d.state.rawValue]),
                                       StorageReason(.deviceAvailability, ["availability": d.availability.statusString])],
                    measurement: measurement, reportedBytes: reported, lastObservedAt: now, lastModified: lastModified,
                    protection: ProtectionRules.forDevice(d), recreationCosts: [.userDataLoss, .recreateDevice],
                    dependencies: [StorageDependency(kind: .runtime, identifier: d.runtimeIdentifier)])
    }

    static func orphanItem(_ name: String, location: String, measurement: StorageMeasurement, lastModified: Date?,
                           now: MeasurementTimestamp, uuidLike: Bool) -> StorageItem {
        StorageItem(id: "devices:" + name, category: uuidLike ? .simulatorDeviceData : .unknownDeveloperStorage,
                    label: uuidLike ? "unlisted device directory" : "unknown entry", location: location,
                    ownership: .unknown, attribution: .unknown,
                    attributionNotes: [StorageReason(.notListedBySimctl)], measurement: measurement,
                    lastObservedAt: now, lastModified: lastModified, protection: ProtectionRules.unmatchedDevice,
                    recreationCosts: [.unknown])
    }

    static func deviceViews(_ input: InventoryInputs, measurements: [String: StorageMeasurement],
                            runtimeVersion: [String: String?]) -> [DeviceStorage] {
        let present = input.deviceDirectories.map { Set($0.map { $0.uppercased() }) }
        return (input.simulators?.devices ?? []).map { d in
            DeviceStorage(
                udid: d.udid, name: d.name, deviceTypeIdentifier: d.deviceTypeIdentifier,
                runtimeIdentifier: d.runtimeIdentifier, runtimeVersion: runtimeVersion[d.runtimeIdentifier] ?? nil,
                state: d.state.rawValue, availability: d.availability.statusString,
                location: StorageRoot.simulatorDevices.displayLocation + "/" + d.udid,
                directoryPresent: present.map { $0.contains(d.udid.uppercased()) }, management: "unmanaged",
                reportedBytes: reportedSize(d),
                measurement: measurements[d.udid] ?? .notMeasured("not scanned"),
                protection: ProtectionRules.forDevice(d),
                notes: [StorageReason(.runtimeReportedOnce)])
        }.sorted { ($0.runtimeIdentifier, $0.name, $0.udid) < ($1.runtimeIdentifier, $1.name, $1.udid) }
    }

    static func categorySummaries(_ items: [StorageItem]) -> [CategorySummary] {
        Dictionary(grouping: items, by: \.category).map { category, group in
            let allocated = group.compactMap(\.measurement.allocatedBytes.value)
            let allMeasured = allocated.count == group.count
            let reported = group.compactMap { $0.reportedBytes?.value }
            let hasReported = group.contains { $0.reportedBytes != nil }
            return CategorySummary(
                category: category, label: category.label, itemCount: group.count,
                allocatedBytes: allMeasured
                    ? .valid(saturatingSum(allocated), unit: "bytes", source: "sum of item allocated sizes", derivation: .derived,
                             confidence: .medium, detail: "APFS clones shared between items may be counted more than once")
                    : .missing(unit: "bytes", source: "sum of item allocated sizes", validity: .unavailable,
                               detail: "\(group.count - allocated.count) of \(group.count) items not measured completely"),
                reportedBytes: hasReported && reported.count == group.filter({ $0.reportedBytes != nil }).count
                    ? .valid(saturatingSum(reported), unit: "bytes", source: "sum of reported sizes", derivation: .derived,
                             confidence: .medium)
                    : .missing(unit: "bytes", source: "sum of reported sizes", validity: hasReported ? .unavailable : .unsupported),
                protectedCount: group.filter { $0.protection.status == .protected }.count,
                reviewCount: group.filter { $0.protection.status == .requiresReview }.count)
        }.sorted { $0.category < $1.category }
    }

    public static func saturatingSum(_ values: [UInt64]) -> UInt64 {
        values.reduce(UInt64(0)) { acc, v in
            let (r, o) = acc.addingReportingOverflow(v)
            return o ? UInt64.max : r
        }
    }

    static func snapshotID(_ inv: StorageInventory) -> String {
        var text = "\(inv.collectedAt.wallClock.timeIntervalSince1970)|\(inv.pressure)|\(inv.level.rawValue)"
        for i in inv.items {
            text += "|\(i.id)=\(i.measurement.allocatedBytes.value.map(String.init) ?? "?")/\(i.reportedBytes?.value.map(String.init) ?? "-")/\(i.protection.status.rawValue)"
        }
        return "inv-" + StableHash.fnv1a64(text)
    }
}

extension ObservationLevel {
    func capped(at cap: ObservationLevel) -> ObservationLevel {
        func rank(_ l: ObservationLevel) -> Int { l == .detailed ? 2 : l == .lightweight ? 1 : 0 }
        return rank(self) > rank(cap) ? cap : self
    }
}
