import CSQLite
import Foundation

/// SQLite の失敗。文に、書こうとした値（人の名前や URL）を入れない。
struct DatabaseError: Error, Equatable {
    let code: Int32
    let message: String

    /// ファイルそのものが壊れている。
    var isCorrupt: Bool { code & 0xFF == SQLITE_CORRUPT || code & 0xFF == SQLITE_NOTADB }
}

/// 表に入れる値。
enum SQLValue: Equatable, Sendable {
    case null
    case int(Int64)
    case real(Double)
    case text(String)

    init(_ value: Int64?) { self = value.map(SQLValue.int) ?? .null }
    init(_ value: Int?) { self = value.map { .int(Int64($0)) } ?? .null }
    init(_ value: Float?) { self = value.map { .real(Double($0)) } ?? .null }
    init(_ value: Double?) { self = value.map(SQLValue.real) ?? .null }
    init(_ value: String?) { self = value.map(SQLValue.text) ?? .null }
    init(_ value: Bool) { self = .int(value ? 1 : 0) }
}

/// 1本の接続。スレッドをまたぐ守りは持たないので、呼ぶ側が1つずつ使う（`Mutex` に入れる）。
final class Database {
    private var handle: OpaquePointer?
    /// 1度作った文は使い回す。
    private var statements: [String: OpaquePointer] = [:]

    init(_ file: URL) throws {
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX
        let result = sqlite3_open_v2(file.path, &handle, flags, nil)
        guard result == SQLITE_OK else {
            let failure = failure(result)
            sqlite3_close_v2(handle)
            handle = nil
            throw failure
        }
        sqlite3_extended_result_codes(handle, 1)
        sqlite3_busy_timeout(handle, 2_000)
    }

    deinit { close() }

    func close() {
        for statement in statements.values { sqlite3_finalize(statement) }
        statements = [:]
        sqlite3_close_v2(handle)
        handle = nil
    }

    /// 決まった文（作成・設定）をそのまま流す。値を埋め込まない。
    func execute(_ sql: String) throws {
        let result = sqlite3_exec(handle, sql, nil, nil, nil)
        guard result == SQLITE_OK else { throw failure(result) }
    }

    /// 変わった行の数を返す。
    @discardableResult
    func run(_ sql: String, _ values: [SQLValue] = []) throws -> Int {
        try step(sql, values) { _ in }
        return Int(sqlite3_changes(handle))
    }

    func query<Result>(_ sql: String, _ values: [SQLValue] = [], _ read: (Row) throws -> Result) throws -> [Result] {
        var all: [Result] = []
        try step(sql, values) { all.append(try read($0)) }
        return all
    }

    func int(_ sql: String, _ values: [SQLValue] = []) throws -> Int64 {
        try query(sql, values) { $0[0].int ?? 0 }.first ?? 0
    }

    /// 途中で投げたら、全部なかったことにする。
    func transaction<Result>(_ work: () throws -> Result) throws -> Result {
        try execute("BEGIN IMMEDIATE")
        do {
            let result = try work()
            try execute("COMMIT")
            return result
        } catch {
            // 空きが無いなど、SQLite が先に戻していることもある。
            if sqlite3_get_autocommit(handle) == 0 { try? execute("ROLLBACK") }
            throw error
        }
    }

    private func step(_ sql: String, _ values: [SQLValue], _ onRow: (Row) throws -> Void) throws {
        let statement = try prepare(sql)
        defer {
            sqlite3_reset(statement)
            sqlite3_clear_bindings(statement)
        }
        for (index, value) in values.enumerated() {
            let position = Int32(index + 1)
            let result = switch value {
            case .null: sqlite3_bind_null(statement, position)
            case .int(let value): sqlite3_bind_int64(statement, position, value)
            case .real(let value): sqlite3_bind_double(statement, position, value)
            case .text(let value): sqlite3_bind_text(statement, position, value, -1, transient)
            }
            guard result == SQLITE_OK else { throw failure(result) }
        }
        let row = Row(statement: statement)
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { return }
            guard result == SQLITE_ROW else { throw failure(result) }
            try onRow(row)
        }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        if let statement = statements[sql] { return statement }
        var statement: OpaquePointer?
        let result = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        guard result == SQLITE_OK, let statement else { throw failure(result) }
        statements[sql] = statement
        return statement
    }

    private func failure(_ code: Int32) -> DatabaseError {
        DatabaseError(code: code, message: handle.map { String(cString: sqlite3_errmsg($0)) } ?? "開けない")
    }
}

/// 渡した字を SQLite の側で写させる印（`SQLITE_TRANSIENT`。C のマクロなので Swift から見えない）。
private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// いま読んでいる1行。`query` の中だけで使う。
struct Row {
    fileprivate let statement: OpaquePointer

    subscript(_ index: Int) -> SQLValue {
        let index = Int32(index)
        return switch sqlite3_column_type(statement, index) {
        case SQLITE_INTEGER: .int(sqlite3_column_int64(statement, index))
        case SQLITE_FLOAT: .real(sqlite3_column_double(statement, index))
        case SQLITE_TEXT: .text(String(cString: sqlite3_column_text(statement, index)))
        default: .null
        }
    }

    /// 欄の名前と値。
    var fields: [(name: String, value: SQLValue)] {
        (0..<Int(sqlite3_column_count(statement))).map { (String(cString: sqlite3_column_name(statement, Int32($0))), self[$0]) }
    }
}

extension SQLValue {
    var int: Int64? { if case .int(let value) = self { value } else { nil } }

    var real: Double? {
        switch self {
        case .real(let value): value
        case .int(let value): Double(value)
        case .null, .text: nil
        }
    }

    var text: String? { if case .text(let value) = self { value } else { nil } }
}

extension Database {
    /// 列の名前と値の組で入れる。`REPLACE` は同じ主キーの行を消してから入れるので、子の行がある表には使わない（子も消える）。
    func insert(_ table: String, _ row: KeyValuePairs<String, SQLValue>, or action: String = "ABORT") throws {
        let names = row.map(\.key).joined(separator: ", ")
        let marks = Array(repeating: "?", count: row.count).joined(separator: ", ")
        try run("INSERT OR \(action) INTO \(table) (\(names)) VALUES (\(marks))", row.map(\.value))
    }

    @discardableResult
    func update(_ table: String, _ row: KeyValuePairs<String, SQLValue>, where condition: String, _ values: [SQLValue]) throws -> Int {
        try run("UPDATE \(table) SET \(row.map { "\($0.key) = ?" }.joined(separator: ", ")) WHERE \(condition)", row.map(\.value) + values)
    }
}

/// 接続を1つずつ使わせる入れ物。`Database` は鍵の外へ出ないので、スレッドをまたいでも安全。
final class DatabaseBox: @unchecked Sendable {
    private let lock = NSLock()
    private var database: Database?

    init(_ database: sending Database?) { self.database = database }

    /// `work` を1つの取引で行う。閉じている・失敗したら nil。壊れていると分かったら、閉じて `onBroken` を呼ぶ。
    func attempt<Result>(onBroken: () -> Void, _ work: (Database) throws -> Result) -> Result? {
        lock.withLock {
            guard let database else { return nil }
            do {
                return try database.transaction { try work(database) }
            } catch {
                if (error as? DatabaseError)?.isCorrupt == true {
                    onBroken()
                    database.close()
                    self.database = nil
                }
                return nil
            }
        }
    }

    /// 書き足しの控え（WAL）を本体に移して空にする。
    func checkpoint() {
        lock.withLock { _ = try? database?.query("PRAGMA wal_checkpoint(TRUNCATE)") { _ in } }
    }

    func close() {
        checkpoint()
        lock.withLock {
            database?.close()
            database = nil
        }
    }
}
