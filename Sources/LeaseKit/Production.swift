import Foundation

/// M4-B: what an explicit production activation enables in the default namespace. Observation is
/// always available and needs no activation; every scope below is off until the user enables it
/// through the trusted approval surface (`docs/production-activation.md`).
public enum ProductionScope: String, Codable, Sendable, CaseIterable, Hashable, Comparable {
    /// Lease, reconcile, boot and shut down explicitly enrolled (`user_enrolled`) devices.
    case simulators
    /// Admit, start and account real workloads (the controlled `xcodebuild` adapter).
    case workloads

    public static func < (a: ProductionScope, b: ProductionScope) -> Bool { a.rawValue < b.rawValue }
}

/// Persisted activation state of a default-namespace authority (schema v3). A test namespace is
/// always "active" for its synthetic fixtures and never reads this record.
public struct ProductionActivation: Codable, Sendable, Hashable {
    public var enabled: Bool
    public var scopes: [ProductionScope]
    public var changedAt: Date?
    /// The approval that changed it last (audit reference); nil when never changed.
    public var approvalId: String?

    public init(enabled: Bool, scopes: [ProductionScope], changedAt: Date? = nil, approvalId: String? = nil) {
        self.enabled = enabled
        self.scopes = scopes.sorted()
        self.changedAt = changedAt
        self.approvalId = approvalId
    }

    public static let disabled = ProductionActivation(enabled: false, scopes: [])

    public func allows(_ scope: ProductionScope) -> Bool { enabled && scopes.contains(scope) }
}
