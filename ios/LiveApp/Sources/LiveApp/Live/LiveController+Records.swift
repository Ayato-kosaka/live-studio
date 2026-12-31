import Foundation
import LiveCore
import LiveStore

// 配信の記録（`history.db`）。配信の側は `Notes.book` に足すだけで、書くのは待たない。
extension LiveController {
    // MARK: 配信中

    /// いま読む枠の帳面を、前に受け取った分から始める。`reading` は、これから読む公開の配信。
    func openBook(reading next: PublicLive? = nil) async {
        guard let id = session?.id else { return }
        let (now, reading) = (status.value.broadcast, next ?? status.value.publicLive)
        guard let record = now.map(BroadcastRecord.init) ?? reading.map(BroadcastRecord.init) else { return }
        let chatId = now == nil ? reading?.liveChatId : now?.liveChatId
        if notes?.book.support?.broadcastId == record.id || notes?.book.accepts(record) == false { return }
        // 前に読んでいた枠の分。
        await saveRecords()
        let ledger = await history.ledger(sessionId: id, broadcastId: record.id)
        guard session?.id == id else { return }
        notes?.book.open(record, ledger: ledger)
        notes?.bookChatId = chatId
        update { $0.support = ledger.totals }
    }

    /// 前の回までに受け取った分。コメントの窓口が、一覧に戻し、もう一度は渡さない。
    func earlierSupport(_ liveChatId: String) -> EarlierSupport {
        guard let notes, notes.bookChatId == liveChatId else { return EarlierSupport() }
        return notes.book.support?.earlier ?? EarlierSupport()
    }

    /// つないだ直後には、始める前の投げ銭も届く。記録には入れ、もう一度は鳴らさない。
    private var alertsSinceMs: Int64 { (session?.log.header.startedAtEpochMs ?? .max) - Timing.clockSlackMs }

    /// 鳴らす前に落ちた分。
    func alertUnfinished() {
        guard let ledger = notes?.book.support else { return }
        alerts.remember(ledger.list)
        ring(ledger.toAlert(sinceMs: alertsSinceMs))
    }

    /// 届いた順に、数えて、記録して、鳴らす。記録に入る前には鳴らさない。
    func receive(_ events: [ChatEvent]) {
        let now = parts.clock.epochMs()
        notes?.insights.accept(events, nowEpochMs: now)
        // 枠を作った配信にコメント欄が無く、ほかの公開の配信を読んでいるときは、枠の記録に混ぜない。
        if let chatId = notes?.bookChatId, wantedChat() ?? chatId == chatId {
            notes?.book.accept(events, nowEpochMs: now)
            if let ledger = notes?.book.support, ledger.hasUnsaved {
                update { $0.support = ledger.totals }
                touchRecords()
            }
        }
        let since = alertsSinceMs
        ring(events.filter { $0.publishedAtMs >= since })
    }

    /// 隠している人の投げ銭は、映像に出さない。
    private func ring(_ events: [ChatEvent]) {
        let hidden = Set(parts.chat?.hidden.value.map(\.channelId) ?? [])
        alerts.offer(events.filter { !($0.author.map { hidden.contains($0.channelId) } ?? false) })
    }

    /// 通知の順番が来た。鳴らすものは、書いてから鳴らす。
    func alerted(_ event: ChatEvent, rings: Bool) async {
        notes?.book.alerted(event)
        if rings { await saveRecords() } else { touchRecords() }
    }

    func touchRecords() { recorded.send(recorded.value &+ 1) }

    /// 足したものを書く。続けて届いた分は1秒ぶんをまとめる。
    func keepRecords() async {
        for await _ in recorded.state.values() {
            await saveRecords()
            guard (try? await parts.clock.sleep(ms: Timing.recordEveryMs)) != nil else { return }
        }
    }

    /// 書けなければ、次に書く分に戻す。配信は止めない。
    func saveRecords() async {
        await recordLock.withLock {
            guard let page = notes?.book.take(nowEpochMs: parts.clock.epochMs()) else { return }
            if await history.write(page) { return }
            notes?.book.keep(page)
            update { $0.notRecorded = true }
        }
    }

    // MARK: YouTube から受け取ったものを消す（仕様8章）

    /// 期限の来たものを消す。アプリを開いたとき・前に戻したとき・OS に起こされたときに呼ぶ。
    public func forgetExpired() async {
        if status.value.isOnAir { return }
        await history.purgeExpired()
        await broadcasts.forgetExpired()
        await parts.sessionLogs.forgetExpired(nowMs: parts.clock.epochMs())
    }

    /// ログアウトした。ログインして読んだものを消す。配信中なら、この回はもう書かない。消せなければ false（次に開いたときに消す）。
    @discardableResult
    public func forgetAccount() async -> Bool {
        let done = await recordLock.withLock {
            notes?.book.signedOut()
            return await history.purgeAccount()
        }
        // もう消しに行けない。
        await broadcasts.forgetYouTube()
        await forgetLogs()
        return done
    }

    /// ログインなしで読んだものも消す。
    @discardableResult
    public func forgetYouTube() async -> Bool {
        let done = await recordLock.withLock {
            notes?.book.forgetYouTube()
            return await history.purgeYouTube()
        }
        await forgetLogs()
        // 作っただけの枠は、番号を捨てる前に消しておく。
        await broadcasts.sweep()
        await broadcasts.forgetYouTube()
        return done
    }

    private func forgetLogs() async {
        update { $0.support = notes?.book.support?.totals ?? SupportTotals() }
        // 書いている途中の回の計測には触らない。
        let current = session?.log.header.startedAtEpochMs ?? .max
        await parts.sessionLogs.forgetYouTube(startedBeforeEpochMs: current, startedAfterEpochMs: current)
    }

    // MARK: 途中で落ちたあと

    /// 途中で落ちた、続けられる配信があれば返す。
    public func interrupted() async -> OpenSession? {
        guard !status.value.isOnAir, let open = await history.interrupted() else { return nil }
        // 枠の記録が期限かログアウトで消えていれば、どの枠に続けるか分からない。
        if open.destination == .account, open.broadcastId == nil {
            await keepInterrupted(open)
            // 配信中にログアウトしてから落ちた回は、計測に数が残っている。
            await parts.sessionLogs.forgetYouTube(open.sessionId)
            return nil
        }
        return open
    }

    /// 落ちた配信を閉じて、まとめに残す。続けるとき・やめるときの両方で、先に呼ぶ。
    public func keepInterrupted(_ interrupted: OpenSession) async {
        let startedAt = Date(timeIntervalSince1970: Double(interrupted.startedAtEpochMs) / 1_000)
        let found = (try? FileManager.default.contentsOfDirectory(
            at: recordingDirectory, includingPropertiesForKeys: [.contentModificationDateKey]
        )) ?? []
        let files = found.compactMap { file -> (URL, Date)? in
            // 書きかけ（.part）は再生できず、次の録画を始めるときに消える。
            guard file.pathExtension == "mp4",
                  let changed = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, changed >= startedAt
            else { return nil }
            return (file, changed)
        }.sorted { $0.1 < $1.1 }.map(\.0)
        await history.closeInterrupted(
            interrupted.sessionId, summary: await parts.sessionLogs.summary(interrupted.sessionId), recordings: files.map(RecordingRecord.init)
        )
    }
}

extension RecordingRecord {
    init(_ file: URL) {
        let size = try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber
        self.init(name: file.lastPathComponent, bytes: size?.int64Value ?? 0)
    }
}
