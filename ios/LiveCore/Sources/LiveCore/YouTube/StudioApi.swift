import Foundation

/// 配信を始めて終えるのに要る操作（`LiveApi`）のほかの、枠の設定・広告・管理者・数。
/// どれも、失敗しても配信に影響しない。使う側は、失敗を知らせるだけで先へ進む。
///
/// 守ることは `LiveApi` と同じ（割り当ての記録・401 のやり直し・失敗は `LiveApiError` だけ・秘密を文に入れない）。
public protocol StudioApi: BroadcastSetupApi, AdsApi, ModeratorApi, StatisticsApi {}

/// 見ている人に届くまでの速さ。始まった後は変えられない。
public enum Latency: String, Codable, Sendable, CaseIterable {
    /// 画質を優先する。
    case normal = "NORMAL"
    case low = "LOW"
    /// 会話向き。1080p まで。
    case ultraLow = "ULTRA_LOW"
}

/// 枠の設定（題・公開範囲・子ども向けかどうかを除く）。次の配信へそのまま引き継ぐ（F-31）。
public struct BroadcastSetup: Codable, Equatable, Sendable {
    /// YouTube の決まり。数え方は Android と同じ（UTF-16 の長さ）。
    public static let maxDescription = 5_000

    public let description: String
    /// `BroadcastSetupApi.categories` の ID。nil なら YouTube の既定。
    public let categoryId: String?
    public let latency: Latency
    /// 見ている人が、配信中に止める・さかのぼることを許すか。
    public let dvr: Bool

    public init(description: String = "", categoryId: String? = nil, latency: Latency = .normal, dvr: Bool = true) throws {
        try require(description.utf16.count <= Self.maxDescription, "説明は\(Self.maxDescription)字まで")
        self.description = description
        self.categoryId = categoryId
        self.latency = latency
        self.dvr = dvr
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            description: try c.value(.description, or: ""),
            categoryId: try c.decodeIfPresent(String.self, forKey: .categoryId),
            latency: try c.value(.latency, or: .normal),
            dvr: try c.value(.dvr, or: true)
        )
    }

    /// 作りたての枠から変えるところがあるか。無ければ要求を送らない。
    public var changesPlayback: Bool { latency != .normal || !dvr }
}

public struct VideoCategory: Equatable, Sendable, Identifiable {
    public let id: String
    public let title: String

    public init(id: String, title: String) {
        self.id = id
        self.title = title
    }
}

/// サムネイルの絵。
public struct ThumbnailImage: Sendable {
    public enum Format: String, Sendable {
        case jpeg = "image/jpeg"
        case png = "image/png"
    }

    /// 公式の上限は種類で違う（映画だけ 2 MiB、ほかは 50 MiB）。携帯の回線で送るので、小さいほうにそろえる。
    public static let maxBytes = 2 * 1024 * 1024

    public let data: Data
    public let format: Format

    public init(_ data: Data, format: Format = .jpeg) throws {
        try require((4...Self.maxBytes).contains(data.count), "サムネイルは2MBまで")
        self.data = data
        self.format = format
    }
}

public protocol BroadcastSetupApi: Sendable {
    /// その国で選べる分類。`language` は `ja` など。
    func categories(region: String, language: String) async throws -> [VideoCategory]

    /// 説明と分類を変える。配信中でもよい。
    func applyDetails(broadcastId: String, description: String, categoryId: String?) async throws

    /// 遅延と巻き戻しを変える。遅延は、映像を送り始める前に呼ぶ。
    func applyPlayback(broadcastId: String, latency: Latency, dvr: Bool) async throws

    /// 1回50単位。電話番号の確認が済んでいないチャンネルは `forbidden`。
    func setThumbnail(broadcastId: String, image: ThumbnailImage) async throws

    /// 予約を取り消す。始まった・終わった枠は消せない。もう無ければ、できたことにする。
    func deleteBroadcast(id: String) async throws
}

/// 自動で入る広告。
public enum AdSchedule: Equatable, Sendable {
    /// 決められる間隔（秒）。
    public static let seconds = 360...3_600

    case off
    /// 決めた間隔で入れる。YouTube が6分きざみに切り下げる。
    case every(seconds: Int)
    /// YouTube が決める（Studio で選んだもの）。
    case byYouTube
}

/// `on` が false なら、この枠は広告を切ってある。アプリからは入れも切りもしない（Studio で変える）。
public struct AdStatus: Equatable, Sendable {
    public let on: Bool
    public let schedule: AdSchedule

    public init(on: Bool, schedule: AdSchedule) {
        self.on = on
        self.schedule = schedule
    }
}

public protocol AdsApi: Sendable {
    /// 広告を使えるチャンネル・配信でなければ nil。画面は、nil のとき広告の項目を出さない。
    func ads(broadcastId: String) async throws -> AdStatus?

    /// いま広告を入れる。長さは YouTube が決める。配信中だけ。
    func insertAd(broadcastId: String) async throws

    /// 自動で入れる間隔を変える。`byYouTube` は渡せない。
    /// 収益化の入切は変えない。切ってある枠では `invalidTransition`。
    func setAdSchedule(broadcastId: String, schedule: AdSchedule) async throws -> AdStatus
}

/// `id` は `ModeratorApi.removeModerator` に渡すもの（チャンネルの ID ではない）。
public struct Moderator: Equatable, Sendable, Identifiable {
    public let id: String
    public let channelId: String
    public let name: String

    public init(id: String, channelId: String, name: String) {
        self.id = id
        self.channelId = channelId
        self.name = name
    }
}

/// チャットの管理者。任命と解除は、そのチャンネルの全部の配信に効く。
public protocol ModeratorApi: Sendable {
    /// 1回50単位。Studio で任命した上位の管理者（managing moderator）は入らない。
    func moderators(liveChatId: String) async throws -> [Moderator]

    /// 1回200単位。もう管理者なら、そのまま返す。
    func addModerator(liveChatId: String, channelId: String) async throws -> Moderator

    /// 1回200単位。
    func removeModerator(id: String) async throws
}

/// 分からない・隠している数は nil。0 とは分ける。
public struct LiveStatistics: Equatable, Sendable {
    public let viewers: Int64?
    public let likes: Int64?

    public init(viewers: Int64?, likes: Int64?) {
        self.viewers = viewers
        self.likes = likes
    }
}

public protocol StatisticsApi: Sendable {
    /// 同時視聴者数と高評価。1回1単位。
    func statistics(broadcastId: String) async throws -> LiveStatistics

    /// 終えた配信。新しい順に50件まで。
    func pastBroadcasts() async throws -> [Broadcast]
}
