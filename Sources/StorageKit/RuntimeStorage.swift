import Foundation
import SRMCore

/// One runtime disk image as reported by `simctl runtime list -j`. Paths are not retained.
public struct RuntimeImage: Sendable, Hashable, Codable {
    /// Image identifier reported by simctl.
    public var imageID: String
    public var runtimeIdentifier: String?
    public var version: String?
    public var build: String?
    public var platformIdentifier: String?
    public var state: String?
    public var kind: String?
    /// `sizeBytes` as reported by simctl (image size; not verified by a scan, not reclaimable space).
    public var reportedBytes: Measured<UInt64>
    public var deletable: Bool?
    public var mounted: Bool
    public var lastUsedAt: String?

    public init(imageID: String, runtimeIdentifier: String?, version: String?, build: String?,
                platformIdentifier: String?, state: String?, kind: String?, reportedBytes: Measured<UInt64>,
                deletable: Bool?, mounted: Bool, lastUsedAt: String?) {
        self.imageID = imageID
        self.runtimeIdentifier = runtimeIdentifier
        self.version = version
        self.build = build
        self.platformIdentifier = platformIdentifier
        self.state = state
        self.kind = kind
        self.reportedBytes = reportedBytes
        self.deletable = deletable
        self.mounted = mounted
        self.lastUsedAt = lastUsedAt
    }
}

public enum RuntimeImageParser {
    static let source = "simctl runtime list -j (sizeBytes)"

    /// Parses `simctl runtime list -j`: a dictionary keyed by image identifier (an array is also accepted).
    /// Unknown keys are ignored; malformed entries are skipped and counted.
    public static func parse(_ data: Data) -> (images: [RuntimeImage], skipped: Int)? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) else { return nil }
        var entries: [(String?, [String: Any])] = []
        if let dict = obj as? [String: Any] {
            for (k, v) in dict { if let e = v as? [String: Any] { entries.append((k, e)) } else { entries.append((k, [:])) } }
        } else if let array = obj as? [Any] {
            for v in array { entries.append((nil, v as? [String: Any] ?? [:])) }
        } else {
            return nil
        }
        var images: [RuntimeImage] = []
        var skipped = 0
        for (key, e) in entries {
            guard let id = (e["identifier"] as? String) ?? key, !id.isEmpty, !e.isEmpty else {
                skipped += 1
                continue
            }
            let size: Measured<UInt64>
            if let n = e["sizeBytes"] as? NSNumber, n.int64Value >= 0 {
                size = .valid(n.uint64Value, unit: "bytes", source: source, confidence: .medium,
                              detail: "reported by simctl; image size, not reclaimable space")
            } else {
                size = .missing(unit: "bytes", source: source, validity: .unavailable, detail: "sizeBytes missing")
            }
            images.append(RuntimeImage(
                imageID: id, runtimeIdentifier: e["runtimeIdentifier"] as? String, version: e["version"] as? String,
                build: e["build"] as? String, platformIdentifier: e["platformIdentifier"] as? String,
                state: e["state"] as? String, kind: e["kind"] as? String, reportedBytes: size,
                deletable: e["deletable"] as? Bool, mounted: (e["mountPath"] as? String).map { !$0.isEmpty } ?? false,
                lastUsedAt: e["lastUsedAt"] as? String))
        }
        images.sort { ($0.runtimeIdentifier ?? "", $0.imageID) < ($1.runtimeIdentifier ?? "", $1.imageID) }
        return (images, skipped)
    }
}

/// Dependency state of a runtime with respect to discovered simulator devices.
public enum RuntimeDependencyState: String, Sendable, Hashable, Codable {
    /// At least one booted (or booting) device uses it.
    case activelyReferenced = "actively_referenced"
    /// Referenced by at least one discovered device.
    case referenced
    /// Installed; no discovered device references it. NOT evidence that it is unused or safe to remove.
    case noDiscoveredReference = "no_discovered_reference"
    /// simctl reports it unavailable.
    case unavailable
    /// The inventory was partial or missing, so references cannot be established.
    case unknown
}

public struct RuntimeStorage: Sendable, Hashable, Codable {
    public var runtimeIdentifier: String
    public var name: String?
    public var version: String?
    public var build: String?
    public var availability: String
    public var dependency: RuntimeDependencyState
    public var deviceCount: Int
    public var bootedDeviceCount: Int
    public var unavailableDeviceCount: Int
    /// Images backing this runtime (normally one).
    public var images: [RuntimeImage]
    /// Sum of reported image sizes (medium confidence) or unavailable.
    public var reportedBytes: Measured<UInt64>
    public var protection: Protection
    public var notes: [StorageReasonCode]
}

public struct RuntimeDependencyModel: Sendable, Hashable, Codable {
    public var runtimes: [RuntimeStorage]
    /// Runtime identifiers referenced by devices but not installed/known.
    public var unknownRuntimeReferences: [String]
    /// Images whose runtime identifier matches no runtime from `simctl list`.
    public var unmatchedImages: [RuntimeImage]
}

/// Builds the read-only runtime ↔ device dependency model. Cleanup never includes a runtime; its removal has an approval of its
/// own (`CleanupReleaseGate.runtimeRemoval`).
public enum RuntimeDependencyResolver {
    public static func resolve(inventory: SimulatorInventory?, images: [RuntimeImage]?) -> RuntimeDependencyModel {
        let devices = inventory?.devices ?? []
        let inventoryKnown = inventory.map { !$0.isPartial } ?? false
        var ids = Set(inventory?.runtimes.map(\.identifier) ?? [])
        for i in images ?? [] { if let r = i.runtimeIdentifier { ids.insert(r) } }
        let runtimeByID = Dictionary((inventory?.runtimes ?? []).map { ($0.identifier, $0) }, uniquingKeysWith: { a, _ in a })
        let imagesByRuntime = Dictionary(grouping: (images ?? []).filter { $0.runtimeIdentifier != nil },
                                         by: { $0.runtimeIdentifier! })
        var result: [RuntimeStorage] = []
        for id in ids.sorted() {
            let rt = runtimeByID[id]
            let refs = devices.filter { $0.runtimeIdentifier == id }
            let booted = refs.filter { [.booted, .booting, .shuttingDown].contains($0.state) || !$0.state.isRecognized }.count
            let unavailableRefs = refs.filter { if case .unavailable = $0.availability { return true } else { return false } }.count
            let imgs = imagesByRuntime[id] ?? []
            var notes: [StorageReasonCode] = []
            let dependency: RuntimeDependencyState
            if case .unavailable = rt?.availability {
                dependency = .unavailable
            } else if booted > 0 {
                dependency = .activelyReferenced
            } else if !refs.isEmpty {
                dependency = .referenced
            } else if inventoryKnown {
                dependency = .noDiscoveredReference
                notes.append(.noDiscoveredDeviceReference)
            } else {
                dependency = .unknown
            }
            if rt == nil { notes.append(.listedOnlyByRuntimeList) }
            if imgs.isEmpty && images != nil { notes.append(.noRuntimeImageMatched) }
            let reported: Measured<UInt64>
            let sizes = imgs.compactMap(\.reportedBytes.value)
            if !imgs.isEmpty && sizes.count == imgs.count {
                let (sum, overflow) = sizes.reduce((UInt64(0), false)) { acc, v in
                    let (r, o) = acc.0.addingReportingOverflow(v)
                    return (o ? UInt64.max : r, acc.1 || o)
                }
                reported = overflow
                    ? .missing(unit: "bytes", source: RuntimeImageParser.source, validity: .invalidOutput, detail: "overflow")
                    : .valid(sum, unit: "bytes", source: RuntimeImageParser.source, derivation: imgs.count > 1 ? .derived : .raw,
                             confidence: .medium, detail: "reported image size; shared by all devices of this runtime")
            } else {
                reported = .missing(unit: "bytes", source: RuntimeImageParser.source,
                                    validity: images == nil ? .unavailable : .unsupported,
                                    detail: images == nil ? "runtime image list unavailable" : "no image size for this runtime")
            }
            var reasons: [ProtectionReason] = [.runtimeRemovalDisabled]
            if !refs.isEmpty { reasons.append(.sharedRuntime) }
            if booted > 0 { reasons.append(.activeSimulator) }
            let availability = rt?.availability.statusString ?? (imgs.first?.state ?? "unknown")
            result.append(RuntimeStorage(
                runtimeIdentifier: id, name: rt?.name, version: rt?.version ?? imgs.first?.version,
                build: rt?.buildVersion ?? imgs.first?.build, availability: availability, dependency: dependency,
                deviceCount: refs.count, bootedDeviceCount: booted, unavailableDeviceCount: unavailableRefs,
                images: imgs, reportedBytes: reported, protection: Protection(status: .protected, reasons: reasons),
                notes: notes))
        }
        let known = Set(inventory?.runtimes.map(\.identifier) ?? [])
        let unknownRefs = Set(devices.map(\.runtimeIdentifier)).subtracting(known).sorted()
        let unmatched = (images ?? []).filter { i in i.runtimeIdentifier.map { !known.contains($0) } ?? true }
        return RuntimeDependencyModel(runtimes: result, unknownRuntimeReferences: inventory == nil ? [] : unknownRefs,
                                      unmatchedImages: inventory == nil ? [] : unmatched)
    }
}
