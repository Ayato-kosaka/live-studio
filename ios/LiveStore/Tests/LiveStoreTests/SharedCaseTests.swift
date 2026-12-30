import Foundation
import LiveCore
import LiveCoreTesting
import Testing
@testable import LiveStore

/// `testdata/db/` の見本。Android と同じ結果になること。
struct SharedCaseTests {
    private struct Step: Codable {
        let events: [ChatEvent]?
        /// 通知の順番が済んだ分（`ChatEvent.dedupeKey`）。
        let shown: [String]?
        let reopenAs: String?
    }

    @Test func support() throws {
        for sample in try RawCase.all("db/support", fields: ["sessionId", "broadcastId", "steps", "sinceMs"]) {
            let room = Room()
            let history = History(directory: room.directory, nowMs: start)
            let broadcast = BroadcastRecord(id: try sample.need("broadcastId", as: String.self), access: .account, title: "見本")
            func begin(_ id: String) -> SessionBook {
                var book = SessionBook(sessionStart(id))
                book.open(broadcast, ledger: history.ledger(sessionId: id, broadcastId: broadcast.id, nowMs: start))
                #expect(history.write(book.take(nowEpochMs: start)))
                return book
            }
            var book = begin(try sample.need("sessionId", as: String.self))
            for step in try sample.need("steps", as: [Step].self) {
                let known = book.support?.toAlert(sinceMs: 0) ?? []
                for event in known where step.shown?.contains(event.dedupeKey) == true { book.alerted(event) }
                for key in step.shown ?? [] where !known.contains(where: { $0.dedupeKey == key }) {
                    // 鳴らし終える前に、連打の数が進んでいた。
                    let event = try #require(known.first { key.hasPrefix($0.id) })
                    guard case .gift(let gift) = event else { continue }
                    book.alerted(.gift(.init(
                        id: gift.id, publishedAtMs: gift.publishedAtMs, author: gift.author, name: gift.name, jewels: gift.jewels,
                        comboCount: Int(key.split(separator: "#")[1])!
                    )))
                }
                book.accept(step.events ?? [], nowEpochMs: start)
                #expect(history.write(book.take(nowEpochMs: start)))
                if let id = step.reopenAs { book = begin(id) }
            }
            let ledger = try #require(book.support)
            let since = try sample.need("sinceMs", as: Int64.self)
            let rows = try #require(history.attempt { try $0.rows(historyTables) })
            try sample.check(rows, except: ["totals", "list", "toAlert"])
            #expect(try sample.mismatches("totals", LiveCasterJSON.encode(ledger.totals)) == [])
            #expect(try sample.mismatches("list", LiveCasterJSON.encode(ledger.list.map(\.id))) == [])
            #expect(try sample.mismatches("toAlert", LiveCasterJSON.encode(ledger.toAlert(sinceMs: since).map(\.dedupeKey))) == [])
        }
    }

    @Test func purge() throws {
        for sample in try RawCase.all("db/purge", fields: ["rows", "action", "nowMs"]) {
            let room = Room()
            let history = History(directory: room.directory, nowMs: 0)
            let rows = try sample.need("rows", as: Rows.self)
            #expect(history.attempt { try $0.insert(rows, historyTables) } != nil)
            let now = try sample.need("nowMs", as: Int64.self)
            switch try sample.field("action", as: String.self) {
            case "EXPIRE": #expect(history.purgeExpired(nowMs: now))
            case "SIGN_OUT": #expect(history.purgeAccount())
            case "FORGET_YOUTUBE": #expect(history.purgeYouTube())
            case let other: Issue.record("知らない消し方: \(other ?? "")")
            }
            try sample.check(try #require(history.attempt { try $0.rows(historyTables) }))
        }
    }

    @Test func minutes() throws {
        for sample in try RawCase.all("db/minutes", fields: ["samples"]) {
            let room = Room()
            let history = History(directory: room.directory, nowMs: start)
            var book = SessionBook(sessionStart("s1"))
            for value in try sample.need("samples", as: [MetricSample].self) { book.minutes.add(value) }
            book.minutes.finish()
            #expect(history.write(book.take(nowEpochMs: start)))
            try sample.check(try #require(history.attempt { try $0.rows(historyTables) }))
        }
    }

    @Test func imports() throws {
        for sample in try RawCase.all("db/import", fields: ["files", "nowMs"]) {
            let room = Room()
            let now = try sample.need("nowMs", as: Int64.self)
            let files = try #require(try JSONSerialization.jsonObject(with: try sample.need("files")) as? [String: Any])
            for (name, content) in files {
                try JSONSerialization.data(withJSONObject: content).write(to: room.file(name))
            }
            // 2回目に何も増えないことも見る。
            for _ in 0..<2 {
                let history = History(directory: room.directory, nowMs: now)
                history.importFiles(from: room.directory, recordings: room.file("recordings"), app: sessionStart("").header, nowMs: now)
                try sample.check(try #require(history.attempt { try $0.rows(historyTables) }))
                history.close()
                for name in files.keys { #expect(!room.has(name)) }
            }
        }
    }

    @Test func scenes() throws {
        for sample in try RawCase.all("db/studio", fields: ["rows", "scenes", "nowMs", "secrets"]) {
            let room = Room()
            let vault = MemoryVault()
            func open() -> Studio { Studio(directory: room.directory, assets: room.file("assets"), vault: vault, nowMs: 0) }
            let studio = open()
            let rows = try sample.need("rows", as: Rows.self)
            #expect(studio.attempt { try $0.insert(rows, studioTables) } != nil)
            let scenes = try SceneCodec.decode(try sample.need("scenes"))
            #expect(studio.save(scenes, nowMs: try sample.need("nowMs", as: Int64.self)))
            try sample.check(try #require(studio.attempt { try $0.rows(studioTables) }))
            for secret in try sample.need("secrets", as: [String].self) { #expect(try !room.contains(secret)) }
            studio.close()
            // 読み直すと、URL も元どおり。
            #expect(open().scenes() == scenes)
        }
    }
}

func sessionStart(_ id: String, at: Int64 = start, title: String? = nil, destination: Destination = .account) -> SessionStart {
    SessionStart(
        header: SessionHeader(sessionId: id, startedAtEpochMs: at, deviceModel: "見本の機種", osVersion: "見本 1", appVersion: "0.1"),
        destination: destination, titleInput: title, orientation: .portrait, target: QualityTarget()
    )
}
