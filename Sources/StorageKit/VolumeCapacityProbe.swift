import Foundation
import SRMCore

/// Capacity of the volume holding the developer directories (the APFS Data volume on macOS).
///
/// - `available`: `volumeAvailableCapacity`, free space the filesystem reports now.
/// - `availableForImportantUsage`: may include purgeable space macOS would free for an important write.
/// - `availableForOpportunisticUsage`: what macOS is willing to give to non-essential writes (usually less).
/// APFS volumes share one container; capacities of sibling volumes overlap and are never summed.
/// Hypothetical reclaimable cleanup space is never added to any of these values.
public struct StorageVolume: Sendable, Hashable, Codable {
    public var pathLabel: String
    public var volumeName: Measured<String>
    /// Short, non-reversible key of the volume UUID (identifies the volume without exposing the UUID).
    public var volumeKey: Measured<String>
    public var fileSystem: Measured<String>
    public var totalBytes: Measured<Int64>
    public var availableBytes: Measured<Int64>
    public var availableForImportantUsageBytes: Measured<Int64>
    public var availableForOpportunisticUsageBytes: Measured<Int64>
    public var collectedAt: MeasurementTimestamp
    public var notes: [StorageReasonCode]
}

public protocol VolumeCapacityProbe: Sendable {
    func volume(path: String, label: String, at: MeasurementTimestamp) -> StorageVolume
}

public struct DarwinVolumeCapacityProbe: VolumeCapacityProbe {
    public init() {}

    public func volume(path: String, label: String, at time: MeasurementTimestamp) -> StorageVolume {
        let source = "URLResourceValues(volume)"
        let keys: Set<URLResourceKey> = [
            .volumeNameKey, .volumeUUIDStringKey, .volumeLocalizedFormatDescriptionKey, .volumeTotalCapacityKey,
            .volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityForOpportunisticUsageKey,
        ]
        let values = try? URL(fileURLWithPath: path, isDirectory: true).resourceValues(forKeys: keys)
        func m<T>(_ v: T?, unit: String) -> Measured<T> where T: Sendable & Hashable & Codable {
            if let v { return .valid(v, unit: unit, source: source, confidence: .high) }
            return .missing(unit: unit, source: source, validity: values == nil ? .unavailable : .unsupported)
        }
        return StorageVolume(
            pathLabel: label,
            volumeName: m(values?.volumeName, unit: "text"),
            volumeKey: m(values?.volumeUUIDString.map { String(StableHash.fnv1a64($0).prefix(12)) }, unit: "text"),
            fileSystem: m(values?.volumeLocalizedFormatDescription, unit: "text"),
            totalBytes: m(values?.volumeTotalCapacity.map(Int64.init), unit: "bytes"),
            availableBytes: m(values?.volumeAvailableCapacity.map(Int64.init), unit: "bytes"),
            availableForImportantUsageBytes: m(values?.volumeAvailableCapacityForImportantUsage, unit: "bytes"),
            availableForOpportunisticUsageBytes: m(values?.volumeAvailableCapacityForOpportunisticUsage, unit: "bytes"),
            collectedAt: time,
            notes: [.apfsContainerSharedCapacity, .importantCapacityIncludesPurgeable, .estimatesNotAddedToCapacity])
    }
}
