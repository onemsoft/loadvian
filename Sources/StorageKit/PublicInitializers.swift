import Foundation
import SRMCore

// Public factories (memberwise initializers stay internal) for value types that other modules assemble directly
// (M7-B synthetic demo inventory). Additive only; no behavior.

extension ScanSummary {
    public static func assemble(rootID: String, durationSeconds: Double, entries: Int, stopReason: ScanStopReason?,
                incompleteReasons: [String], rootError: String?, peakOpenDirectories: Int,
                hardLinkIdentitiesRetained: Int) -> ScanSummary {
        ScanSummary(rootID: rootID, durationSeconds: durationSeconds, entries: entries, stopReason: stopReason, incompleteReasons: incompleteReasons, rootError: rootError, peakOpenDirectories: peakOpenDirectories, hardLinkIdentitiesRetained: hardLinkIdentitiesRetained)
    }
}

extension RuntimeDependencyModel {
    public static func assemble(runtimes: [RuntimeStorage], unknownRuntimeReferences: [String], unmatchedImages: [RuntimeImage]) -> RuntimeDependencyModel {
        RuntimeDependencyModel(runtimes: runtimes, unknownRuntimeReferences: unknownRuntimeReferences, unmatchedImages: unmatchedImages)
    }
}

extension DeviceStorage {
    public static func assemble(udid: String, name: String, deviceTypeIdentifier: String?, runtimeIdentifier: String,
                runtimeVersion: String?, state: String, availability: String, location: String, directoryPresent: Bool?,
                management: String, reportedBytes: Measured<UInt64>, measurement: StorageMeasurement,
                protection: Protection, notes: [StorageReason]) -> DeviceStorage {
        DeviceStorage(udid: udid, name: name, deviceTypeIdentifier: deviceTypeIdentifier, runtimeIdentifier: runtimeIdentifier, runtimeVersion: runtimeVersion, state: state, availability: availability, location: location, directoryPresent: directoryPresent, management: management, reportedBytes: reportedBytes, measurement: measurement, protection: protection, notes: notes)
    }
}

extension StorageInventory {
    public static func assemble(snapshotID: String, collectedAt: MeasurementTimestamp, pressure: String, level: ObservationLevel,
                volume: StorageVolume?, roots: [RootObservation], items: [StorageItem], devices: [DeviceStorage],
                runtimes: RuntimeDependencyModel, derivedData: [DerivedDataAttribution], scans: [ScanSummary],
                categories: [CategorySummary], activity: ActivityObservation, issues: [DiagnosticError],
                notes: [StorageReason]) -> StorageInventory {
        StorageInventory(snapshotID: snapshotID, collectedAt: collectedAt, pressure: pressure, level: level, volume: volume, roots: roots, items: items, devices: devices, runtimes: runtimes, derivedData: derivedData, scans: scans, categories: categories, activity: activity, issues: issues, notes: notes)
    }
}

