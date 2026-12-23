import Foundation
import IPCKit
import LeaseKit
import SRMCore
import StateStore
import StorageKit

// M8-F.2A (D-205, D-206): the daemon owns AI storage history and the AI project registry in the one
// authoritative StateStore (schema v6). These handlers add no scanning, no filesystem traversal and no
// execution: a save stores validated aggregate snapshots that the client measured; register checks a root
// with `realpath` and `lstat` only; nothing reads, moves or deletes provider data or project files.

extension RequestRouter {
    static func historyFailure(_ reason: String, field: String? = nil) -> LeaseFailure {
        var args = ["reason": reason]
        if let field { args["field"] = field }
        return LeaseFailure(.invalidParams, args)
    }

    static func payloadEncoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        e.dateEncodingStrategy = .millisecondsSince1970
        return e
    }

    static func payloadDecoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .millisecondsSince1970
        return d
    }

    func aiHistory(_ method: IPCMethod, id: String, data: Data, peer: PeerCredentials) throws -> Outcome {
        guard case .trusted = trustedSurface.verifyHistory(peer) else { throw LeaseFailure(.untrustedApprovalSurface) }
        switch method {
        case .aiHistorySave:
            return ok(id, try saveHistory(try params(AIHistorySaveParams.self, data)))
        case .aiHistoryList:
            return ok(id, try listHistory(try params(AIHistoryListParams.self, data)))
        case .aiHistoryReset:
            let p = try params(AIHistoryResetParams.self, data)
            guard p.confirm else { throw Self.historyFailure("confirmation_required", field: "confirm") }
            let n = try authority.historyWrite { try $0.resetAIHistory() }
            authority.log("ai history reset deleted=\(n)")
            return ok(id, AIHistoryResetResult(deletedSnapshots: n))
        case .aiProjectsList:
            let rows = try authority.read { try $0.aiProjects() }
            return ok(id, AIProjectsListResult(projects: rows.compactMap { r in
                r.rootPath.map { AIProjectEntry(id: r.id, displayName: r.displayName, provider: r.provider,
                                                 registeredAtMs: r.registeredAt.milliseconds, rootPath: $0) }
            }))
        case .aiProjectRegister:
            let p = try params(AIProjectRegisterParams.self, data)
            if let f = p.provider, !StateStore.aiFamilies.contains(f) { throw Self.historyFailure("provider", field: "provider") }
            let root: String
            switch AIProjectRootValidation.canonical(p.root) {
            case .success(let c): root = c
            case .failure(let f): throw Self.historyFailure(f.rawValue, field: "root")
            }
            let now = authority.clock.now().wallClock
            let r = try authority.historyWrite { try $0.registerAIProject(displayName: p.displayName, rootPath: root,
                                                                             provider: p.provider, now: now) }
            return ok(id, AIProjectResult(id: r.id, displayName: r.displayName, provider: r.provider, state: r.state))
        case .aiProjectUnregister:
            let p = try params(AIProjectUnregisterParams.self, data)
            guard LeaseIdentifiers.isSafeToken(p.projectId), p.projectId.hasPrefix("prj_") else {
                throw LeaseFailure(.invalidIdentifier, ["field": "project_id"])
            }
            let now = authority.clock.now().wallClock
            let r = try authority.historyWrite { try $0.unregisterAIProject(id: p.projectId, now: now) }
            return ok(id, AIProjectResult(id: r.id, displayName: r.displayName, provider: r.provider, state: r.state))
        default:
            throw LeaseFailure(.unknownMethod)
        }
    }

    /// Decodes, validates and re-encodes every snapshot before one transactional insert with pruning.
    func saveHistory(_ p: AIHistorySaveParams) throws -> AIHistorySaveResult {
        guard (1...AIHistoryLimits.maxSnapshotsPerSave).contains(p.snapshots.count) else {
            throw Self.historyFailure("snapshot_count", field: "snapshots")
        }
        let now = authority.clock.now().wallClock
        let known = Set(try authority.read { try $0.aiProjects(includeUnregistered: true) }.map(\.id))
        let decoder = Self.payloadDecoder()
        let encoder = Self.payloadEncoder()
        var families: Set<AIProviderFamily> = []
        var records: [AIStorageSnapshotRecord] = []
        for raw in p.snapshots {
            guard raw.utf8.count <= AIHistoryLimits.maxPayloadBytes else { throw Self.historyFailure("payload_too_large") }
            guard let snap = try? decoder.decode(AIFamilySnapshot.self, from: Data(raw.utf8)) else {
                throw Self.historyFailure("payload_malformed")
            }
            if let reason = AISnapshotValidation.reason(snap, scanID: p.scanId, now: now, knownProjectIDs: known) {
                throw Self.historyFailure(reason)
            }
            guard families.insert(snap.family).inserted else { throw Self.historyFailure("duplicate_family") }
            guard let canonical = try? encoder.encode(snap), canonical.count <= AIHistoryLimits.maxPayloadBytes else {
                throw Self.historyFailure("payload_too_large")
            }
            records.append(AIStorageSnapshotRecord(
                id: LeaseIdentifiers.generate(prefix: "ais_"), scanId: snap.scanID, family: snap.family.rawValue,
                complete: snap.isComplete, startedAt: snap.startedAt, completedAt: snap.completedAt,
                methodologyVersion: snap.methodologyVersion, catalogRevision: snap.catalogRevision,
                comparabilityKey: snap.comparabilityKey, payload: String(decoding: canonical, as: UTF8.self)))
        }
        let pruned = try authority.historyWrite { try $0.saveAISnapshots(records, now: now) }
        authority.log("ai history saved snapshots=\(records.count) pruned=\(pruned)")
        return AIHistorySaveResult(snapshotIds: records.map(\.id), prunedSnapshots: pruned)
    }

    /// Totals of everything that is saved (M12, D-269). The stored payloads are decoded one family at a time.
    func historySummary() throws -> AIHistorySummaryResult {
        let decoder = Self.payloadDecoder()
        var snapshots: [AIFamilySnapshot] = []
        var undecodable = 0
        for f in AIProviderFamily.allCases {
            let rows = try authority.read { try $0.aiSnapshots(family: f.rawValue, limit: AIHistoryLimits.maxListLimit) }
            for r in rows {
                if let s = try? decoder.decode(AIFamilySnapshot.self, from: Data(r.payload.utf8)),
                   s.payloadVersion == AIFamilySnapshot.currentPayloadVersion, s.family == f { snapshots.append(s) } else { undecodable += 1 }
            }
        }
        // The folder of a project is needed to recognize the project list a measurement was made with; it is not returned.
        let projects = try authority.read { try $0.aiProjects() }.compactMap { r in
            r.rootPath.map { AIRegisteredProject(id: r.id, displayName: r.displayName, provider: r.provider.flatMap(AIProviderFamily.init(rawValue:)),
                                                 registeredAt: r.registeredAt, rootPath: $0, rootAvailability: .unavailable) }
        }
        let summary = AIHistorySummary.make(snapshots: snapshots, projects: projects, undecodable: undecodable)
        return AIHistorySummaryResult(summary: String(decoding: try Self.payloadEncoder().encode(summary), as: UTF8.self))
    }

    static let rowOverheadBytes = 256

    /// Upper bound of the bytes `payload` occupies as an encoded JSON string value.
    static func embeddedSize(_ payload: String) -> Int {
        var n = 2
        for b in payload.utf8 {
            switch b {
            case 0x22, 0x5C: n += 2
            case 0..<0x20: n += 6
            default: n += 1
            }
        }
        return n
    }

    /// One bounded page, newest first, at most `listPageBudgetBytes` of payload (always at least one row).
    func listHistory(_ p: AIHistoryListParams) throws -> AIHistoryListResult {
        guard StateStore.aiFamilies.contains(p.family) else { throw Self.historyFailure("family", field: "family") }
        let limit = min(max(p.limit ?? 50, 1), AIHistoryLimits.maxListLimit)
        if let b = p.before, !LeaseIdentifiers.isSafeToken(b.id) { throw LeaseFailure(.invalidIdentifier, ["field": "before"]) }
        let records = try authority.read {
            try $0.aiSnapshots(family: p.family, completeOnly: p.completeOnly ?? false, limit: limit + 1,
                               before: p.before.map { ($0.completedAtMs, $0.id) })
        }
        var rows: [AIHistoryRow] = []
        var bytes = 0
        var truncated = records.count > limit
        for r in records.prefix(limit) {
            // Budget by the size the payload takes once embedded as a JSON string (quotes and backslashes
            // double), plus the row's other fields, so a full page always fits the response frame limit.
            let size = Self.embeddedSize(r.payload) + Self.rowOverheadBytes
            if !rows.isEmpty, bytes + size > AIHistoryLimits.listPageBudgetBytes { truncated = true; break }
            bytes += size
            rows.append(AIHistoryRow(id: r.id, scanId: r.scanId, family: r.family, complete: r.complete,
                                     completedAtMs: r.completedAt.milliseconds, payload: r.payload))
        }
        let next = truncated ? rows.last.map { AIHistoryCursor(completedAtMs: $0.completedAtMs, id: $0.id) } : nil
        return AIHistoryListResult(rows: rows, next: next)
    }
}

extension LeaseAuthority {
    /// AI history writes: normal mode, open store, not shutting down. No production scope: this is
    /// Loadvian's own measurement data and grants no simulator or workload authority. Store errors are
    /// classified like every other write (busy, constraint, persistence failure → recovery).
    func historyWrite<T>(_ body: (StateStore) throws -> T) throws -> T {
        try lock.withLock {
            let store = try requireMutable(scope: nil)
            return try guarded {
                do { return try body(store) } catch let e as AIHistoryStoreError {
                    throw RequestRouter.historyFailure(Self.reason(e))
                }
            }
        }
    }

    static func reason(_ e: AIHistoryStoreError) -> String {
        switch e {
        case .payloadTooLarge: "payload_too_large"
        case .invalidRecord(let w): "invalid_record:" + w.prefix(40).filter { $0.isLetter || $0 == " " || $0 == "-" }
        case .projectLimitReached: "project_limit_reached"
        case .rootAlreadyRegistered: "root_already_registered"
        case .projectNotFound: "project_not_found"
        case .projectAlreadyUnregistered: "project_already_unregistered"
        }
    }
}
