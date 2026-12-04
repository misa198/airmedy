import Foundation
import SQLite3

enum SQLiteError: Error, CustomStringConvertible {
    case open(String)
    case statement(String)

    var description: String {
        switch self {
        case .open(let message), .statement(let message): message
        }
    }
}

/// A small, serialized SQLite connection. Every call runs under one lock, so callers on any
/// thread see a consistent database; `transaction` makes a group of statements atomic.
final class SQLiteDatabase: @unchecked Sendable {
    typealias Row = [String: SQLiteValue]

    private var handle: OpaquePointer?
    private let lock = NSRecursiveLock()

    init(url: URL) throws {
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(url.path, &db, flags, nil) == SQLITE_OK else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "Unable to open database"
            sqlite3_close(db)
            throw SQLiteError.open(message)
        }
        handle = db
        try execute("PRAGMA journal_mode=WAL")
        try execute("PRAGMA foreign_keys=ON")
    }

    deinit {
        sqlite3_close(handle)
    }

    var userVersion: Int {
        get { (try? query("PRAGMA user_version").first?["user_version"]?.int) ?? 0 }
    }

    func setUserVersion(_ version: Int) throws {
        try execute("PRAGMA user_version = \(version)")
    }

    func transaction<T>(_ body: () throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        try execute("BEGIN IMMEDIATE")
        do {
            let value = try body()
            try execute("COMMIT")
            return value
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    func execute(_ sql: String, _ arguments: SQLiteValue...) throws {
        try execute(sql, arguments: arguments)
    }

    func execute(_ sql: String, arguments: [SQLiteValue]) throws {
        lock.lock()
        defer { lock.unlock() }
        let statement = try prepare(sql, arguments)
        defer { sqlite3_finalize(statement) }
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW { result = sqlite3_step(statement) }
        guard result == SQLITE_DONE else { throw SQLiteError.statement(errorMessage) }
    }

    func query(_ sql: String, _ arguments: SQLiteValue...) throws -> [Row] {
        try query(sql, arguments: arguments)
    }

    func query(_ sql: String, arguments: [SQLiteValue]) throws -> [Row] {
        lock.lock()
        defer { lock.unlock() }
        let statement = try prepare(sql, arguments)
        defer { sqlite3_finalize(statement) }
        var rows: [Row] = []
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { break }
            guard result == SQLITE_ROW else { throw SQLiteError.statement(errorMessage) }
            var row: Row = [:]
            for index in 0..<sqlite3_column_count(statement) {
                let name = String(cString: sqlite3_column_name(statement, index))
                switch sqlite3_column_type(statement, index) {
                case SQLITE_INTEGER: row[name] = .integer(sqlite3_column_int64(statement, index))
                case SQLITE_FLOAT: row[name] = .real(sqlite3_column_double(statement, index))
                case SQLITE_TEXT: row[name] = .text(String(cString: sqlite3_column_text(statement, index)))
                default: row[name] = .null
                }
            }
            rows.append(row)
        }
        return rows
    }

    private var errorMessage: String { String(cString: sqlite3_errmsg(handle)) }

    private func prepare(_ sql: String, _ arguments: [SQLiteValue]) throws -> OpaquePointer? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else {
            throw SQLiteError.statement(errorMessage)
        }
        for (offset, argument) in arguments.enumerated() {
            let index = Int32(offset + 1)
            switch argument {
            case .null: sqlite3_bind_null(statement, index)
            case .integer(let value): sqlite3_bind_int64(statement, index, value)
            case .real(let value): sqlite3_bind_double(statement, index, value)
            case .text(let value): sqlite3_bind_text(statement, index, value, -1, SQLITE_TRANSIENT)
            }
        }
        return statement
    }
}

enum SQLiteValue: Equatable {
    case null
    case integer(Int64)
    case real(Double)
    case text(String)

    var string: String? { if case .text(let value) = self { value } else { nil } }
    var int64: Int64? {
        switch self {
        case .integer(let value): value
        case .real(let value): Int64(value)
        default: nil
        }
    }
    var int: Int? { int64.map(Int.init) }
}

extension SQLiteValue: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral {
    init(stringLiteral value: String) { self = .text(value) }
    init(integerLiteral value: Int64) { self = .integer(value) }
    init(_ value: String?) { self = value.map(SQLiteValue.text) ?? .null }
    init(_ value: Int) { self = .integer(Int64(value)) }
    init(_ value: Int32) { self = .integer(Int64(value)) }
    init(_ value: Int64) { self = .integer(value) }
    init(_ value: Bool) { self = .integer(value ? 1 : 0) }
}

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
