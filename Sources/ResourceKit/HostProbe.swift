import Foundation
import SRMCore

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

/// Raw access to host facts. The Darwin implementation uses sysctl, Mach host statistics and
/// URL resource values only: no subprocesses, no recursive scans, no polling.
public protocol HostProbe: Sendable {
    func sysctlInteger(_ name: String) -> Result<Int64, ProbeFailure>
    func sysctlString(_ name: String) -> Result<String, ProbeFailure>
    func swapUsage() -> Result<SwapUsage, ProbeFailure>
    func vmCounters() -> Result<VMCounters, ProbeFailure>
    func volumeCapacity(path: String) -> Result<(total: Int64?, available: Int64?, important: Int64?), ProbeFailure>
}
