import Foundation
import LiveCore

/// 配信の記録（`history.db`、8表）。呼んだスレッドで読み書きするので、アプリでは1本の列から呼ぶ。
///
/// 開けないとき・書けないときも投げない。読みは空、書きは false を返し、配信は続けられる。
public final class History: Sendable {
    /// YouTube の決まりは30日。確かめる間隔と時計のずれの分を見て、28日で消す。
    public static let keepYouTubeMs: Int64 = 28 * 24 * 60 * 60_000
    /// 分ごとの計測と、出来事。
    static let keepMinutesMs: Int64 = 365 * 24 * 60 * 60_000
    /// これより先の時刻が付いたものは、時計が進んでいたあいだに保存したもの。戻すといつまでも古くならないので、期限が来たものと同じに扱う。
    public static let clockSlackMs: Int64 = 24 * 60 * 60_000
    /// 退避した読めないファイルには、送った人の名前が入っている。期限を1件ずつ見られないので、早く捨てる。
    private static let keepSetAsideMs: Int64 = 24 * 60 * 60_000

    public let condition: StoreCondition
    private let file: DatabaseFile
    private let database: DatabaseBox

    /// `directory` に開き、期限の来たものを消してから返す。
    public convenience init(directory: URL, nowMs: Int64) {
        self.init(directory: directory, schema: .history)
        purgeExpired(nowMs: nowMs)
    }

    init(directory: URL, schema: Schema) {
        file = DatabaseFile(directory: directory, schema: schema)
        let opened = file.open()
        condition = opened.condition
        database = DatabaseBox(opened.database)
    }

    /// `work` を1つの取引で行う。だめなら nil。
    /// 使っている途中で壊れていると分かったら、この回は書くのをやめ、次に開くときに作り直す（いま作り直すと、続きの行の親が無い）。
    func attempt<Result>(_ work: (Database) throws -> Result) -> Result? {
        database.attempt(onBroken: file.markBroken, work)
    }

    /// `work` を1つの取引で行う。だめなら false。
    func done(_ work: (Database) throws -> Void) -> Bool { attempt(work) != nil }

    public func close() { database.close() }

    // MARK: 配信中

    /// 1つの取引で書く。書けなければ false で、何も書いていない。
    public func write(_ page: SessionPage) -> Bool { done { try Self.write(page, $0) } }

    private static func write(_ page: SessionPage, _ db: Database) throws {
        let id = page.start.header.sessionId
        if let broadcast = page.broadcast { try save(broadcast, nowMs: page.nowEpochMs, db) }
        if page.isFirst { try insert(page.start, state: "LIVE", broadcastId: nil, db) }
        if let title = page.titleInput { try db.update("live_session", ["title_input": .text(title)], where: "session_id = ?", [.text(id)]) }
        // 配信キーの配信で公開のコメントだけを読んだときは、枠と結ばない。
        if let broadcast = page.broadcast, broadcast.access == .account {
            try db.update("live_session", ["broadcast_id": .text(broadcast.id)], where: "session_id = ?", [.text(id)])
        }
        try db.run("UPDATE live_session SET last_alive_at_ms = MAX(last_alive_at_ms, ?) WHERE session_id = ?", [.int(page.nowEpochMs), .text(id)])
        for minute in page.minutes { try insert(minute, id, db) }
        for (seq, mark) in page.marks {
            try db.insert("session_event", [
                "session_id": .text(id), "seq": SQLValue(seq), "elapsed_ms": .int(mark.atMs), "kind": .text(mark.kind.rawValue), "detail": .text(mark.detail),
            ], or: "REPLACE")
        }
        guard let broadcastId = page.broadcastId else { return }
        for minute in page.reactions { try insert(minute, id, broadcastId, db) }
        for row in page.support { try insert(row, db) }
    }

    /// 初めてなら期限を決めて入れ、前からあれば、期限を延ばさずに題などを新しくする。
    static func save(_ broadcast: BroadcastRecord, nowMs: Int64, needsComplete: Bool = false, _ db: Database) throws {
        try db.insert("youtube_broadcast", [
            "broadcast_id": .text(broadcast.id), "access": .text(broadcast.access.rawValue), "title": .text(broadcast.title),
            "needs_complete": SQLValue(needsComplete), "saved_at_ms": .int(nowMs), "expires_at_ms": .int(nowMs + keepYouTubeMs),
        ], or: "IGNORE")
        try db.update("youtube_broadcast", [
            "title": .text(broadcast.title), "privacy": SQLValue(broadcast.privacy?.rawValue),
            "scheduled_start_ms": SQLValue(broadcast.scheduledStartMs), "actual_start_ms": SQLValue(broadcast.actualStartMs),
        ], where: "broadcast_id = ?", [.text(broadcast.id)])
        if broadcast.access == .account {
            // 前に公開の配信として読んだ枠でも、ログインして使ったら、ログアウトで消す。
            try db.run("UPDATE youtube_broadcast SET access = 'ACCOUNT' WHERE broadcast_id = ?", [.text(broadcast.id)])
            try db.run(
                "UPDATE youtube_broadcast SET channel_id = (SELECT channel_id FROM youtube_channel WHERE is_current = 1) WHERE broadcast_id = ? AND channel_id IS NULL",
                [.text(broadcast.id)]
            )
        }
    }

    static func insert(_ start: SessionStart, state: String, broadcastId: String?, _ db: Database) throws {
        let header = start.header
        try db.insert("live_session", [
            "session_id": .text(header.sessionId), "broadcast_id": SQLValue(broadcastId), "state": .text(state),
            "destination": .text(start.destination.rawValue), "title_input": SQLValue(start.titleInput),
            "orientation": .text(start.orientation.rawValue), "started_at_ms": .int(header.startedAtEpochMs),
            "last_alive_at_ms": .int(header.startedAtEpochMs), "device_model": .text(header.deviceModel),
            "os_version": .text(header.osVersion), "app_version": .text(header.appVersion),
            "target_resolution": .text(start.target.resolution.rawValue), "target_fps": SQLValue(start.target.fps),
            "target_kbps": SQLValue(start.target.videoBitrateKbps),
        ], or: "IGNORE")
    }

    private static func insert(_ minute: SessionMinute, _ id: String, _ db: Database) throws {
        try db.insert("session_minute", [
            "session_id": .text(id), "minute_index": .int(minute.index), "sample_count": SQLValue(minute.sampleCount),
            "connected_sec": SQLValue(minute.connectedSec), "average_kbps": SQLValue(minute.averageKbps), "average_fps": .real(minute.averageFps),
            "max_queued_ms": .int(minute.maxQueuedMs), "dropped_by_encoder": .int(minute.droppedByEncoder),
            "dropped_by_network": .int(minute.droppedByNetwork), "resolution": .text(minute.resolution.rawValue),
            "target_fps": SQLValue(minute.targetFps), "thermal_level": .text(minute.thermalLevel.rawValue),
            "max_battery_c": SQLValue(minute.maxBatteryC), "battery_percent": SQLValue(minute.batteryPercent),
            "average_cpu_percent": SQLValue(minute.averageCpuPercent), "max_memory_mb": SQLValue(minute.maxMemoryMb),
            "network_kind": SQLValue(minute.networkKind?.rawValue),
        ], or: "REPLACE")
    }

    static func insert(_ minute: YouTubeMinute, _ id: String, _ broadcastId: String, _ db: Database) throws {
        try db.insert("youtube_minute", [
            "session_id": .text(id), "minute_index": .int(minute.index), "broadcast_id": .text(broadcastId),
            "viewers_max": SQLValue(minute.viewersMax), "likes_last": SQLValue(minute.likesLast), "chat_count": .int(minute.chatCount),
        ], or: "REPLACE")
    }

    private static func insert(_ row: SupportRow, _ db: Database) throws {
        try db.insert("support_event", [
            "support_id": .text(row.id), "session_id": .text(row.sessionId), "broadcast_id": .text(row.broadcastId),
            "kind": .text(row.kind.rawValue), "published_at_ms": .int(row.publishedAtMs), "author_channel_id": SQLValue(row.authorChannelId),
            "author_name": SQLValue(row.authorName), "message": SQLValue(row.message), "amount_micros": SQLValue(row.amount?.micros),
            "currency": SQLValue(row.amount?.currency), "amount_display": SQLValue(row.amount?.display), "tier": SQLValue(row.tier),
            "item_name": SQLValue(row.itemName), "months": SQLValue(row.months), "gift_count": SQLValue(row.giftCount),
            "jewels": SQLValue(row.jewels), "combo_count": SQLValue(row.comboCount), "alerted": SQLValue(row.alerted),
            "removed_at_ms": SQLValue(row.removedAtMs),
        ], or: "REPLACE")
    }

    /// 枠の帳面を、前に書いた分から始める。
    public func ledger(sessionId: String, broadcastId: String, nowMs: Int64) -> SupportLedger {
        let rows = attempt {
            try Self.support($0, "e.broadcast_id = ? AND b.expires_at_ms > ?", [.text(broadcastId), .int(nowMs)])
        }
        return SupportLedger(sessionId: sessionId, broadcastId: broadcastId, saved: rows ?? [])
    }

    private static func support(_ db: Database, _ condition: String, _ values: [SQLValue]) throws -> [SupportRow] {
        try db.query("""
            SELECT support_id, session_id, e.broadcast_id, kind, published_at_ms, author_channel_id, author_name, message, amount_micros,
              currency, amount_display, tier, item_name, months, gift_count, jewels, combo_count, alerted, removed_at_ms
            FROM support_event e JOIN youtube_broadcast b ON b.broadcast_id = e.broadcast_id
            WHERE \(condition) ORDER BY published_at_ms, support_id
            """, values) { row -> SupportRow? in
            // 新しい版が足した種類は、読み飛ばす。
            guard let id = row[0].text, let sessionId = row[1].text, let broadcastId = row[2].text,
                  let kind = row[3].text.flatMap(SupportKind.init), let publishedAtMs = row[4].int
            else { return nil }
            var event = SupportRow(id: id, sessionId: sessionId, broadcastId: broadcastId, kind: kind, publishedAtMs: publishedAtMs)
            (event.authorChannelId, event.authorName, event.message) = (row[5].text, row[6].text, row[7].text)
            if let micros = row[8].int, let currency = row[9].text {
                event.amount = ChatAmount(micros: micros, currency: currency, display: row[10].text ?? "")
            }
            (event.tier, event.itemName) = (row[11].int.map { Int($0) }, row[12].text)
            (event.months, event.giftCount) = (row[13].int.map { Int($0) }, row[14].int.map { Int($0) })
            (event.jewels, event.comboCount) = (row[15].int.map { Int($0) }, row[16].int.map { Int($0) })
            (event.alerted, event.removedAtMs) = (row[17].int == 1, row[18].int)
            return event
        }.compactMap(\.self)
    }

    // MARK: 終わったあと

    /// 始めた記録を書けていなかった回では false。
    public func finish(_ id: String, _ end: SessionEnd) -> Bool {
        done { db in
            let found = try db.update("live_session", [
                "state": .text(end.endedAtMs == nil ? "INTERRUPTED" : "ENDED"), "ended_at_ms": SQLValue(end.endedAtMs),
                "recording_interrupted": SQLValue(end.recordingInterrupted),
            ], where: "session_id = ?", [.text(id)])
            guard found == 1 else { throw DatabaseError(code: 0, message: "始めた記録が無い") }
            if let endedAtMs = end.endedAtMs {
                try db.run("UPDATE live_session SET last_alive_at_ms = MAX(last_alive_at_ms, ?) WHERE session_id = ?", [.int(endedAtMs), .text(id)])
            }
            if let summary = end.summary { try Self.save(summary, db) } else {
                try db.run("UPDATE live_session SET duration_ms = MAX(last_alive_at_ms - started_at_ms, 0) WHERE session_id = ?", [.text(id)])
            }
            let startedAtMs = try db.int("SELECT started_at_ms FROM live_session WHERE session_id = ?", [.text(id)])
            try Self.save(end.recordings, id, startedAtMs: startedAtMs, db)
            if end.leftOpen {
                try db.run(
                    "UPDATE youtube_broadcast SET needs_complete = 1 WHERE broadcast_id = (SELECT broadcast_id FROM live_session WHERE session_id = ?)",
                    [.text(id)]
                )
            }
        }
    }

    static func save(_ summary: SessionSummary, _ db: Database) throws {
        try db.update("live_session", [
            "duration_ms": .int(summary.durationMs), "sample_count": .int(summary.sampleCount), "average_kbps": SQLValue(summary.averageKbps),
            "average_fps": SQLValue(summary.averageFps), "disconnects": SQLValue(summary.disconnects),
            "disconnected_ms": .int(summary.disconnectedMs), "dropped_by_encoder": .int(summary.droppedByEncoder),
            "dropped_by_network": .int(summary.droppedByNetwork), "max_battery_c": SQLValue(summary.maxBatteryC),
            "battery_percent_used": SQLValue(summary.batteryPercentUsed), "severe_ms": SQLValue(summary.severeMs),
        ], where: "session_id = ?", [.text(summary.header.sessionId)])
    }

    static func save(_ recordings: [RecordingRecord], _ id: String, startedAtMs: Int64, _ db: Database) throws {
        for (index, recording) in recordings.enumerated() {
            try db.insert("recording_file", [
                "file_name": .text(recording.name), "session_id": .text(id), "part": SQLValue(index + 1), "state": .text("READY"),
                "started_at_ms": .int(startedAtMs), "byte_size": .int(recording.bytes),
            ], or: "IGNORE")
        }
    }

    /// 途中で落ちたままの配信。いちばん新しい1つだけを返し、ほかは落ちたものとして閉じる。
    public func interrupted(nowMs: Int64) -> OpenSession? {
        attempt { db in
            let open = try db.query("""
                SELECT session_id, started_at_ms, destination, orientation, b.broadcast_id, COALESCE(b.title, title_input, '')
                FROM live_session s LEFT JOIN youtube_broadcast b ON b.broadcast_id = s.broadcast_id AND b.expires_at_ms > ?
                WHERE state = 'LIVE' ORDER BY started_at_ms DESC
                """, [.int(nowMs)]) { row in
                OpenSession(
                    sessionId: row[0].text ?? "", startedAtEpochMs: row[1].int ?? 0,
                    destination: row[2].text.flatMap(Destination.init) ?? .streamKey, orientation: row[3].text.flatMap(Orientation.init) ?? .portrait,
                    broadcastId: row[4].text, title: row[5].text ?? ""
                )
            }
            for old in open.dropFirst() {
                try db.run(
                    "UPDATE live_session SET state = 'INTERRUPTED', duration_ms = MAX(last_alive_at_ms - started_at_ms, 0) WHERE session_id = ?",
                    [.text(old.sessionId)]
                )
            }
            return open.first
        } ?? nil
    }

    /// 終わった配信の全部。新しい順。移り変わり（`insights`）は大きいので入れない。
    public func recaps(nowMs: Int64) -> [Recap] {
        let all = recaps(nowMs: nowMs, "s.state != 'LIVE'", [])
        // 消せなかったものは、残っていても見せない。
        return leftToForget == nil ? all : all.map(\.withoutYouTube)
    }

    /// 1回ぶん。移り変わりも読む。
    public func recap(_ id: String, nowMs: Int64) -> Recap? {
        guard var recap = recaps(nowMs: nowMs, "s.session_id = ?", [.text(id)]).first else { return nil }
        if leftToForget != nil { return recap.withoutYouTube }
        recap.insights = insights(id, startedAtMs: recap.summary.header.startedAtEpochMs, nowMs: nowMs)
        return recap
    }

    private func recaps(nowMs: Int64, _ condition: String, _ values: [SQLValue]) -> [Recap] {
        attempt { db in
            var files: [String: [String]] = [:]
            for (id, name) in try db.query("SELECT session_id, file_name FROM recording_file ORDER BY session_id, part", [], { ($0[0].text ?? "", $0[1].text ?? "") }) {
                files[id, default: []].append(name)
            }
            // 消すのが間に合っていなくても、期限を過ぎた枠のものは読まない。
            return try db.query("""
                SELECT s.session_id, s.started_at_ms, s.device_model, s.os_version, s.app_version, s.duration_ms, s.sample_count,
                  s.average_kbps, s.average_fps, s.disconnects, s.disconnected_ms, s.dropped_by_encoder, s.dropped_by_network,
                  s.max_battery_c, s.battery_percent_used, s.severe_ms, s.recording_interrupted, COALESCE(b.title, s.title_input, ''),
                  b.broadcast_id, b.needs_complete, MIN(COALESCE(b.expires_at_ms, y.expires_at_ms), COALESCE(y.expires_at_ms, b.expires_at_ms)),
                  y.viewers, y.chat
                FROM live_session s
                LEFT JOIN youtube_broadcast b ON b.broadcast_id = s.broadcast_id AND b.expires_at_ms > ?
                LEFT JOIN (
                  SELECT m.session_id, MAX(m.viewers_max) AS viewers, SUM(m.chat_count) AS chat, MIN(o.expires_at_ms) AS expires_at_ms
                  FROM youtube_minute m JOIN youtube_broadcast o ON o.broadcast_id = m.broadcast_id
                  WHERE o.expires_at_ms > ? GROUP BY m.session_id
                ) y ON y.session_id = s.session_id
                WHERE \(condition) ORDER BY s.started_at_ms DESC
                """, [.int(nowMs), .int(nowMs)] + values) { row in
                let id = row[0].text ?? ""
                let summary = SessionSummary(
                    header: SessionHeader(
                        sessionId: id, startedAtEpochMs: row[1].int ?? 0, deviceModel: row[2].text ?? "", osVersion: row[3].text ?? "",
                        appVersion: row[4].text ?? ""
                    ),
                    durationMs: row[5].int ?? 0, sampleCount: row[6].int ?? 0, averageKbps: Int(row[7].int ?? 0), averageFps: Float(row[8].real ?? 0),
                    disconnects: Int(row[9].int ?? 0), disconnectedMs: row[10].int ?? 0, droppedByEncoder: row[11].int ?? 0,
                    droppedByNetwork: row[12].int ?? 0, maxBatteryC: row[13].real.map { Float($0) }, batteryPercentUsed: row[14].int.map { Int($0) },
                    severeMs: row[15].int, peakViewers: row[21].int, chatReceived: row[22].int ?? 0
                )
                let broadcastId = row[18].text
                return Recap(
                    summary: summary, title: row[17].text ?? "", watchUrl: broadcastId.map(BroadcastRecord.watchUrl), recordings: files[id] ?? [],
                    recordingInterrupted: row[16].int == 1, leftOpenBroadcastId: row[19].int == 1 ? broadcastId : nil,
                    youTubeExpiresAtMs: row[20].int
                )
            }
        } ?? []
    }

    private func insights(_ id: String, startedAtMs: Int64, nowMs: Int64) -> SessionInsights? {
        attempt { db in
            var recorder = InsightsRecorder(startedAtEpochMs: startedAtMs)
            let minutes = try db.query("""
                SELECT minute_index, viewers_max, likes_last, chat_count FROM youtube_minute m
                JOIN youtube_broadcast b ON b.broadcast_id = m.broadcast_id
                WHERE session_id = ? AND b.expires_at_ms > ? ORDER BY minute_index
                """, [.text(id), .int(nowMs)]) { ($0[0].int ?? 0, $0[1].int, $0[2].int, $0[3].int ?? 0) }
            for (index, viewers, likes, chat) in minutes { recorder.restore(minute: index, viewers: viewers, likes: likes, chat: chat) }
            let support = try Self.support(db, "session_id = ? AND b.expires_at_ms > ?", [.text(id), .int(nowMs)])
            recorder.restore(support: support.map(\.event))
            return recorder.snapshot().nonEmpty
        } ?? nil
    }

    public func delete(_ id: String) -> Bool {
        done { db in
            try db.run("DELETE FROM recording_file WHERE session_id = ?", [.text(id)])
            try db.run("DELETE FROM live_session WHERE session_id = ?", [.text(id)])
            // その回だけが使っていた枠。ログインなしで読んだ配信は、回と結んでいない。
            try db.run("""
                DELETE FROM youtube_broadcast WHERE broadcast_id NOT IN (SELECT broadcast_id FROM live_session WHERE broadcast_id IS NOT NULL)
                  AND broadcast_id NOT IN (SELECT broadcast_id FROM youtube_minute) AND broadcast_id NOT IN (SELECT broadcast_id FROM support_event)
                """)
        }
    }

    /// YouTube の側で終えられた。
    public func completed(_ broadcastId: String) -> Bool {
        done { try $0.update("youtube_broadcast", ["needs_complete": .int(0)], where: "broadcast_id = ?", [.text(broadcastId)]) }
    }

    // MARK: アカウントと消去

    /// API でいま読めたチャンネル。許可が生きていることを確かめた印にもなる。前と違えば、前のチャンネルから得たものを消す。
    @discardableResult
    public func verified(_ channel: MyChannel, nowMs: Int64) -> Bool {
        purge { db in
            let others = try db.run("DELETE FROM youtube_channel WHERE channel_id != ?", [.text(channel.id)])
            try db.insert("youtube_channel", [
                "channel_id": .text(channel.id), "title": .text(channel.title), "verified_at_ms": .int(nowMs),
            ], or: "IGNORE")
            try db.update("youtube_channel", [
                "title": .text(channel.title), "avatar_url": SQLValue(channel.avatarUrl), "is_current": .int(1), "verified_at_ms": .int(nowMs),
            ], where: "channel_id = ?", [.text(channel.id)])
            // 始めたときに、まだチャンネルを読めていなかった枠。
            try db.run("UPDATE youtube_broadcast SET channel_id = ? WHERE channel_id IS NULL AND access = 'ACCOUNT'", [.text(channel.id)])
            return others
        }
    }

    /// アカウントを選び直した。だれのものか分からないままの枠を、次のチャンネルのものにしない。
    @discardableResult
    public func accountChanged() -> Bool {
        purge { try $0.run("DELETE FROM youtube_broadcast WHERE channel_id IS NULL AND access = 'ACCOUNT'") }
    }

    /// 期限の来たものを消す。配信中には呼ばない。
    @discardableResult
    public func purgeExpired(nowMs: Int64) -> Bool {
        func date(_ ms: Int64) -> Date { Date(timeIntervalSince1970: Double(ms) / 1_000) }
        file.dropSetAside(keeping: date(nowMs - Self.keepSetAsideMs)..<date(nowMs + Self.clockSlackMs))
        return purge { db in
            let old = nowMs - Self.keepYouTubeMs
            // 時計が進んでいるあいだに保存したものは、期限も先になっている。
            let ahead = nowMs + Self.clockSlackMs
            let minutes = nowMs - Self.keepMinutesMs
            return try db.run("DELETE FROM youtube_broadcast WHERE expires_at_ms <= ? OR saved_at_ms > ?", [.int(nowMs), .int(ahead)])
                + db.run("DELETE FROM youtube_channel WHERE verified_at_ms <= ? OR verified_at_ms > ?", [.int(old), .int(ahead)])
                + db.run("DELETE FROM session_minute WHERE session_id IN (SELECT session_id FROM live_session WHERE started_at_ms <= ?)", [.int(minutes)])
                + db.run("DELETE FROM session_event WHERE session_id IN (SELECT session_id FROM live_session WHERE started_at_ms <= ?)", [.int(minutes)])
        }
    }

    /// ログアウト・許可の取り消し。ログインして読んだもの全部。
    @discardableResult
    public func purgeAccount() -> Bool { forget(all: false) }

    /// 「YouTube のデータを消す」。ログインなしで読んだものも。
    @discardableResult
    public func purgeYouTube() -> Bool { forget(all: true) }

    /// 消すと決めた印。消し終える前に落ちても、空きが無くて消せなくても、次に必ず消す。
    private var forgetMark: URL { file.url.appendingPathExtension("forget") }
    private var forgetAllMark: URL { file.url.appendingPathExtension("forget-all") }

    /// 消し残しているもの。true なら、ログインなしで読んだ分も。無ければ nil。
    private var leftToForget: Bool? {
        func has(_ mark: URL) -> Bool { FileManager.default.fileExists(atPath: mark.path) }
        return has(forgetAllMark) ? true : has(forgetMark) ? false : nil
    }

    /// 前に消し終えていなければ、消す。配信中には呼ばない。
    public func finishForgetting() { if let all = leftToForget { _ = forget(all: all) } }

    private func forget(all: Bool) -> Bool {
        let all = all || leftToForget == true
        let files = FileManager.default
        // 中身が無いので、空きが無くても残せる。
        _ = files.createFile(atPath: (all ? forgetAllMark : forgetMark).path, contents: nil)
        file.dropSetAside(keeping: nil)
        guard done({ db in
            try db.run("DELETE FROM youtube_channel")
            try db.run("DELETE FROM youtube_broadcast\(all ? "" : " WHERE access = 'ACCOUNT'")")
        }) else { return false }
        // 前に、行を消したあと、控えを空にする前に落ちていることがある。
        database.checkpoint()
        for mark in [forgetMark, forgetAllMark] { try? files.removeItem(at: mark) }
        return true
    }

    private func purge(_ work: (Database) throws -> Int) -> Bool {
        guard let count = attempt(work) else { return false }
        if count > 0 { database.checkpoint() }
        return true
    }
}
