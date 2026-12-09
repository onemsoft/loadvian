import Foundation

/// CPU topology as reported by sysctl. Apple silicon exposes performance levels.
public struct CPUConfiguration: Sendable, Hashable, Codable {
    public var logicalCores: Measured<Int>
    public var physicalCores: Measured<Int>
    /// `hw.perflevel0.physicalcpu` (performance cores on Apple silicon).
    public var performanceCores: Measured<Int>
    /// `hw.perflevel1.physicalcpu` (efficiency cores on Apple silicon).
    public var efficiencyCores: Measured<Int>

    public init(logicalCores: Measured<Int>, physicalCores: Measured<Int>,
                performanceCores: Measured<Int>, efficiencyCores: Measured<Int>) {
        self.logicalCores = logicalCores
        self.physicalCores = physicalCores
        self.performanceCores = performanceCores
        self.efficiencyCores = efficiencyCores
    }
}

/// Static facts about the host. Contains no host name, user name or serial number.
public struct HostEnvironment: Sendable, Hashable, Codable {
    /// `hw.machine`, for example `arm64`.
    public var architecture: Measured<String>
    /// `hw.model`, for example `Mac16,1`.
    public var modelIdentifier: Measured<String>
    /// `kern.osproductversion`, for example `27.2.1`.
    public var osProductVersion: Measured<String>
    /// `kern.osversion` (build), for example `26B131`.
    public var osBuildVersion: Measured<String>
    /// `hw.memsize`.
    public var physicalMemoryBytes: Measured<UInt64>
    public var cpu: CPUConfiguration
    /// True when the current process runs under Rosetta translation.
    public var runningTranslated: Measured<Bool>
    public var collectedAt: MeasurementTimestamp

    public init(architecture: Measured<String>, modelIdentifier: Measured<String>,
                osProductVersion: Measured<String>, osBuildVersion: Measured<String>,
                physicalMemoryBytes: Measured<UInt64>, cpu: CPUConfiguration,
                runningTranslated: Measured<Bool>, collectedAt: MeasurementTimestamp) {
        self.architecture = architecture
        self.modelIdentifier = modelIdentifier
        self.osProductVersion = osProductVersion
        self.osBuildVersion = osBuildVersion
        self.physicalMemoryBytes = physicalMemoryBytes
        self.cpu = cpu
        self.runningTranslated = runningTranslated
        self.collectedAt = collectedAt
    }

    public var isAppleSilicon: Bool? {
        architecture.value.map { $0 == "arm64" || $0.hasPrefix("arm64") }
    }
}

/// Classification of the active developer directory.
public enum XcodeStatus: Sendable, Hashable, Codable {
    /// A full Xcode is selected and `xcodebuild -version` answered.
    case available
    /// Only Command Line Tools are selected: simctl is not available.
    case commandLineToolsOnly
    /// `xcode-select -p` failed or points to a missing directory.
    case developerDirectoryInvalid
    /// No developer directory could be determined.
    case notFound
    case unrecognized(String)

    public var rawValue: String {
        switch self {
        case .available: "available"
        case .commandLineToolsOnly: "command_line_tools_only"
        case .developerDirectoryInvalid: "developer_directory_invalid"
        case .notFound: "not_found"
        case .unrecognized(let raw): raw
        }
    }

    public init(rawValue: String) {
        switch rawValue {
        case "available": self = .available
        case "command_line_tools_only": self = .commandLineToolsOnly
        case "developer_directory_invalid": self = .developerDirectoryInvalid
        case "not_found": self = .notFound
        default: self = .unrecognized(rawValue)
        }
    }

    public init(from decoder: any Decoder) throws {
        self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
}

public struct XcodeEnvironment: Sendable, Hashable, Codable {
    public var status: XcodeStatus
    /// Sanitized developer directory (home replaced by `~`).
    public var developerDirectory: String?
    /// For example `27.2`.
    public var xcodeVersion: String?
    /// For example `27B52`.
    public var buildVersion: String?
    public var issues: [DiagnosticError]
    public var collectedAt: MeasurementTimestamp

    public init(status: XcodeStatus, developerDirectory: String?, xcodeVersion: String?,
                buildVersion: String?, issues: [DiagnosticError], collectedAt: MeasurementTimestamp) {
        self.status = status
        self.developerDirectory = developerDirectory
        self.xcodeVersion = xcodeVersion
        self.buildVersion = buildVersion
        self.issues = issues
        self.collectedAt = collectedAt
    }
}
