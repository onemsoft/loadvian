import Foundation
import LeaseKit

/// The single-writer, transactional authority store (native SQLite, WAL, `synchronous=FULL`).
///
/// Safety rests on the database, not only on in-process locks:
/// - a partial unique index allows at most one active lease per device (I1);
/// - fencing generations and the authority epoch can only grow (triggers);
/// - ended leases and sessions can never become active again (triggers);
/// - ownership evidence is append-only (triggers);
/// - every multi-row change runs in one `BEGIN IMMEDIATE` transaction.
/// Callers in other processes therefore cannot double-grant even if they bypass the daemon.
public final class StateStore: @unchecked Sendable {
    public struct Options: Sendable {
        public var busyTimeoutMilliseconds: Int32
        public var limits: LeaseLimits
        public var faults: StoreFaults?
        /// M8-C (D-177): whether an existing default-namespace store older than the current schema may be
        /// upgraded by this open. The daemon and `loadviand recover` pass
        /// `StateStore.defaultNamespaceUpgradeAuthorized`, so a development build never migrates the
        /// production store shared with an installed release. Test namespaces and fresh stores are unaffected.
        public var permitsDefaultNamespaceUpgrade: Bool

        public init(busyTimeoutMilliseconds: Int32 = 2_000, limits: LeaseLimits = .standard, faults: StoreFaults? = nil,
                    permitsDefaultNamespaceUpgrade: Bool = true) {
            self.busyTimeoutMilliseconds = busyTimeoutMilliseconds
            self.limits = limits
            self.faults = faults
            self.permitsDefaultNamespaceUpgrade = permitsDefaultNamespaceUpgrade
        }
    }

    /// M8-C (D-177): schema v6 was a development schema. M8-F.2B (RB-F1-01, D-209): the Product Owner
    /// authorized the v1.2.0 release candidate to upgrade the default-namespace store (v3 or v5 → v6, with a
    /// verified pre-migration backup, in one transaction). An installed v1.1 refuses a v6 store
    /// (`unsupportedSchema`); rollback restores the kept backup (`docs/upgrade-and-rollback.md` §8).
    public static let defaultNamespaceUpgradeAuthorized = true

    public static var currentSchemaVersion: Int64 { StoreSchema.currentVersion }

    public enum OpenResult: Sendable {
        /// Store opened, schema current, integrity and invariants hold.
        case ready(StateStore)
        /// Store opened and readable, but grants must stop (persisted or newly detected recovery).
        case recovery(StateStore, LeaseReasonCode, detail: String)
        /// The file cannot be trusted or understood. Nothing was written to it.
        case unavailable(LeaseReasonCode, detail: String)
        /// Configuration mismatch (for example a test daemon pointed at a default-namespace store).
        case refused(LeaseFailure)
    }

    private let lock = NSLock()
    private let connection: SQLiteConnection
    public let path: String
    /// M7-D (D-161): the verified backup written before this open upgraded the schema (nil when no
    /// migration of an existing store ran).
    public private(set) var preMigrationBackupPath: String?
    public let options: Options
    public private(set) var namespaceKind: AuthorityNamespaceKind
    private var instanceId: String?

    private init(connection: SQLiteConnection, path: String, options: Options, namespaceKind: AuthorityNamespaceKind) {
        self.connection = connection
        self.path = path
        self.options = options
        self.namespaceKind = namespaceKind
    }

    // MARK: - Opening, migration, integrity

    public static func open(path: String, namespaceKind: AuthorityNamespaceKind, now: Date,
                            options: Options = Options()) -> OpenResult {
        let exists = FileManager.default.fileExists(atPath: path)
        if exists {
            // C-002: establish the stored namespace from a private snapshot before the real file is
            // opened by SQLite at all (no connection, no WAL recovery, no -shm writes on the original).
            switch NamespacePreflight.run(databasePath: path) {
            case .empty:
                break
            case .namespace(let stored):
                if stored != namespaceKind {
                    return .refused(LeaseFailure(.notTestNamespace, ["stored": stored.rawValue,
                                                                      "requested": namespaceKind.rawValue]))
                }
            case .failed(let reason, let detail):
                return .unavailable(reason, detail: "namespace preflight: " + detail)
            }
        }
        let conn: SQLiteConnection
        var backup: String?
        do {
            conn = try SQLiteConnection(path: path, create: !exists)
        } catch let e as SQLiteError {
            return .unavailable(e.kind == .notADatabase || e.kind == .corrupt ? .storeCorrupt : .storeUnavailable,
                                detail: e.description)
        } catch {
            return .unavailable(.storeUnavailable, detail: "open failed")
        }
        conn.setBusyTimeout(milliseconds: options.busyTimeoutMilliseconds)
        do {
            // Read-only inspection first: a foreign, corrupt or newer file is never modified.
            var version = try conn.scalarInt("PRAGMA user_version", operation: "user_version") ?? 0
            let tables = Set(try conn.query("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'",
                                            operation: "tables") { $0.text(0) })
            if version == StoreSchema.fencedVersion, tables == StoreSchema.tables(forVersion: StoreSchema.currentVersion),
               try conn.scalarText("SELECT value FROM schema_meta WHERE key = ?", [.text(StoreSchema.fenceKey)],
                                   operation: "fence") == StoreSchema.fenceValue {
                version = StoreSchema.currentVersion // the same schema, closed to older binaries
            }
            if version > StoreSchema.currentVersion {
                conn.close()
                return .unavailable(.unsupportedSchema, detail: "user_version=\(version) supported=\(StoreSchema.currentVersion)")
            }
            if version == 0, !tables.isEmpty {
                conn.close()
                return .unavailable(.unsupportedSchema, detail: "unversioned database with \(tables.count) tables")
            }
            if version >= 1 {
                if tables != StoreSchema.tables(forVersion: version) {
                    conn.close()
                    return .unavailable(.unsupportedSchema, detail: "table set mismatch")
                }
                let check = try conn.query("PRAGMA quick_check", operation: "quick_check") { $0.text(0) }
                if check != ["ok"] {
                    conn.close()
                    return .unavailable(.integrityCheckFailed, detail: "quick_check: \(check.prefix(3).joined(separator: "; "))")
                }
                let app = try conn.scalarText("SELECT value FROM schema_meta WHERE key = 'application'", operation: "meta")
                if app != StoreSchema.applicationTag {
                    conn.close()
                    return .unavailable(.unsupportedSchema, detail: "application tag mismatch")
                }
                // C-002: the stored namespace is checked before WAL, pragmas or migration touch the
                // file, so a store of the other namespace (for example a v1 production store opened
                // by a test daemon) is refused byte-for-byte unchanged.
                let stored = try conn.scalarText("SELECT namespace_kind FROM authority WHERE id = 1",
                                                 operation: "namespace")
                guard let stored, let storedKind = AuthorityNamespaceKind(rawValue: stored) else {
                    conn.close()
                    return .unavailable(.unsupportedSchema, detail: "authority namespace missing")
                }
                if storedKind != namespaceKind {
                    conn.close()
                    return .refused(LeaseFailure(.notTestNamespace, ["stored": storedKind.rawValue,
                                                                      "requested": namespaceKind.rawValue]))
                }
                // D-177: checked before WAL, pragmas, backup or migration touch the file.
                if version < StoreSchema.currentVersion, storedKind == .default, !options.permitsDefaultNamespaceUpgrade {
                    conn.close()
                    return .unavailable(.unsupportedSchema,
                                        detail: "default-namespace upgrade from v\(version) to v\(StoreSchema.currentVersion) "
                                            + "is not authorized in this build; the store was not modified")
                }
            }
            let mode = try conn.scalarText("PRAGMA journal_mode = WAL", operation: "journal_mode")
            guard mode?.lowercased() == "wal" else {
                conn.close()
                return .unavailable(.storeUnavailable, detail: "journal_mode=\(mode ?? "nil")")
            }
            // journal_size_limit truncates the WAL after checkpoints; it is not a hard bound on an
            // active WAL (F-12).
            try conn.execute("""
                PRAGMA synchronous = FULL; PRAGMA foreign_keys = ON; PRAGMA trusted_schema = OFF;
                PRAGMA journal_size_limit = 8388608;
                """, operation: "pragmas")
            if version < StoreSchema.currentVersion {
                do {
                    // M7-D (D-161): an existing store is copied consistently before its schema changes;
                    // without a verified backup the migration does not run and the file stays as it was.
                    var expectedDataVersion: Int64?
                    if version >= 1 {
                        expectedDataVersion = try conn.scalarInt("PRAGMA data_version", operation: "backup.data_version")
                        backup = try PreMigrationBackup.create(conn, databasePath: path, fromVersion: version,
                                                               faults: options.faults)
                    }
                    try migrate(conn, from: version, namespaceKind: namespaceKind, now: now, faults: options.faults,
                                expectedDataVersion: expectedDataVersion)
                } catch {
                    conn.close()
                    return .unavailable(.migrationFailed, detail: describe(error))
                }
            }
        } catch let e as SQLiteError {
            conn.close()
            let code: LeaseReasonCode = (e.kind == .notADatabase || e.kind == .corrupt) ? .storeCorrupt : .storeUnavailable
            return .unavailable(code, detail: e.description)
        } catch {
            conn.close()
            return .unavailable(.storeUnavailable, detail: describe(error))
        }

        let store = StateStore(connection: conn, path: path, options: options, namespaceKind: namespaceKind)
        store.preMigrationBackupPath = backup
        do {
            let authority = try store.authority()
            guard authority.namespaceKind == namespaceKind else {
                conn.close()
                return .refused(LeaseFailure(.notTestNamespace, ["stored": authority.namespaceKind.rawValue,
                                                                  "requested": namespaceKind.rawValue]))
            }
            store.namespaceKind = authority.namespaceKind
            // Rows written before the fence existed, or a fence whose reason is gone. Without the fence such a store
            // is not used: an older binary could later open it.
            do { try store.alignDowngradeFence() } catch {
                conn.close()
                return .unavailable(.storeUnavailable, detail: "downgrade fence: " + describe(error))
            }
            if let reason = authority.recoveryReason {
                return .recovery(store, reason, detail: "persisted")
            }
            let violations = try store.invariantViolations()
            if let first = violations.first {
                let detail = violations.prefix(5).map { "\($0.kind.rawValue):\($0.subject)" }.joined(separator: ",")
                _ = store.enterRecovery(first.recoveryReason, detail: detail, now: now)
                return .recovery(store, first.recoveryReason, detail: detail)
            }
            return .ready(store)
        } catch {
            conn.close()
            return .unavailable(.storeCorrupt, detail: describe(error))
        }
    }

    /// Creates (from 0) or upgrades the schema to the current version in one transaction. A failure
    /// rolls everything back; the file keeps its previous version.
    private static func migrate(_ conn: SQLiteConnection, from version: Int64, namespaceKind: AuthorityNamespaceKind,
                                now: Date, faults: StoreFaults?, expectedDataVersion: Int64? = nil) throws {
        // v3 rebuilds `managed_devices` (SQLite table-rebuild procedure): foreign-key enforcement is
        // switched off outside the transaction and restored afterwards; integrity is checked with
        // `foreign_key_check` before commit.
        try conn.execute("PRAGMA foreign_keys = OFF", operation: "migrate.fk_off")
        defer { try? conn.execute("PRAGMA foreign_keys = ON", operation: "migrate.fk_on") }
        try conn.execute("BEGIN IMMEDIATE", operation: "migrate.begin")
        do {
            // D-161: another connection committed after the backup was taken: it no longer matches.
            if let expectedDataVersion,
               try conn.scalarInt("PRAGMA data_version", operation: "migrate.data_version") != expectedDataVersion {
                throw SQLiteError(kind: .busy, code: 5, extendedCode: 5, operation: "migrate.data_version",
                                  message: "store changed after the pre-migration backup")
            }
            let ms = now.milliseconds
            if version == 0 {
                for statement in StoreSchema.v1 { try conn.execute(statement, operation: "migrate.ddl") }
                try conn.run("INSERT INTO schema_meta (key, value) VALUES ('application', ?), ('schema_version', ?), ('created_at_ms', ?)",
                             [.text(StoreSchema.applicationTag), .text("1"), .text(String(ms))],
                             operation: "migrate.meta")
                try conn.run("""
                    INSERT INTO authority (id, namespace_id, namespace_kind, epoch, recovery_reason, recovery_since_ms, updated_at_ms)
                    VALUES (1, ?, ?, 1, NULL, NULL, ?)
                    """, [.text(LeaseIdentifiers.generate(prefix: "ns_")), .text(namespaceKind.rawValue), .int(ms)],
                             operation: "migrate.authority")
            }
            if version < 2 {
                for statement in StoreSchema.v2 { try conn.execute(statement, operation: "migrate.v2") }
            }
            if version < 3 {
                for statement in StoreSchema.v3 { try conn.execute(statement, operation: "migrate.v3") }
                let dangling = try conn.query("PRAGMA foreign_key_check", operation: "migrate.fk_check") { $0.text(0) }
                guard dangling.isEmpty else {
                    throw SQLiteError(kind: .constraint, code: 19, extendedCode: 787, operation: "migrate.v3",
                                      message: "foreign key check failed")
                }
            }
            if version < 4 {
                for statement in StoreSchema.v4 { try conn.execute(statement, operation: "migrate.v4") }
            }
            if version < 5 {
                for statement in StoreSchema.v5 { try conn.execute(statement, operation: "migrate.v5") }
            }
            if version < 6 {
                for statement in StoreSchema.v6 { try conn.execute(statement, operation: "migrate.v6") }
                if faults?.consumePoint("migrate.v6") != nil {
                    throw SQLiteError(kind: .ioError, code: 10, extendedCode: 10, operation: "migrate.v6",
                                      message: "injected failure")
                }
            }
            try conn.run("UPDATE schema_meta SET value = ? WHERE key = 'schema_version'",
                         [.text(String(StoreSchema.currentVersion))], operation: "migrate.meta_version")
            try conn.execute("PRAGMA user_version = \(StoreSchema.currentVersion)", operation: "migrate.version")
            if faults?.consumeWriteFailure() != nil {
                throw SQLiteError(kind: .ioError, code: 10, extendedCode: 10, operation: "migrate", message: "injected failure")
            }
            try conn.execute("COMMIT", operation: "migrate.commit")
        } catch {
            try? conn.execute("ROLLBACK", operation: "migrate.rollback")
            throw error
        }
    }

    static func describe(_ error: any Error) -> String {
        if let e = error as? SQLiteError { return e.description }
        if let f = error as? LeaseFailure { return f.code.rawValue }
        if let b = error as? PreMigrationBackup.Failure { return b.description }
        return "unexpected error"
    }

    public func close() {
        lock.withLock { connection.close() }
    }

    /// Full `PRAGMA integrity_check` (slower than the startup `quick_check`).
    public func integrityCheck() throws -> [String] {
        try lock.withLock { try connection.query("PRAGMA integrity_check", operation: "integrity_check") { $0.text(0) } }
    }

    // MARK: - Transactions and audit

    /// M8-C: one locked write transaction for extensions in other files (AI history).
    func lockedWrite<T>(_ operation: String, _ body: (SQLiteConnection) throws -> T) throws -> T {
        try lock.withLock { try write(operation) { try body(connection) } }
    }

    func lockedRead<T>(_ body: (SQLiteConnection) throws -> T) throws -> T {
        try lock.withLock { try body(connection) }
    }

    private func write<T>(_ operation: String, _ body: () throws -> T) throws -> T {
        try connection.execute("BEGIN IMMEDIATE", operation: operation + ".begin")
        do {
            let result = try body()
            switch options.faults?.consumeWriteFailure(operation: operation) {
            case .io?:
                throw SQLiteError(kind: .ioError, code: 10, extendedCode: 10, operation: operation,
                                  message: "injected write failure")
            case .busy?:
                throw SQLiteError(kind: .busy, code: 5, extendedCode: 5, operation: operation, message: "injected busy")
            case nil: break
            }
            try connection.execute("COMMIT", operation: operation + ".commit")
            return result
        } catch {
            try? connection.execute("ROLLBACK", operation: operation + ".rollback")
            throw error
        }
    }

    /// One transaction: sequence high-water check (F-15), the mutation, then the idempotency record
    /// with the encoded response (F-03). Any failure rolls back all three.
    private func idempotentWrite<T>(_ operation: String, sessionId: String, _ ctx: IdempotencyContext?,
                                    encode: (T) throws -> String, now: Date, _ body: () throws -> T) throws -> T {
        try write(operation) {
            if let ctx { try advanceSequenceLocked(sessionId: sessionId, ctx) }
            let result = try body()
            if let ctx {
                try recordIdempotencyLocked(sessionId: sessionId, ctx, response: try encode(result), now: now)
            }
            return result
        }
    }

    private func advanceSequenceLocked(sessionId: String, _ ctx: IdempotencyContext) throws {
        guard ctx.sequence >= 1 else { throw LeaseFailure(.invalidParams, ["field": "sequence"]) }
        let session = try requireActiveSessionLocked(sessionId)
        if try count("SELECT COUNT(*) FROM idempotency WHERE session_id = ? AND request_id = ?",
                     [.text(sessionId), .text(ctx.requestId)]) > 0 {
            throw LeaseFailure(.idempotencyConflict, ["request_id": ctx.requestId])
        }
        let n = try connection.run("""
            UPDATE sessions SET last_request_seq = ? WHERE id = ? AND state = 'active' AND last_request_seq < ?
            """, [.int(ctx.sequence), .text(sessionId), .int(ctx.sequence)], operation: "session.sequence")
        guard n == 1 else {
            throw LeaseFailure(.requestSequenceStale, ["last": String(session.lastRequestSequence)])
        }
    }

    private func recordIdempotencyLocked(sessionId: String, _ ctx: IdempotencyContext, response: String,
                                         now: Date) throws {
        switch options.faults?.consumePoint("idempotency.record") {
        case .io?: throw SQLiteError(kind: .ioError, code: 10, extendedCode: 10, operation: "idempotency.record",
                                     message: "injected failure")
        case .busy?: throw SQLiteError(kind: .busy, code: 5, extendedCode: 5, operation: "idempotency.record",
                                       message: "injected busy")
        case nil: break
        }
        try connection.run("""
            INSERT INTO idempotency (session_id, request_id, method, params_digest, response, created_at_ms)
            VALUES (?, ?, ?, ?, ?, ?)
            """, [.text(sessionId), .text(ctx.requestId), .text(ctx.method), .text(ctx.paramsDigest), .text(response),
                  .int(now.milliseconds)], operation: "idempotency.put")
        try connection.run("""
            DELETE FROM idempotency WHERE session_id = ? AND id NOT IN
              (SELECT id FROM idempotency WHERE session_id = ? ORDER BY id DESC LIMIT ?)
            """, [.text(sessionId), .text(sessionId), .int(Int64(options.limits.maxIdempotencyEntriesPerSession))],
                           operation: "idempotency.prune")
    }

    private func audit(_ kind: String, subject: String?, reason: LeaseReasonCode?, detail: String?, now: Date) throws {
        try connection.run("INSERT INTO audit_events (at_ms, instance_id, kind, subject, reason, detail) VALUES (?, ?, ?, ?, ?, ?)",
                           [.int(now.milliseconds), .optional(instanceId), .text(kind), .optional(subject),
                            .optional(reason?.rawValue), .optional(detail)], operation: "audit")
        let last = connection.lastInsertRowID
        let cap = Int64(max(options.limits.maxAuditEvents, 100))
        if last % 64 == 0, last > cap {
            try connection.run("DELETE FROM audit_events WHERE seq <= ?", [.int(last - cap)], operation: "audit.prune")
        }
    }

    /// Records an event that is not part of a state transition (for example a rejected request).
    public func appendAudit(kind: String, subject: String?, reason: LeaseReasonCode?, detail: String?, now: Date) throws {
        try lock.withLock { try write("audit") { try audit(kind, subject: subject, reason: reason, detail: detail, now: now) } }
    }

    // MARK: - Row mapping

    private static let deviceSelect = """
        SELECT d.id, d.name, d.pool, d.ownership, d.device_type, d.runtime, d.fence_generation, d.enrolled_at_ms,
               a.state, a.reason, a.since_ms
        FROM managed_devices d JOIN device_availability a ON a.device_id = d.id
        """
    private static let leaseSelect = """
        SELECT id, device_id, session_id, project, epoch, fence, state, end_reason, created_at_ms, expires_at_ms,
               renewed_at_ms, ended_at_ms, ttl_ms, renew_count, queue_request_id, authority_instance_id FROM leases
        """
    private static let sessionSelect = """
        SELECT id, client_id, instance_id, token_hash, label, client_kind, bound, state, end_reason, created_at_ms,
               last_seen_at_ms, ended_at_ms, idle_timeout_ms, peer_pid, last_request_seq FROM sessions
        """
    private static let queueSelect = """
        SELECT seq, id, session_id, pool, project, ttl_ms, state, lease_id, enqueued_at_ms, wait_deadline_ms,
               ended_at_ms, end_reason FROM queue_requests
        """

    private static func mapDevice(_ r: SQLRow) throws -> ManagedDevice {
        guard let ownership = DeviceOwnership(rawValue: r.text(3)), let availability = DeviceAvailability(rawValue: r.text(8))
        else { throw LeaseFailure(.invariantViolation, ["device_id": r.text(0)]) }
        return ManagedDevice(id: r.text(0), name: r.text(1), pool: r.text(2), ownership: ownership,
                             deviceType: r.optionalText(4), runtime: r.optionalText(5), fenceGeneration: r.int(6),
                             availability: availability, availabilityReason: LeaseReasonCode(stored: r.text(9)),
                             availabilitySince: Date(milliseconds: r.int(10)), enrolledAt: Date(milliseconds: r.int(7)))
    }

    private static func mapLease(_ r: SQLRow) throws -> LeaseRecord {
        guard let state = LeaseState(rawValue: r.text(6)) else { throw LeaseFailure(.invariantViolation, ["lease_id": r.text(0)]) }
        return LeaseRecord(id: r.text(0), deviceId: r.text(1), sessionId: r.text(2), project: r.text(3), epoch: r.int(4),
                           fence: r.int(5), state: state, endReason: r.optionalText(7).map(LeaseReasonCode.init(stored:)),
                           createdAt: Date(milliseconds: r.int(8)), expiresAt: Date(milliseconds: r.int(9)),
                           renewedAt: r.optionalInt(10).map(Date.init(milliseconds:)),
                           endedAt: r.optionalInt(11).map(Date.init(milliseconds:)), ttlMilliseconds: r.int(12),
                           renewCount: r.int(13), queueRequestId: r.optionalText(14), authorityInstanceId: r.text(15))
    }

    private static func mapSession(_ r: SQLRow) throws -> (SessionRecord, String) {
        guard let state = SessionState(rawValue: r.text(7)) else {
            throw LeaseFailure(.invariantViolation, ["session_id": r.text(0)])
        }
        let record = SessionRecord(id: r.text(0), clientId: r.text(1), instanceId: r.text(2), label: r.optionalText(4),
                                   clientKind: r.text(5), boundToConnection: r.int(6) == 1, state: state,
                                   endReason: r.optionalText(8).map(LeaseReasonCode.init(stored:)),
                                   createdAt: Date(milliseconds: r.int(9)), lastSeenAt: Date(milliseconds: r.int(10)),
                                   endedAt: r.optionalInt(11).map(Date.init(milliseconds:)),
                                   idleTimeoutMilliseconds: r.int(12), peerPID: r.optionalInt(13).map { Int32(clamping: $0) },
                                   lastRequestSequence: r.int(14))
        return (record, r.text(3))
    }

    private static func mapQueue(_ r: SQLRow) throws -> QueueRecord {
        guard let state = QueueRequestState(rawValue: r.text(6)) else {
            throw LeaseFailure(.invariantViolation, ["queue_id": r.text(1)])
        }
        return QueueRecord(id: r.text(1), sequence: r.int(0), sessionId: r.text(2), pool: r.text(3), project: r.text(4),
                           ttlMilliseconds: r.int(5), state: state, leaseId: r.optionalText(7),
                           enqueuedAt: Date(milliseconds: r.int(8)), waitDeadlineAt: Date(milliseconds: r.int(9)),
                           endedAt: r.optionalInt(10).map(Date.init(milliseconds:)),
                           endReason: r.optionalText(11).map(LeaseReasonCode.init(stored:)))
    }

    // MARK: - Unlocked reads (callers hold `lock`)

    private func authorityLocked() throws -> AuthorityRecord {
        let rows = try connection.query("""
            SELECT namespace_id, namespace_kind, epoch, recovery_reason, recovery_since_ms FROM authority WHERE id = 1
            """, operation: "authority") { r -> AuthorityRecord in
            guard let kind = AuthorityNamespaceKind(rawValue: r.text(1)) else {
                throw LeaseFailure(.invariantViolation, ["table": "authority"])
            }
            return AuthorityRecord(namespaceId: r.text(0), namespaceKind: kind, epoch: r.int(2),
                                   recoveryReason: r.optionalText(3).map(LeaseReasonCode.init(stored:)),
                                   recoverySince: r.optionalInt(4).map(Date.init(milliseconds:)))
        }
        guard let first = rows.first else { throw LeaseFailure(.invariantViolation, ["table": "authority"]) }
        return first
    }

    private func deviceLocked(_ id: String) throws -> ManagedDevice? {
        try connection.query(Self.deviceSelect + " WHERE d.id = ?", [.text(id)], operation: "device", Self.mapDevice).first
    }

    private func leaseLocked(_ id: String) throws -> LeaseRecord? {
        try connection.query(Self.leaseSelect + " WHERE id = ?", [.text(id)], operation: "lease", Self.mapLease).first
    }

    private func sessionLocked(_ id: String) throws -> (SessionRecord, String)? {
        try connection.query(Self.sessionSelect + " WHERE id = ?", [.text(id)], operation: "session", Self.mapSession).first
    }

    private func queueLocked(_ id: String) throws -> QueueRecord? {
        try connection.query(Self.queueSelect + " WHERE id = ?", [.text(id)], operation: "queue", Self.mapQueue).first
    }

    private func count(_ sql: String, _ values: [SQLValue] = []) throws -> Int {
        Int(try connection.scalarInt(sql, values, operation: "count") ?? 0)
    }

    /// Test namespace only (synthetic fixtures and their test-only resolution).
    private func requireTestAuthority() throws -> AuthorityRecord {
        let auth = try authorityLocked()
        if auth.recoveryReason != nil { throw LeaseFailure(.recoveryMode, ["reason": auth.recoveryReason?.rawValue ?? ""]) }
        if auth.namespaceKind != .test { throw LeaseFailure(.notTestNamespace) }
        return auth
    }

    /// Mutations of the lease authority: any test namespace, or a default namespace whose persisted
    /// production activation includes `scope` (M4-B, checked inside the same transaction).
    private func requireWritableAuthority(scope: ProductionScope) throws -> AuthorityRecord {
        let auth = try authorityLocked()
        if auth.recoveryReason != nil { throw LeaseFailure(.recoveryMode, ["reason": auth.recoveryReason?.rawValue ?? ""]) }
        if auth.namespaceKind == .test { return auth }
        guard try activationLocked().allows(scope) else {
            throw LeaseFailure(.productionNotActivated, ["scope": scope.rawValue])
        }
        return auth
    }

    /// Default namespace only; never mutated through a test namespace.
    private func requireDefaultAuthority() throws -> AuthorityRecord {
        let auth = try authorityLocked()
        if auth.recoveryReason != nil { throw LeaseFailure(.recoveryMode, ["reason": auth.recoveryReason?.rawValue ?? ""]) }
        guard auth.namespaceKind == .default else { throw LeaseFailure(.namespaceMismatch, ["actual": "test"]) }
        return auth
    }

    private func activationLocked() throws -> ProductionActivation {
        guard let row = try connection.query(
            "SELECT enabled, scopes, changed_at_ms, approval_id FROM production_activation WHERE id = 1",
            operation: "activation", { r in
                ProductionActivation(enabled: r.int(0) == 1,
                                     scopes: r.text(1).split(separator: ",").compactMap { ProductionScope(rawValue: String($0)) },
                                     changedAt: r.optionalInt(2).map { Date(milliseconds: $0) },
                                     approvalId: r.optionalText(3))
            }).first else { return .disabled }
        return row
    }

    // MARK: - Public reads

    public func authority() throws -> AuthorityRecord { try lock.withLock { try authorityLocked() } }

    public func device(_ id: String) throws -> ManagedDevice? { try lock.withLock { try deviceLocked(id) } }

    public func devices() throws -> [ManagedDevice] {
        try lock.withLock {
            try connection.query(Self.deviceSelect + " ORDER BY d.pool, d.id", operation: "devices", Self.mapDevice)
        }
    }

    public func devices(in availability: DeviceAvailability) throws -> [ManagedDevice] {
        try lock.withLock {
            try connection.query(Self.deviceSelect + " WHERE a.state = ? ORDER BY d.id", [.text(availability.rawValue)],
                                 operation: "devices_in_state", Self.mapDevice)
        }
    }

    public func pools() throws -> [PoolRecord] {
        try lock.withLock {
            try connection.query("""
                SELECT p.name,
                  (SELECT COUNT(*) FROM managed_devices d WHERE d.pool = p.name),
                  (SELECT COUNT(*) FROM managed_devices d JOIN device_availability a ON a.device_id = d.id
                     WHERE d.pool = p.name AND a.state = 'available'),
                  (SELECT COUNT(*) FROM queue_requests q WHERE q.pool = p.name AND q.state = 'waiting')
                FROM pools p ORDER BY p.name
                """, operation: "pools") { r in
                PoolRecord(name: r.text(0), deviceCount: Int(r.int(1)), availableCount: Int(r.int(2)),
                           waitingCount: Int(r.int(3)))
            }
        }
    }

    public func lease(_ id: String) throws -> LeaseRecord? { try lock.withLock { try leaseLocked(id) } }

    public func leases(state: LeaseState? = nil, sessionId: String? = nil, deviceId: String? = nil,
                       limit: Int) throws -> [LeaseRecord] {
        var clauses: [String] = []
        var values: [SQLValue] = []
        if let state { clauses.append("state = ?"); values.append(.text(state.rawValue)) }
        if let sessionId { clauses.append("session_id = ?"); values.append(.text(sessionId)) }
        if let deviceId { clauses.append("device_id = ?"); values.append(.text(deviceId)) }
        let whereSQL = clauses.isEmpty ? "" : " WHERE " + clauses.joined(separator: " AND ")
        values.append(.int(Int64(min(max(limit, 1), options.limits.maxListLimit))))
        return try lock.withLock {
            try connection.query(Self.leaseSelect + whereSQL + " ORDER BY created_at_ms DESC, id LIMIT ?", values,
                                 operation: "leases", Self.mapLease)
        }
    }

    public func session(_ id: String) throws -> SessionRecord? { try lock.withLock { try sessionLocked(id)?.0 } }

    /// The session and its token hash (for authentication by the daemon only; never sent to clients).
    public func sessionCredentials(_ id: String) throws -> (SessionRecord, String)? {
        try lock.withLock { try sessionLocked(id) }
    }

    public func sessions(state: SessionState? = nil, limit: Int) throws -> [SessionRecord] {
        var values: [SQLValue] = []
        var whereSQL = ""
        if let state { whereSQL = " WHERE state = ?"; values.append(.text(state.rawValue)) }
        values.append(.int(Int64(min(max(limit, 1), options.limits.maxListLimit))))
        return try lock.withLock {
            try connection.query(Self.sessionSelect + whereSQL + " ORDER BY created_at_ms DESC, id LIMIT ?", values,
                                 operation: "sessions") { try Self.mapSession($0).0 }
        }
    }

    public func queueRequest(_ id: String) throws -> QueueRecord? { try lock.withLock { try queueLocked(id) } }

    public func queueRequests(state: QueueRequestState? = nil, limit: Int) throws -> [QueueRecord] {
        var values: [SQLValue] = []
        var whereSQL = ""
        if let state { whereSQL = " WHERE state = ?"; values.append(.text(state.rawValue)) }
        values.append(.int(Int64(min(max(limit, 1), options.limits.maxListLimit))))
        return try lock.withLock {
            try connection.query(Self.queueSelect + whereSQL + " ORDER BY seq LIMIT ?", values, operation: "queue",
                                 Self.mapQueue)
        }
    }

    public func auditEvents(subject: String? = nil, limit: Int) throws -> [AuditEvent] {
        var values: [SQLValue] = []
        var whereSQL = ""
        if let subject { whereSQL = " WHERE subject = ?"; values.append(.text(subject)) }
        values.append(.int(Int64(min(max(limit, 1), options.limits.maxListLimit))))
        return try lock.withLock {
            try connection.query("SELECT seq, at_ms, instance_id, kind, subject, reason, detail FROM audit_events"
                                 + whereSQL + " ORDER BY seq DESC LIMIT ?", values, operation: "audit_list") { r in
                AuditEvent(sequence: r.int(0), at: Date(milliseconds: r.int(1)), instanceId: r.optionalText(2),
                           kind: r.text(3), subject: r.optionalText(4),
                           reason: r.optionalText(5).map(LeaseReasonCode.init(stored:)), detail: r.optionalText(6))
            }
        }
    }

    public func ownershipEvidence(deviceId: String) throws -> [String] {
        try lock.withLock {
            try connection.query("SELECT kind, detail FROM ownership_evidence WHERE device_id = ? ORDER BY seq",
                                 [.text(deviceId)], operation: "evidence") { "\($0.text(0)):\($0.text(1))" }
        }
    }

    public func statistics() throws -> StoreStatistics {
        try lock.withLock {
            let pageCount = try connection.scalarInt("PRAGMA page_count") ?? 0
            let pageSize = try connection.scalarInt("PRAGMA page_size") ?? 0
            let mode = try connection.scalarText("PRAGMA journal_mode") ?? "unknown"
            let version = try connection.scalarInt("PRAGMA user_version") ?? 0
            let attributes = try? FileManager.default.attributesOfItem(atPath: path + "-wal")
            let walSize = (attributes?[.size] as? NSNumber)?.int64Value
            return StoreStatistics(
                schemaVersion: version, journalMode: mode, pageCount: pageCount, pageSize: pageSize,
                databaseBytes: pageCount * pageSize, walBytes: walSize,
                managedDevices: try count("SELECT COUNT(*) FROM managed_devices"),
                activeLeases: try count("SELECT COUNT(*) FROM leases WHERE state = 'active'"),
                totalLeases: try count("SELECT COUNT(*) FROM leases"),
                activeSessions: try count("SELECT COUNT(*) FROM sessions WHERE state = 'active'"),
                waitingQueueRequests: try count("SELECT COUNT(*) FROM queue_requests WHERE state = 'waiting'"),
                auditEvents: try count("SELECT COUNT(*) FROM audit_events"))
        }
    }

    // MARK: - Invariants and recovery

    public func invariantViolations() throws -> [InvariantViolation] {
        try lock.withLock { try invariantViolationsLocked() }
    }

    private func invariantViolationsLocked() throws -> [InvariantViolation] {
        let authority = try authorityLocked()
        let devices = try connection.query(Self.deviceSelect, operation: "inv.devices", Self.mapDevice)
        let active = try connection.query(Self.leaseSelect + " WHERE state = 'active'", operation: "inv.leases", Self.mapLease)
        let sessions = try connection.query(
            Self.sessionSelect + " WHERE id IN (SELECT session_id FROM leases WHERE state = 'active')",
            operation: "inv.sessions") { try Self.mapSession($0).0 }
        var maxFence: [String: Int64] = [:]
        for (device, fence) in try connection.query("SELECT device_id, MAX(fence) FROM leases GROUP BY device_id",
                                                     operation: "inv.fence", { ($0.text(0), $0.int(1)) }) {
            maxFence[device] = fence
        }
        let evidence = Set(try connection.query("SELECT DISTINCT device_id FROM ownership_evidence",
                                                operation: "inv.evidence") { $0.text(0) })
        let missing = try connection.query("""
            SELECT q.id FROM queue_requests q WHERE q.state = 'granted'
              AND (q.lease_id IS NULL OR NOT EXISTS (SELECT 1 FROM leases l WHERE l.id = q.lease_id))
            """, operation: "inv.queue") { $0.text(0) }
        return InvariantChecker.check(authority: authority, devices: devices, activeLeases: active, sessions: sessions,
                                      maxFenceByDevice: maxFence, devicesWithEvidence: evidence,
                                      grantedQueueWithoutLease: missing)
    }

    /// Persists recovery mode. Leases, devices and evidence are left exactly as they are (preserved for
    /// diagnosis); the daemon reports managed devices as effectively quarantined. Returns false if
    /// the flag could not be written (the caller keeps recovery in memory).
    @discardableResult
    public func enterRecovery(_ reason: LeaseReasonCode, detail: String, now: Date) -> Bool {
        lock.withLock {
            do {
                try write("recovery.enter") {
                    try connection.run("""
                        UPDATE authority SET recovery_reason = COALESCE(recovery_reason, ?),
                          recovery_since_ms = COALESCE(recovery_since_ms, ?), updated_at_ms = ? WHERE id = 1
                        """, [.text(reason.rawValue), .int(now.milliseconds), .int(now.milliseconds)], operation: "recovery.flag")
                    try audit("recovery.entered", subject: nil, reason: reason, detail: String(detail.prefix(500)), now: now)
                }
                return true
            } catch {
                return false
            }
        }
    }

    public struct RecoveryAcknowledgement: Codable, Sendable, Hashable {
        public var previousReason: LeaseReasonCode?
        public var newEpoch: Int64
        public var leasesRevoked: Int
        public var sessionsEnded: Int
        public var queueRequestsCancelled: Int
        public var devicesQuarantined: Int
        public var remainingViolations: [InvariantViolation]
    }

    /// Explicit, offline recovery acknowledgement (`loadviand recover --acknowledge`). Not automatic and
    /// not destructive: rows are kept, active leases are ended as `revoked_recovery`, every managed
    /// device becomes `quarantined` (no automatic reassignment), fencing generations are raised to at
    /// least the highest recorded fence, and the epoch increases so every old token is stale.
    public func acknowledgeRecovery(now: Date) throws -> RecoveryAcknowledgement {
        try lock.withLock {
            let integrity = try connection.query("PRAGMA integrity_check", operation: "recover.integrity") { $0.text(0) }
            guard integrity == ["ok"] else { throw LeaseFailure(.integrityCheckFailed) }
            let ms = now.milliseconds
            var ack = try write("recovery.acknowledge") { () -> RecoveryAcknowledgement in
                let before = try authorityLocked()
                let leases = try connection.run("""
                    UPDATE leases SET state = 'ended', end_reason = 'revoked_recovery', ended_at_ms = ? WHERE state = 'active'
                    """, [.int(ms)], operation: "recover.leases")
                let sessions = try connection.run("""
                    UPDATE sessions SET state = 'authority_lost', end_reason = 'revoked_recovery', ended_at_ms = ?
                    WHERE state = 'active'
                    """, [.int(ms)], operation: "recover.sessions")
                let queue = try connection.run("""
                    UPDATE queue_requests SET state = 'cancelled', end_reason = 'revoked_recovery', ended_at_ms = ?
                    WHERE state = 'waiting'
                    """, [.int(ms)], operation: "recover.queue")
                let devices = try connection.run("""
                    UPDATE device_availability SET state = 'quarantined', reason = 'revoked_recovery', since_ms = ?,
                      reconcile_attempts = 0 WHERE state <> 'quarantined'
                    """, [.int(ms)], operation: "recover.devices")
                try connection.run("""
                    UPDATE managed_devices SET fence_generation = MAX(fence_generation,
                      (SELECT COALESCE(MAX(l.fence), 0) FROM leases l WHERE l.device_id = managed_devices.id))
                    """, operation: "recover.fences")
                try connection.run("""
                    UPDATE authority SET epoch = epoch + 1, recovery_reason = NULL, recovery_since_ms = NULL,
                      updated_at_ms = ? WHERE id = 1
                    """, [.int(ms)], operation: "recover.epoch")
                try audit("recovery.acknowledged", subject: nil, reason: .recoveryAcknowledged,
                          detail: "previous=\(before.recoveryReason?.rawValue ?? "none") leases=\(leases) devices=\(devices)",
                          now: now)
                return RecoveryAcknowledgement(previousReason: before.recoveryReason, newEpoch: before.epoch + 1,
                                               leasesRevoked: leases, sessionsEnded: sessions,
                                               queueRequestsCancelled: queue, devicesQuarantined: devices,
                                               remainingViolations: [])
            }
            ack.remainingViolations = try invariantViolationsLocked()
            if let first = ack.remainingViolations.first {
                _ = try? write("recovery.reenter") {
                    try connection.run("UPDATE authority SET recovery_reason = ?, recovery_since_ms = ? WHERE id = 1",
                                       [.text(first.recoveryReason.rawValue), .int(ms)], operation: "recover.reenter")
                }
            }
            return ack
        }
    }

    // MARK: - Daemon instances and restart reconciliation

    /// Registers a new daemon instance. Authority never survives a restart: every session of an
    /// earlier instance ends as `authority_lost`, its leases end as `authority_lost_restart` and their
    /// devices move to `reconciling` (never directly to `available`).
    public func registerInstance(id: String, pid: Int32, bootSession: String?, now: Date) throws -> RestartSummary {
        try lock.withLock {
            let summary = try write("instance.register") { () -> RestartSummary in
                let previous = try connection.query("""
                    SELECT id, boot_session, clean_shutdown, stopped_at_ms FROM daemon_instances
                    ORDER BY started_at_ms DESC, id DESC LIMIT 1
                    """, operation: "instance.previous") { r in
                    (r.text(0), r.optionalText(1), r.int(2) == 1, r.optionalInt(3))
                }.first
                try connection.run("""
                    INSERT INTO daemon_instances (id, pid, boot_session, started_at_ms, stopped_at_ms, clean_shutdown)
                    VALUES (?, ?, ?, ?, NULL, 0)
                    """, [.text(id), .int(Int64(pid)), .optional(bootSession), .int(now.milliseconds)],
                                   operation: "instance.insert")
                if let previous, previous.3 == nil {
                    // The previous instance never recorded a stop: it crashed or was killed.
                    try connection.run("UPDATE daemon_instances SET stopped_at_ms = ?, clean_shutdown = 0 WHERE id = ?",
                                       [.int(now.milliseconds), .text(previous.0)], operation: "instance.mark_unclean")
                }
                var sessionsEnded = 0
                var leasesEnded = 0
                var queueEnded = 0
                let stale = try connection.query(Self.sessionSelect + " WHERE state = 'active' AND instance_id <> ?",
                                                 [.text(id)], operation: "instance.stale") { try Self.mapSession($0).0 }
                for s in stale {
                    let r = try endSessionLocked(s.id, state: .authorityLost, reason: .authorityLostRestart, now: now)
                    sessionsEnded += 1
                    leasesEnded += r.leases
                    queueEnded += r.queue
                }
                // Orphans (active lease without an active session) cannot exist under the invariants;
                // end them conservatively if they do.
                for lease in try connection.query(Self.leaseSelect + """
                     WHERE state = 'active' AND session_id NOT IN (SELECT id FROM sessions WHERE state = 'active')
                    """, operation: "instance.orphans", Self.mapLease) {
                    try endLeaseLocked(lease, reason: .authorityLostRestart, now: now)
                    leasesEnded += 1
                }
                var bootChanged: Bool?
                if let oldBoot = previous?.1, let newBoot = bootSession { bootChanged = oldBoot != newBoot }
                let summary = RestartSummary(previousInstanceId: previous?.0,
                                             previousShutdownClean: previous.map { $0.2 && $0.3 != nil },
                                             bootSessionChanged: bootChanged, sessionsEnded: sessionsEnded,
                                             leasesEnded: leasesEnded, queueRequestsExpired: queueEnded)
                instanceId = id
                try audit("daemon.started", subject: id, reason: leasesEnded > 0 ? .authorityLostRestart : nil,
                          detail: "previous_clean=\(summary.previousShutdownClean.map { String($0) } ?? "none") "
                              + "boot_changed=\(bootChanged.map { String($0) } ?? "unknown") "
                              + "sessions_ended=\(sessionsEnded) leases_ended=\(leasesEnded)", now: now)
                return summary
            }
            instanceId = id
            return summary
        }
    }

    /// Tests only: a second connection of the same daemon instance (multi-connection race tests).
    /// Never registers or ends anything.
    func adoptInstanceForTesting(_ id: String) { lock.withLock { instanceId = id } }

    public func markInstanceStopped(id: String, clean: Bool, now: Date) throws {
        try lock.withLock {
            try write("instance.stop") {
                try connection.run("UPDATE daemon_instances SET stopped_at_ms = ?, clean_shutdown = ? WHERE id = ?",
                                   [.int(now.milliseconds), .int(clean ? 1 : 0), .text(id)], operation: "instance.stop")
                try audit("daemon.stopped", subject: id, reason: nil, detail: "clean=\(clean)", now: now)
            }
        }
    }

    // MARK: - Fixture enrollment (test namespace only)

    /// Enrolls synthetic fixture devices. Idempotent: existing devices keep their availability and
    /// fence (a restart never resets a quarantined device to available).
    public func enrollFixture(_ specs: [FixtureDeviceSpec], now: Date) throws -> Int {
        try lock.withLock {
            try write("fixture.enroll") {
                _ = try requireTestAuthority()
                var added = 0
                let ms = now.milliseconds
                for spec in specs {
                    guard LeaseIdentifiers.isSafeToken(spec.id), LeaseIdentifiers.isSafeToken(spec.pool),
                          LeaseIdentifiers.isSafeDisplayName(spec.name) else {
                        throw LeaseFailure(.invalidIdentifier, ["field": "fixture"])
                    }
                    if let existing = try deviceLocked(spec.id) {
                        guard existing.pool == spec.pool else { throw LeaseFailure(.invalidParams, ["device_id": spec.id]) }
                        continue
                    }
                    try connection.run("INSERT OR IGNORE INTO pools (name, created_at_ms) VALUES (?, ?)",
                                       [.text(spec.pool), .int(ms)], operation: "fixture.pool")
                    try connection.run("""
                        INSERT INTO managed_devices (id, name, pool, ownership, device_type, runtime, fence_generation, enrolled_at_ms)
                        VALUES (?, ?, ?, 'synthetic_fixture', ?, ?, 0, ?)
                        """, [.text(spec.id), .text(spec.name), .text(spec.pool), .optional(spec.deviceType),
                              .optional(spec.runtime), .int(ms)], operation: "fixture.device")
                    try connection.run("""
                        INSERT INTO device_availability (device_id, state, reason, since_ms, reconcile_attempts)
                        VALUES (?, 'available', 'fixture_enrolled', ?, 0)
                        """, [.text(spec.id), .int(ms)], operation: "fixture.availability")
                    try connection.run("""
                        INSERT INTO ownership_evidence (device_id, kind, detail, recorded_at_ms)
                        VALUES (?, 'synthetic_fixture', 'enrolled_by_test_fixture', ?)
                        """, [.text(spec.id), .int(ms)], operation: "fixture.evidence")
                    try audit("device.enrolled", subject: spec.id, reason: .fixtureEnrolled, detail: "pool=\(spec.pool)", now: now)
                    added += 1
                }
                return added
            }
        }
    }

    // MARK: - Sessions

    public struct PeerIdentity: Sendable, Hashable {
        public var uid: UInt32
        public var pid: Int32?
        public var pidStartMicroseconds: Int64?

        public init(uid: UInt32, pid: Int32?, pidStartMicroseconds: Int64?) {
            self.uid = uid
            self.pid = pid
            self.pidStartMicroseconds = pidStartMicroseconds
        }
    }

    public func openSession(instanceId: String, clientKind: String, label: String?, bound: Bool, peer: PeerIdentity,
                            tokenHash: String, idleTimeoutMilliseconds: Int64, now: Date) throws -> SessionRecord {
        try lock.withLock {
            try write("session.open") {
                let active = try count("SELECT COUNT(*) FROM sessions WHERE state = 'active'")
                guard active < options.limits.maxActiveSessions else {
                    throw LeaseFailure(.sessionLimit, ["max": String(options.limits.maxActiveSessions)])
                }
                let ms = now.milliseconds
                var clientId: String?
                if let pid = peer.pid, let start = peer.pidStartMicroseconds {
                    clientId = try connection.scalarText("SELECT id FROM clients WHERE uid = ? AND pid = ? AND pid_start_us = ?",
                                                         [.int(Int64(peer.uid)), .int(Int64(pid)), .int(start)],
                                                         operation: "client.find")
                }
                if clientId == nil {
                    let id = LeaseIdentifiers.generate(prefix: LeaseIdentifiers.clientPrefix)
                    try connection.run("""
                        INSERT INTO clients (id, uid, pid, pid_start_us, kind, first_seen_at_ms) VALUES (?, ?, ?, ?, ?, ?)
                        """, [.text(id), .int(Int64(peer.uid)), .optional(peer.pid.map { Int64($0) }),
                              .optional(peer.pidStartMicroseconds), .text(clientKind), .int(ms)], operation: "client.insert")
                    clientId = id
                }
                let sessionId = LeaseIdentifiers.generate(prefix: LeaseIdentifiers.sessionPrefix)
                try connection.run("""
                    INSERT INTO sessions (id, client_id, instance_id, token_hash, label, client_kind, bound, state, end_reason,
                      created_at_ms, last_seen_at_ms, ended_at_ms, idle_timeout_ms, peer_pid)
                    VALUES (?, ?, ?, ?, ?, ?, ?, 'active', NULL, ?, ?, NULL, ?, ?)
                    """, [.text(sessionId), .text(clientId ?? ""), .text(instanceId), .text(tokenHash), .optional(label),
                          .text(clientKind), .int(bound ? 1 : 0), .int(ms), .int(ms), .int(idleTimeoutMilliseconds),
                          .optional(peer.pid.map { Int64($0) })], operation: "session.insert")
                try audit("session.opened", subject: sessionId, reason: nil,
                          detail: "bound=\(bound) kind=\(clientKind) pid=\(peer.pid.map { String($0) } ?? "unknown")", now: now)
                guard let created = try sessionLocked(sessionId)?.0 else { throw LeaseFailure(.internalError) }
                return created
            }
        }
    }

    public func touchSession(_ id: String, now: Date) throws {
        try lock.withLock {
            _ = try write("session.touch") {
                try connection.run("UPDATE sessions SET last_seen_at_ms = ? WHERE id = ? AND state = 'active'",
                                   [.int(now.milliseconds), .text(id)], operation: "session.touch")
            }
        }
    }

    public struct SessionEndResult: Sendable, Hashable {
        public var ended: Bool
        public var leases: Int
        public var queue: Int
        public var affectedPools: [String]
    }

    @discardableResult
    public func endSession(_ id: String, state: SessionState, reason: LeaseReasonCode, now: Date) throws -> SessionEndResult {
        try lock.withLock {
            try write("session.end") { try endSessionLocked(id, state: state, reason: reason, now: now) }
        }
    }

    private func endSessionLocked(_ id: String, state: SessionState, reason: LeaseReasonCode,
                                  now: Date) throws -> SessionEndResult {
        precondition(state != .active)
        let ms = now.milliseconds
        let changed = try connection.run("""
            UPDATE sessions SET state = ?, end_reason = ?, ended_at_ms = ? WHERE id = ? AND state = 'active'
            """, [.text(state.rawValue), .text(reason.rawValue), .int(ms), .text(id)], operation: "session.end")
        guard changed == 1 else { return SessionEndResult(ended: false, leases: 0, queue: 0, affectedPools: []) }
        var pools: Set<String> = []
        let active = try connection.query(Self.leaseSelect + " WHERE session_id = ? AND state = 'active'", [.text(id)],
                                          operation: "session.leases", Self.mapLease)
        for lease in active {
            try endLeaseLocked(lease, reason: reason, now: now)
            if let d = try deviceLocked(lease.deviceId) { pools.insert(d.pool) }
        }
        let queue = try connection.run("""
            UPDATE queue_requests SET state = 'cancelled', end_reason = ?, ended_at_ms = ? WHERE session_id = ? AND state = 'waiting'
            """, [.text(reason.rawValue), .int(ms), .text(id)], operation: "session.queue")
        try connection.run("DELETE FROM idempotency WHERE session_id = ?", [.text(id)], operation: "session.idempotency")
        try audit("session.ended", subject: id, reason: reason,
                  detail: "state=\(state.rawValue) leases=\(active.count) queue=\(queue)", now: now)
        return SessionEndResult(ended: true, leases: active.count, queue: queue, affectedPools: pools.sorted())
    }

    // MARK: - Leases

    private func endLeaseLocked(_ lease: LeaseRecord, reason: LeaseReasonCode, now: Date) throws {
        let ms = now.milliseconds
        let n = try connection.run("""
            UPDATE leases SET state = 'ended', end_reason = ?, ended_at_ms = ? WHERE id = ? AND state = 'active'
            """, [.text(reason.rawValue), .int(ms), .text(lease.id)], operation: "lease.end")
        guard n == 1 else { throw LeaseFailure(.leaseNotActive, ["lease_id": lease.id]) }
        // Released or expired is never "available": the device must be reconciled first.
        let m = try connection.run("""
            UPDATE device_availability SET state = 'reconciling', reason = ?, since_ms = ?, reconcile_attempts = 0
            WHERE device_id = ? AND state = 'leased'
            """, [.text(reason.rawValue), .int(ms), .text(lease.deviceId)], operation: "lease.end.device")
        guard m == 1 else { throw LeaseFailure(.invariantViolation, ["device_id": lease.deviceId]) }
        try audit("lease.ended", subject: lease.id, reason: reason,
                  detail: "device=\(lease.deviceId) fence=\(lease.fence) session=\(lease.sessionId)", now: now)
    }

    private func grantLocked(device: ManagedDevice, sessionId: String, project: String, ttlMilliseconds: Int64,
                             authority: AuthorityRecord, queueRequestId: String?, now: Date) throws -> (LeaseRecord, FencingToken) {
        guard let instanceId, !instanceId.isEmpty else { throw LeaseFailure(.staleAuthorityInstance) }
        let ms = now.milliseconds
        let fence = device.fenceGeneration + 1
        let f = try connection.run("UPDATE managed_devices SET fence_generation = ? WHERE id = ? AND fence_generation = ?",
                                   [.int(fence), .text(device.id), .int(device.fenceGeneration)], operation: "grant.fence")
        guard f == 1 else { throw LeaseFailure(.staleFence, ["device_id": device.id]) }
        let a = try connection.run("""
            UPDATE device_availability SET state = 'leased', reason = 'lease_granted', since_ms = ?, reconcile_attempts = 0
            WHERE device_id = ? AND state = 'available'
            """, [.int(ms), .text(device.id)], operation: "grant.availability")
        guard a == 1 else { throw LeaseFailure(.deviceNotAvailable, ["device_id": device.id]) }
        let leaseId = LeaseIdentifiers.generate(prefix: LeaseIdentifiers.leasePrefix)
        try connection.run("""
            INSERT INTO leases (id, device_id, session_id, project, epoch, fence, state, end_reason, created_at_ms,
              expires_at_ms, renewed_at_ms, ended_at_ms, ttl_ms, renew_count, queue_request_id, authority_instance_id)
            VALUES (?, ?, ?, ?, ?, ?, 'active', NULL, ?, ?, NULL, NULL, ?, 0, ?, ?)
            """, [.text(leaseId), .text(device.id), .text(sessionId), .text(project), .int(authority.epoch), .int(fence),
                  .int(ms), .int(ms + ttlMilliseconds), .int(ttlMilliseconds), .optional(queueRequestId),
                  .text(instanceId)],
                           operation: "grant.insert")
        try audit("lease.granted", subject: leaseId, reason: .leaseGranted,
                  detail: "device=\(device.id) fence=\(fence) epoch=\(authority.epoch) session=\(sessionId)", now: now)
        guard let lease = try leaseLocked(leaseId) else { throw LeaseFailure(.internalError) }
        return (lease, FencingToken(namespaceId: authority.namespaceId, authorityInstanceId: instanceId,
                                    epoch: authority.epoch, deviceId: device.id, generation: fence))
    }

    /// `excluding`: available devices without fresh idle evidence (M4-B real devices); never granted.
    private func firstAvailableLocked(pool: String, excluding: Set<String> = []) throws -> ManagedDevice? {
        try connection.query(Self.deviceSelect + " WHERE d.pool = ? AND a.state = 'available' ORDER BY d.id",
                             [.text(pool)], operation: "available", Self.mapDevice).first { !excluding.contains($0.id) }
    }

    private func requireActiveSessionLocked(_ id: String) throws -> SessionRecord {
        guard let session = try sessionLocked(id)?.0 else { throw LeaseFailure(.sessionNotFound) }
        guard session.state == .active else {
            throw LeaseFailure(.sessionNotActive, ["state": session.state.rawValue])
        }
        return session
    }

    /// Grants or enqueues. With `idempotency`, the sequence check, the mutation and the recorded
    /// response (`encode`) commit in one transaction (F-03): a failed record leaves no mutation.
    public func acquire(_ request: AcquireRequest, idempotency: IdempotencyContext? = nil,
                        encode: (AcquireOutcome) throws -> String = { _ in "" }, now: Date) throws -> AcquireOutcome {
        try lock.withLock {
            try idempotentWrite("lease.acquire", sessionId: request.sessionId, idempotency, encode: encode,
                                now: now) { () -> AcquireOutcome in
                let authority = try requireWritableAuthority(scope: .simulators)
                _ = try requireActiveSessionLocked(request.sessionId)
                let held = try count("SELECT COUNT(*) FROM leases WHERE session_id = ? AND state = 'active'",
                                     [.text(request.sessionId)])
                guard held < options.limits.maxLeasesPerSession else {
                    throw LeaseFailure(.leaseLimit, ["max": String(options.limits.maxLeasesPerSession)])
                }
                if let deviceId = request.deviceId {
                    guard let device = try deviceLocked(deviceId) else {
                        throw LeaseFailure(.deviceNotManaged, ["device_id": deviceId])
                    }
                    let waiting = try count("SELECT COUNT(*) FROM queue_requests WHERE pool = ? AND state = 'waiting'",
                                            [.text(device.pool)])
                    guard QueueRules.directAcquireAllowed(waitingInPool: waiting) else {
                        throw LeaseFailure(.queueHasWaiters, ["pool": device.pool, "waiting": String(waiting)])
                    }
                    guard device.availability.isGrantable else {
                        throw LeaseFailure(.deviceNotAvailable, ["device_id": deviceId,
                                                                  "availability": device.availability.rawValue])
                    }
                    guard !request.unverified.contains(deviceId) else {
                        throw LeaseFailure(.deviceUnverified, ["device_id": deviceId])
                    }
                    let (lease, token) = try grantLocked(device: device, sessionId: request.sessionId,
                                                         project: request.project, ttlMilliseconds: request.ttlMilliseconds,
                                                         authority: authority, queueRequestId: nil, now: now)
                    return .granted(lease, token)
                }
                guard let pool = request.pool else { throw LeaseFailure(.invalidParams, ["field": "pool"]) }
                guard try count("SELECT COUNT(*) FROM pools WHERE name = ?", [.text(pool)]) == 1 else {
                    throw LeaseFailure(.poolNotFound, ["pool": pool])
                }
                let waiting = try count("SELECT COUNT(*) FROM queue_requests WHERE pool = ? AND state = 'waiting'",
                                        [.text(pool)])
                if !QueueRules.directAcquireAllowed(waitingInPool: waiting) {
                    guard request.wait else {
                        throw LeaseFailure(.queueHasWaiters, ["pool": pool, "waiting": String(waiting)])
                    }
                    return .queued(try enqueueLocked(request, pool: pool, now: now))
                }
                guard let device = try firstAvailableLocked(pool: pool, excluding: request.unverified) else {
                    guard request.wait else { throw LeaseFailure(.noDeviceAvailable, ["pool": pool]) }
                    return .queued(try enqueueLocked(request, pool: pool, now: now))
                }
                let (lease, token) = try grantLocked(device: device, sessionId: request.sessionId, project: request.project,
                                                     ttlMilliseconds: request.ttlMilliseconds, authority: authority,
                                                     queueRequestId: nil, now: now)
                return .granted(lease, token)
            }
        }
    }

    private func enqueueLocked(_ request: AcquireRequest, pool: String, now: Date) throws -> QueueRecord {
        if let existing = try connection.query(Self.queueSelect + " WHERE session_id = ? AND pool = ? AND state = 'waiting'",
                                               [.text(request.sessionId), .text(pool)], operation: "queue.duplicate",
                                               Self.mapQueue).first {
            return existing // duplicate request from the same session: same queue position
        }
        let inPool = try count("SELECT COUNT(*) FROM queue_requests WHERE pool = ? AND state = 'waiting'", [.text(pool)])
        guard inPool < options.limits.maxQueueLengthPerPool else {
            throw LeaseFailure(.queueFull, ["pool": pool, "max": String(options.limits.maxQueueLengthPerPool)])
        }
        let bySession = try count("SELECT COUNT(*) FROM queue_requests WHERE session_id = ? AND state = 'waiting'",
                                  [.text(request.sessionId)])
        guard bySession < options.limits.maxWaitingPerSession else {
            throw LeaseFailure(.queueFull, ["session_max": String(options.limits.maxWaitingPerSession)])
        }
        let id = LeaseIdentifiers.generate(prefix: LeaseIdentifiers.queuePrefix)
        let ms = now.milliseconds
        try connection.run("""
            INSERT INTO queue_requests (id, session_id, pool, project, ttl_ms, state, lease_id, enqueued_at_ms,
              wait_deadline_ms, ended_at_ms, end_reason) VALUES (?, ?, ?, ?, ?, 'waiting', NULL, ?, ?, NULL, NULL)
            """, [.text(id), .text(request.sessionId), .text(pool), .text(request.project), .int(request.ttlMilliseconds),
                  .int(ms), .int(ms + request.waitMilliseconds)], operation: "queue.insert")
        try audit("queue.enqueued", subject: id, reason: nil, detail: "pool=\(pool) session=\(request.sessionId)", now: now)
        guard let record = try queueLocked(id) else { throw LeaseFailure(.internalError) }
        return record
    }

    /// Grants the head of `pool`'s FIFO queue if a device is available. Waiting requests whose session
    /// is no longer active are cancelled on the way (they can never be served).
    ///
    /// C-001/C-003: `authorize` is consulted for the exact head request selected inside the grant
    /// transaction, immediately before a device is taken. `.end` ends that request (no lease, no fence)
    /// and moves on to the next head; `.stop` grants nothing and leaves every request untouched.
    /// There is no default: a caller cannot grant from the queue without deciding per request.
    public func grantNextQueued(pool: String, now: Date, excluding unverified: Set<String> = [],
                                authorize: (QueueRecord) -> QueueGrantDecision)
        throws -> (QueueRecord, LeaseRecord, FencingToken)? {
        try lock.withLock {
            try write("queue.grant") { () -> (QueueRecord, LeaseRecord, FencingToken)? in
                let authority = try authorityLocked()
                let activated = authority.namespaceKind == .test ? true : try activationLocked().allows(.simulators)
                guard authority.recoveryReason == nil, activated else { return nil }
                for _ in 0..<(options.limits.maxQueueLengthPerPool + 1) {
                    guard let head = try connection.query(Self.queueSelect + " WHERE pool = ? AND state = 'waiting' ORDER BY seq LIMIT 1",
                                                          [.text(pool)], operation: "queue.head", Self.mapQueue).first
                    else { return nil }
                    switch authorize(head) {
                    case .grant:
                        break
                    case .stop:
                        return nil
                    case .end(let state, let reason):
                        precondition(state == .expired || state == .cancelled)
                        let n = try connection.run("""
                            UPDATE queue_requests SET state = ?, end_reason = ?, ended_at_ms = ?
                            WHERE id = ? AND state = 'waiting'
                            """, [.text(state.rawValue), .text(reason.rawValue), .int(now.milliseconds), .text(head.id)],
                                                   operation: "queue.refuse")
                        guard n == 1 else { throw LeaseFailure(.internalError) }
                        try audit("queue.ended", subject: head.id, reason: reason, detail: "state=\(state.rawValue)", now: now)
                        continue
                    }
                    let session = try sessionLocked(head.sessionId)?.0
                    let held = try count("SELECT COUNT(*) FROM leases WHERE session_id = ? AND state = 'active'",
                                         [.text(head.sessionId)])
                    if session?.state != .active || held >= options.limits.maxLeasesPerSession {
                        let reason: LeaseReasonCode = session?.state != .active ? .sessionNotActive : .leaseLimit
                        try connection.run("""
                            UPDATE queue_requests SET state = 'cancelled', end_reason = ?, ended_at_ms = ?
                            WHERE id = ? AND state = 'waiting'
                            """, [.text(reason.rawValue), .int(now.milliseconds), .text(head.id)], operation: "queue.skip")
                        try audit("queue.cancelled", subject: head.id, reason: reason, detail: nil, now: now)
                        continue
                    }
                    guard let device = try firstAvailableLocked(pool: pool, excluding: unverified) else { return nil }
                    let (lease, token) = try grantLocked(device: device, sessionId: head.sessionId, project: head.project,
                                                         ttlMilliseconds: head.ttlMilliseconds, authority: authority,
                                                         queueRequestId: head.id, now: now)
                    let n = try connection.run("""
                        UPDATE queue_requests SET state = 'granted', lease_id = ?, ended_at_ms = ?, end_reason = 'queue_granted'
                        WHERE id = ? AND state = 'waiting'
                        """, [.text(lease.id), .int(now.milliseconds), .text(head.id)], operation: "queue.granted")
                    guard n == 1 else { throw LeaseFailure(.internalError) }
                    guard let updated = try queueLocked(head.id) else { throw LeaseFailure(.internalError) }
                    return (updated, lease, token)
                }
                return nil
            }
        }
    }

    public func endQueueRequest(_ id: String, sessionId: String?, state: QueueRequestState, reason: LeaseReasonCode,
                                idempotency: IdempotencyContext? = nil, encode: (QueueRecord) throws -> String = { _ in "" },
                                now: Date) throws -> QueueRecord {
        precondition(state == .cancelled || state == .expired)
        return try lock.withLock {
            try idempotentWrite("queue.end", sessionId: sessionId ?? "", sessionId == nil ? nil : idempotency,
                                encode: encode, now: now) {
                guard let q = try queueLocked(id) else { throw LeaseFailure(.queueNotFound) }
                if let sessionId, q.sessionId != sessionId { throw LeaseFailure(.queueNotFound) }
                guard q.state == .waiting else { throw LeaseFailure(.queueNotWaiting, ["state": q.state.rawValue]) }
                try connection.run("""
                    UPDATE queue_requests SET state = ?, end_reason = ?, ended_at_ms = ? WHERE id = ? AND state = 'waiting'
                    """, [.text(state.rawValue), .text(reason.rawValue), .int(now.milliseconds), .text(id)],
                                   operation: "queue.end")
                try audit("queue.ended", subject: id, reason: reason, detail: "state=\(state.rawValue)", now: now)
                guard let updated = try queueLocked(id) else { throw LeaseFailure(.internalError) }
                return updated
            }
        }
    }

    /// Renewal needs the production scope; a surrender (`requireScope: false`) only gives authority
    /// back and stays possible after a deactivation.
    private func validatedLeaseLocked(sessionId: String, leaseId: String, token: FencingToken, requireScope: Bool = true)
        throws -> (LeaseRecord, AuthorityRecord) {
        let authority: AuthorityRecord
        if requireScope {
            authority = try requireWritableAuthority(scope: .simulators)
        } else {
            authority = try authorityLocked()
            if authority.recoveryReason != nil { throw LeaseFailure(.recoveryMode) }
        }
        guard let lease = try leaseLocked(leaseId) else { throw LeaseFailure(.leaseNotFound) }
        guard let device = try deviceLocked(lease.deviceId) else {
            throw LeaseFailure(.invariantViolation, ["device_id": lease.deviceId])
        }
        if let failure = FenceValidation.validate(lease: lease, device: device, authority: authority,
                                                  currentInstanceId: instanceId ?? "", sessionId: sessionId,
                                                  presented: token) {
            throw failure
        }
        _ = try requireActiveSessionLocked(sessionId)
        return (lease, authority)
    }

    /// Read-only fence, lease and session validation (`lease.validate`). Returns the lease.
    public func validateLease(sessionId: String, leaseId: String, token: FencingToken) throws -> LeaseRecord {
        try lock.withLock {
            let authority = try authorityLocked()
            if authority.recoveryReason != nil { throw LeaseFailure(.recoveryMode) }
            guard let lease = try leaseLocked(leaseId) else { throw LeaseFailure(.leaseNotFound) }
            guard let device = try deviceLocked(lease.deviceId) else {
                throw LeaseFailure(.invariantViolation, ["device_id": lease.deviceId])
            }
            if let failure = FenceValidation.validate(lease: lease, device: device, authority: authority,
                                                      currentInstanceId: instanceId ?? "", sessionId: sessionId,
                                                      presented: token) {
                throw failure
            }
            _ = try requireActiveSessionLocked(sessionId)
            return lease
        }
    }

    public func renew(sessionId: String, leaseId: String, token: FencingToken, ttlMilliseconds: Int64,
                      idempotency: IdempotencyContext? = nil, encode: (LeaseRecord) throws -> String = { _ in "" },
                      now: Date) throws -> LeaseRecord {
        try lock.withLock {
            try idempotentWrite("lease.renew", sessionId: sessionId, idempotency, encode: encode, now: now) {
                let (lease, _) = try validatedLeaseLocked(sessionId: sessionId, leaseId: leaseId, token: token)
                let ms = now.milliseconds
                let n = try connection.run("""
                    UPDATE leases SET expires_at_ms = ?, renewed_at_ms = ?, ttl_ms = ?, renew_count = renew_count + 1
                    WHERE id = ? AND state = 'active' AND fence = ?
                    """, [.int(ms + ttlMilliseconds), .int(ms), .int(ttlMilliseconds), .text(lease.id), .int(lease.fence)],
                                           operation: "lease.renew")
                guard n == 1 else { throw LeaseFailure(.leaseNotActive) }
                try audit("lease.renewed", subject: lease.id, reason: nil, detail: "ttl_ms=\(ttlMilliseconds)", now: now)
                guard let updated = try leaseLocked(lease.id) else { throw LeaseFailure(.internalError) }
                return updated
            }
        }
    }

    public func release(sessionId: String, leaseId: String, token: FencingToken, idempotency: IdempotencyContext? = nil,
                        encode: (LeaseRecord) throws -> String = { _ in "" }, now: Date) throws -> LeaseRecord {
        try lock.withLock {
            try idempotentWrite("lease.release", sessionId: sessionId, idempotency, encode: encode, now: now) {
                let (lease, _) = try validatedLeaseLocked(sessionId: sessionId, leaseId: leaseId, token: token,
                                                          requireScope: false)
                try endLeaseLocked(lease, reason: .leaseReleased, now: now)
                guard let updated = try leaseLocked(lease.id) else { throw LeaseFailure(.internalError) }
                return updated
            }
        }
    }

    /// Ends an active lease for a daemon-side reason (expiry, holder lost). Returns nil if the lease
    /// was not active any more.
    public func endLease(_ leaseId: String, reason: LeaseReasonCode, now: Date) throws -> LeaseRecord? {
        try lock.withLock {
            try write("lease.end") { () -> LeaseRecord? in
                guard let lease = try leaseLocked(leaseId), lease.state == .active else { return nil }
                try endLeaseLocked(lease, reason: reason, now: now)
                return try leaseLocked(leaseId)
            }
        }
    }

    // MARK: - Availability transitions (reconciliation)

    /// Compare-and-set availability transition, validated against `AvailabilityTransitions`.
    @discardableResult
    public func transition(deviceId: String, from: DeviceAvailability, to: DeviceAvailability, reason: LeaseReasonCode,
                           now: Date) throws -> Bool {
        guard AvailabilityTransitions.canTransition(from: from, to: to) else {
            throw LeaseFailure(.invariantViolation, ["from": from.rawValue, "to": to.rawValue])
        }
        return try lock.withLock {
            try write("availability.transition") {
                let n = try connection.run("""
                    UPDATE device_availability SET state = ?, reason = ?, since_ms = ?, reconcile_attempts = 0
                    WHERE device_id = ? AND state = ?
                    """, [.text(to.rawValue), .text(reason.rawValue), .int(now.milliseconds), .text(deviceId),
                          .text(from.rawValue)], operation: "availability.transition")
                if n == 1 {
                    try audit("device.availability", subject: deviceId, reason: reason,
                              detail: "from=\(from.rawValue) to=\(to.rawValue)", now: now)
                }
                return n == 1
            }
        }
    }

    public func recordReconcileAttempt(deviceId: String, observation: WorkloadObservation, now: Date) throws {
        try lock.withLock {
            try write("availability.attempt") {
                try connection.run("""
                    UPDATE device_availability SET reconcile_attempts = reconcile_attempts + 1 WHERE device_id = ?
                      AND state = 'reconciling'
                    """, [.text(deviceId)], operation: "availability.attempt")
                try audit("device.reconcile_check", subject: deviceId, reason: nil,
                          detail: "workload=\(observation.rawValue)", now: now)
            }
        }
    }

    /// Test namespace only: an explicit, per-device action that returns a quarantined synthetic
    /// device to `available`. There is no equivalent for real devices in Phase 04.
    public func resolveQuarantineForTest(deviceId: String, now: Date) throws -> ManagedDevice {
        try lock.withLock {
            try write("quarantine.resolve_test") {
                _ = try requireTestAuthority()
                guard let device = try deviceLocked(deviceId) else { throw LeaseFailure(.deviceNotManaged) }
                guard device.availability == .quarantined else {
                    throw LeaseFailure(.deviceNotAvailable, ["availability": device.availability.rawValue])
                }
                try connection.run("""
                    UPDATE device_availability SET state = 'available', reason = 'quarantine_resolved_test', since_ms = ?,
                      reconcile_attempts = 0 WHERE device_id = ? AND state = 'quarantined'
                    """, [.int(now.milliseconds), .text(deviceId)], operation: "quarantine.resolve")
                try audit("device.quarantine_resolved", subject: deviceId, reason: .quarantineResolvedTest, detail: nil,
                          now: now)
                guard let updated = try deviceLocked(deviceId) else { throw LeaseFailure(.internalError) }
                return updated
            }
        }
    }

    // MARK: - Cleanup operations (M7-B.1, D-150)

    /// Every stored (executing or uncertain) cleanup operation.
    public func cleanupOperations() throws -> [CleanupOperationRow] {
        try lock.withLock {
            try connection.query("""
                SELECT id, kind, target, plan_id, operation, state, generation, app_instance_id, owner_pid, owner_start_us,
                       uncertain_reason, created_at_ms, updated_at_ms, root_dev, root_ino, target_dev, target_ino
                FROM cleanup_operations ORDER BY created_at_ms, id LIMIT 64
                """, operation: "cleanup.list") { r in
                var row = CleanupOperationRow(id: r.text(0), kind: r.text(1), target: r.text(2), planId: r.text(3),
                                              operation: r.text(4), state: r.text(5), generation: r.text(6),
                                              appInstanceId: r.text(7), ownerPid: r.optionalInt(8).map { Int32(clamping: $0) },
                                              ownerStartMicroseconds: r.optionalInt(9), uncertainReason: r.optionalText(10),
                                              createdAt: Date(milliseconds: r.int(11)), updatedAt: Date(milliseconds: r.int(12)))
                if let rd = r.optionalInt(13), let ri = r.optionalInt(14), let td = r.optionalInt(15), let ti = r.optionalInt(16) {
                    row.identity = CleanupOperationRow.Identity(rootDevice: UInt64(bitPattern: rd), rootInode: UInt64(bitPattern: ri),
                                                                targetDevice: UInt64(bitPattern: td),
                                                                targetInode: UInt64(bitPattern: ti))
                }
                return row
            }
        }
    }

    private func wantedVersion() throws -> Int64 {
        let known = StoreSchema.unfencedOperations.map { "'\($0)'" }.joined(separator: ", ")
        let foreign = try connection.scalarInt("SELECT COUNT(*) FROM cleanup_operations WHERE operation NOT IN (\(known))",
                                               operation: "fence.count") ?? 0
        return foreign > 0 ? StoreSchema.fencedVersion : StoreSchema.currentVersion
    }

    /// In the caller's transaction, so that a row and its fence appear and disappear together.
    private func updateDowngradeFence() throws {
        let wanted = try wantedVersion()
        guard try connection.scalarInt("PRAGMA user_version", operation: "fence.version") != wanted else { return }
        if wanted == StoreSchema.fencedVersion {
            _ = try connection.run("INSERT OR REPLACE INTO schema_meta (key, value) VALUES (?, ?)",
                                   [.text(StoreSchema.fenceKey), .text(StoreSchema.fenceValue)], operation: "fence.set")
        } else {
            _ = try connection.run("DELETE FROM schema_meta WHERE key = ?", [.text(StoreSchema.fenceKey)], operation: "fence.clear")
        }
        try connection.execute("PRAGMA user_version = \(wanted)", operation: "fence.user_version")
    }

    private func alignDowngradeFence() throws {
        try lock.withLock {
            guard try connection.scalarInt("PRAGMA user_version", operation: "fence.version") != wantedVersion() else { return }
            try write("fence.align") { try updateDowngradeFence() }
        }
    }

    /// Whether older binaries are locked out because an operation is unresolved (D-224).
    public func isDowngradeFenced() throws -> Bool {
        try lock.withLock { try connection.scalarInt("PRAGMA user_version", operation: "fence.read") == StoreSchema.fencedVersion }
    }

    /// Inserts or replaces one cleanup operation (one transaction).
    public func saveCleanupOperation(_ row: CleanupOperationRow) throws {
        try lock.withLock {
            try write("cleanup.save") {
                _ = try connection.run("""
                    INSERT OR REPLACE INTO cleanup_operations (id, kind, target, plan_id, operation, state, generation,
                      app_instance_id, owner_pid, owner_start_us, uncertain_reason, created_at_ms, updated_at_ms,
                      root_dev, root_ino, target_dev, target_ino)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """, [.text(row.id), .text(row.kind), .text(row.target), .text(row.planId), .text(row.operation),
                          .text(row.state), .text(row.generation), .text(row.appInstanceId),
                          row.ownerPid.map { .int(Int64($0)) } ?? .null, row.ownerStartMicroseconds.map { .int($0) } ?? .null,
                          row.uncertainReason.map { .text($0) } ?? .null, .int(row.createdAt.milliseconds),
                          .int(row.updatedAt.milliseconds),
                          row.identity.map { .int(Int64(bitPattern: $0.rootDevice)) } ?? .null,
                          row.identity.map { .int(Int64(bitPattern: $0.rootInode)) } ?? .null,
                          row.identity.map { .int(Int64(bitPattern: $0.targetDevice)) } ?? .null,
                          row.identity.map { .int(Int64(bitPattern: $0.targetInode)) } ?? .null], operation: "cleanup.save")
                try updateDowngradeFence()
            }
        }
    }

    /// Removes one cleanup operation; false when it was not stored.
    @discardableResult
    public func deleteCleanupOperation(_ id: String) throws -> Bool {
        try lock.withLock {
            try write("cleanup.delete") {
                let removed = try connection.run("DELETE FROM cleanup_operations WHERE id = ?", [.text(id)], operation: "cleanup.delete") > 0
                try updateDowngradeFence()
                return removed
            }
        }
    }

    // MARK: - Production activation and enrolled real devices (M4-B, default namespace)

    public func activation() throws -> ProductionActivation {
        try lock.withLock {
            guard try authorityLocked().namespaceKind == .default else { return .disabled }
            return try activationLocked()
        }
    }

    /// Persists the activation decided through the trusted approval surface. Deactivation stops new
    /// grants and admissions; held leases can still be surrendered and expire normally.
    public func setActivation(enabled: Bool, scopes: [ProductionScope], approvalId: String, now: Date) throws
        -> ProductionActivation {
        try lock.withLock {
            try write("production.activation") {
                _ = try requireDefaultAuthority()
                let list = enabled ? Array(Set(scopes)).sorted() : []
                try connection.run("""
                    UPDATE production_activation SET enabled = ?, scopes = ?, changed_at_ms = ?, approval_id = ? WHERE id = 1
                    """, [.int(enabled ? 1 : 0), .text(list.map(\.rawValue).joined(separator: ",")), .int(now.milliseconds),
                          .text(approvalId)], operation: "production.activation")
                try audit("production.activation", subject: approvalId,
                          reason: enabled ? .productionActivated : .productionDeactivated,
                          detail: "scopes=\(list.map(\.rawValue).joined(separator: "+"))", now: now)
                return try activationLocked()
            }
        }
    }

    /// Enrolls an existing real device by its exact UDID after an explicit user approval. Never
    /// infers ownership from names. The device starts `reconciling`: it becomes `available` only
    /// after positive idle evidence. A previously unenrolled device is re-enrolled the same way.
    public func enrollUserDevice(udid: String, name: String, pool: String, deviceType: String?, runtime: String?,
                                 approvalId: String, now: Date) throws -> ManagedDevice {
        try lock.withLock {
            try write("device.enroll_user") {
                _ = try requireDefaultAuthority()
                _ = try requireWritableAuthority(scope: .simulators)
                guard let uuid = UUID(uuidString: udid), uuid.uuidString == udid,
                      LeaseIdentifiers.isSafeToken(pool), LeaseIdentifiers.isSafeDisplayName(name) else {
                    throw LeaseFailure(.invalidIdentifier, ["field": "device_id"])
                }
                let ms = now.milliseconds
                if let existing = try deviceLocked(udid) {
                    guard existing.ownership == .userEnrolled, existing.availability == .unavailable,
                          existing.pool == pool else {
                        throw LeaseFailure(.deviceStateConflict, ["availability": existing.availability.rawValue])
                    }
                    try connection.run("""
                        UPDATE device_availability SET state = 'reconciling', reason = 'user_enrolled', since_ms = ?,
                          reconcile_attempts = 0 WHERE device_id = ? AND state = 'unavailable'
                        """, [.int(ms), .text(udid)], operation: "device.reenroll")
                } else {
                    try connection.run("INSERT OR IGNORE INTO pools (name, created_at_ms) VALUES (?, ?)",
                                       [.text(pool), .int(ms)], operation: "device.pool")
                    try connection.run("""
                        INSERT INTO managed_devices (id, name, pool, ownership, device_type, runtime, fence_generation, enrolled_at_ms)
                        VALUES (?, ?, ?, 'user_enrolled', ?, ?, 0, ?)
                        """, [.text(udid), .text(name), .text(pool), .optional(deviceType), .optional(runtime), .int(ms)],
                                       operation: "device.insert")
                    try connection.run("""
                        INSERT INTO device_availability (device_id, state, reason, since_ms, reconcile_attempts)
                        VALUES (?, 'reconciling', 'user_enrolled', ?, 0)
                        """, [.text(udid), .int(ms)], operation: "device.availability")
                }
                try connection.run("""
                    INSERT INTO ownership_evidence (device_id, kind, detail, recorded_at_ms) VALUES (?, 'user_approval', ?, ?)
                    """, [.text(udid), .text(approvalId), .int(ms)], operation: "device.evidence")
                try audit("device.enrolled", subject: udid, reason: .userEnrolled, detail: "pool=\(pool) approval=\(approvalId)",
                          now: now)
                guard let device = try deviceLocked(udid) else { throw LeaseFailure(.internalError) }
                return device
            }
        }
    }

    /// Ends management of an enrolled device that holds no lease (`unavailable`, never granted again
    /// until re-enrolled). Rows and evidence are kept (append-only history).
    public func unenrollUserDevice(udid: String, approvalId: String, now: Date) throws -> ManagedDevice {
        try lock.withLock {
            try write("device.unenroll_user") {
                _ = try requireDefaultAuthority()
                guard let device = try deviceLocked(udid), device.ownership == .userEnrolled else {
                    throw LeaseFailure(.deviceNotManaged, ["device_id": udid])
                }
                guard [.available, .reconciling, .quarantined].contains(device.availability) else {
                    throw LeaseFailure(.deviceStateConflict, ["availability": device.availability.rawValue])
                }
                try connection.run("""
                    UPDATE device_availability SET state = 'unavailable', reason = 'device_unenrolled', since_ms = ?,
                      reconcile_attempts = 0 WHERE device_id = ? AND state = ?
                    """, [.int(now.milliseconds), .text(udid), .text(device.availability.rawValue)], operation: "device.unenroll")
                try audit("device.unenrolled", subject: udid, reason: .deviceUnenrolled, detail: "approval=\(approvalId)",
                          now: now)
                guard let updated = try deviceLocked(udid) else { throw LeaseFailure(.internalError) }
                return updated
            }
        }
    }

    /// User-approved quarantine resolution for an enrolled device: back to `reconciling`, so it is
    /// granted again only after positive idle evidence (never straight to `available`).
    public func resolveQuarantineUser(udid: String, approvalId: String, now: Date) throws -> ManagedDevice {
        try lock.withLock {
            try write("quarantine.resolve_user") {
                _ = try requireDefaultAuthority()
                _ = try requireWritableAuthority(scope: .simulators)
                guard let device = try deviceLocked(udid), device.ownership == .userEnrolled else {
                    throw LeaseFailure(.deviceNotManaged, ["device_id": udid])
                }
                guard device.availability == .quarantined else {
                    throw LeaseFailure(.deviceStateConflict, ["availability": device.availability.rawValue])
                }
                try connection.run("""
                    UPDATE device_availability SET state = 'reconciling', reason = 'quarantine_resolved_user', since_ms = ?,
                      reconcile_attempts = 0 WHERE device_id = ? AND state = 'quarantined'
                    """, [.int(now.milliseconds), .text(udid)], operation: "quarantine.resolve_user")
                try audit("device.quarantine_resolved", subject: udid, reason: .quarantineResolvedUser,
                          detail: "approval=\(approvalId)", now: now)
                guard let updated = try deviceLocked(udid) else { throw LeaseFailure(.internalError) }
                return updated
            }
        }
    }

    // MARK: - Idempotency

    public struct IdempotentEntry: Sendable, Hashable {
        public var method: String
        public var paramsDigest: String
        public var response: String
    }

    public func idempotentResponse(sessionId: String, requestId: String) throws -> IdempotentEntry? {
        try lock.withLock {
            try connection.query("""
                SELECT method, params_digest, response FROM idempotency WHERE session_id = ? AND request_id = ?
                """, [.text(sessionId), .text(requestId)], operation: "idempotency.get") {
                IdempotentEntry(method: $0.text(0), paramsDigest: $0.text(1), response: $0.text(2))
            }.first
        }
    }

    public func recordIdempotentResponse(sessionId: String, requestId: String, method: String, paramsDigest: String,
                                         response: String, now: Date) throws {
        try lock.withLock {
            try write("idempotency.put") {
                try connection.run("""
                    INSERT OR IGNORE INTO idempotency (session_id, request_id, method, params_digest, response, created_at_ms)
                    VALUES (?, ?, ?, ?, ?, ?)
                    """, [.text(sessionId), .text(requestId), .text(method), .text(paramsDigest), .text(response),
                          .int(now.milliseconds)], operation: "idempotency.put")
                try connection.run("""
                    DELETE FROM idempotency WHERE session_id = ? AND id NOT IN
                      (SELECT id FROM idempotency WHERE session_id = ? ORDER BY id DESC LIMIT ?)
                    """, [.text(sessionId), .text(sessionId), .int(Int64(options.limits.maxIdempotencyEntriesPerSession))],
                                   operation: "idempotency.prune")
            }
        }
    }
}

extension Date {
    public var milliseconds: Int64 { Int64((timeIntervalSince1970 * 1_000).rounded()) }
    public init(milliseconds: Int64) { self.init(timeIntervalSince1970: Double(milliseconds) / 1_000) }
}

/// Per-request decision of the lease authority at the queue grant boundary (C-001, C-003).
public enum QueueGrantDecision: Sendable, Hashable {
    /// The request is still authorized: grant it if a device is available.
    case grant
    /// The request can never be served (expired wait, missing deadline, expired session): end it.
    case end(QueueRequestState, LeaseReasonCode)
    /// No grant may happen now (for example shutdown): grant nothing, change nothing.
    case stop
}

/// Non-mutating namespace preflight for an existing store (C-002).
///
/// The original files are only ever read through `O_RDONLY | O_NOFOLLOW` descriptors: the main
/// database, its `-wal` (committed but uncheckpointed transactions) and a `-journal` are copied into a
/// private temporary directory, and SQLite opens the copy only. The original is never handed to SQLite
/// here, so neither the database nor its `-wal`/`-shm` sidecars can be created, recovered, checkpointed
/// or truncated by the check. Identity (presence, device, inode, size, mtime, ctime) of every file is
/// compared before and after the copy; any change, unreadable file or non-regular node fails closed.
enum NamespacePreflight {
    enum Outcome: Sendable, Hashable {
        /// A database without any table (user_version 0): no namespace exists yet.
        case empty
        case namespace(AuthorityNamespaceKind)
        case failed(LeaseReasonCode, String)
    }

    struct FileIdentity: Hashable {
        var device: Int64
        var inode: UInt64
        var size: Int64
        var mtime: Int
        var mtimeNanoseconds: Int
        var ctime: Int
        var ctimeNanoseconds: Int
    }

    static let sidecarSuffixes = ["", "-wal", "-journal"]
    static let copyBufferBytes = 1 << 16

    /// nil: absent. Throws for anything that is not a regular file (symlink, directory, ...).
    static func identity(_ path: String) throws -> FileIdentity? {
        var st = stat()
        if lstat(path, &st) != 0 {
            if errno == ENOENT { return nil }
            throw PreflightError("stat_failed")
        }
        guard st.st_mode & S_IFMT == S_IFREG else { throw PreflightError("not_regular_file") }
        return FileIdentity(device: Int64(st.st_dev), inode: UInt64(st.st_ino), size: Int64(st.st_size),
                            mtime: st.st_mtimespec.tv_sec, mtimeNanoseconds: st.st_mtimespec.tv_nsec,
                            ctime: st.st_ctimespec.tv_sec, ctimeNanoseconds: st.st_ctimespec.tv_nsec)
    }

    struct PreflightError: Error {
        var detail: String
        init(_ detail: String) { self.detail = detail }
    }

    /// Copies `source` (read-only, no-follow) to a new private file `target`.
    static func copy(_ source: String, to target: String, expected: FileIdentity) throws {
        let input = open(source, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard input >= 0 else { throw PreflightError("open_failed") }
        defer { close(input) }
        var st = stat()
        guard fstat(input, &st) == 0, st.st_mode & S_IFMT == S_IFREG, UInt64(st.st_ino) == expected.inode,
              Int64(st.st_dev) == expected.device else { throw PreflightError("file_replaced") }
        let output = open(target, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard output >= 0 else { throw PreflightError("snapshot_create_failed") }
        defer { close(output) }
        var buffer = [UInt8](repeating: 0, count: copyBufferBytes)
        while true {
            let n = buffer.withUnsafeMutableBytes { read(input, $0.baseAddress, copyBufferBytes) }
            if n == 0 { break }
            guard n > 0 else { throw PreflightError("read_failed") }
            var written = 0
            while written < n {
                let w = buffer.withUnsafeBytes { write(output, $0.baseAddress! + written, n - written) }
                guard w > 0 else { throw PreflightError("snapshot_write_failed") }
                written += w
            }
        }
    }

    static func run(databasePath path: String) -> Outcome {
        var template = Array((NSTemporaryDirectory() + "loadvian-preflight.XXXXXX").utf8CString)
        guard let created = template.withUnsafeMutableBufferPointer({ mkdtemp($0.baseAddress!) }) else {
            return .failed(.storeUnavailable, "snapshot_directory_failed")
        }
        let directory = String(cString: created)
        defer { try? FileManager.default.removeItem(atPath: directory) } // our private snapshot only
        let snapshot = directory + "/snapshot.sqlite3"
        do {
            let before = try sidecarSuffixes.map { try identity(path + $0) }
            guard before[0] != nil else { throw PreflightError("database_missing") }
            for (suffix, id) in zip(sidecarSuffixes, before) {
                if let id { try copy(path + suffix, to: snapshot + suffix, expected: id) }
            }
            let after = try sidecarSuffixes.map { try identity(path + $0) }
            guard before == after else { throw PreflightError("store_changed_during_snapshot") }
        } catch let e as PreflightError {
            return .failed(.storeUnavailable, e.detail)
        } catch {
            return .failed(.storeUnavailable, "snapshot_failed")
        }
        do {
            let conn = try SQLiteConnection(path: snapshot, create: false)
            defer { conn.close() }
            let version = try conn.scalarInt("PRAGMA user_version", operation: "preflight.user_version") ?? 0
            let tables = try conn.query("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'",
                                        operation: "preflight.tables") { $0.text(0) }
            if version == 0, tables.isEmpty { return .empty }
            guard tables.contains("authority"),
                  let stored = try conn.scalarText("SELECT namespace_kind FROM authority WHERE id = 1",
                                                   operation: "preflight.namespace"),
                  let kind = AuthorityNamespaceKind(rawValue: stored) else {
                return .failed(.unsupportedSchema, "namespace_unavailable")
            }
            return .namespace(kind)
        } catch let e as SQLiteError {
            return .failed(e.kind == .notADatabase || e.kind == .corrupt ? .storeCorrupt : .storeUnavailable,
                           "snapshot_unreadable")
        } catch {
            return .failed(.storeUnavailable, "snapshot_unreadable")
        }
    }
}

