/// Versioned SQLite schema for the Phase 04 authority store. Only Phase 04 tables exist here
/// (no build slots, no admission or scheduling tables). Timestamps are wall-clock milliseconds
/// since 1970 and are informational; monotonic deadlines are never persisted.
enum StoreSchema {
    static let currentVersion: Int64 = 6

    /// Downgrade fence (M9-R1, D-224). While the ledger holds a row that schema 6 binaries before M9 cannot
    /// interpret, the store carries this `user_version`: v1.2.0 rc2 and older then refuse it as newer, unchanged,
    /// instead of leasing a simulator whose optimization is unresolved. Same tables as schema 6; reserved for this
    /// purpose (the next real schema is 8). `fenceKey` in `schema_meta` tells it from an unknown schema 7.
    static let fencedVersion: Int64 = 7
    static let fenceKey = "downgrade_fence"
    static let fenceValue = "unresolved_operation"
    /// `cleanup_operations.operation` values every schema 6 binary understands.
    static let unfencedOperations = ["trash_derived_data", "delete_unavailable_simulator"]
    static let applicationTag = "simulator-resource-manager.authority"

    /// Applied inside one transaction on a fresh database.
    static let v1: [String] = [
        """
        CREATE TABLE schema_meta (
          key TEXT PRIMARY KEY,
          value TEXT NOT NULL
        ) WITHOUT ROWID
        """,
        """
        CREATE TABLE authority (
          id INTEGER PRIMARY KEY CHECK (id = 1),
          namespace_id TEXT NOT NULL,
          namespace_kind TEXT NOT NULL CHECK (namespace_kind IN ('default', 'test')),
          epoch INTEGER NOT NULL CHECK (epoch >= 1),
          recovery_reason TEXT,
          recovery_since_ms INTEGER,
          updated_at_ms INTEGER NOT NULL
        )
        """,
        """
        CREATE TRIGGER authority_epoch_never_decreases BEFORE UPDATE OF epoch ON authority
        WHEN NEW.epoch < OLD.epoch BEGIN SELECT RAISE(ABORT, 'epoch_regression'); END
        """,
        """
        CREATE TRIGGER authority_namespace_immutable BEFORE UPDATE OF namespace_id, namespace_kind ON authority
        WHEN NEW.namespace_id <> OLD.namespace_id OR NEW.namespace_kind <> OLD.namespace_kind
        BEGIN SELECT RAISE(ABORT, 'namespace_immutable'); END
        """,
        """
        CREATE TABLE daemon_instances (
          id TEXT PRIMARY KEY,
          pid INTEGER NOT NULL,
          boot_session TEXT,
          started_at_ms INTEGER NOT NULL,
          stopped_at_ms INTEGER,
          clean_shutdown INTEGER NOT NULL DEFAULT 0 CHECK (clean_shutdown IN (0, 1))
        ) WITHOUT ROWID
        """,
        """
        CREATE TABLE clients (
          id TEXT PRIMARY KEY,
          uid INTEGER NOT NULL,
          pid INTEGER,
          pid_start_us INTEGER,
          kind TEXT NOT NULL,
          first_seen_at_ms INTEGER NOT NULL
        ) WITHOUT ROWID
        """,
        """
        CREATE TABLE sessions (
          id TEXT PRIMARY KEY,
          client_id TEXT NOT NULL REFERENCES clients(id),
          instance_id TEXT NOT NULL REFERENCES daemon_instances(id),
          token_hash TEXT NOT NULL,
          label TEXT,
          client_kind TEXT NOT NULL,
          bound INTEGER NOT NULL CHECK (bound IN (0, 1)),
          state TEXT NOT NULL CHECK (state IN ('active', 'closed', 'expired', 'holder_lost', 'authority_lost')),
          end_reason TEXT,
          created_at_ms INTEGER NOT NULL,
          last_seen_at_ms INTEGER NOT NULL,
          ended_at_ms INTEGER,
          idle_timeout_ms INTEGER NOT NULL CHECK (idle_timeout_ms > 0),
          peer_pid INTEGER,
          CHECK ((state = 'active' AND ended_at_ms IS NULL) OR (state <> 'active' AND ended_at_ms IS NOT NULL))
        ) WITHOUT ROWID
        """,
        """
        CREATE TRIGGER sessions_never_reactivate BEFORE UPDATE OF state ON sessions
        WHEN OLD.state <> 'active' AND NEW.state = 'active' BEGIN SELECT RAISE(ABORT, 'session_reactivation'); END
        """,
        """
        CREATE TABLE pools (
          name TEXT PRIMARY KEY,
          created_at_ms INTEGER NOT NULL
        ) WITHOUT ROWID
        """,
        """
        CREATE TABLE managed_devices (
          id TEXT PRIMARY KEY,
          name TEXT NOT NULL,
          pool TEXT NOT NULL REFERENCES pools(name),
          ownership TEXT NOT NULL CHECK (ownership IN ('synthetic_fixture')),
          device_type TEXT,
          runtime TEXT,
          fence_generation INTEGER NOT NULL DEFAULT 0 CHECK (fence_generation >= 0),
          enrolled_at_ms INTEGER NOT NULL
        ) WITHOUT ROWID
        """,
        """
        CREATE TRIGGER fence_never_decreases BEFORE UPDATE OF fence_generation ON managed_devices
        WHEN NEW.fence_generation < OLD.fence_generation BEGIN SELECT RAISE(ABORT, 'fence_regression'); END
        """,
        """
        CREATE TABLE device_availability (
          device_id TEXT PRIMARY KEY REFERENCES managed_devices(id),
          state TEXT NOT NULL CHECK (state IN ('available', 'reserved', 'leased', 'reconciling', 'quarantined', 'unavailable')),
          reason TEXT NOT NULL,
          since_ms INTEGER NOT NULL,
          reconcile_attempts INTEGER NOT NULL DEFAULT 0
        ) WITHOUT ROWID
        """,
        """
        CREATE TABLE queue_requests (
          seq INTEGER PRIMARY KEY AUTOINCREMENT,
          id TEXT NOT NULL UNIQUE,
          session_id TEXT NOT NULL REFERENCES sessions(id),
          pool TEXT NOT NULL REFERENCES pools(name),
          project TEXT NOT NULL,
          ttl_ms INTEGER NOT NULL CHECK (ttl_ms > 0),
          state TEXT NOT NULL CHECK (state IN ('waiting', 'granted', 'cancelled', 'expired')),
          lease_id TEXT,
          enqueued_at_ms INTEGER NOT NULL,
          wait_deadline_ms INTEGER NOT NULL,
          ended_at_ms INTEGER,
          end_reason TEXT
        )
        """,
        "CREATE UNIQUE INDEX queue_one_waiting_per_session_pool ON queue_requests(session_id, pool) WHERE state = 'waiting'",
        "CREATE INDEX queue_waiting_by_pool ON queue_requests(pool, seq) WHERE state = 'waiting'",
        """
        CREATE TABLE leases (
          id TEXT PRIMARY KEY,
          device_id TEXT NOT NULL REFERENCES managed_devices(id),
          session_id TEXT NOT NULL REFERENCES sessions(id),
          project TEXT NOT NULL,
          epoch INTEGER NOT NULL CHECK (epoch >= 1),
          fence INTEGER NOT NULL CHECK (fence >= 1),
          state TEXT NOT NULL CHECK (state IN ('active', 'ended')),
          end_reason TEXT,
          created_at_ms INTEGER NOT NULL,
          expires_at_ms INTEGER NOT NULL,
          renewed_at_ms INTEGER,
          ended_at_ms INTEGER,
          ttl_ms INTEGER NOT NULL CHECK (ttl_ms > 0),
          renew_count INTEGER NOT NULL DEFAULT 0,
          queue_request_id TEXT REFERENCES queue_requests(id),
          CHECK ((state = 'active' AND end_reason IS NULL AND ended_at_ms IS NULL)
              OR (state = 'ended' AND end_reason IS NOT NULL AND ended_at_ms IS NOT NULL))
        ) WITHOUT ROWID
        """,
        // I1 at the database level: at most one active lease per device, whatever the caller does.
        "CREATE UNIQUE INDEX leases_one_active_per_device ON leases(device_id) WHERE state = 'active'",
        // A fencing generation is issued once per device.
        "CREATE UNIQUE INDEX leases_unique_fence ON leases(device_id, fence)",
        "CREATE INDEX leases_by_session ON leases(session_id, state)",
        """
        CREATE TRIGGER leases_never_reactivate BEFORE UPDATE OF state ON leases
        WHEN OLD.state = 'ended' BEGIN SELECT RAISE(ABORT, 'lease_reactivation'); END
        """,
        """
        CREATE TRIGGER leases_identity_immutable BEFORE UPDATE OF device_id, session_id, fence, epoch ON leases
        BEGIN SELECT RAISE(ABORT, 'lease_identity_immutable'); END
        """,
        """
        CREATE TABLE ownership_evidence (
          seq INTEGER PRIMARY KEY AUTOINCREMENT,
          device_id TEXT NOT NULL REFERENCES managed_devices(id),
          kind TEXT NOT NULL,
          detail TEXT NOT NULL,
          recorded_at_ms INTEGER NOT NULL
        )
        """,
        """
        CREATE TRIGGER ownership_evidence_append_only_update BEFORE UPDATE ON ownership_evidence
        BEGIN SELECT RAISE(ABORT, 'append_only'); END
        """,
        """
        CREATE TRIGGER ownership_evidence_append_only_delete BEFORE DELETE ON ownership_evidence
        BEGIN SELECT RAISE(ABORT, 'append_only'); END
        """,
        """
        CREATE TABLE idempotency (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          session_id TEXT NOT NULL REFERENCES sessions(id),
          request_id TEXT NOT NULL,
          method TEXT NOT NULL,
          params_digest TEXT NOT NULL,
          response TEXT NOT NULL,
          created_at_ms INTEGER NOT NULL,
          UNIQUE (session_id, request_id)
        )
        """,
        """
        CREATE TABLE audit_events (
          seq INTEGER PRIMARY KEY AUTOINCREMENT,
          at_ms INTEGER NOT NULL,
          instance_id TEXT,
          kind TEXT NOT NULL,
          subject TEXT,
          reason TEXT,
          detail TEXT
        )
        """,
    ]

    /// v1 → v2 (Phase 04-A), applied in one transaction:
    /// - `leases.authority_instance_id`: the daemon lifecycle that issued the lease, part of the
    ///   fencing contract (F-06). Pre-v2 rows get '' and can never validate against a live instance.
    /// - `sessions.last_request_seq`: per-session mutation high-water mark (F-15).
    /// - the lease identity trigger also protects the new column.
    static let v2: [String] = [
        "ALTER TABLE leases ADD COLUMN authority_instance_id TEXT NOT NULL DEFAULT ''",
        "ALTER TABLE sessions ADD COLUMN last_request_seq INTEGER NOT NULL DEFAULT 0 CHECK (last_request_seq >= 0)",
        "DROP TRIGGER leases_identity_immutable",
        """
        CREATE TRIGGER leases_identity_immutable
        BEFORE UPDATE OF device_id, session_id, fence, epoch, authority_instance_id ON leases
        BEGIN SELECT RAISE(ABORT, 'lease_identity_immutable'); END
        """,
        """
        CREATE TRIGGER sessions_request_seq_never_decreases BEFORE UPDATE OF last_request_seq ON sessions
        WHEN NEW.last_request_seq < OLD.last_request_seq BEGIN SELECT RAISE(ABORT, 'request_seq_regression'); END
        """,
    ]

    /// v2 → v3 (M4-B), applied in one transaction with foreign-key enforcement switched off around it
    /// (SQLite's documented table-rebuild procedure; `PRAGMA foreign_key_check` must be empty before
    /// commit):
    /// - `managed_devices.ownership` also accepts `user_enrolled` (explicitly enrolled real devices);
    /// - `production_activation`: the explicit, persisted production activation (disabled by default).
    static let v3: [String] = [
        """
        CREATE TABLE managed_devices_v3 (
          id TEXT PRIMARY KEY,
          name TEXT NOT NULL,
          pool TEXT NOT NULL REFERENCES pools(name),
          ownership TEXT NOT NULL CHECK (ownership IN ('synthetic_fixture', 'user_enrolled')),
          device_type TEXT,
          runtime TEXT,
          fence_generation INTEGER NOT NULL DEFAULT 0 CHECK (fence_generation >= 0),
          enrolled_at_ms INTEGER NOT NULL
        ) WITHOUT ROWID
        """,
        """
        INSERT INTO managed_devices_v3 (id, name, pool, ownership, device_type, runtime, fence_generation, enrolled_at_ms)
        SELECT id, name, pool, ownership, device_type, runtime, fence_generation, enrolled_at_ms FROM managed_devices
        """,
        "DROP TABLE managed_devices",
        "ALTER TABLE managed_devices_v3 RENAME TO managed_devices",
        """
        CREATE TRIGGER fence_never_decreases BEFORE UPDATE OF fence_generation ON managed_devices
        WHEN NEW.fence_generation < OLD.fence_generation BEGIN SELECT RAISE(ABORT, 'fence_regression'); END
        """,
        """
        CREATE TRIGGER managed_devices_ownership_immutable BEFORE UPDATE OF id, ownership ON managed_devices
        BEGIN SELECT RAISE(ABORT, 'ownership_immutable'); END
        """,
        """
        CREATE TABLE production_activation (
          id INTEGER PRIMARY KEY CHECK (id = 1),
          enabled INTEGER NOT NULL CHECK (enabled IN (0, 1)),
          scopes TEXT NOT NULL,
          changed_at_ms INTEGER,
          approval_id TEXT,
          CHECK (enabled = 1 OR scopes = '')
        )
        """,
        "INSERT INTO production_activation (id, enabled, scopes, changed_at_ms, approval_id) VALUES (1, 0, '', NULL, NULL)",
    ]

    /// v3 → v4 (M7-B.1, D-150): cleanup operations that started (`executing`) or whose outcome is not
    /// established (`uncertain`). They keep blocking conflicting participating work across daemon
    /// restarts until the trusted app reconciles them. `reserved` (not started) entries are never stored.
    /// Minimal metadata only: target name or UDID, ids, owner process identity and times.
    static let v4: [String] = [
        """
        CREATE TABLE cleanup_operations (
          id TEXT PRIMARY KEY,
          kind TEXT NOT NULL CHECK (kind IN ('derived_data', 'simulator')),
          target TEXT NOT NULL,
          plan_id TEXT NOT NULL,
          operation TEXT NOT NULL,
          state TEXT NOT NULL CHECK (state IN ('executing', 'uncertain')),
          generation TEXT NOT NULL,
          app_instance_id TEXT NOT NULL,
          owner_pid INTEGER,
          owner_start_us INTEGER,
          uncertain_reason TEXT,
          created_at_ms INTEGER NOT NULL,
          updated_at_ms INTEGER NOT NULL
        ) WITHOUT ROWID
        """,
    ]

    /// v4 → v5 (M7-B.2, D-157): the filesystem identity bound to a DerivedData operation at `begin` (pinned
    /// root and approved object, `st_dev`/`st_ino` as 64-bit bit patterns). Additive columns; v4 rows keep
    /// NULL (identity unknown: recovery never acts on them automatically). No new table.
    static let v5: [String] = [
        "ALTER TABLE cleanup_operations ADD COLUMN root_dev INTEGER",
        "ALTER TABLE cleanup_operations ADD COLUMN root_ino INTEGER",
        "ALTER TABLE cleanup_operations ADD COLUMN target_dev INTEGER",
        "ALTER TABLE cleanup_operations ADD COLUMN target_ino INTEGER",
    ]

    /// v5 → v6 (M8-C, D-177/D-178/D-180): AI storage measurement history and the local project registry.
    /// Additive tables only (no existing table changes). Snapshots hold aggregate measurements per provider
    /// family (bounded JSON payload; never per-file inventories, raw provider names, paths or contents).
    /// Projects hold the minimum metadata of an explicit user registration; unregistering clears the root.
    static let v6: [String] = [
        """
        CREATE TABLE ai_storage_snapshots (
          id TEXT PRIMARY KEY,
          scan_id TEXT NOT NULL,
          family TEXT NOT NULL CHECK (family IN ('claude', 'cursor', 'codex')),
          complete INTEGER NOT NULL CHECK (complete IN (0, 1)),
          started_at_ms INTEGER NOT NULL,
          completed_at_ms INTEGER NOT NULL CHECK (completed_at_ms >= started_at_ms),
          methodology_version INTEGER NOT NULL CHECK (methodology_version >= 1),
          catalog_revision TEXT NOT NULL,
          comparability_key TEXT NOT NULL,
          payload TEXT NOT NULL CHECK (length(CAST(payload AS BLOB)) <= 65536),
          created_at_ms INTEGER NOT NULL
        ) WITHOUT ROWID
        """,
        "CREATE INDEX ai_storage_snapshots_series ON ai_storage_snapshots (family, complete, completed_at_ms)",
        """
        CREATE TABLE ai_projects (
          id TEXT PRIMARY KEY,
          display_name TEXT NOT NULL CHECK (length(display_name) BETWEEN 1 AND 80),
          root_path TEXT,
          provider TEXT CHECK (provider IS NULL OR provider IN ('claude', 'cursor', 'codex')),
          state TEXT NOT NULL CHECK (state IN ('registered', 'unregistered')),
          registered_at_ms INTEGER NOT NULL,
          updated_at_ms INTEGER NOT NULL,
          CHECK ((state = 'registered') = (root_path IS NOT NULL))
        ) WITHOUT ROWID
        """,
        "CREATE UNIQUE INDEX ai_projects_active_root ON ai_projects (root_path) WHERE state = 'registered'",
        """
        CREATE TRIGGER ai_projects_unregistered_final BEFORE UPDATE OF state ON ai_projects
        WHEN OLD.state = 'unregistered' BEGIN SELECT RAISE(ABORT, 'project_unregistered'); END
        """,
    ]

    /// Tables of a valid store per schema version (used to detect foreign or half-migrated files).
    static func tables(forVersion version: Int64) -> Set<String> {
        var t = v1Tables
        if version >= 3 { t.insert("production_activation") }
        if version >= 4 { t.insert("cleanup_operations") }
        if version >= 6 { t.formUnion(["ai_storage_snapshots", "ai_projects"]) }
        return t
    }

    /// Tables that a valid v1 store must contain (used to detect foreign or half-migrated files).
    static let v1Tables: Set<String> = [
        "schema_meta", "authority", "daemon_instances", "clients", "sessions", "pools", "managed_devices",
        "device_availability", "queue_requests", "leases", "ownership_evidence", "idempotency", "audit_events",
    ]
}
