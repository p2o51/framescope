//! A very small sqlite3 wrapper — just enough for the session store: exec,
//! prepared statements with positional binds, and typed column reads.

import CSQLite
import Foundation

let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

final class SQLiteConnection {
    private var db: OpaquePointer?

    init(path: String) throws {
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(path, &handle, flags, nil) == SQLITE_OK, let handle else {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown error"
            sqlite3_close_v2(handle)
            throw FrameScopeError("could not open \(path): \(msg)")
        }
        db = handle
        sqlite3_busy_timeout(handle, 5000)
        try exec("PRAGMA journal_mode=WAL;")
    }

    deinit { sqlite3_close_v2(db) }

    var lastInsertRowID: Int64 { sqlite3_last_insert_rowid(db) }

    private func errorMessage() -> String {
        db.map { String(cString: sqlite3_errmsg($0)) } ?? "no connection"
    }

    /// Run one or more statements, discarding any rows.
    func exec(_ sql: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &err) != SQLITE_OK {
            let msg = err.map { String(cString: $0) } ?? errorMessage()
            sqlite3_free(err)
            throw FrameScopeError(msg)
        }
    }

    /// Run a statement with binds; returns the rows produced by `row`.
    @discardableResult
    func query<T>(_ sql: String,
                  _ binds: [SQLValue] = [],
                  row: (Row) throws -> T) throws -> [T] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw FrameScopeError(errorMessage())
        }
        defer { sqlite3_finalize(stmt) }
        for (i, b) in binds.enumerated() { b.bind(to: stmt, at: Int32(i + 1)) }

        var out: [T] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                out.append(try row(Row(stmt: stmt)))
            } else if rc == SQLITE_DONE {
                break
            } else {
                throw FrameScopeError(errorMessage())
            }
        }
        return out
    }

    /// Run a statement with binds for its side effect.
    func run(_ sql: String, _ binds: [SQLValue] = []) throws {
        _ = try query(sql, binds) { _ in () }
    }

    struct Row {
        let stmt: OpaquePointer?

        func int(_ i: Int32) -> Int64 { sqlite3_column_int64(stmt, i) }
        func double(_ i: Int32) -> Double { sqlite3_column_double(stmt, i) }

        func isNull(_ i: Int32) -> Bool {
            sqlite3_column_type(stmt, i) == SQLITE_NULL
        }
        func optInt(_ i: Int32) -> Int64? { isNull(i) ? nil : int(i) }
        func optDouble(_ i: Int32) -> Double? { isNull(i) ? nil : double(i) }

        func text(_ i: Int32) -> String {
            guard let c = sqlite3_column_text(stmt, i) else { return "" }
            return String(cString: c)
        }
    }
}

/// A bindable value — mirrors the `params![]` list on the Rust side.
enum SQLValue {
    case int(Int64)
    case double(Double)
    case text(String)
    case null

    static func opt(_ v: Double?) -> SQLValue { v.map { .double($0) } ?? .null }
    static func opt(_ v: Int64?) -> SQLValue { v.map { .int($0) } ?? .null }

    func bind(to stmt: OpaquePointer?, at index: Int32) {
        switch self {
        case .int(let v): sqlite3_bind_int64(stmt, index, v)
        case .double(let v): sqlite3_bind_double(stmt, index, v)
        case .text(let v): sqlite3_bind_text(stmt, index, v, -1, SQLITE_TRANSIENT)
        case .null: sqlite3_bind_null(stmt, index)
        }
    }
}
