import Foundation
import SQLite3

struct SQLiteError: Error, CustomStringConvertible {
    let message: String
    var description: String { message }
}

private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// sqlite3 C API 를 감싼 최소 래퍼. 연결 하나는 스레드 하나에서만 쓴다 (레이더 SQLite.swift 이식)
final class SQLiteDB {
    private var handle: OpaquePointer?

    init(path: String, readOnly: Bool = false) throws {
        let flags = readOnly
            ? SQLITE_OPEN_READONLY | SQLITE_OPEN_URI
            : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
        let target = readOnly ? "file:\(Self.encodeURI(path))?mode=ro" : path
        let code = sqlite3_open_v2(target, &handle, flags, nil)
        guard code == SQLITE_OK else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "열기 실패"
            sqlite3_close(handle)
            handle = nil
            throw SQLiteError(message: message)
        }
        sqlite3_busy_timeout(handle, 3000)
    }

    deinit { sqlite3_close(handle) }

    private static func encodeURI(_ path: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "?#")
        return path.addingPercentEncoding(withAllowedCharacters: allowed) ?? path
    }

    @discardableResult
    func run(_ sql: String, _ params: [Any?] = []) throws -> Int64 {
        let statement = try prepare(sql, params)
        defer { sqlite3_finalize(statement) }
        let code = sqlite3_step(statement)
        guard code == SQLITE_DONE || code == SQLITE_ROW else { throw lastError() }
        return sqlite3_last_insert_rowid(handle)
    }

    func rows(_ sql: String, _ params: [Any?] = []) throws -> [[String: Any]] {
        let statement = try prepare(sql, params)
        defer { sqlite3_finalize(statement) }
        var output: [[String: Any]] = []
        while true {
            let code = sqlite3_step(statement)
            if code == SQLITE_DONE { break }
            guard code == SQLITE_ROW else { throw lastError() }
            var row: [String: Any] = [:]
            for index in 0..<sqlite3_column_count(statement) {
                let name = String(cString: sqlite3_column_name(statement, index))
                switch sqlite3_column_type(statement, index) {
                case SQLITE_INTEGER: row[name] = sqlite3_column_int64(statement, index)
                case SQLITE_FLOAT: row[name] = sqlite3_column_double(statement, index)
                case SQLITE_TEXT: row[name] = String(cString: sqlite3_column_text(statement, index))
                case SQLITE_BLOB:
                    let count = Int(sqlite3_column_bytes(statement, index))
                    row[name] = sqlite3_column_blob(statement, index).map { Data(bytes: $0, count: count) } ?? Data()
                default: break
                }
            }
            output.append(row)
        }
        return output
    }

    func execScript(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw lastError() }
    }

    /// body 를 한 트랜잭션으로 실행한다. 실패하면 되돌린다
    func transaction<T>(_ body: () throws -> T) throws -> T {
        try execScript("BEGIN IMMEDIATE")
        do {
            let value = try body()
            try execScript("COMMIT")
            return value
        } catch {
            try? execScript("ROLLBACK")
            throw error
        }
    }

    private func prepare(_ sql: String, _ params: [Any?]) throws -> OpaquePointer? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else { throw lastError() }
        for (offset, value) in params.enumerated() {
            let index = Int32(offset + 1)
            switch value {
            case let number as Int: sqlite3_bind_int64(statement, index, Int64(number))
            case let number as Int64: sqlite3_bind_int64(statement, index, number)
            case let number as Double: sqlite3_bind_double(statement, index, number)
            case let text as String: sqlite3_bind_text(statement, index, text, -1, transient)
            default: sqlite3_bind_null(statement, index)
            }
        }
        return statement
    }

    private func lastError() -> SQLiteError {
        SQLiteError(message: handle.map { String(cString: sqlite3_errmsg($0)) } ?? "알 수 없는 오류")
    }
}
