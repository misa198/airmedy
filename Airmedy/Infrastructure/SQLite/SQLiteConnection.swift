import Foundation
import SQLite3

nonisolated struct SQLiteFailure: Error, LocalizedError {
    let operation: String
    let code: Int32
    let message: String

    var errorDescription: String? { "\(operation) (SQLite \(code)): \(message)" }
}

// Confined to SQLiteStore's actor; statements never escape their synchronous scope.
nonisolated final class SQLiteConnection {
    private var handle: OpaquePointer?

    init(url: URL) throws {
        guard url.isFileURL, !url.path.contains("\0") else {
            throw SQLiteFailure(operation: "Open", code: SQLITE_MISUSE, message: "Invalid database URL")
        }
        let result = sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
        guard result == SQLITE_OK else {
            let error = failure("Open", code: result)
            sqlite3_close_v2(handle)
            handle = nil
            throw error
        }
        do {
            try check(sqlite3_busy_timeout(handle, 5000), operation: "Set busy timeout")
            try executeScript("PRAGMA foreign_keys = ON;")
        } catch {
            sqlite3_close_v2(handle)
            handle = nil
            throw error
        }
    }

    deinit { sqlite3_close_v2(handle) }

    func executeScript(_ sql: String) throws {
        try check(sqlite3_exec(handle, sql, nil, nil, nil), operation: "Execute SQL")
    }

    func execute(_ sql: String, parameters: [String]) throws {
        try run(sql, values: parameters.map(SQLiteValue.text))
    }

    func run(_ sql: String, values: [SQLiteValue] = []) throws {
        _ = try rows(sql, values: values)
    }

    func rows(_ sql: String, values: [SQLiteValue] = []) throws -> [[String: SQLiteValue]] {
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        guard sqlite3_bind_parameter_count(statement) == values.count else {
            throw SQLiteFailure(operation: "Bind", code: SQLITE_MISUSE, message: "Parameter count mismatch")
        }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            let result: Int32
            switch value {
            case .null: result = sqlite3_bind_null(statement, index)
                case .integer(let number): result = sqlite3_bind_int64(statement, index, number)
                case .real(let number): result = sqlite3_bind_double(statement, index, number)
            case .text(let text):
                result = text.utf8CString.withUnsafeBufferPointer {
                    sqlite3_bind_text(statement, index, $0.baseAddress, Int32($0.count - 1), transient)
                }
            case .blob(let data):
                if data.isEmpty { result = sqlite3_bind_zeroblob(statement, index, 0) }
                else { result = data.withUnsafeBytes { sqlite3_bind_blob(statement, index, $0.baseAddress, Int32($0.count), transient) } }
            }
            try check(result, operation: "Bind")
        }
        var rows: [[String: SQLiteValue]] = []
        while true {
            try Task.checkCancellation()
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { return rows }
            if result == SQLITE_INTERRUPT { try Task.checkCancellation() }
            guard result == SQLITE_ROW else { throw failure("Read", code: result) }
            var row: [String: SQLiteValue] = [:]
            for index in 0..<sqlite3_column_count(statement) {
                let value: SQLiteValue
                switch sqlite3_column_type(statement, index) {
                case SQLITE_NULL: value = .null
                case SQLITE_INTEGER: value = .integer(sqlite3_column_int64(statement, index))
                case SQLITE_FLOAT: value = .real(sqlite3_column_double(statement, index))
                case SQLITE_BLOB:
                    let count = Int(sqlite3_column_bytes(statement, index))
                    value = .blob(count == 0 ? Data() : Data(bytes: sqlite3_column_blob(statement, index)!, count: count))
                default:
                    let count = Int(sqlite3_column_bytes(statement, index))
                    let bytes = UnsafeBufferPointer(start: sqlite3_column_text(statement, index), count: count)
                    value = .text(String(decoding: bytes, as: UTF8.self))
                }
                row[String(cString: sqlite3_column_name(statement, index))] = value
            }
            rows.append(row)
        }
    }

    /// Interrupt long read statements even before SQLite produces the first row.
    func cancellableRead<Result>(_ read: () throws -> Result) throws -> Result {
        try Task.checkCancellation()
        sqlite3_progress_handler(handle, 10_000, { _ in Task.isCancelled ? 1 : 0 }, nil)
        defer { sqlite3_progress_handler(handle, 0, nil, nil) }
        return try read()
    }

    func integers(_ sql: String) throws -> [Int] {
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        var values: [Int] = []
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { return values }
            guard result == SQLITE_ROW else { throw failure("Read", code: result) }
            values.append(Int(sqlite3_column_int64(statement, 0)))
        }
    }

    func transaction(_ operation: () throws -> Void) throws {
        try executeScript("BEGIN IMMEDIATE;")
        do {
            try operation()
            try Task.checkCancellation()
            try executeScript("COMMIT;")
        } catch {
            // SQLite can already have rolled back after an I/O or full-disk error.
            if sqlite3_get_autocommit(handle) == 0 {
                do { try executeScript("ROLLBACK;") }
                catch { throw failure("Rollback failed; close and reopen storage", code: sqlite3_errcode(handle)) }
            }
            throw error
        }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        let result = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        guard result == SQLITE_OK, let statement else {
            sqlite3_finalize(statement)
            throw failure("Prepare", code: result)
        }
        return statement
    }

    private func check(_ code: Int32, operation: String) throws {
        guard code == SQLITE_OK else { throw failure(operation, code: code) }
    }

    private func failure(_ operation: String, code: Int32) -> SQLiteFailure {
        SQLiteFailure(operation: operation, code: code, message: String(cString: sqlite3_errmsg(handle)))
    }
}

nonisolated enum SQLiteValue: Sendable, Equatable {
    case null, integer(Int64), real(Double), text(String), blob(Data)
    var string: String { if case .text(let value) = self { return value }; return "" }
    var integer: Int64 { if case .integer(let value) = self { return value }; return 0 }
    var double: Double { if case .real(let value) = self { return value }; if case .integer(let value) = self { return Double(value) }; return 0 }
    var data: Data { if case .blob(let value) = self { return value }; return Data() }
}
