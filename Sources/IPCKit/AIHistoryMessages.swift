import Foundation

// Protocol v6 (M8-F.2A, D-205): AI storage history and the AI project registry, owned by the daemon.
// Snapshots cross the socket as the canonical JSON text of one aggregate family snapshot (StorageKit
// `AIFamilySnapshot`); the daemon decodes, validates and re-encodes every one before storing it. No method
// here reads, moves or deletes AI provider data or project directories, and no field carries SQL, a scan
// root or a command.

public enum AIHistoryLimits {
    /// One snapshot per provider family and scan.
    public static let maxSnapshotsPerSave = 3
    /// Matches `AIHistoryRetention.maxPayloadBytes` (canonical JSON of one family snapshot).
    public static let maxPayloadBytes = 65_536
    /// Rows per `ai_history.list` page; retention keeps at most 100 per family (90 complete + 10 partial).
    public static let maxListLimit = 100
    /// Payload bytes per `ai_history.list` response page (kept well under the 1 MiB response frame).
    public static let listPageBudgetBytes = 640 * 1_024
}

/// Where stored measurements come from: the Loadvian app or CLI measured them and the daemon validated
/// their shape, identifiers and bounds. The daemon never re-measures provider storage.
public enum AIHistoryProvenance: String, Codable, Sendable, Hashable {
    case clientReportedValidated = "client_reported_validated"
}

public struct AIHistorySaveParams: Codable, Sendable, Hashable {
    public var scanId: String
    /// Canonical JSON of one `AIFamilySnapshot` each (at most one per family).
    public var snapshots: [String]

    public init(scanId: String, snapshots: [String]) {
        self.scanId = scanId
        self.snapshots = snapshots
    }
}

public struct AIHistorySaveResult: Codable, Sendable, Hashable {
    public var snapshotIds: [String]
    public var prunedSnapshots: Int
    public var provenance: AIHistoryProvenance

    public init(snapshotIds: [String], prunedSnapshots: Int, provenance: AIHistoryProvenance = .clientReportedValidated) {
        self.snapshotIds = snapshotIds
        self.prunedSnapshots = prunedSnapshots
        self.provenance = provenance
    }
}

/// Keyset cursor: rows strictly older than (completedAtMs, id), newest first.
public struct AIHistoryCursor: Codable, Sendable, Hashable {
    public var completedAtMs: Int64
    public var id: String

    public init(completedAtMs: Int64, id: String) {
        self.completedAtMs = completedAtMs
        self.id = id
    }
}

public struct AIHistoryListParams: Codable, Sendable, Hashable {
    public var family: String
    public var completeOnly: Bool?
    public var limit: Int?
    public var before: AIHistoryCursor?

    public init(family: String, completeOnly: Bool? = nil, limit: Int? = nil, before: AIHistoryCursor? = nil) {
        self.family = family
        self.completeOnly = completeOnly
        self.limit = limit
        self.before = before
    }
}

public struct AIHistoryRow: Codable, Sendable, Hashable {
    public var id: String
    public var scanId: String
    public var family: String
    public var complete: Bool
    public var completedAtMs: Int64
    public var payload: String

    public init(id: String, scanId: String, family: String, complete: Bool, completedAtMs: Int64, payload: String) {
        self.id = id
        self.scanId = scanId
        self.family = family
        self.complete = complete
        self.completedAtMs = completedAtMs
        self.payload = payload
    }
}

public struct AIHistoryListResult: Codable, Sendable, Hashable {
    public var rows: [AIHistoryRow]
    /// Present when more rows exist; pass it as `before` for the next page.
    public var next: AIHistoryCursor?
    public var provenance: AIHistoryProvenance

    public init(rows: [AIHistoryRow], next: AIHistoryCursor?, provenance: AIHistoryProvenance = .clientReportedValidated) {
        self.rows = rows
        self.next = next
        self.provenance = provenance
    }
}

/// Protocol v8 (M12, D-269): canonical JSON of one `AIHistorySummary` (StorageKit). Totals only; no path, no payload.
public struct AIHistorySummaryResult: Codable, Sendable, Hashable {
    public var summary: String
    public var provenance: AIHistoryProvenance

    public init(summary: String, provenance: AIHistoryProvenance = .clientReportedValidated) {
        self.summary = summary
        self.provenance = provenance
    }
}

public struct AIHistoryResetParams: Codable, Sendable, Hashable {
    /// Must be true: the caller obtained an explicit confirmation from the user.
    public var confirm: Bool

    public init(confirm: Bool) { self.confirm = confirm }
}

public struct AIHistoryResetResult: Codable, Sendable, Hashable {
    public var deletedSnapshots: Int
    public var providerDataTouched: Bool

    public init(deletedSnapshots: Int) {
        self.deletedSnapshots = deletedSnapshots
        providerDataTouched = false
    }
}

public struct AIProjectEntry: Codable, Sendable, Hashable {
    public var id: String
    public var displayName: String
    public var provider: String?
    public var registeredAtMs: Int64
    /// Canonical root, returned only to Loadvian's own trusted surfaces for local attribution and
    /// availability checks. Clients never print or export it.
    public var rootPath: String

    public init(id: String, displayName: String, provider: String?, registeredAtMs: Int64, rootPath: String) {
        self.id = id
        self.displayName = displayName
        self.provider = provider
        self.registeredAtMs = registeredAtMs
        self.rootPath = rootPath
    }
}

public struct AIProjectsListResult: Codable, Sendable, Hashable {
    public var projects: [AIProjectEntry]

    public init(projects: [AIProjectEntry]) { self.projects = projects }
}

public struct AIProjectRegisterParams: Codable, Sendable, Hashable {
    public var displayName: String
    /// Absolute path; the daemon canonicalizes and checks it itself (`realpath` and `lstat` only).
    public var root: String
    public var provider: String?

    public init(displayName: String, root: String, provider: String? = nil) {
        self.displayName = displayName
        self.root = root
        self.provider = provider
    }
}

public struct AIProjectUnregisterParams: Codable, Sendable, Hashable {
    public var projectId: String

    public init(projectId: String) { self.projectId = projectId }
}

public struct AIProjectResult: Codable, Sendable, Hashable {
    public var id: String
    public var displayName: String
    public var provider: String?
    public var state: String
    public var filesTouched: Bool

    public init(id: String, displayName: String, provider: String?, state: String) {
        self.id = id
        self.displayName = displayName
        self.provider = provider
        self.state = state
        filesTouched = false
    }
}
