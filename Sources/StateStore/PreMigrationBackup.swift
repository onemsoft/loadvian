import Foundation
import SQLite3

/// M7-D (D-161): a consistent, bounded copy of an existing store, taken before its schema is upgraded.
///
/// - The copy is made with `VACUUM INTO` on the store's own connection, so it is one transactionally
///   consistent snapshot that includes committed WAL frames (copying the `-wal`/`-shm` files is never done).
/// - It only reads the original. When the backup cannot be made or verified, the migration does not run
///   and the original keeps its previous schema byte-for-byte (`migration_failed`, retried at the next start).
/// - Bounded: one file per source version (`authority.pre-v5-from-v3.sqlite3`), replaced atomically by a
///   newer backup of the same version; stores over `maxDatabaseBytes` or volumes without room are refused.
/// - The file is created `0600` inside the validated `0700` state directory and verified (read-only
///   `quick_check`, `user_version`) before it is renamed into place. It is never read automatically:
///   restoring it is the documented manual rollback (`docs/upgrade-and-rollback.md`).
enum PreMigrationBackup {
    /// The authority store is small (bounded audit and idempotency); anything larger is not backed up.
    static let maxDatabaseBytes: Int64 = 256 * 1_024 * 1_024
    /// Free space that must remain on the volume after the copy.
    static let freeSpaceMarginBytes: Int64 = 64 * 1_024 * 1_024

    struct Failure: Error, CustomStringConvertible {
        let reason: String
        var description: String { "pre-migration backup: " + reason }
    }

    static func fileName(fromVersion version: Int64) -> String {
        "authority.pre-v\(StoreSchema.currentVersion)-from-v\(version).sqlite3"
    }

    /// Writes the backup and returns its path. Must run outside a transaction (SQLite refuses
    /// `VACUUM INTO` inside one); the caller detects later writers with `PRAGMA data_version`.
    static func create(_ conn: SQLiteConnection, databasePath: String, fromVersion version: Int64,
                       faults: StoreFaults?) throws -> String {
        // Same canonical parent as the store connection (`SQLITE_OPEN_NOFOLLOW` refuses `/tmp` → `/private/tmp`).
        let directory = (SQLiteConnection.canonicalParent(databasePath) as NSString).deletingLastPathComponent
        let pageCount = try conn.scalarInt("PRAGMA page_count", operation: "backup.page_count") ?? 0
        let pageSize = try conn.scalarInt("PRAGMA page_size", operation: "backup.page_size") ?? 0
        let bytes = pageCount * pageSize
        guard bytes <= maxDatabaseBytes else { throw Failure(reason: "store too large (\(bytes) bytes)") }
        var fs = statfs()
        guard statfs(directory, &fs) == 0 else { throw Failure(reason: "volume capacity unavailable") }
        let available = Int64(fs.f_bavail) * Int64(fs.f_bsize)
        guard available >= bytes + freeSpaceMarginBytes else { throw Failure(reason: "insufficient free space") }

        let final = (directory as NSString).appendingPathComponent(fileName(fromVersion: version))
        let temporary = (directory as NSString).appendingPathComponent(".backup-\(UUID().uuidString.lowercased()).tmp")
        do {
            _ = try conn.run("VACUUM INTO ?", [.text(temporary)], operation: "backup.vacuum_into")
            if faults?.consumePoint("migrate.backup") != nil { throw Failure(reason: "injected failure") }
            guard chmod(temporary, 0o600) == 0 else { throw Failure(reason: "chmod failed") }
            let fd = open(temporary, O_RDONLY | O_NOFOLLOW)
            guard fd >= 0 else { throw Failure(reason: "reopen failed") }
            let synced = fsync(fd) == 0
            close(fd)
            guard synced else { throw Failure(reason: "fsync failed") }
            let copy = try SQLiteConnection(path: temporary, create: false, readOnly: true)
            defer { copy.close() }
            let check = try copy.query("PRAGMA quick_check", operation: "backup.verify") { $0.text(0) }
            guard try copy.scalarInt("PRAGMA user_version", operation: "backup.verify_version") == version,
                  check == ["ok"] else {
                throw Failure(reason: "verification failed")
            }
            copy.close()
            guard rename(temporary, final) == 0 else { throw Failure(reason: "rename failed") }
            return final
        } catch {
            unlink(temporary)
            throw error
        }
    }
}
