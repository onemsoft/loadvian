import Foundation
import SRMCore

/// Operations an optimization provider may offer. Raw values are part of the JSON contract.
public enum ProviderOperation: String, Sendable, Hashable, Codable, CaseIterable {
    case version
    case listProfiles = "list_profiles"
    case listFeatures = "list_features"
    case deviceStatus = "device_status"
    case deviceMeasure = "device_measure"
    case deviceVerify = "device_verify"
    case deviceFeatureCheck = "device_feature_check"
    case optimize
    case restore
    case watch
    case diskClean = "disk_clean"
    case clone

    /// Whether the operation changes simulator or host state.
    public var mutates: Bool {
        switch self {
        case .version, .listProfiles, .listFeatures, .deviceStatus, .deviceMeasure, .deviceVerify, .deviceFeatureCheck:
            false
        case .optimize, .restore, .watch, .diskClean, .clone:
            true
        }
    }
}

public struct OperationCapability: Sendable, Hashable, Codable {
    public var operation: ProviderOperation
    public var mutates: Bool
    public var enabled: Bool
    /// Why a disabled operation is disabled (stable code such as `mutation_disabled_phase_02`).
    public var disabledReason: String?

    public init(operation: ProviderOperation, enabled: Bool, disabledReason: String?) {
        self.operation = operation
        self.mutates = operation.mutates
        self.enabled = enabled
        self.disabledReason = enabled ? nil : disabledReason
    }
}

public enum ProviderAvailability: String, Sendable, Hashable, Codable {
    case available
    case notInstalled = "not_installed"
    /// Installed but the version is outside the tested range or unparseable.
    case incompatible
    case error
}

public enum VersionCompatibility: String, Sendable, Hashable, Codable {
    case tested
    case untestedNewer = "untested_newer"
    case untestedOlder = "untested_older"
    case unknown
}

/// Whether slimming survives a simulator reboot on a runtime (upstream gate, not proof).
public enum RuntimePersistence: String, Sendable, Hashable, Codable {
    case persistent
    case sessionOnly = "session_only"
    case unsupported
    case unknown
}

/// A requested optimization, represented as data only. Never executable in Phase 02.
public struct OptimizationPlan: Sendable, Hashable, Codable {
    public var providerID: String
    public var udid: String
    /// Categories the provider would disable.
    public var disableCategories: [String]
    /// Categories explicitly kept enabled.
    public var keepCategories: [String]
    public var persistence: RuntimePersistence
    /// Upstream per-category estimates. Not additive; vary by runtime and workload.
    public var upstreamEstimateNote: String
    /// The upstream command this plan corresponds to, for review only (never executed by loadvian).
    public var upstreamCommandPreview: [String]
    public var requiresAuthorization: Bool
    public var executable: Bool
    public var warnings: [String]
}

/// Restoration back to a stock simulator, represented as data only.
public struct RestorationPlan: Sendable, Hashable, Codable {
    public var providerID: String
    public var udid: String
    public var upstreamCommandPreview: [String]
    public var requiresAuthorization: Bool
    public var executable: Bool
    public var warnings: [String]
}

/// An optional external optimization provider. Implementations are read-only in Phase 02:
/// mutating operations are reported as disabled and plans are never executed.
public protocol OptimizationProvider: Sendable {
    var providerID: String { get }
    var displayName: String { get }
    func status(includeCatalog: Bool) async -> ProviderStatus
    func optimizationPlan(udid: String, keepCategories: [String], runtimePlatform: String?,
                          runtimeVersion: String?, catalog: [ProviderCategory]) -> Result<OptimizationPlan, DiagnosticError>
    func restorationPlan(udid: String) -> Result<RestorationPlan, DiagnosticError>
}

public struct ProviderCategory: Sendable, Hashable, Codable {
    public var id: String
    public var name: String
    public var description: String
    public var downside: String
    public var approxMemoryMB: Int?
    public var labelCount: Int
}

public struct ProviderFeature: Sendable, Hashable, Codable {
    public var id: String
    public var name: String
    public var labels: [String]
}

public struct ProviderStatus: Sendable, Hashable, Codable {
    public var providerID: String
    public var displayName: String
    public var availability: ProviderAvailability
    /// Sanitized executable location (`~` for the home directory), nil when not found.
    public var executable: String?
    public var version: String?
    public var testedVersionRange: String
    public var compatibility: VersionCompatibility
    public var readOnly: Bool
    public var capabilities: [OperationCapability]
    public var categories: [ProviderCategory]?
    public var features: [ProviderFeature]?
    public var errors: [DiagnosticError]
    public var notes: [String]
}
