import Foundation
import LiveCore

/// 配信中の印。始めたときに書き、終えたときに消す。次に開いたときに残っていれば、途中で落ちている（「続きから」を出す）。
/// 配信キーは入れない。
public struct OpenSession: Codable, Equatable, Sendable {
    public let sessionId: String
    public let startedAtEpochMs: Int64
    public let destination: Destination
    public let orientation: Orientation
    public let broadcastId: String?
    public var title: String
    /// 落ちる少し前までの移り変わり。
    public var insights: SessionInsights?

    public init(
        sessionId: String, startedAtEpochMs: Int64, destination: Destination, orientation: Orientation,
        broadcastId: String? = nil, title: String = "", insights: SessionInsights? = nil
    ) {
        self.sessionId = sessionId
        self.startedAtEpochMs = startedAtEpochMs
        self.destination = destination
        self.orientation = orientation
        self.broadcastId = broadcastId
        self.title = title
        self.insights = insights
    }
}

public final class OpenSessionStore: Sendable {
    private let file: JSONFile<OpenSession>
    private let lane: any DiskLane

    public init(directory: URL, lane: any DiskLane = QueueLane()) {
        file = JSONFile(url: directory.appendingPathComponent("open-session.json"))
        self.lane = lane
    }

    public func read() async -> OpenSession? { await lane.run { [file] in file.read() } }

    public func write(_ session: OpenSession) async { await lane.run { [file] in _ = file.write(session) } }

    public func clear() async { await lane.run { [file] in file.delete() } }
}

/// 終わった配信のまとめ（F-14）。コメントと投稿者は入れない。
public struct Recap: Codable, Equatable, Sendable, Identifiable {
    public var summary: SessionSummary
    public var title: String
    public var watchUrl: String?
    /// 録画のファイル名。置き場はアプリを更新すると変わるので、名前だけを持つ。
    public var recordings: [String]
    /// 録画が途中で止まったとき true。
    public var recordingInterrupted: Bool
    /// 終えるときに閉じられなかった配信枠。
    public var leftOpenBroadcastId: String?

    /// 視聴者数・コメント・投げ銭の移り変わり（F-34）。取れなかった配信では nil。
    public var insights: SessionInsights?

    public var id: String { summary.header.sessionId }

    public init(
        summary: SessionSummary, title: String = "", watchUrl: String? = nil, recordings: [String] = [],
        recordingInterrupted: Bool = false, leftOpenBroadcastId: String? = nil, insights: SessionInsights? = nil
    ) {
        self.summary = summary
        self.title = title
        self.watchUrl = watchUrl
        self.recordings = recordings
        self.recordingInterrupted = recordingInterrupted
        self.leftOpenBroadcastId = leftOpenBroadcastId
        self.insights = insights
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            summary: try c.decode(SessionSummary.self, forKey: .summary),
            title: try c.value(.title, or: ""),
            watchUrl: try c.decodeIfPresent(String.self, forKey: .watchUrl),
            recordings: try c.value(.recordings, or: []),
            recordingInterrupted: try c.value(.recordingInterrupted, or: false),
            leftOpenBroadcastId: try c.decodeIfPresent(String.self, forKey: .leftOpenBroadcastId),
            // 移り変わりだけが読めなくても、まとめは残す。
            insights: try? c.decodeIfPresent(SessionInsights.self, forKey: .insights)
        )
    }
}

extension Recap {
    fileprivate var withoutYouTube: Recap {
        var next = self
        next.title = ""
        next.watchUrl = nil
        next.insights = nil
        next.summary.peakViewers = nil
        next.summary.chatReceived = 0
        return next
    }
}

public final class RecapStore: Sendable {
    private struct Saved: Codable, Sendable { var recaps: [Recap] }

    static let max = 30

    /// YouTube API の決まりで、受け取ったものを許可の確かめ直しなしに持っていてよい長さ。
    static let keepYouTubeMs: Int64 = 30 * 24 * 60 * 60_000

    private let file: JSONFile<Saved>
    private let lane: any DiskLane
    private let lock = AsyncLock()
    private let source = StateSource<[Recap]>([])

    /// 新しい順。
    public var recaps: StateValue<[Recap]> { source.state }

    public init(directory: URL, lane: any DiskLane = QueueLane()) {
        file = JSONFile(url: directory.appendingPathComponent("recaps.json"))
        self.lane = lane
        source.send(file.read()?.recaps ?? [])
    }

    /// 足して、押し出された古い記録を返す（計測のファイルも消せるように）。
    func add(_ recap: Recap) async -> [Recap] {
        await update { [recap] + $0.filter { $0.id != recap.id } }
    }

    /// 同じ回の記録を、並びを変えずに書き換える。
    func replace(_ recap: Recap) async {
        _ = await update { $0.map { $0.id == recap.id ? recap : $0 } }
    }

    func remove(_ id: String) async {
        _ = await update { $0.filter { $0.id != id } }
    }

    /// `startedBeforeEpochMs` より前に始まった回から、YouTube から受け取ったもの（題・URL・数）を消す。
    func forgetYouTube(startedBeforeEpochMs: Int64) async {
        _ = await update { $0.map { $0.summary.header.startedAtEpochMs < startedBeforeEpochMs ? $0.withoutYouTube : $0 } }
    }

    private func update(_ change: @Sendable ([Recap]) -> [Recap]) async -> [Recap] {
        await lock.withLock {
            let all = change(source.value)
            let kept = Array(all.prefix(Self.max))
            if kept == source.value { return [] }
            // 書けなくても、開いているあいだは見られるようにする。
            source.send(kept)
            await lane.run { [file] in _ = file.write(Saved(recaps: kept)) }
            return Array(all.dropFirst(Self.max))
        }
    }
}
