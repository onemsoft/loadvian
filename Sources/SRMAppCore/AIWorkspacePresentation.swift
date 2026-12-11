import Foundation
import SRMCLI
import SRMCore
import StorageKit

// M8-E (D-189–D-196): UI-independent, unit-tested presentation logic of the AI Workspace. Views only render
// what these types decide; nothing here traverses, persists or deletes anything.

/// Lifecycle of the user-initiated AI scan (brief §9). Every terminal state is a valid outcome.
public enum AIScanPhase: String, Sendable, Hashable, CaseIterable {
    case idle
    case discovering
    case scanning
    case completed
    case partial
    case cancelled
    /// Another scan holds the shared admission (this process or another Loadvian process).
    case busy
    /// Memory pressure was not normal at admission: refused, never retried automatically.
    case pressureDenied = "pressure_denied"
    case permissionDenied = "permission_denied"
    case failed

    public var isRunning: Bool { self == .discovering || self == .scanning }

    /// Classifies a refusal or failure of `AIWorkspaceService.scan`.
    public static func refusal(_ e: DiagnosticError) -> AIScanPhase {
        switch e.code {
        case .unsafeConditions:
            switch e.context["reason"] {
            case ScanAdmission.Reason.busyInProcess.rawValue, ScanAdmission.Reason.busyOtherProcess.rawValue: return .busy
            case ScanAdmission.Reason.lockUnavailable.rawValue: return .failed
            default: return .pressureDenied
            }
        case .permissionDenied: return .permissionDenied
        case .commandCancelled: return .cancelled
        default: return .failed
        }
    }

    /// Terminal phase of a finished traversal: a cancellation or safety stop is reported, never hidden.
    public static func outcome(_ report: AIStorageReport) -> AIScanPhase {
        if report.scan.stopReason == .cancelled { return .cancelled }
        switch report.totals.measurement.completeness.status {
        case .complete: return .completed
        case .partial, .notScanned: return .partial
        }
    }
}

/// Monotonic scan generation: a result is applied only if no newer scan was started meanwhile (brief §19).
public struct AIScanGeneration: Sendable, Hashable {
    public private(set) var current = 0
    public init() {}
    public mutating func next() -> Int {
        current += 1
        return current
    }
    public func isCurrent(_ g: Int) -> Bool { g == current }
}

/// Where AI history comes from (M8-F.2A, D-204). The app never opens the production store itself.
public enum AIHistoryAvailability: Sendable, Hashable {
    /// Supported path: the running Loadvian service (protocol 6) owns history and the project registry.
    case service(socketPath: String)
    /// Development build with the explicit variable: isolated test-namespace store (D-193).
    case isolatedDevelopment(stateDirectory: String)
    /// Demo mode shows no real history.
    case demo

    public var isAvailable: Bool { if case .demo = self { false } else { true } }
    public var isDevelopment: Bool { if case .isolatedDevelopment = self { true } else { false } }

    /// The access for this availability; nil in demo mode.
    public var history: AIWorkspaceHistory? {
        switch self {
        case .service(let socket): AIWorkspaceHistory(socketPath: socket)
        case .isolatedDevelopment(let dir): AIWorkspaceHistory(stateDirectory: dir)
        case .demo: nil
        }
    }
}

/// Development-only gate for history persistence in the app (mirrors `CleanupFeatureGate`).
public enum AIHistoryFeatureGate {
    public static let environmentKey = "LOADVIAN_DEV_AI_HISTORY"

    public static var compiledIn: Bool {
        #if DEBUG
        true
        #else
        false
        #endif
    }

    /// `<per-user temp>/loadvian-ai-dev-state`, a single level directly under the per-user temp
    /// directory so `SecureDirectory.ensure(create: true)` can create it (it creates one level only); outside
    /// every production location. `AIHistorySession`
    /// validates it again with `NamespaceIsolation` before opening.
    public static func isolatedStateDirectory() -> String {
        var tmp = NSTemporaryDirectory()
        while tmp.hasSuffix("/") { tmp.removeLast() }
        return tmp + "/loadvian-ai-dev-state"
    }

    public static func availability(environment: [String: String] = ProcessInfo.processInfo.environment, demo: Bool,
                                    socketPath: String, compiledIn: Bool = AIHistoryFeatureGate.compiledIn) -> AIHistoryAvailability {
        if demo { return .demo }
        guard compiledIn, environment[environmentKey] == "1" else { return .service(socketPath: socketPath) }
        return .isolatedDevelopment(stateDirectory: isolatedStateDirectory())
    }
}

/// A byte value with its truth status: unavailable stays unavailable, never zero (brief §7).
public enum AIByteValue: Sendable, Hashable {
    case value(UInt64)
    case unavailable(reason: String)

    public init(_ m: Measured<UInt64>) {
        if m.isValid, let v = m.value { self = .value(v) } else { self = .unavailable(reason: m.validity.rawValue) }
    }

    public var bytes: UInt64? { if case .value(let v) = self { v } else { nil } }
}

/// Overview figures of one inventory (brief §7).
public struct AIWorkspaceSummary: Sendable, Hashable {
    public var familyCount: Int
    public var installedVariants: Int
    public var totalVariants: Int
    public var logical: AIByteValue
    public var allocated: AIByteValue
    public var privateBytes: AIByteValue
    public var protected: AIByteValue
    public var unknown: AIByteValue
    public var completeness: ScanCompleteness
    public var scanned: Bool
    public var cleanupEvaluation: String
    /// Allocated bytes of roots shared by several variants, counted once (never repeated per variant).
    public var sharedRoots: Int

    public static func make(_ r: AIStorageReport) -> AIWorkspaceSummary {
        let installed = r.providers.filter { $0.discovery.status != .notInstalled }.count
        return AIWorkspaceSummary(
            familyCount: Set(r.providers.map(\.discovery.family)).count, installedVariants: installed,
            totalVariants: r.providers.count, logical: AIByteValue(r.totals.measurement.logicalBytes),
            allocated: AIByteValue(r.totals.measurement.allocatedBytes),
            privateBytes: AIByteValue(r.totals.measurement.privateBytes),
            protected: AIByteValue(r.totals.protectedAllocatedBytes), unknown: AIByteValue(r.totals.unknownAllocatedBytes),
            completeness: r.totals.measurement.completeness, scanned: r.scan.performed,
            cleanupEvaluation: r.cleanup.evaluation, sharedRoots: r.roots.filter(\.shared).count)
    }

    /// Per family, the allocated bytes of that family's roots (each root once, shared roots belong to one
    /// family); unavailable when the family total is not a complete measurement.
    public static func byFamily(_ r: AIStorageReport) -> [(family: AIProviderFamily, allocated: AIByteValue)] {
        r.families.compactMap { t in t.family.map { ($0, AIByteValue(t.measurement.allocatedBytes)) } }
            .sorted { $0.family < $1.family }
    }
}

/// Review filters (brief §14). Filtering never changes a disposition; it only narrows what is shown.
public struct AIReviewFilter: Sendable, Hashable {
    public var families: Set<AIProviderFamily> = []
    public var dispositions: Set<AIReviewDisposition> = []
    public var classes: Set<AIArtifactClass> = []
    /// Only observations with at least one file strictly older than the scan's threshold.
    public var olderOnly = false

    public init() {}

    public func apply(_ items: [AIArtifactObservation]) -> [AIArtifactObservation] {
        items.filter { a in
            (families.isEmpty || families.contains(a.family))
                && (dispositions.isEmpty || dispositions.contains(a.disposition))
                && (classes.isEmpty || classes.contains(a.artifactClass))
                && (!olderOnly || (a.age?.olderFiles ?? 0) > 0)
        }
    }

    /// Only a verified cleanup candidate may ever be selectable, and in M8-E nothing is selectable at all:
    /// the preview is not executable (brief §14/§15).
    public static func isSelectable(_ a: AIArtifactObservation, executionAuthorized: Bool = false) -> Bool {
        executionAuthorized && a.disposition == .verifiedCleanupCandidate
    }
}

/// Age threshold semantics (brief §13): exact counts exist only for the threshold the scan collected.
public enum AIThresholdState: Sendable, Hashable {
    /// The shown counts are exact for this threshold (strictly older than N days at the scan reference).
    case exact(days: Int, reference: Date?)
    /// A different threshold was selected: exact counts need a new, explicitly started scan.
    case rescanRequired(selected: Int, scanned: Int)
    /// No scan yet.
    case notScanned(selected: Int)
    case invalid

    public static func evaluate(selected: Int, review: AICleanupReviewReport?) -> AIThresholdState {
        guard AIAgeThreshold.isValid(selected) else { return .invalid }
        guard let review, review.scanPerformed else { return .notScanned(selected: selected) }
        return review.thresholdDays == selected ? .exact(days: selected, reference: review.reference)
            : .rescanRequired(selected: selected, scanned: review.thresholdDays)
    }
}

/// Non-executable preview facts (brief §15). The type has no initializer that can make it executable.
public struct AIPreviewPresentation: Sendable, Hashable {
    public var executable: Bool
    public var executionCapability: String
    public var evaluationStatus: String
    public var candidateCount: Int
    public var allocated: AIByteValue
    public var logical: AIByteValue
    /// True when "0 candidates" must not be read as "nothing to clean": unsupported or not evaluated.
    public var zeroIsNotAFinding: Bool

    public static func make(_ p: AICleanupPlanPreview, review: AICleanupReviewReport) -> AIPreviewPresentation {
        AIPreviewPresentation(executable: p.executable, executionCapability: p.executionCapability,
                              evaluationStatus: review.estimate.status, candidateCount: p.candidateCount,
                              allocated: AIByteValue(p.allocatedBytes), logical: AIByteValue(p.logicalBytes),
                              zeroIsNotAFinding: review.estimate.status != "evaluated")
    }
}

/// Points for the history chart: actual saved snapshots only, never interpolated or extrapolated.
public struct AIHistoryPoint: Sendable, Hashable, Identifiable {
    public var id: String
    public var family: AIProviderFamily
    public var at: Date
    public var allocatedBytes: UInt64
    public var complete: Bool

    public static func points(_ snapshots: [AIProviderFamily: [AIFamilySnapshot]], limit: Int = 100) -> [AIHistoryPoint] {
        snapshots.flatMap { family, list in
            list.prefix(limit).compactMap { s in
                s.measurement.allocatedBytes.map {
                    AIHistoryPoint(id: s.scanID + "-" + family.rawValue, family: family, at: s.completedAt,
                                   allocatedBytes: $0, complete: s.isComplete)
                }
            }
        }.sorted { ($0.at, $0.family) < ($1.at, $1.family) }
    }
}

/// Display rules for identifiers (brief §18): never raw group keys, session identifiers or absolute paths.
public enum AIPrivacy {
    /// A home-relative display location (`~/…`) is shown; anything else is reduced to its last component.
    public static func displayLocation(_ s: String) -> String {
        if s.hasPrefix("~/") || !s.hasPrefix("/") { return s }
        return "…/" + (s as NSString).lastPathComponent
    }
}

/// Localizable form of compatibility evidence (M8-F.1, D-199). The registry keeps its English technical
/// descriptions (CLI/JSON output is unchanged); the app maps each one to a stable key
/// `ai.evidence.<slug>`. Version-difference limitations carry the validated versions as an argument.
/// An unmapped description stays visible verbatim, never hidden.
public struct AIEvidenceText: Sendable, Hashable {
    public var key: String
    public var argument: String?
    /// The original technical description (shown as help text).
    public var source: String

    static let versionDiffers = "installed version differs from validated "
    static let runtimeDiffers = "embedded runtime builds differ from validated "

    public static func make(_ text: String) -> AIEvidenceText {
        if text.hasPrefix(versionDiffers) {
            return AIEvidenceText(key: "ai.evidence.version_differs", argument: String(text.dropFirst(versionDiffers.count)), source: text)
        }
        if text.hasPrefix(runtimeDiffers) {
            return AIEvidenceText(key: "ai.evidence.runtime_differs", argument: String(text.dropFirst(runtimeDiffers.count)), source: text)
        }
        if text.hasPrefix("installed signed v1.2.0 app, complete metadata inventory") {
            return AIEvidenceText(key: "ai.evidence.production_inventory_complete", argument: nil, source: text)
        }
        if text.hasPrefix("inventory covers the known authorized roots only") {
            return AIEvidenceText(key: "ai.evidence.known_roots_only", argument: nil, source: text)
        }
        if text.hasPrefix("native engine, complete run") {
            return AIEvidenceText(key: "ai.evidence.native_engine_complete", argument: nil, source: text)
        }
        if text.hasPrefix("native engine on synthetic fixtures") {
            return AIEvidenceText(key: "ai.evidence.native_engine_fixtures", argument: nil, source: text)
        }
        return AIEvidenceText(key: "ai.evidence." + slug(text), argument: nil, source: text)
    }

    /// Lowercase ASCII letters and digits; every other run of characters becomes one `_`.
    public static func slug(_ text: String) -> String {
        var out = ""
        var pendingSeparator = false
        for scalar in text.lowercased().unicodeScalars {
            if (scalar >= "a" && scalar <= "z") || (scalar >= "0" && scalar <= "9") {
                if pendingSeparator && !out.isEmpty { out.append("_") }
                pendingSeparator = false
                out.unicodeScalars.append(scalar)
            } else {
                pendingSeparator = true
            }
        }
        return out
    }
}

/// Why a scan was deferred for resource reasons (M8-F.1, D-199): memory pressure is reported apart from
/// other host thresholds (swap-out, free disk) and from the resource policy (hysteresis, warm-up).
public enum AIResourceDenial: String, Sendable, Hashable, CaseIterable {
    case memoryPressure = "memory_pressure"
    case hostResources = "host_resources"
    case resourcePolicy = "resource_policy"

    public static let contextKey = "denial"

    /// App-side gate: the kernel memory pressure first, then the host thresholds, then the policy.
    public static func classify(memoryPressure: MemoryPressureState?, hostCondition: HostCondition) -> AIResourceDenial {
        if let memoryPressure, memoryPressure != .normal { return .memoryPressure }
        if hostCondition == .warning || hostCondition == .critical { return .hostResources }
        return .resourcePolicy
    }

    /// Engine refusal: `ScanPolicy` refuses on memory pressure only (it carries `pressure` in its context).
    public static func classify(_ e: DiagnosticError) -> AIResourceDenial? {
        if let d = e.context[contextKey].flatMap(AIResourceDenial.init(rawValue:)) { return d }
        return e.context["pressure"] != nil ? .memoryPressure : nil
    }
}
