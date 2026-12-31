import Foundation
import LiveCore

extension History {
    /// 前の版のファイル（`recaps.json`・`open-session.json`）を取り込み、件数が合ってからファイルを消す。
    /// 書けなければファイルを残し、次に開いたときにもう一度行う。同じ回は1度しか入らない。
    ///
    /// 投げ銭は、前の版が合計しか残していないので引き継げない（1件1行の表に、1件ずつの値が要る）。
    /// - `app`: 途中の配信には端末の名前が残っていないので、いまの端末と版を入れる
    public func importFiles(from directory: URL, recordings: URL, app: SessionHeader, nowMs: Int64) {
        let files = LegacyFiles(directory)
        if let recaps = files.recaps() {
            let saved = done { db in
                for recap in recaps { try Self.save(recap, recordings: recordings, nowMs: nowMs, db) }
                try Self.check(recaps.map(\.id), db)
            }
            files.done(files.recapFile, saved: saved, nowMs: nowMs)
        }
        if let open = files.openSession() {
            let saved = open.session.map { session in
                done { db in
                    try Self.save(session, open.insights, app, nowMs: nowMs, db)
                    try Self.check([session.sessionId], db)
                }
            } ?? true
            files.done(files.openFile, saved: saved, nowMs: nowMs)
        }
        // 取り込んだあとに行う。先に行うと、消したものが前の版のファイルから戻る。
        finishForgetting()
    }

    private static func check(_ ids: [String], _ db: Database) throws {
        for id in ids where try db.int("SELECT COUNT(*) FROM live_session WHERE session_id = ?", [.text(id)]) != 1 {
            throw DatabaseError(code: 0, message: "取り込んだ件数が合わない")
        }
    }

    private static func save(_ recap: Recap, recordings: URL, nowMs: Int64, _ db: Database) throws {
        let summary = recap.summary
        let (id, startedAtMs) = (recap.id, summary.header.startedAtEpochMs)
        guard try db.int("SELECT COUNT(*) FROM live_session WHERE session_id = ?", [.text(id)]) == 0 else { return }
        let found = (recap.watchUrl.flatMap(videoId) ?? recap.leftOpenBroadcastId)
        let broadcast = startedAtMs + keepYouTubeMs > nowMs ? found : nil
        if let broadcast {
            // 利用者が入れた題か、YouTube から読んだ題かが分からない。28日で消える方に入れる。
            try save(BroadcastRecord(id: broadcast, access: .account, title: recap.title), nowMs: startedAtMs, needsComplete: recap.leftOpenBroadcastId != nil, db)
        }
        // 向きと選んだ画質は残っていない。
        try insert(SessionStart(
            header: summary.header, destination: found == nil ? .streamKey : .account, titleInput: nil, orientation: .portrait, target: QualityTarget()
        ), state: "ENDED", broadcastId: broadcast, db)
        let endedAtMs = startedAtMs + summary.durationMs
        try db.update("live_session", [
            "target_kbps": .int(0), "ended_at_ms": .int(endedAtMs), "last_alive_at_ms": .int(endedAtMs), "recording_interrupted": SQLValue(recap.recordingInterrupted),
        ], where: "session_id = ?", [.text(id)])
        try save(summary, db)
        try save(recap.recordings.map { path in
            let name = (path as NSString).lastPathComponent
            return RecordingRecord(name: name, bytes: StoreFiles.size(recordings.appendingPathComponent(name)))
        }, id, startedAtMs: startedAtMs, db)
        if let broadcast { try save(recap.insights, peak: summary.peakViewers, chat: summary.chatReceived, id, broadcast, db) }
    }

    private static func save(_ session: OpenSession, _ insights: SessionInsights?, _ app: SessionHeader, nowMs: Int64, _ db: Database) throws {
        guard try db.int("SELECT COUNT(*) FROM live_session WHERE session_id = ?", [.text(session.sessionId)]) == 0 else { return }
        let broadcast = session.startedAtEpochMs + keepYouTubeMs > nowMs ? session.broadcastId : nil
        if let broadcast { try save(BroadcastRecord(id: broadcast, access: .account, title: session.title), nowMs: session.startedAtEpochMs, db) }
        try insert(SessionStart(
            header: SessionHeader(
                sessionId: session.sessionId, startedAtEpochMs: session.startedAtEpochMs, deviceModel: app.deviceModel, osVersion: app.osVersion,
                appVersion: app.appVersion
            ),
            destination: session.destination, titleInput: nil, orientation: session.orientation, target: QualityTarget()
        ), state: "LIVE", broadcastId: broadcast, db)
        if let broadcast { try save(insights, peak: nil, chat: 0, session.sessionId, broadcast, db) }
    }

    /// まとめに残っていた移り変わりを、分ごとの行に戻す。移り変わりが無ければ、最大と合計を最初の分に入れる。
    private static func save(_ insights: SessionInsights?, peak: Int64?, chat: Int64, _ id: String, _ broadcastId: String, _ db: Database) throws {
        var minutes: [Int64: YouTubeMinute] = [:]
        func change(_ atMs: Int64, _ change: (inout YouTubeMinute) -> Void) {
            let index = max(atMs, 0) / MinuteRecorder.minuteMs
            change(&minutes[index, default: YouTubeMinute(index: index)])
        }
        for point in insights?.viewers ?? [] { change(point.atMs) { $0.viewersMax = point.value } }
        for point in insights?.chat ?? [] { change(point.atMs) { $0.chatCount = point.value } }
        if minutes.isEmpty, peak != nil || chat > 0 {
            change(0) { $0.viewersMax = peak; $0.chatCount = chat }
        }
        if let likes = insights?.likes { change((minutes.keys.max() ?? 0) * MinuteRecorder.minuteMs) { $0.likesLast = likes } }
        for minute in minutes.values { try insert(minute, id, broadcastId, db) }
    }

    private static func videoId(_ url: String) -> String? {
        URLComponents(string: url)?.queryItems?.first { $0.name == "v" }?.value.flatMap { $0.isEmpty ? nil : $0 }
    }
}

private struct LegacyFiles {
    let recapFile: URL
    let openFile: URL

    init(_ directory: URL) {
        recapFile = directory.appendingPathComponent("recaps.json")
        openFile = directory.appendingPathComponent("open-session.json")
    }

    /// 読めた回だけ。ファイルが無ければ nil。
    func recaps() -> [Recap]? {
        struct Saved: Decodable { let recaps: [Lenient<Recap>] }
        guard let data = try? Data(contentsOf: recapFile) else { return nil }
        return ((try? LiveCasterJSON.decode(Saved.self, from: data))?.recaps ?? []).compactMap(\.value)
    }

    func openSession() -> (session: OpenSession?, insights: SessionInsights?)? {
        struct Extra: Decodable { let insights: SessionInsights? }
        guard let data = try? Data(contentsOf: openFile) else { return nil }
        return (try? LiveCasterJSON.decode(OpenSession.self, from: data), (try? LiveCasterJSON.decode(Extra.self, from: data))?.insights)
    }

    /// 取り込めなかったファイルにも YouTube の値が入っている。ずっと失敗し続けても、期限を過ぎて持たない。
    func done(_ file: URL, saved: Bool, nowMs: Int64) {
        let files = FileManager.default
        let changed = try? files.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
        let old = changed.map { Int64($0.timeIntervalSince1970 * 1_000) + 24 * 60 * 60_000 <= nowMs } ?? true
        if saved || old { try? files.removeItem(at: file) }
    }

    /// 1つが壊れていても、並びの残りを読む。
    private struct Lenient<Value: Decodable>: Decodable {
        let value: Value?

        init(from decoder: any Decoder) throws { value = try? Value(from: decoder) }
    }
}
