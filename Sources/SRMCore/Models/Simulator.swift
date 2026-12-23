import Foundation

/// Device state as reported by `simctl`. Unknown states are preserved verbatim.
public enum DeviceState: Sendable, Hashable, Codable, Comparable {
    case shutdown
    case booted
    case booting
    case shuttingDown
    case creating
    case unrecognized(String)

    public var rawValue: String {
        switch self {
        case .shutdown: "Shutdown"
        case .booted: "Booted"
        case .booting: "Booting"
        case .shuttingDown: "Shutting Down"
        case .creating: "Creating"
        case .unrecognized(let raw): raw
        }
    }

    public init(rawValue: String) {
        switch rawValue {
        case "Shutdown": self = .shutdown
        case "Booted": self = .booted
        case "Booting": self = .booting
        case "Shutting Down": self = .shuttingDown
        case "Creating": self = .creating
        default: self = .unrecognized(rawValue)
        }
    }

    public var isRecognized: Bool {
        if case .unrecognized = self { return false }
        return true
    }

    public init(from decoder: any Decoder) throws {
        self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }

    public static func < (lhs: DeviceState, rhs: DeviceState) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// Availability as reported by `simctl` (`isAvailable` + `availabilityError`).
/// This is NOT lease availability; leases are a separate future concept (D-015).
public enum AvailabilityState: Sendable, Hashable, Codable {
    case available
    case unavailable(reason: String?)
    /// `isAvailable` was missing from the source.
    case unknown

    private enum CodingKeys: String, CodingKey { case status, reason }

    public var statusString: String {
        switch self {
        case .available: "available"
        case .unavailable: "unavailable"
        case .unknown: "unknown"
        }
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let status = try c.decode(String.self, forKey: .status)
        switch status {
        case "available": self = .available
        case "unavailable": self = .unavailable(reason: try c.decodeIfPresent(String.self, forKey: .reason))
        default: self = .unknown
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(statusString, forKey: .status)
        if case .unavailable(let reason) = self { try c.encodeIfPresent(reason, forKey: .reason) }
    }
}

public struct SimulatorRuntime: Sendable, Hashable, Codable {
    /// For example `com.apple.CoreSimulator.SimRuntime.iOS-26-5`.
    public var identifier: String
    public var name: String?
    public var platform: String?
    public var version: String?
    public var buildVersion: String?
    public var availability: AvailabilityState
    public var isInternal: Bool?

    public init(identifier: String, name: String?, platform: String?, version: String?,
                buildVersion: String?, availability: AvailabilityState, isInternal: Bool?) {
        self.identifier = identifier
        self.name = name
        self.platform = platform
        self.version = version
        self.buildVersion = buildVersion
        self.availability = availability
        self.isInternal = isInternal
    }
}

public struct SimulatorDeviceType: Sendable, Hashable, Codable {
    public var identifier: String
    public var name: String?
    public var productFamily: String?
    public var minRuntimeVersion: String?
    public var maxRuntimeVersion: String?

    public init(identifier: String, name: String?, productFamily: String?,
                minRuntimeVersion: String?, maxRuntimeVersion: String?) {
        self.identifier = identifier
        self.name = name
        self.productFamily = productFamily
        self.minRuntimeVersion = minRuntimeVersion
        self.maxRuntimeVersion = maxRuntimeVersion
    }
}

public struct SimulatorDevice: Sendable, Hashable, Codable {
    /// Canonical upper-case UDID.
    public var udid: String
    public var name: String
    public var state: DeviceState
    public var availability: AvailabilityState
    /// Key of the `devices` map this device was listed under.
    public var runtimeIdentifier: String
    public var deviceTypeIdentifier: String?
    /// `lastUsedAt` (or legacy `lastBootedAt`) as reported (kept as a string: format is not guaranteed).
    public var lastUsedAt: String?
    /// `dataPathSize` as reported by simctl (logical bytes; not allocated size, see storage-safety.md).
    public var reportedDataSizeBytes: Int64?

    public init(udid: String, name: String, state: DeviceState, availability: AvailabilityState,
                runtimeIdentifier: String, deviceTypeIdentifier: String?, lastUsedAt: String?,
                reportedDataSizeBytes: Int64?) {
        self.udid = udid
        self.name = name
        self.state = state
        self.availability = availability
        self.runtimeIdentifier = runtimeIdentifier
        self.deviceTypeIdentifier = deviceTypeIdentifier
        self.lastUsedAt = lastUsedAt
        self.reportedDataSizeBytes = reportedDataSizeBytes
    }
}

/// A non-fatal problem found while building an inventory.
public struct InventoryIssue: Sendable, Hashable, Codable {
    public var code: DiagnosticCode
    public var message: String
    /// Identifier the issue refers to, when safe to show (UDID or runtime identifier).
    public var subject: String?

    public init(code: DiagnosticCode, message: String, subject: String? = nil) {
        self.code = code
        self.message = message
        self.subject = subject
    }
}

/// Point-in-time simulator inventory. Ordering of every array is deterministic.
public struct SimulatorInventory: Sendable, Hashable, Codable {
    public var runtimes: [SimulatorRuntime]
    public var deviceTypes: [SimulatorDeviceType]
    public var devices: [SimulatorDevice]
    public var issues: [InventoryIssue]
    /// True when one or more sections or entries could not be read.
    public var isPartial: Bool
    public var source: String
    public var collectedAt: MeasurementTimestamp

    public init(runtimes: [SimulatorRuntime], deviceTypes: [SimulatorDeviceType], devices: [SimulatorDevice],
                issues: [InventoryIssue], isPartial: Bool, source: String, collectedAt: MeasurementTimestamp) {
        self.runtimes = runtimes
        self.deviceTypes = deviceTypes
        self.devices = devices
        self.issues = issues
        self.isPartial = isPartial
        self.source = source
        self.collectedAt = collectedAt
    }

    public func devices(in state: DeviceState) -> [SimulatorDevice] { devices.filter { $0.state == state } }
}

/// One start of a simulator: its `launchd_sim` process. A restart of the simulator or of the Mac gives another one.
public struct SimulatorBootSession: Sendable, Hashable, Codable {
    public var processID: Int32
    public var startMicroseconds: Int64

    public init(processID: Int32, startMicroseconds: Int64) {
        self.processID = processID
        self.startMicroseconds = startMicroseconds
    }
}
