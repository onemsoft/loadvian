import Foundation

/// Stable, machine-readable error codes. Raw values are part of the JSON contract.
public enum DiagnosticCode: Sendable, Hashable, Codable {
    case xcodeNotFound
    case developerDirectoryInvalid
    case commandLineToolsOnly
    case simulatorServiceUnavailable
    case commandSpawnFailed
    case commandTimedOut
    case commandCancelled
    case commandFailed
    case outputTruncated
    case invalidOutput
    case emptyOutput
    case partialData
    case duplicateIdentifier
    case invalidIdentifier
    case measurementUnavailable
    case permissionDenied
    case usage
    case internalError
    case providerUnavailable
    case providerIncompatible
    case operationDisabled
    /// Phase 03: refused because host conditions (memory pressure) are not safe for the requested work.
    case unsafeConditions
    case unrecognized(String)

    public var rawValue: String {
        switch self {
        case .xcodeNotFound: "xcode_not_found"
        case .developerDirectoryInvalid: "developer_directory_invalid"
        case .commandLineToolsOnly: "command_line_tools_only"
        case .simulatorServiceUnavailable: "simulator_service_unavailable"
        case .commandSpawnFailed: "command_spawn_failed"
        case .commandTimedOut: "command_timed_out"
        case .commandCancelled: "command_cancelled"
        case .commandFailed: "command_failed"
        case .outputTruncated: "output_truncated"
        case .invalidOutput: "invalid_output"
        case .emptyOutput: "empty_output"
        case .partialData: "partial_data"
        case .duplicateIdentifier: "duplicate_identifier"
        case .invalidIdentifier: "invalid_identifier"
        case .measurementUnavailable: "measurement_unavailable"
        case .permissionDenied: "permission_denied"
        case .usage: "usage"
        case .internalError: "internal_error"
        case .providerUnavailable: "provider_unavailable"
        case .providerIncompatible: "provider_incompatible"
        case .operationDisabled: "operation_disabled"
        case .unsafeConditions: "unsafe_conditions"
        case .unrecognized(let raw): raw
        }
    }

    public static let allKnown: [DiagnosticCode] = [
        .xcodeNotFound, .developerDirectoryInvalid, .commandLineToolsOnly, .simulatorServiceUnavailable,
        .commandSpawnFailed, .commandTimedOut, .commandCancelled, .commandFailed, .outputTruncated,
        .invalidOutput, .emptyOutput, .partialData, .duplicateIdentifier, .invalidIdentifier,
        .measurementUnavailable, .permissionDenied, .usage, .internalError,
        .providerUnavailable, .providerIncompatible, .operationDisabled, .unsafeConditions,
    ]

    public init(rawValue: String) {
        self = Self.allKnown.first(where: { $0.rawValue == rawValue }) ?? .unrecognized(rawValue)
    }

    public init(from decoder: any Decoder) throws {
        self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
}

/// A sanitized, serializable diagnostic. Never contains environment variables or credentials.
public struct DiagnosticError: Error, Sendable, Hashable, Codable {
    public var code: DiagnosticCode
    /// Human-readable, sanitized message.
    public var message: String
    /// Optional sanitized key/value context (for example `exit_status`, `timeout_ms`).
    public var context: [String: String]

    public init(code: DiagnosticCode, message: String, context: [String: String] = [:]) {
        self.code = code
        self.message = message
        self.context = context
    }
}

extension DiagnosticError: LocalizedError {
    public var errorDescription: String? { "\(code.rawValue): \(message)" }
}
