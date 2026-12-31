import Foundation
import LiveCore
import Testing
@testable import LiveStore

struct HistoryTests {
    private let room = Room()
    private let broadcast = BroadcastRecord(id: "b1", access: .account, title: "読んだ題")

    private func open(at now: Int64 = start) -> History { History(directory: room.directory, nowMs: now) }

    private func begin(_ history: History, _ id: String = "s1", at: Int64 = start, title: String? = nil) -> SessionBook {
        var book = SessionBook(sessionStart(id, at: at, title: title))
        book.open(broadcast, ledger: history.ledger(sessionId: id, broadcastId: broadcast.id, nowMs: at))
        return book
    }

    private func superChat(_ id: String, at: Int64 = 1_000, by name: String = "見本の人") -> ChatEvent {
        .superChat(.init(
            id: id, publishedAtMs: start + at, author: ChatAuthor(channelId: "UC-\(name)", displayName: name),
            amount: ChatAmount(micros: 1_000_000, currency: "JPY", display: "¥1"), tier: 1, text: "見本の本文"
        ))
    }

    private func summary(_ id: String = "s1") -> SessionSummary {
        SessionSummary(
            header: sessionStart(id).header, durationMs: 60_000, sampleCount: 60, averageKbps: 5_800, averageFps: 29.5, disconnects: 1,
            disconnectedMs: 2_000, droppedByEncoder: 3, droppedByNetwork: 4, maxBatteryC: 39.5, batteryPercentUsed: 2, severeMs: nil,
            peakViewers: 12, chatReceived: 2
        )
    }

    private func end(_ history: History, _ id: String = "s1", leftOpen: Bool = false) {
        #expect(history.finish(id, SessionEnd(
            endedAtMs: start + 60_000, summary: summary(id), recordings: [RecordingRecord(name: "live-\(id)-01.mp4", bytes: 5)],
            recordingInterrupted: true, leftOpen: leftOpen
        )))
    }

    /// 配信中に数えたものと、残した行から作り直したものが同じになる。
    @Test func aRecapComesBackAsItWas() throws {
        let history = open()
        var book = begin(history)
        var live = InsightsRecorder(startedAtEpochMs: start)
        let gift = ChatEvent.gift(.init(id: "g", publishedAtMs: start + 70_000, author: ChatAuthor(channelId: "UC-g", displayName: "見本"), name: "花", jewels: 3, comboCount: 4))
        for (now, events) in [(1_000, [superChat("a"), superChat("b")]), (70_000, [gift]), (200_000, [superChat("c", at: 130_000)])] as [(Int64, [ChatEvent])] {
            book.accept(events, nowEpochMs: start + now)
            live.accept(events, nowEpochMs: start + now)
            book.statistics(atEpochMs: start + now, viewers: now / 1_000, likes: 9)
            live.statistics(atEpochMs: start + now, viewers: now / 1_000, likes: 9)
            #expect(history.write(book.take(nowEpochMs: start + now)))
        }
        end(history, leftOpen: true)
        history.close()

        let recap = try #require(open().recap("s1", nowMs: start + 1))
        #expect(recap.insights == live.snapshot())
        #expect(recap.title == "読んだ題")
        #expect(recap.watchUrl == "https://www.youtube.com/watch?v=b1")
        #expect(recap.leftOpenBroadcastId == "b1")
        #expect(recap.recordings == ["live-s1-01.mp4"])
        #expect(recap.recordingInterrupted)
        #expect(recap.summary.averageFps == 29.5 && recap.summary.maxBatteryC == 39.5 && recap.summary.severeMs == nil)
        #expect(recap.summary.peakViewers == 200)
        #expect(recap.summary.chatReceived == 4)
        #expect(recap.youTubeExpiresAtMs == start + 1_000 + 28 * day)
    }

    /// 期限を延ばさない。消すのが間に合っていなくても読めない。
    @Test func whatExpiredIsNotReadEvenBeforeItIsPurged() throws {
        let history = open()
        var book = begin(history, title: "入れた題")
        book.accept([superChat("a")], nowEpochMs: start)
        #expect(history.write(book.take(nowEpochMs: start)))
        var renamed = broadcast
        renamed.title = "変えた題"
        book.update(renamed)
        #expect(history.write(book.take(nowEpochMs: start + 5 * day)))
        end(history)
        #expect(history.recap("s1", nowMs: start + 28 * day - 1)?.title == "変えた題")
        let late = try #require(history.recap("s1", nowMs: start + 28 * day))
        #expect(late.title == "入れた題")
        #expect(late.watchUrl == nil && late.insights == nil && late.summary.peakViewers == nil && late.summary.chatReceived == 0)
        #expect(history.ledger(sessionId: "s2", broadcastId: "b1", nowMs: start + 28 * day).list.isEmpty)
        // 画面に持っている分も、同じ時刻で隠れる。
        let shown = try #require(history.recap("s1", nowMs: start))
        #expect(shown.shown(atEpochMs: start + 28 * day).insights == nil)
        #expect(shown.shown(atEpochMs: start + 28 * day - 1) == shown)
    }

    @Test func purgedNamesAreGoneFromTheFiles() throws {
        let history = open()
        var book = begin(history)
        book.accept((0..<200).map { superChat("a\($0)", by: "のこってはいけない名前") }, nowEpochMs: start)
        #expect(history.write(book.take(nowEpochMs: start)))
        #expect(try room.contains("のこってはいけない名前"))
        #expect(history.purgeAccount())
        #expect(try !room.contains("のこってはいけない名前"))
        #expect(try !room.contains("見本の本文"))
    }

    /// 投稿を消されたら、名前はファイルからも消える（次に控えを空にしたとき）。
    @Test func aDeletedMessageLeavesNoName() throws {
        let history = open()
        var book = begin(history)
        book.accept([superChat("a", by: "けされた名前")], nowEpochMs: start)
        #expect(history.write(book.take(nowEpochMs: start)))
        book.accept([.deleted(.init(id: "a", publishedAtMs: start + 2_000))], nowEpochMs: start)
        #expect(history.write(book.take(nowEpochMs: start)))
        history.close()
        #expect(try !room.contains("けされた名前"))
    }

    /// 空きが無くなっても失わず、空いたら、途中の配信の行から全部書ける。
    @Test func whatCouldNotBeWrittenIsWrittenLater() throws {
        let history = open()
        #expect(history.attempt { try $0.query("PRAGMA max_page_count = 1") { _ in } } != nil)
        var book = begin(history)
        book.mark(SessionMark(atMs: 0, kind: .streamStarted))
        book.accept((0..<500).map { superChat("a\($0)") }, nowEpochMs: start)
        book.statistics(atEpochMs: start, viewers: 3, likes: nil)
        for _ in 0..<3 {
            let page = book.take(nowEpochMs: start)
            #expect(!history.write(page))
            book.keep(page)
        }
        #expect(history.recaps(nowMs: start).isEmpty)
        #expect(history.attempt { try $0.query("PRAGMA max_page_count = 100000") { _ in } } != nil)
        #expect(history.write(book.take(nowEpochMs: start)))
        let rows = try #require(history.attempt { try $0.rows(historyTables) })
        #expect(rows["support_event"]?.count == 500)
        #expect(rows["live_session"]?.first?["broadcast_id"] == .text("b1"))
        #expect(rows["session_event"]?.count == 1)
        #expect(rows["youtube_minute"]?.first?["viewers_max"] == .int(3))
        // もう書くものは無い。
        #expect(book.take(nowEpochMs: start).support.isEmpty)
    }

    @Test func aCrashedSessionIsFoundAndClosed() throws {
        let first = open()
        var old = SessionBook(sessionStart("old", at: start - day, destination: .streamKey))
        #expect(first.write(old.take(nowEpochMs: start - day + 9_000)))
        var book = begin(first)
        #expect(first.write(book.take(nowEpochMs: start + 120_000)))
        first.close()

        let history = open()
        #expect(history.recaps(nowMs: start).isEmpty)
        let found = try #require(history.interrupted(nowMs: start))
        #expect(found == OpenSession(
            sessionId: "s1", startedAtEpochMs: start, destination: .account, orientation: .portrait, broadcastId: "b1", title: "読んだ題"
        ))
        #expect(history.finish("s1", SessionEnd(endedAtMs: nil, summary: nil, recordings: [], recordingInterrupted: false, leftOpen: false)))
        #expect(history.interrupted(nowMs: start) == nil)
        #expect(history.recaps(nowMs: start).map(\.id) == ["s1", "old"])
        #expect(history.recaps(nowMs: start).map(\.summary.durationMs) == [120_000, 9_000])
    }

    @Test func signingOutWhileLiveStopsWritingWhatCameFromYouTube() throws {
        let history = open()
        var book = begin(history)
        book.accept([superChat("a")], nowEpochMs: start)
        let page = book.take(nowEpochMs: start)
        book.forgetYouTube()
        // 書けずに戻ってきた分も、もう持たない。
        book.keep(page)
        book.accept([superChat("b")], nowEpochMs: start)
        book.statistics(atEpochMs: start, viewers: 5, likes: 5)
        book.minutes.add(MetricSample(
            atMs: 0, quality: QualityState(thermalLevel: .normal, resolution: .p720, fps: 30, videoBitrateKbps: 4_000, widgetFps: 15, beauty: .full, preview: .full),
            encodedFps: 30, sentKbps: 4_000, queuedMs: 0, droppedByEncoder: 0, droppedByNetwork: 0, connected: true
        ))
        book.minutes.finish()
        #expect(history.write(book.take(nowEpochMs: start)))
        let rows = try #require(history.attempt { try $0.rows(historyTables) })
        #expect(rows["youtube_broadcast"]?.isEmpty == true && rows["support_event"]?.isEmpty == true && rows["youtube_minute"]?.isEmpty == true)
        #expect(rows["session_minute"]?.count == 1)
    }

    /// 前に公開の配信として読んだ枠を、ログインして使ったら、ログアウトで消える側に移る。
    @Test func aPublicBroadcastUsedWhileSignedInBelongsToTheAccount() throws {
        let history = open()
        var watching = SessionBook(sessionStart("s0", destination: .streamKey))
        watching.open(BroadcastRecord(PublicLive(videoId: "b1", title: "公開", liveChatId: "c")), ledger: SupportLedger(sessionId: "s0", broadcastId: "b1"))
        #expect(history.write(watching.take(nowEpochMs: start)))
        #expect(history.purgeAccount())
        var rows = try #require(history.attempt { try $0.rows(historyTables) })
        #expect(rows["youtube_broadcast"]?.count == 1)
        #expect(rows["live_session"]?.first?["broadcast_id"] == .null)
        var book = begin(history)
        #expect(history.write(book.take(nowEpochMs: start)))
        #expect(history.purgeAccount())
        rows = try #require(history.attempt { try $0.rows(historyTables) })
        #expect(rows["youtube_broadcast"]?.isEmpty == true)
    }

    @Test func theChannelIsTiedToBroadcastsReadBeforeIt() throws {
        let history = open()
        var book = begin(history)
        #expect(history.write(book.take(nowEpochMs: start)))
        #expect(history.verified(MyChannel(id: "UC-old", title: "前"), nowMs: start))
        #expect(history.attempt { try $0.query("SELECT channel_id FROM youtube_broadcast") { $0[0] } } == [.text("UC-old")])
        #expect(history.verified(MyChannel(id: "UC-me", title: "見本"), nowMs: start + 1))
        let rows = try #require(history.attempt { try $0.rows(historyTables) })
        #expect(rows["youtube_channel"]?.map { $0["channel_id"] } == [.text("UC-me")], "前のチャンネルから得たものは、別のチャンネルに替えたら持ち続けない")
        #expect(rows["youtube_broadcast"]?.isEmpty == true)
    }

    @Test func aBroadcastWithoutAnOwnerIsNotGivenToTheNextChannel() throws {
        let history = open()
        var book = begin(history)
        #expect(history.write(book.take(nowEpochMs: start)))
        #expect(history.accountChanged())
        #expect(history.verified(MyChannel(id: "UC-me", title: "見本"), nowMs: start))
        #expect(history.attempt { try $0.int("SELECT COUNT(*) FROM youtube_broadcast") } == 0)
    }

    @Test func deletingARecapTakesItsBroadcastUnlessAnotherUsesIt() throws {
        let history = open()
        for id in ["s1", "s2"] {
            var book = begin(history, id)
            #expect(history.write(book.take(nowEpochMs: start)))
            end(history, id)
        }
        #expect(history.delete("s1"))
        var rows = try #require(history.attempt { try $0.rows(historyTables) })
        #expect(rows["youtube_broadcast"]?.count == 1 && rows["recording_file"]?.count == 1)
        #expect(history.completed("b1"))
        #expect(history.delete("s2"))
        rows = try #require(history.attempt { try $0.rows(historyTables) })
        #expect(rows.values.flatMap { $0 }.isEmpty)
    }

    /// ログインなしで読んだ配信は、回と結んでいない。まとめを消したら、一緒に消える。
    @Test func deletingARecapTakesThePublicChatItRead() throws {
        let history = open()
        var book = SessionBook(sessionStart("s1", destination: .streamKey))
        book.open(BroadcastRecord(PublicLive(videoId: "p1", title: "公開", liveChatId: "c")), ledger: SupportLedger(sessionId: "s1", broadcastId: "p1"))
        book.accept([superChat("a")], nowEpochMs: start)
        #expect(history.write(book.take(nowEpochMs: start)))
        #expect(history.delete("s1"))
        let rows = try #require(history.attempt { try $0.rows(historyTables) })
        #expect(rows.values.flatMap { $0 }.isEmpty)
    }

    private func block(_ history: History, _ sql: String) { #expect(history.attempt { try $0.execute(sql) } != nil) }

    /// 消せなかったら、見せるのをやめて、次に消す。
    @Test func whatCouldNotBeErasedIsHiddenAndErasedLater() throws {
        let history = open()
        var book = begin(history)
        book.accept([superChat("a", by: "のこってはいけない名前")], nowEpochMs: start)
        #expect(history.write(book.take(nowEpochMs: start)))
        end(history)
        block(history, "CREATE TRIGGER t BEFORE DELETE ON youtube_broadcast BEGIN SELECT RAISE(ABORT, '見本'); END")
        #expect(!history.purgeYouTube())
        #expect(history.recaps(nowMs: start).first?.watchUrl == nil && history.recap("s1", nowMs: start)?.insights == nil)
        block(history, "DROP TRIGGER t")
        history.close()

        // 落ちて、開き直した。
        let next = open()
        next.importFiles(from: room.directory, recordings: room.directory, app: sessionStart("").header, nowMs: start)
        next.close()
        #expect(try !room.contains("のこってはいけない名前"))
        #expect(!room.has("history.db.forget") && !room.has("history.db.forget-all"))
    }

    /// 前に消し残した「ログインなしで読んだ分も」を、あとからのログアウトで弱めない。
    @Test func signingOutLaterDoesNotWeakenAnUnfinishedErase() throws {
        let history = open()
        var book = SessionBook(sessionStart("s1", destination: .streamKey))
        book.open(BroadcastRecord(PublicLive(videoId: "p1", title: "公開", liveChatId: "c")), ledger: SupportLedger(sessionId: "s1", broadcastId: "p1"))
        #expect(history.write(book.take(nowEpochMs: start)))
        block(history, "CREATE TRIGGER t BEFORE DELETE ON youtube_broadcast BEGIN SELECT RAISE(ABORT, '見本'); END")
        #expect(!history.purgeYouTube())
        block(history, "DROP TRIGGER t")
        #expect(history.purgeAccount())
        #expect(history.attempt { try $0.int("SELECT COUNT(*) FROM youtube_broadcast") } == 0)
    }

    /// 消す印があるのに、取り込んでいない前の版のファイルから戻さない。
    @Test func anUnfinishedEraseCoversTheOldFiles() throws {
        var recap = Recap(summary: summary(), title: "前の版の題")
        recap.watchUrl = "https://www.youtube.com/watch?v=AAAAAAAAAAA"
        struct Saved: Encodable { let recaps: [Recap] }
        try LiveCasterJSON.encode(Saved(recaps: [recap])).write(to: room.file("recaps.json"))
        try room.write("", to: "history.db.forget")
        let history = open(at: start)
        history.importFiles(from: room.directory, recordings: room.directory, app: sessionStart("").header, nowMs: start)
        #expect(history.recaps(nowMs: start).map(\.title) == [""])
        history.close()
        #expect(try !room.contains("前の版の題"))
    }

    /// 書けなかったまとめを、ログアウトのあとに書いても、消したものは戻らない。
    @Test func aSessionWrittenLateHasNothingFromYouTubeAfterSigningOut() throws {
        let history = open()
        var book = begin(history, title: "入れた題")
        book.accept([superChat("a")], nowEpochMs: start)
        let recap = Recap(summary: summary(), title: "読んだ題", watchUrl: "https://example.invalid/", leftOpenBroadcastId: "b1")
        var late = UnsavedSession(recap: recap, page: book.take(nowEpochMs: start), end: SessionEnd(
            endedAtMs: start + 60_000, summary: summary(), recordings: [], recordingInterrupted: false, leftOpen: true
        ))
        let kept = late
        late.forgetYouTube()
        #expect(late.recap.watchUrl == nil && late.recap.leftOpenBroadcastId == nil)
        #expect(late.save(to: history) && late.save(to: history))
        #expect(history.recaps(nowMs: start).map(\.title) == ["入れた題"])
        #expect(history.attempt { try $0.int("SELECT COUNT(*) FROM youtube_broadcast") } == 0)
        #expect(kept.save(to: history))
        #expect(history.recaps(nowMs: start).map(\.leftOpenBroadcastId) == ["b1"])
    }

    @Test func aFileSetAsideWhileTheClockWasAheadIsNotKept() throws {
        let now = Int64(Date().timeIntervalSince1970 * 1_000)
        for (days, stays) in [(100, false), (-2, false), (0, true)] {
            try room.write("名前", to: "history.db.unreadable")
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: Double(days) * 86_400)], ofItemAtPath: room.file("history.db.unreadable").path)
            #expect(open(at: now).purgeExpired(nowMs: now))
            #expect(room.has("history.db.unreadable") == stays)
        }
    }

    /// 書けないあいだに終わった・落ちたときのために、元のファイルを消さない。
    @Test func aFailedImportKeepsTheFiles() throws {
        let now = Int64(Date().timeIntervalSince1970 * 1_000)
        let recap = Recap(summary: summary(), title: "題")
        struct Saved: Encodable { let recaps: [Recap] }
        try LiveCasterJSON.encode(Saved(recaps: [recap])).write(to: room.file("recaps.json"))
        let history = open(at: now)
        #expect(history.attempt { try $0.execute("CREATE TRIGGER t BEFORE INSERT ON live_session BEGIN SELECT RAISE(ABORT, '見本'); END") } != nil)
        history.importFiles(from: room.directory, recordings: room.directory, app: sessionStart("").header, nowMs: now)
        #expect(room.has("recaps.json"))
        #expect(history.attempt { try $0.execute("DROP TRIGGER t") } != nil)
        history.importFiles(from: room.directory, recordings: room.directory, app: sessionStart("").header, nowMs: now)
        #expect(!room.has("recaps.json"))
        #expect(history.recaps(nowMs: now).map(\.id) == ["s1"])
    }
}
