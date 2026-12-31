import Foundation
import LiveCore
import LiveStore
import Synchronization

/// このアプリが作った配信枠を、使い始めるまで預かる。始める・予約する途中でやめた枠を、チャンネルに空のまま残さないため。
///
/// 作った枠は、使い始める（`used`）まで端末に控えておく。通信できなくて消せなかった枠も、途中で落ちた枠も、
/// 次にチャンネルを読めたとき（`sweep`）に消す。**続きから始めた枠や、前からある予約は、ここを通らないので消えない。**
public final class MadeBroadcasts: Sendable {
    private struct Made: Codable, Sendable {
        let id: String
        let atEpochMs: Int64
    }

    private struct Saved: Codable, Sendable { var made: [Made] }

    private let live: (any LiveApi)?
    private let studio: (any StudioApi)?
    private let clock: any LiveClock
    private let spawn: Spawner
    private let file: JSONFile<Saved>
    private let lane: any DiskLane
    /// いま始めている・予約している枠。`sweep` で消さない。
    private let inHand = Mutex<Set<String>>([])

    /// `executor` は、試験で時刻と実行の順を決めるため。アプリでは nil。
    public convenience init(directory: URL, lane: any DiskLane = QueueLane(), parts: any LiveParts, executor: (any TaskExecutor)? = nil) {
        self.init(directory: directory, lane: lane, live: parts.liveApi, studio: parts.studio, clock: parts.clock, executor: executor)
    }

    init(
        directory: URL, lane: any DiskLane = QueueLane(), live: (any LiveApi)?, studio: (any StudioApi)?, clock: any LiveClock,
        executor: (any TaskExecutor)? = nil
    ) {
        self.live = live
        self.studio = studio
        self.clock = clock
        spawn = Spawner(executor: executor)
        self.lane = lane
        file = JSONFile(url: directory.appendingPathComponent("made-broadcasts.json"))
    }

    /// 途中で取り消されても、頼んだ枠の番号は最後まで受け取り、消す。
    func create(_ request: NewBroadcast) async throws -> Broadcast {
        guard let live else { throw LiveApiError(.unauthorized) }
        let answer = StateSource<Result<Broadcast, Refusal>?>(nil)
        spawn { [self] in
            do {
                let made = try await live.createBroadcast(request)
                inHand.withLock { _ = $0.insert(made.id) }
                let entry = Made(id: made.id, atEpochMs: clock.epochMs())
                await change { $0.append(entry) }
                answer.send(.success(made))
            } catch {
                answer.send(.failure(Refusal(cause: error)))
            }
        }
        for await result in answer.state.values() {
            switch result {
            case .success(let made): return made
            case .failure(let refusal): throw refusal.cause
            case nil: continue
            }
        }
        spawn { [self] in
            for await result in answer.state.values() {
                guard let result else { continue }
                if case .success(let made) = result { await remove(made.id) }
                return
            }
        }
        throw CancellationError()
    }

    /// 理由を、形を変えずに頼んだ側へ渡す。
    private struct Refusal: Error, Equatable {
        let cause: any Error
        static func == (_: Refusal, _: Refusal) -> Bool { false }
    }

    /// 使い始めた。もう消さない。
    func used(_ id: String) async {
        await forget(id)
        inHand.withLock { _ = $0.remove(id) }
    }

    /// 使わなかった。待たずに消しに行く。
    func discard(_ id: String) { spawn { [self] in await remove(id) } }

    /// 前に消せなかった枠を消す。チャンネルを読めたときに呼ぶ。配信中の枠は、続きから続けられるように残す。
    func sweep() async {
        await forgetExpired()
        let busy = inHand.withLock { $0 }
        for made in await lane.run({ [file] in file.read()?.made ?? [] }) where !busy.contains(made.id) {
            await remove(made.id, endingLive: false)
        }
    }

    /// ずっと消しに行けなかった枠の番号も、期限が来たら持ち続けない。
    func forgetExpired() async {
        let now = clock.epochMs()
        // 先の時刻のものは、時計が進んでいたあいだに控えたもの。
        await change { $0.removeAll { !(-History.clockSlackMs..<History.keepYouTubeMs).contains(now - $0.atEpochMs) } }
    }

    /// ログアウトした。もう消しに行けないので、番号も持ち続けない。
    func forgetYouTube() async { await lane.run { [file] in file.delete() } }

    private func remove(_ id: String, endingLive: Bool = true) async {
        if await isGone(id, endingLive) { await forget(id) }
        inHand.withLock { _ = $0.remove(id) }
    }

    /// もう気にしなくてよければ true。映像が届いて始まっていた枠は消せないので、`endingLive` なら終える。
    private func isGone(_ id: String, _ endingLive: Bool) async -> Bool {
        guard let live, let studio else { return false }
        do {
            switch try await live.broadcast(id: id).status {
            case .liveStarting, .live: if endingLive { _ = try await live.complete(broadcastId: id) }
            case .complete, .revoked: break
            case .created, .ready, .testStarting, .testing: try await studio.deleteBroadcast(id: id)
            }
            return true
        } catch {
            return (error as? LiveApiError)?.kind == .notFound
        }
    }

    private func forget(_ id: String) async { await change { $0.removeAll { $0.id == id } } }

    /// 読んでから書くまでを1つの仕事にして、同時に変えても失わない。
    private func change(_ change: @escaping @Sendable (inout [Made]) -> Void) async {
        await lane.run { [file] in
            let before = file.read()?.made ?? []
            var next = before
            change(&next)
            if next.count != before.count { file.write(Saved(made: next)) }
        }
    }
}
