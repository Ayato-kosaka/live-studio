import CSQLite
import Foundation

/// データベースの版と、1つずつ上げる手順。版は SQLite の `user_version` に持つ。
struct Schema: Sendable {
    /// `testdata/db/` のファイルと同じ名前。
    let name: String
    /// n 番目（1から）を流すと、版 n になる。1番目は作成の文。出した手順は直さず、足すだけにする。
    let steps: [@Sendable (Database) throws -> Void]

    var version: Int64 { Int64(steps.count) }

    /// 足りない手順を順に流す。1つの版ごとに1つの取引なので、途中で落ちても、続きから流せる。
    func migrate(_ database: Database) throws {
        for next in try database.int("PRAGMA user_version")..<version {
            try database.transaction {
                try steps[Int(next)](database)
                try database.execute("PRAGMA user_version = \(next + 1)")
            }
        }
    }
}

/// 開いた結果。画面で1回だけ知らせるために使う。
public enum StoreCondition: Equatable, Sendable {
    case ready
    /// 壊れていたので、退避して新しく作った。
    case startedOver
    /// 新しい版のアプリが書いたもの。消さずに、開かないでおく。
    case newerVersion
    /// 開けない・作れない（空きが無いなど）。
    case unavailable

    public var isOpen: Bool { self == .ready || self == .startedOver }
}

/// データベースのファイル1つ。
struct DatabaseFile: Sendable {
    let url: URL
    let schema: Schema

    init(directory: URL, schema: Schema) {
        url = directory.appendingPathComponent("\(schema.name).db")
        self.schema = schema
    }

    /// 動いている途中で壊れていると分かった印。次に開くときに退避する。
    private var brokenMark: URL { url.appendingPathExtension("broken-mark") }
    /// 退避した、読めないファイル。最新の1つだけを持つ。
    var setAside: URL { url.appendingPathExtension("unreadable") }

    func markBroken() { _ = FileManager.default.createFile(atPath: brokenMark.path, contents: nil) }

    /// 開く。壊れていれば退避して作り直す。`isNew` は、いま作ったばかりのとき true。
    func open() -> (database: Database?, condition: StoreCondition, isNew: Bool) {
        let files = FileManager.default
        StoreFiles.prepare(url.deletingLastPathComponent())
        if !files.fileExists(atPath: brokenMark.path) {
            do {
                let (database, isNew) = try openOnce()
                return (database, .ready, isNew)
            } catch is NewerVersion {
                return (nil, .newerVersion, false)
            } catch let error as DatabaseError where !error.isCorrupt {
                return (nil, .unavailable, false)
            } catch {}
        }
        moveAside()
        guard let (database, isNew) = try? openOnce() else { return (nil, .unavailable, false) }
        try? files.removeItem(at: brokenMark)
        return (database, .startedOver, isNew)
    }

    private struct NewerVersion: Error {}

    private func openOnce() throws -> (Database, isNew: Bool) {
        let database = try Database(url)
        do {
            // 新しい版のものには、設定の1つも書かない。
            let version = try database.int("PRAGMA user_version")
            if version > schema.version { throw NewerVersion() }
            // 配信中に1分ごと・1秒ごとに書くので、書き足しだけで済む形にする。消した字は 0 で上書きする。
            _ = try database.query("PRAGMA journal_mode = WAL") { _ in }
            try database.execute("PRAGMA synchronous = NORMAL; PRAGMA foreign_keys = ON;")
            _ = try database.query("PRAGMA secure_delete = ON") { _ in }
            try schema.migrate(database)
            // 頭だけ読めて中が壊れているものを、使い始める前に見つける。
            for table in try database.query("SELECT name FROM sqlite_master WHERE type = 'table'", [], { $0[0].text ?? "" }) {
                _ = try database.query("SELECT * FROM \(table) LIMIT 1") { _ in }
            }
            return (database, version == 0)
        } catch {
            database.close()
            throw error
        }
    }

    private func moveAside() {
        let files = FileManager.default
        try? files.removeItem(at: setAside)
        try? files.moveItem(at: url, to: setAside)
        for ending in ["-wal", "-shm"] { try? files.removeItem(atPath: url.path + ending) }
    }

    /// 退避したものを、`before` より前に退避していれば消す。nil なら必ず消す。
    func dropSetAside(before: Date?) {
        let files = FileManager.default
        if let before {
            guard let changed = try? files.attributesOfItem(atPath: setAside.path)[.modificationDate] as? Date, changed <= before else { return }
        }
        try? files.removeItem(at: setAside)
    }
}
