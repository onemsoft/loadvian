import Foundation

/// Why a low-level probe failed.
public struct ProbeFailure: Error, Sendable, Hashable {
    public var validity: MeasurementValidity
    public var detail: String

    public init(validity: MeasurementValidity, detail: String) {
        self.validity = validity
        self.detail = detail
    }

    public static func errno(_ code: Int32, _ what: String) -> ProbeFailure {
        let validity: MeasurementValidity
        switch code {
        case EPERM, EACCES: validity = .permissionDenied
        case ENOENT, ENOTSUP, EOPNOTSUPP: validity = .unsupported
        default: validity = .unavailable
        }
        return ProbeFailure(validity: validity, detail: "\(what): errno=\(code)")
    }
}
