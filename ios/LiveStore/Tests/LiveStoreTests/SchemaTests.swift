import Foundation
import LiveCore
import LiveCoreTesting
import Testing
@testable import LiveStore

struct SchemaTests {
    /// 表・列・型・必須・既定・主キー・外部キー・索引の全部。
    private func shape(_ db: Database) throws -> [String] {
        func lines(_ sql: String) throws -> [String] {
            try db.query(sql) { $0.fields.map { "\($0.name)=\($0.value)" }.joined(separator: " ") }.sorted()
        }
        let names = try db.query("SELECT type, name, tbl_name FROM sqlite_master WHERE name NOT LIKE 'sqlite_%' ORDER BY type, name") {
            [$0[0], $0[1], $0[2]].compactMap(\.text)
        }
        return try names.flatMap { found in
            try found[0] == "table"
                ? [found[1]] + lines("PRAGMA table_info(\(found[1]))") + lines("PRAGMA foreign_key_list(\(found[1]))")
                : [found[2], found[1]] + lines("PRAGMA index_info(\(found[1]))")
        }
    }

    @Test(arguments: [Schema.history, .studio]) func isTheSharedOne(schema: Schema) throws {
        let room = Room()
        let ours = try Database(room.file("ours.db"))
        try schema.migrate(ours)
        let shared = try Database(room.file("shared.db"))
        let sql = try String(contentsOf: TestData.root.appendingPathComponent("db/\(schema.name).sql"), encoding: .utf8)
        try shared.execute(sql)
        let expected = try shape(shared)
        #expect(expected.count > 40)
        #expect(try shape(ours) == expected)
        #expect(try ours.int("PRAGMA user_version") == 1)
        #expect(try ours.query("PRAGMA foreign_key_check") { _ in 0 }.isEmpty)
    }

    private static let older = Schema(name: "try", steps: [{ try $0.execute("CREATE TABLE a (id INTEGER NOT NULL PRIMARY KEY, name TEXT NOT NULL)") }])
    private static let newer = Schema(name: "try", steps: older.steps + [
        { try $0.execute("ALTER TABLE a ADD COLUMN size INTEGER NOT NULL DEFAULT 7") },
        { try $0.execute("CREATE TABLE b (id INTEGER NOT NULL PRIMARY KEY)") },
    ])

    @Test func raisingTheVersionKeepsTheValues() throws {
        let room = Room()
        let first = DatabaseFile(directory: room.directory, schema: Self.older).open()
        #expect(first.condition == .ready && first.isNew)
        try #require(first.database).run("INSERT INTO a (id, name) VALUES (1, '見本')")
        first.database?.close()

        let second = DatabaseFile(directory: room.directory, schema: Self.newer).open()
        #expect(second.condition == .ready && !second.isNew)
        let db = try #require(second.database)
        #expect(try db.int("PRAGMA user_version") == 3)
        #expect(try db.query("SELECT name, size FROM a") { [$0[0], $0[1]] } == [[.text("見本"), .int(7)]])
        #expect(try db.int("SELECT COUNT(*) FROM b") == 0)
    }

    /// 途中の手順で落ちても、済んだ版までは残り、次に続きから上げられる。
    @Test func aFailedStepLeavesThePreviousVersion() throws {
        let room = Room()
        let broken = Schema(name: "try", steps: Self.older.steps + [{
            try $0.execute("CREATE TABLE b (id INTEGER NOT NULL PRIMARY KEY)")
            throw DatabaseError(code: 13, message: "空きが無い")
        }])
        let opened = DatabaseFile(directory: room.directory, schema: broken).open()
        #expect(opened.database == nil && opened.condition == .unavailable)
        let db = try #require(DatabaseFile(directory: room.directory, schema: Self.newer).open().database)
        #expect(try db.int("PRAGMA user_version") == 3)
    }

    @Test func aNewerDatabaseIsLeftUntouched() throws {
        let room = Room()
        let newer = DatabaseFile(directory: room.directory, schema: Schema(name: "history", steps: Self.newer.steps)).open()
        newer.database?.close()
        let before = try Data(contentsOf: room.file("history.db"))
        let history = History(directory: room.directory, nowMs: start)
        #expect(history.condition == .newerVersion)
        #expect(history.recaps(nowMs: start).isEmpty)
        #expect(!history.purgeYouTube())
        #expect(try Data(contentsOf: room.file("history.db")) == before)
    }

    @Test func aBrokenFileIsSetAsideAndRemovedLater() throws {
        let room = Room()
        try room.write(String(repeating: "こわれている", count: 1_000), to: "history.db")
        let history = History(directory: room.directory, nowMs: Int64(Date().timeIntervalSince1970 * 1_000))
        #expect(history.condition == .startedOver)
        #expect(room.has("history.db.unreadable"))
        #expect(history.verified(MyChannel(id: "UC-me", title: "見本"), nowMs: start))
        history.close()
        // 中には人の名前が入っているかもしれないので、長くは持たない。
        let later = History(directory: room.directory, nowMs: Int64(Date().timeIntervalSince1970 * 1_000) + 2 * day)
        #expect(later.condition == .ready)
        #expect(!room.has("history.db.unreadable"))
    }

    /// 頭は読めるが、途中のページが壊れているもの。使っているあいだに見つけ、次に開くときに作り直す。
    @Test func damageFoundWhileRunningStartsOverNextTime() throws {
        let room = Room()
        let file = DatabaseFile(directory: room.directory, schema: .history)
        file.open().database?.close()
        file.markBroken()
        #expect(History(directory: room.directory, nowMs: start).condition == .startedOver)
        #expect(History(directory: room.directory, nowMs: start).condition == .ready)
    }
}

extension Schema: CustomTestStringConvertible {
    public var testDescription: String { name }
}
