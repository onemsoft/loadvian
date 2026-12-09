import Foundation
import SRMCore

/// Tolerant parser for `xcrun simctl list -j`.
///
/// - unknown keys are ignored; unknown states are preserved as `.unrecognized`
/// - an entry that cannot be read is skipped and reported as an issue (partial inventory)
/// - duplicates (same UDID listed twice) keep the first occurrence in deterministic order
/// - malformed or empty JSON is an error
public struct SimctlParser: Sendable {
    public init() {}

    public func parse(_ data: Data, collectedAt: MeasurementTimestamp,
                      source: String = "xcrun simctl list -j") throws(DiagnosticError) -> SimulatorInventory {
        guard !data.allSatisfy({ $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }) else {
            throw DiagnosticError(code: .emptyOutput, message: "simctl returned no output")
        }
        let root: [String: Any]
        do {
            guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw DiagnosticError(code: .invalidOutput, message: "simctl JSON root is not an object")
            }
            root = obj
        } catch let e as DiagnosticError {
            throw e
        } catch {
            throw DiagnosticError(code: .invalidOutput, message: "simctl output is not valid JSON")
        }

        var issues: [InventoryIssue] = []
        var partial = false

        // Runtimes
        var runtimes: [SimulatorRuntime] = []
        if let raw = root["runtimes"] {
            if let list = raw as? [Any] {
                for (i, item) in list.enumerated() {
                    guard let dict = item as? [String: Any], let id = dict["identifier"] as? String, !id.isEmpty else {
                        issues.append(InventoryIssue(code: .partialData, message: "runtime entry \(i) has no identifier"))
                        partial = true
                        continue
                    }
                    runtimes.append(SimulatorRuntime(
                        identifier: id,
                        name: dict["name"] as? String,
                        platform: dict["platform"] as? String,
                        version: dict["version"] as? String,
                        buildVersion: dict["buildversion"] as? String,
                        availability: Self.availability(dict),
                        isInternal: dict["isInternal"] as? Bool
                    ))
                }
            } else {
                issues.append(InventoryIssue(code: .partialData, message: "runtimes section has an unexpected type"))
                partial = true
            }
        } else {
            issues.append(InventoryIssue(code: .partialData, message: "runtimes section missing"))
            partial = true
        }

        // Device types
        var deviceTypes: [SimulatorDeviceType] = []
        if let raw = root["devicetypes"] {
            if let list = raw as? [Any] {
                for (i, item) in list.enumerated() {
                    guard let dict = item as? [String: Any], let id = dict["identifier"] as? String, !id.isEmpty else {
                        issues.append(InventoryIssue(code: .partialData, message: "device type entry \(i) has no identifier"))
                        partial = true
                        continue
                    }
                    deviceTypes.append(SimulatorDeviceType(
                        identifier: id,
                        name: dict["name"] as? String,
                        productFamily: dict["productFamily"] as? String,
                        minRuntimeVersion: dict["minRuntimeVersionString"] as? String,
                        maxRuntimeVersion: dict["maxRuntimeVersionString"] as? String
                    ))
                }
            } else {
                issues.append(InventoryIssue(code: .partialData, message: "devicetypes section has an unexpected type"))
                partial = true
            }
        } else {
            issues.append(InventoryIssue(code: .partialData, message: "devicetypes section missing"))
            partial = true
        }

        // Devices: { runtimeIdentifier: [device] }
        var devices: [SimulatorDevice] = []
        if let raw = root["devices"] {
            if let map = raw as? [String: Any] {
                for runtimeID in map.keys.sorted() {
                    guard let list = map[runtimeID] as? [Any] else {
                        issues.append(InventoryIssue(code: .partialData, message: "device list for runtime has an unexpected type", subject: runtimeID))
                        partial = true
                        continue
                    }
                    for item in list {
                        guard let dict = item as? [String: Any] else {
                            issues.append(InventoryIssue(code: .partialData, message: "device entry is not an object", subject: runtimeID))
                            partial = true
                            continue
                        }
                        guard let rawUDID = dict["udid"] as? String else {
                            issues.append(InventoryIssue(code: .partialData, message: "device entry has no udid", subject: runtimeID))
                            partial = true
                            continue
                        }
                        guard let udid = SimulatorUDID.canonical(rawUDID) else {
                            issues.append(InventoryIssue(code: .invalidIdentifier, message: "device entry has an invalid udid", subject: runtimeID))
                            partial = true
                            continue
                        }
                        guard let stateRaw = dict["state"] as? String else {
                            issues.append(InventoryIssue(code: .partialData, message: "device entry has no state", subject: udid))
                            partial = true
                            continue
                        }
                        devices.append(SimulatorDevice(
                            udid: udid,
                            name: (dict["name"] as? String) ?? "",
                            state: DeviceState(rawValue: stateRaw),
                            availability: Self.availability(dict),
                            runtimeIdentifier: runtimeID,
                            deviceTypeIdentifier: dict["deviceTypeIdentifier"] as? String,
                            lastUsedAt: (dict["lastUsedAt"] as? String) ?? (dict["lastBootedAt"] as? String),
                            reportedDataSizeBytes: (dict["dataPathSize"] as? NSNumber)?.int64Value
                        ))
                    }
                }
            } else {
                issues.append(InventoryIssue(code: .partialData, message: "devices section has an unexpected type"))
                partial = true
            }
        } else {
            issues.append(InventoryIssue(code: .partialData, message: "devices section missing"))
            partial = true
        }

        // Unrecognized device states are preserved but surfaced.
        for d in devices where !d.state.isRecognized {
            issues.append(InventoryIssue(code: .unrecognized("unrecognized_state"),
                                         message: "device state '\(d.state.rawValue)' is not recognized", subject: d.udid))
        }

        // Deterministic ordering, then de-duplication.
        runtimes.sort { Self.runtimeOrder($0, $1) }
        runtimes = Self.dedupe(runtimes, key: \.identifier, issues: &issues)
        deviceTypes.sort { $0.identifier < $1.identifier }
        deviceTypes = Self.dedupe(deviceTypes, key: \.identifier, issues: &issues)
        devices.sort { lhs, rhs in
            (lhs.runtimeIdentifier, lhs.name, lhs.udid) < (rhs.runtimeIdentifier, rhs.name, rhs.udid)
        }
        devices = Self.dedupe(devices, key: \.udid, issues: &issues)
        issues.sort { ($0.code.rawValue, $0.subject ?? "", $0.message) < ($1.code.rawValue, $1.subject ?? "", $1.message) }

        return SimulatorInventory(runtimes: runtimes, deviceTypes: deviceTypes, devices: devices,
                                  issues: issues, isPartial: partial, source: source, collectedAt: collectedAt)
    }

    static func availability(_ dict: [String: Any]) -> AvailabilityState {
        guard let isAvailable = dict["isAvailable"] as? Bool else { return .unknown }
        return isAvailable ? .available : .unavailable(reason: dict["availabilityError"] as? String)
    }

    static func runtimeOrder(_ a: SimulatorRuntime, _ b: SimulatorRuntime) -> Bool {
        let pa = a.platform ?? "", pb = b.platform ?? ""
        if pa != pb { return pa < pb }
        let va = versionComponents(a.version), vb = versionComponents(b.version)
        if va != vb { return va.lexicographicallyPrecedes(vb) }
        return a.identifier < b.identifier
    }

    static func versionComponents(_ v: String?) -> [Int] {
        (v ?? "").split(separator: ".").map { Int($0) ?? 0 }
    }

    static func dedupe<T>(_ items: [T], key: KeyPath<T, String>, issues: inout [InventoryIssue]) -> [T] {
        var seen = Set<String>()
        var out: [T] = []
        for item in items {
            let k = item[keyPath: key]
            if seen.insert(k).inserted {
                out.append(item)
            } else {
                issues.append(InventoryIssue(code: .duplicateIdentifier, message: "duplicate entry ignored", subject: k))
            }
        }
        return out
    }
}
