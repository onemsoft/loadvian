import Foundation

/// Why a measurement does or does not carry a value. Unknown is never reported as zero.
public enum MeasurementValidity: Sendable, Hashable, Codable {
    case valid
    /// The source exists but returned nothing usable.
    case unavailable
    /// The OS refused access (for example EPERM/EACCES).
    case permissionDenied
    /// Not supported on this host/OS.
    case unsupported
    /// The source returned output that could not be parsed.
    case invalidOutput
    /// Not enough samples or too short an interval to derive the value (for example the first sample of a rate).
    case insufficientData
    /// The underlying counters are discontinuous (counter reset, reboot, sleep/wake): the value is not computed.
    case discontinuity
    /// The value is older than the freshness bound of its consumer.
    case stale
    /// Collection was deliberately skipped (overlap, backpressure, pressure-adaptive sampling).
    case skipped
    /// A validity reported by a newer version; preserved verbatim.
    case unrecognized(String)

    public var rawValue: String {
        switch self {
        case .valid: "valid"
        case .unavailable: "unavailable"
        case .permissionDenied: "permission_denied"
        case .unsupported: "unsupported"
        case .invalidOutput: "invalid_output"
        case .insufficientData: "insufficient_data"
        case .discontinuity: "discontinuity"
        case .stale: "stale"
        case .skipped: "skipped"
        case .unrecognized(let raw): raw
        }
    }

    public init(rawValue: String) {
        switch rawValue {
        case "valid": self = .valid
        case "unavailable": self = .unavailable
        case "permission_denied": self = .permissionDenied
        case "unsupported": self = .unsupported
        case "invalid_output": self = .invalidOutput
        case "insufficient_data": self = .insufficientData
        case "discontinuity": self = .discontinuity
        case "stale": self = .stale
        case "skipped": self = .skipped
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

/// How much a valid value can be trusted. `nil` on a `Measured` means "not assessed" (Phase 01 values).
public enum MeasurementConfidence: String, Sendable, Hashable, Codable {
    /// Direct read of a documented kernel/OS counter.
    case high
    /// Derived, aggregated or depends on an assumption documented next to the metric.
    case medium
    /// Heuristic or known to double count / undercount.
    case low
}

/// Whether a value was read directly from a source or computed from other values.
public enum ValueDerivation: String, Sendable, Hashable, Codable {
    case raw
    case derived
}

/// A single measured value with its unit, source and validity.
/// `value` is nil whenever `validity != .valid`.
public struct Measured<Value: Sendable & Hashable & Codable>: Sendable, Hashable, Codable {
    public var value: Value?
    public var unit: String
    public var source: String
    public var validity: MeasurementValidity
    public var derivation: ValueDerivation
    /// Sanitized detail when the value is missing (for example "errno=1"), or a caveat on a valid value.
    public var detail: String?
    /// Trust level of a valid value; nil when not assessed.
    public var confidence: MeasurementConfidence?

    public init(value: Value?, unit: String, source: String, validity: MeasurementValidity,
                derivation: ValueDerivation = .raw, detail: String? = nil,
                confidence: MeasurementConfidence? = nil) {
        self.value = validity == .valid ? value : nil
        self.unit = unit
        self.source = source
        self.validity = value == nil && validity == .valid ? .unavailable : validity
        self.derivation = derivation
        self.detail = detail
        self.confidence = self.validity == .valid ? confidence : nil
    }

    public static func valid(_ value: Value, unit: String, source: String,
                             derivation: ValueDerivation = .raw,
                             confidence: MeasurementConfidence? = nil, detail: String? = nil) -> Measured {
        Measured(value: value, unit: unit, source: source, validity: .valid, derivation: derivation,
                 detail: detail, confidence: confidence)
    }

    public var isValid: Bool { validity == .valid && value != nil }

    public static func missing(unit: String, source: String, validity: MeasurementValidity,
                               detail: String? = nil) -> Measured {
        Measured(value: nil, unit: unit, source: source, validity: validity, detail: detail)
    }
}

/// Confidence of attributing a resource to an owner (process group, simulator, ...).
public enum AttributionConfidence: Sendable, Hashable, Codable {
    case matchedHigh
    case matchedPartial
    case notFound
    case ambiguous
    case error
    case unrecognized(String)

    public var rawValue: String {
        switch self {
        case .matchedHigh: "matched/high"
        case .matchedPartial: "matched/partial"
        case .notFound: "not_found"
        case .ambiguous: "ambiguous"
        case .error: "error"
        case .unrecognized(let raw): raw
        }
    }

    public init(rawValue: String) {
        switch rawValue {
        case "matched/high": self = .matchedHigh
        case "matched/partial": self = .matchedPartial
        case "not_found": self = .notFound
        case "ambiguous": self = .ambiguous
        case "error": self = .error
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
