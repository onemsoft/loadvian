import Foundation
import SQLite3

/// A classified SQLite failure. `message` is SQLite's own text (no paths, no user data) and is kept
/// for logs and audit details only; clients receive reason codes.
public struct SQLiteError: Error, Sendable, Hashable, CustomStringConvertible {
    public enum Kind: String, Sendable, Codable {
        case busy, corrupt, notADatabase = "not_a_database", full, ioError = "io_error", constraint
        case readOnly = "read_only", cantOpen = "cant_open", misuse, other
    }

    public var kind: Kind
    public var code: Int32
    public var extendedCode: Int32
    public var operation: String
    public var message: String

    public init(kind: Kind, code: Int32, extendedCode: Int32, operation: String, message: String) {
        self.kind = kind
        self.code = code
        self.extendedCode = extendedCode
        self.operation = operation
        self.message = message
    }

    static func classify(_ primary: Int32) -> Kind {
        switch primary {
        case SQLITE_BUSY, SQLITE_LOCKED: .busy
        case SQLITE_CORRUPT: .corrupt
        case SQLITE_NOTADB: .notADatabase
        case SQLITE_FULL: .full
        case SQLITE_IOERR: .ioError
        case SQLITE_CONSTRAINT: .constraint
        case SQLITE_READONLY: .readOnly
        case SQLITE_CANTOPEN: .cantOpen
        case SQLITE_MISUSE: .misuse
        default: .other
        }
    }

    /// Failures after which the persisted state can no longer be trusted or written.
    public var isPersistenceFailure: Bool {
        switch kind {
        case .corrupt, .notADatabase, .full, .ioError, .readOnly, .cantOpen: true
        default: false
        }
    }

    public var description: String { "sqlite \(kind.rawValue) (\(extendedCode)) during \(operation): \(message)" }
}

public enum SQLValue: Sendable, Hashable {
    case int(Int64)
    case text(String)
    case null

    public static func optional(_ s: String?) -> SQLValue { s.map { .text($0) } ?? .null }
    public static func optional(_ i: Int64?) -> SQLValue { i.map { .int($0) } ?? .null }
}

/// One row of a result set; valid only inside the mapping closure.
struct SQLRow {
    let statement: OpaquePointer

    func int(_ index: Int32) -> Int64 { sqlite3_column_int64(statement, index) }

    func optionalInt(_ index: Int32) -> Int64? {
        sqlite3_column_type(statement, index) == SQLITE_NULL ? nil : sqlite3_column_int64(statement, index)
    }

    func text(_ index: Int32) -> String {
        guard let p = sqlite3_column_text(statement, index) else { return "" }
        return String(cString: p)
    }

    func optionalText(_ index: Int32) -> String? {
        guard sqlite3_column_type(statement, index) != SQLITE_NULL, let p = sqlite3_column_text(statement, index) else {
            return nil
        }
        return String(cString: p)
    }
}

/// Minimal native SQLite connection (Darwin `SQLite3` module, no package dependency). Not
/// thread-safe by itself: `StateStore` serializes all access with its own lock.
final class SQLiteConnection {
    private(set) var handle: OpaquePointer?

    /// `SQLITE_OPEN_NOFOLLOW` (SQLite 3.31+): refuse to open a database path that is a symlink.
    static let openNoFollow: Int32 = 0x0100_0000

    /// `SQLITE_OPEN_NOFOLLOW` rejects a symbolic link anywhere in the path, including system links such
    /// as `/tmp` or `/var` → `/private/...`. The parent directory is therefore resolved with `realpath`
    /// (callers validate it separately); the database file name itself is never resolved, so a symlinked
    /// database file is still refused.
    static func canonicalParent(_ path: String) -> String {
        let parent = (path as NSString).deletingLastPathComponent
        let name = (path as NSString).lastPathComponent
        guard !parent.isEmpty, !name.isEmpty, let resolved = realpath(parent, nil) else { return path }
        defer { free(resolved) }
        let dir = String(cString: resolved)
        return (dir as NSString).appendingPathComponent(name)
    }

    init(path: String, create: Bool, readOnly: Bool = false) throws {
        var flags: Int32 = readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE
        if create && !readOnly { flags |= SQLITE_OPEN_CREATE }
        flags |= SQLITE_OPEN_NOMUTEX | Self.openNoFollow
        var db: OpaquePointer?
        let rc = sqlite3_open_v2(Self.canonicalParent(path), &db, flags, nil)
        guard rc == SQLITE_OK, let db else {
            let ext = db.map { sqlite3_extended_errcode($0) } ?? rc
            let msg = db.flatMap { sqlite3_errmsg($0) }.map { String(cString: $0) } ?? "open failed"
            if let db { sqlite3_close_v2(db) }
            throw SQLiteError(kind: SQLiteError.classify(ext & 0xff), code: ext & 0xff, extendedCode: ext,
                              operation: "open", message: msg)
        }
        handle = db
        sqlite3_extended_result_codes(db, 1)
    }

    deinit { close() }

    func close() {
        if let h = handle {
            sqlite3_close_v2(h)
            handle = nil
        }
    }

    func error(_ operation: String, _ rc: Int32) -> SQLiteError {
        guard let h = handle else {
            return SQLiteError(kind: .misuse, code: SQLITE_MISUSE, extendedCode: SQLITE_MISUSE, operation: operation,
                               message: "connection closed")
        }
        let ext = sqlite3_extended_errcode(h)
        let primary = (ext & 0xff) != 0 ? ext & 0xff : rc & 0xff
        return SQLiteError(kind: SQLiteError.classify(primary), code: primary, extendedCode: ext,
                           operation: operation, message: String(cString: sqlite3_errmsg(h)))
    }

    func setBusyTimeout(milliseconds: Int32) {
        if let h = handle { sqlite3_busy_timeout(h, milliseconds) }
    }

    /// Executes one or more statements without parameters.
    func execute(_ sql: String, operation: String = "execute") throws {
        guard let h = handle else { throw error(operation, SQLITE_MISUSE) }
        let rc = sqlite3_exec(h, sql, nil, nil, nil)
        guard rc == SQLITE_OK else { throw error(operation, rc) }
    }

    private func prepare(_ sql: String, _ operation: String) throws -> OpaquePointer {
        guard let h = handle else { throw error(operation, SQLITE_MISUSE) }
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(h, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let stmt else { throw error(operation, rc) }
        return stmt
    }

    private func bind(_ stmt: OpaquePointer, _ values: [SQLValue], _ operation: String) throws {
        // SQLITE_TRANSIENT: SQLite copies the bytes before the call returns.
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, v) in values.enumerated() {
            let idx = Int32(i + 1)
            let rc: Int32
            switch v {
            case .int(let n): rc = sqlite3_bind_int64(stmt, idx, n)
            case .text(let s): rc = sqlite3_bind_text(stmt, idx, s, -1, transient)
            case .null: rc = sqlite3_bind_null(stmt, idx)
            }
            guard rc == SQLITE_OK else { throw error(operation, rc) }
        }
    }

    /// Runs a statement that returns no rows; returns the number of changed rows.
    @discardableResult
    func run(_ sql: String, _ values: [SQLValue] = [], operation: String = "run") throws -> Int {
        let stmt = try prepare(sql, operation)
        defer { sqlite3_finalize(stmt) }
        try bind(stmt, values, operation)
        var rc = sqlite3_step(stmt)
        while rc == SQLITE_ROW { rc = sqlite3_step(stmt) }
        guard rc == SQLITE_DONE else { throw error(operation, rc) }
        return Int(sqlite3_changes(handle))
    }

    func query<T>(_ sql: String, _ values: [SQLValue] = [], operation: String = "query",
                  _ map: (SQLRow) throws -> T) throws -> [T] {
        let stmt = try prepare(sql, operation)
        defer { sqlite3_finalize(stmt) }
        try bind(stmt, values, operation)
        var out: [T] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                out.append(try map(SQLRow(statement: stmt)))
            } else if rc == SQLITE_DONE {
                break
            } else {
                throw error(operation, rc)
            }
        }
        return out
    }

    func scalarInt(_ sql: String, _ values: [SQLValue] = [], operation: String = "scalar") throws -> Int64? {
        try query(sql, values, operation: operation) { $0.optionalInt(0) }.first ?? nil
    }

    func scalarText(_ sql: String, _ values: [SQLValue] = [], operation: String = "scalar") throws -> String? {
        try query(sql, values, operation: operation) { $0.optionalText(0) }.first ?? nil
    }

    var lastInsertRowID: Int64 { handle.map { sqlite3_last_insert_rowid($0) } ?? 0 }
}
