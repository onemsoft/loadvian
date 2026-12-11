import Foundation
import LeaseKit

// M8-C (D-177, D-178, D-180): AI storage measurement history and the local project registry (schema v6).
// The store keeps aggregate measurement payloads only; it never interprets them. Nothing here reads or
// changes AI provider data or registered project directories.

/// One aggregate measurement of one provider family from one scan.
public struct AIStorageSnapshotRecord: Sendable, Hashable {
    public var id: String
    public var scanId: String
    public var family: String
    public var complete: Bool
    public var startedAt: Date
    public var completedAt: Date
    public var methodologyVersion: Int
    public var catalogRevision: String
    public var comparabilityKey: String
    /// JSON of the aggregate snapshot (bounded by `AIHistoryRetention.maxPayloadBytes`).
    public var payload: String

    public init(id: String, scanId: String, family: String, complete: Bool, startedAt: Date, completedAt: Date,
                methodologyVersion: Int, catalogRevision: String, comparabilityKey: String, payload: String) {
        self.id = id
        self.scanId = scanId
        self.family = family
        self.complete = complete
        self.startedAt = startedAt
        self.completedAt = completedAt
        self.methodologyVersion = methodologyVersion
        self.catalogRevision = catalogRevision
        self.comparabilityKey = comparabilityKey
        self.payload = payload
    }
}

/// Bounded retention (D-178). Per family: the newest `completePerFamily` complete snapshots and, kept
/// apart so they can never push out a complete baseline, the newest `partialPerFamily` partial ones.
/// Global bound: 3 families × (90 + 10) rows × 64 KiB = at most ~19 MiB of payload (typically a few KiB each).
public struct AIHistoryRetention: Sendable, Hashable {
    public var completePerFamily: Int
    public var partialPerFamily: Int
    public static let maxPayloadBytes = 65_536

    public init(completePerFamily: Int = 90, partialPerFamily: Int = 10) {
        self.completePerFamily = min(max(completePerFamily, 1), 90)
        self.partialPerFamily = min(max(partialPerFamily, 0), 10)
    }

    public static let standard = AIHistoryRetention()
}

public struct AIProjectRecord: Sendable, Hashable {
    public var id: String
    public var displayName: String
    /// Canonical absolute root; nil once unregistered (the registration keeps no path afterwards).
    public var rootPath: String?
    public var provider: String?
    public var state: String
    public var registeredAt: Date
    public var updatedAt: Date
}

public enum AIHistoryStoreError: Error, Sendable, Hashable, CustomStringConvertible {
    case payloadTooLarge(Int)
    case invalidRecord(String)
    case projectLimitReached(Int)
    case rootAlreadyRegistered
    case projectNotFound
    case projectAlreadyUnregistered

    public var description: String {
        switch self {
        case .payloadTooLarge(let n): "snapshot payload of \(n) bytes exceeds \(AIHistoryRetention.maxPayloadBytes)"
        case .invalidRecord(let w): "invalid record: \(w)"
        case .projectLimitReached(let n): "at most \(n) registered projects"
        case .rootAlreadyRegistered: "this project root is already registered"
        case .projectNotFound: "no such project registration"
        case .projectAlreadyUnregistered: "the project registration was already removed"
        }
    }
}

extension StateStore {
    public static let maxRegisteredAIProjects = 200
    public static let aiFamilies: Set<String> = ["claude", "cursor", "codex"]

    /// Inserts the snapshots of one scan and prunes each touched family to the retention bounds, in one
    /// transaction (all or nothing). Returns the number of pruned rows.
    @discardableResult
    public func saveAISnapshots(_ records: [AIStorageSnapshotRecord], retention: AIHistoryRetention = .standard,
                                now: Date) throws -> Int {
        for r in records {
            guard Self.aiFamilies.contains(r.family) else { throw AIHistoryStoreError.invalidRecord("family") }
            let bytes = r.payload.utf8.count
            guard bytes <= AIHistoryRetention.maxPayloadBytes else { throw AIHistoryStoreError.payloadTooLarge(bytes) }
            guard r.completedAt >= r.startedAt else { throw AIHistoryStoreError.invalidRecord("timestamps") }
        }
        return try lockedWrite("ai_history.save") { conn in
            for r in records {
                _ = try conn.run("""
                    INSERT INTO ai_storage_snapshots (id, scan_id, family, complete, started_at_ms, completed_at_ms,
                      methodology_version, catalog_revision, comparability_key, payload, created_at_ms)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """, [.text(r.id), .text(r.scanId), .text(r.family), .int(r.complete ? 1 : 0),
                          .int(r.startedAt.milliseconds), .int(r.completedAt.milliseconds),
                          .int(Int64(r.methodologyVersion)), .text(r.catalogRevision), .text(r.comparabilityKey),
                          .text(r.payload), .int(now.milliseconds)], operation: "ai_history.insert")
            }
            var pruned = 0
            for family in Set(records.map(\.family)).sorted() {
                for (complete, keep) in [(1, retention.completePerFamily), (0, retention.partialPerFamily)] {
                    pruned += try conn.run("""
                        DELETE FROM ai_storage_snapshots WHERE family = ? AND complete = ? AND id NOT IN (
                          SELECT id FROM ai_storage_snapshots WHERE family = ? AND complete = ?
                          ORDER BY completed_at_ms DESC, id DESC LIMIT ?)
                        """, [.text(family), .int(Int64(complete)), .text(family), .int(Int64(complete)), .int(Int64(keep))],
                                           operation: "ai_history.prune")
                }
            }
            return pruned
        }
    }

    /// Newest first. `family` nil lists every family.
    /// `before` (M8-F.2A keyset paging): only rows strictly older than (completed_at_ms, id).
    public func aiSnapshots(family: String? = nil, completeOnly: Bool = false, limit: Int = 200,
                            before: (completedAtMs: Int64, id: String)? = nil) throws -> [AIStorageSnapshotRecord] {
        let bounded = Int64(min(max(limit, 1), 300))
        var sql = """
            SELECT id, scan_id, family, complete, started_at_ms, completed_at_ms, methodology_version, catalog_revision,
                   comparability_key, payload FROM ai_storage_snapshots WHERE 1 = 1
            """
        var values: [SQLValue] = []
        if let family { sql += " AND family = ?"; values.append(.text(family)) }
        if completeOnly { sql += " AND complete = 1" }
        if let before {
            sql += " AND (completed_at_ms < ? OR (completed_at_ms = ? AND id < ?))"
            values += [.int(before.completedAtMs), .int(before.completedAtMs), .text(before.id)]
        }
        sql += " ORDER BY completed_at_ms DESC, id DESC LIMIT ?"
        values.append(.int(bounded))
        return try lockedRead { conn in
            try conn.query(sql, values, operation: "ai_history.list") { r in
                AIStorageSnapshotRecord(id: r.text(0), scanId: r.text(1), family: r.text(2), complete: r.int(3) == 1,
                                        startedAt: Date(milliseconds: r.int(4)), completedAt: Date(milliseconds: r.int(5)),
                                        methodologyVersion: Int(r.int(6)), catalogRevision: r.text(7),
                                        comparabilityKey: r.text(8), payload: r.text(9))
            }
        }
    }

    /// Deletes Loadvian's own measurement history (explicitly authorized by the caller). Never touches
    /// provider data or the project registry. Returns the number of deleted snapshots.
    @discardableResult
    public func resetAIHistory() throws -> Int {
        try lockedWrite("ai_history.reset") { conn in
            try conn.run("DELETE FROM ai_storage_snapshots", operation: "ai_history.reset")
        }
    }

    /// Registers a project root (identity association only). The caller validates and canonicalizes the
    /// root; the store keeps it locally and never reports it.
    public func registerAIProject(displayName: String, rootPath: String, provider: String?, now: Date) throws -> AIProjectRecord {
        let name = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...80).contains(name.count), !name.contains(where: \.isNewline) else {
            throw AIHistoryStoreError.invalidRecord("display name must be 1-80 characters")
        }
        guard rootPath.hasPrefix("/"), rootPath.utf8.count <= 1_024 else { throw AIHistoryStoreError.invalidRecord("root") }
        if let provider, !Self.aiFamilies.contains(provider) { throw AIHistoryStoreError.invalidRecord("provider") }
        let id = LeaseIdentifiers.generate(prefix: "prj_")
        return try lockedWrite("ai_projects.register") { conn in
            let active = try conn.scalarInt("SELECT COUNT(*) FROM ai_projects WHERE state = 'registered'",
                                            operation: "ai_projects.count") ?? 0
            guard active < Int64(Self.maxRegisteredAIProjects) else {
                throw AIHistoryStoreError.projectLimitReached(Self.maxRegisteredAIProjects)
            }
            let existing = try conn.scalarInt("SELECT COUNT(*) FROM ai_projects WHERE state = 'registered' AND root_path = ?",
                                              [.text(rootPath)], operation: "ai_projects.duplicate") ?? 0
            guard existing == 0 else { throw AIHistoryStoreError.rootAlreadyRegistered }
            _ = try conn.run("""
                INSERT INTO ai_projects (id, display_name, root_path, provider, state, registered_at_ms, updated_at_ms)
                VALUES (?, ?, ?, ?, 'registered', ?, ?)
                """, [.text(id), .text(name), .text(rootPath), provider.map { .text($0) } ?? .null,
                      .int(now.milliseconds), .int(now.milliseconds)], operation: "ai_projects.insert")
            return AIProjectRecord(id: id, displayName: name, rootPath: rootPath, provider: provider, state: "registered",
                                   registeredAt: Date(milliseconds: now.milliseconds),
                                   updatedAt: Date(milliseconds: now.milliseconds))
        }
    }

    /// Ends a registration: the row stays (history keeps referring to its id) but its root is cleared.
    /// No file of the project or of any provider is touched.
    public func unregisterAIProject(id: String, now: Date) throws -> AIProjectRecord {
        try lockedWrite("ai_projects.unregister") { conn in
            let rows = try conn.query("SELECT state FROM ai_projects WHERE id = ?", [.text(id)],
                                      operation: "ai_projects.lookup") { $0.text(0) }
            guard let state = rows.first else { throw AIHistoryStoreError.projectNotFound }
            guard state == "registered" else { throw AIHistoryStoreError.projectAlreadyUnregistered }
            _ = try conn.run("UPDATE ai_projects SET state = 'unregistered', root_path = NULL, updated_at_ms = ? WHERE id = ?",
                             [.int(now.milliseconds), .text(id)], operation: "ai_projects.update")
            return try Self.projects(conn, includeUnregistered: true).first { $0.id == id }!
        }
    }

    public func aiProjects(includeUnregistered: Bool = false) throws -> [AIProjectRecord] {
        try lockedRead { conn in try Self.projects(conn, includeUnregistered: includeUnregistered) }
    }

    private static func projects(_ conn: SQLiteConnection, includeUnregistered: Bool) throws -> [AIProjectRecord] {
        let sql = "SELECT id, display_name, root_path, provider, state, registered_at_ms, updated_at_ms FROM ai_projects"
            + (includeUnregistered ? "" : " WHERE state = 'registered'") + " ORDER BY registered_at_ms, id LIMIT 1000"
        return try conn.query(sql, operation: "ai_projects.list") { r in
            AIProjectRecord(id: r.text(0), displayName: r.text(1), rootPath: r.optionalText(2), provider: r.optionalText(3),
                            state: r.text(4), registeredAt: Date(milliseconds: r.int(5)),
                            updatedAt: Date(milliseconds: r.int(6)))
        }
    }
}
