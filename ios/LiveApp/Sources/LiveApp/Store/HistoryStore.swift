import Foundation
import LiveCore
import LiveStore

/// 配信の記録（`history.db`）の窓口。読み書きは1本の列で、頼んだ順に行う。
///
/// 開けない・書けないときも、配信は続けられる。終わった回のまとめは、書けなくても開いているあいだは見せる。
public final class HistoryStore: Sendable {
    private let history: History
    private let lane: any DiskLane
    private let clock: any LiveClock
    /// 書けなかったまとめ。
    private let unsaved = StateSource<[Recap]>([])
    private let source = StateSource<[Recap]>([])

    /// 新しい順。移り変わり（`insights`）は、`loadInsights` を呼んだ回と、いま終わった回にだけ入る。
    public var recaps: StateValue<[Recap]> { source.state }

    public var condition: StoreCondition { history.condition }

    /// 期限の来たものを消し、前の版のファイルがあれば取り込んでから開く。
    /// - `recordings`: 録画の置き場（取り込んだ録画の大きさを読むため）
    public init(directory: URL, recordings: URL, app: AppInfo, clock: any LiveClock, lane: any DiskLane = QueueLane("history")) {
        self.lane = lane
        self.clock = clock
        let now = clock.epochMs()
        history = History(directory: directory, nowMs: now)
        history.importFiles(from: directory, recordings: recordings, app: SessionHeader(
            sessionId: "", startedAtEpochMs: now, deviceModel: app.deviceModel, osVersion: app.osVersion, appVersion: app.version
        ), nowMs: now)
        source.send(history.recaps(nowMs: now))
    }

    private func run<Result: Sendable>(_ work: @escaping @Sendable (History, _ nowMs: Int64) -> Result) async -> Result {
        await lane.run { [history, clock] in work(history, clock.epochMs()) }
    }

    /// `change` のあとの一覧に替える。
    @discardableResult
    private func changing<Result: Sendable>(_ change: @escaping @Sendable (History, _ nowMs: Int64) -> Result) async -> Result {
        let (result, saved) = await run { history, now in (change(history, now), history.recaps(nowMs: now)) }
        // 読んであった移り変わりは残す。枠が消えた回には、期限が無い。
        let read = Dictionary(source.value.map { ($0.id, $0.insights) }, uniquingKeysWith: { first, _ in first })
        let kept = saved.map { recap in
            var recap = recap
            if recap.youTubeExpiresAtMs != nil, recap.insights == nil { recap.insights = read[recap.id] ?? nil }
            return recap
        }
        source.send(unsaved.value + kept)
        return result
    }

    // MARK: 配信中

    /// 書けなければ false。`page` は、次に書く分に戻すこと。
    func write(_ page: SessionPage) async -> Bool { await run { history, _ in history.write(page) } }

    /// 枠に届いた投げ銭を、前の回の分から始める。
    func ledger(sessionId: String, broadcastId: String) async -> SupportLedger {
        await run { $0.ledger(sessionId: sessionId, broadcastId: broadcastId, nowMs: $1) }
    }

    // MARK: 終わったあと

    /// 配信を閉じる。`recap` は、書けなかったときに見せる形。
    func finish(_ recap: Recap, _ end: SessionEnd) async {
        let id = recap.id
        if await run({ history, _ in history.finish(id, end) }) == false { unsaved.send([recap] + unsaved.value.filter { $0.id != id }) }
        await loadInsights(id)
    }

    /// 1回ぶんの移り変わりを読む。
    public func loadInsights(_ id: String) async {
        let recap = await run { $0.recap(id, nowMs: $1) }
        await changing { _, _ in }
        guard let recap else { return }
        source.send(source.value.map { $0.id == id ? recap : $0 })
    }

    /// 途中で落ちた配信。
    func interrupted() async -> OpenSession? { await changing { $0.interrupted(nowMs: $1) } }

    /// 途中で落ちた配信を閉じる。`summary` は、計測の記録が残っていなければ nil。
    func closeInterrupted(_ id: String, summary: SessionSummary?, recordings: [RecordingRecord]) async {
        await changing { history, _ in
            history.finish(id, SessionEnd(
                endedAtMs: nil, summary: summary, recordings: recordings, recordingInterrupted: !recordings.isEmpty, leftOpen: false
            ))
        }
    }

    func completed(_ broadcastId: String) async { await changing { history, _ in history.completed(broadcastId) } }

    func remove(_ id: String) async {
        unsaved.send(unsaved.value.filter { $0.id != id })
        await changing { history, _ in history.delete(id) }
    }

    // MARK: アカウントと消去

    func verified(_ channel: MyChannel) async { await run { _ = $0.verified(channel, nowMs: $1) } }

    /// 期限の来たものを消す。配信中には呼ばない。
    func purgeExpired() async {
        let now = clock.epochMs()
        unsaved.send(unsaved.value.map { $0.shown(atEpochMs: now) })
        await changing { $0.purgeExpired(nowMs: $1) }
    }

    /// ログアウトした。ログインして読んだものを消す。
    func purgeAccount() async {
        unsaved.send(unsaved.value.map(\.withoutYouTube))
        await changing { history, _ in history.purgeAccount() }
    }

    /// ログインなしで読んだものも消す。
    func purgeYouTube() async {
        unsaved.send(unsaved.value.map(\.withoutYouTube))
        await changing { history, _ in history.purgeYouTube() }
    }

    func close() async { await run { history, _ in history.close() } }
}
