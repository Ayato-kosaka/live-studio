import Foundation
import LiveCore
import LiveStore
import Synchronization

/// 配信の記録（`history.db`）の窓口。読み書きは1本の列で、頼んだ順に行う。
///
/// 開けない・書けないときも、配信は続けられる。終わった回のまとめは、書けなくても開いているあいだは見せる。
public final class HistoryStore: Sendable {
    private let history: History
    private let exports: URL
    private let lane: any DiskLane
    private let clock: any LiveClock
    /// 書けなかったまとめ。新しい順。書けるようになったら書く。`lane` の中でも読む。
    private let unsaved = Mutex<[UnsavedSession]>([])
    private let source = StateSource<[Recap]>([])

    /// 新しい順。移り変わり（`insights`）は、`loadInsights` を呼んだ回と、いま終わった回にだけ入る。
    public var recaps: StateValue<[Recap]> { source.state }

    public var condition: StoreCondition { history.condition }

    /// 期限の来たものを消し、前の版のファイルがあれば取り込んでから開く。
    /// - `recordings`: 録画の置き場（取り込んだ録画の大きさを読むため）
    public init(directory: URL, recordings: URL, app: AppInfo, clock: any LiveClock, lane: any DiskLane = QueueLane("history")) {
        self.lane = lane
        self.clock = clock
        exports = LiveFiles(directory).exports
        let now = clock.epochMs()
        history = History(directory: directory, nowMs: now)
        history.importFiles(from: directory, recordings: recordings, app: SessionHeader(
            sessionId: "", startedAtEpochMs: now, deviceModel: app.deviceModel, osVersion: app.osVersion, appVersion: app.version
        ), nowMs: now)
        source.send(history.recaps(nowMs: now))
    }

    private func run<Result: Sendable>(_ work: @escaping @Sendable (History, _ nowMs: Int64) -> Result) async -> Result {
        await lane.run { [self] in
            saveLeftovers()
            return work(history, clock.epochMs())
        }
    }

    /// 前に書けなかったまとめを、先に書く。消す仕事は、`unsaved` から除いてから列に並ぶので、消したものは戻らない。
    private func saveLeftovers() {
        for session in unsaved.withLock({ $0 }) {
            guard session.save(to: history) else { return }
            unsaved.withLock { $0.removeAll { $0.recap.id == session.recap.id } }
        }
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
        source.send(unsaved.withLock { $0.map(\.recap) } + kept)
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

    /// 配信を閉じる。書けなければ、書けるようになるまで持つ。
    func finish(_ session: UnsavedSession) async {
        let id = session.recap.id
        if await run({ history, _ in session.save(to: history) }) == false { unsaved.withLock { $0.insert(session, at: 0) } }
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

    func completed(_ broadcastId: String) async {
        changeUnsaved { $0.completed(broadcastId) }
        await changing { history, _ in history.completed(broadcastId) }
    }

    func remove(_ id: String) async {
        unsaved.withLock { $0.removeAll { $0.recap.id == id } }
        await changing { history, _ in history.delete(id) }
    }

    // MARK: アカウントと消去

    /// 前と違うチャンネルなら、前のチャンネルから得たものは消えている。
    func verified(_ channel: MyChannel) async { await changing { $0.verified(channel, nowMs: $1) } }

    /// 別のアカウント・チャンネルを選んだ。
    func accountChanged() async { await changing { history, _ in history.accountChanged() } }

    /// 期限の来たものを消す。配信中には呼ばない。
    func purgeExpired() async {
        let now = clock.epochMs()
        changeUnsaved { if $0.recap.shown(atEpochMs: now) != $0.recap { $0.forgetYouTube() } }
        await changing { history, now in
            history.finishForgetting()
            return history.purgeExpired(nowMs: now)
        }
        await dropExports(olderThanSec: 24 * 60 * 60)
    }

    /// 渡すために書き出した計測。渡している途中かもしれないので、期限の片づけでは、少し前のものだけを消す。
    private func dropExports(olderThanSec: Double) async {
        await lane.run { [exports] in
            let made = try? FileManager.default.attributesOfItem(atPath: exports.path)[.modificationDate] as? Date
            // 時計が戻って先の時刻になっているものも消す。
            if let made, abs(made.timeIntervalSinceNow) >= olderThanSec { try? FileManager.default.removeItem(at: exports) }
        }
    }

    /// ログアウトした。ログインして読んだものを消す。消せなければ false で、見せるのをやめ、次に消す。
    func purgeAccount() async -> Bool {
        changeUnsaved { $0.forgetYouTube() }
        await dropExports(olderThanSec: 0)
        return await changing { history, _ in history.purgeAccount() }
    }

    /// ログインなしで読んだものも消す。
    func purgeYouTube() async -> Bool {
        changeUnsaved { $0.forgetYouTube() }
        await dropExports(olderThanSec: 0)
        return await changing { history, _ in history.purgeYouTube() }
    }

    private func changeUnsaved(_ change: (inout UnsavedSession) -> Void) {
        unsaved.withLock { all in for index in all.indices { change(&all[index]) } }
    }

    func close() async { await run { history, _ in history.close() } }
}
