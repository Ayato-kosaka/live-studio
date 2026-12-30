/// 使う YouTube Data API の口と、1回の単位。
/// 出所: https://developers.google.com/youtube/v3/determine_quota_cost （2026-12-30 確認）
public enum ApiMethod: String, Sendable, CaseIterable {
    case channelsList = "CHANNELS_LIST"
    case videosList = "VIDEOS_LIST"
    case broadcastsList = "BROADCASTS_LIST"
    case broadcastsInsert = "BROADCASTS_INSERT"
    case broadcastsUpdate = "BROADCASTS_UPDATE"
    case broadcastsBind = "BROADCASTS_BIND"
    case broadcastsTransition = "BROADCASTS_TRANSITION"
    case streamsList = "STREAMS_LIST"
    case streamsInsert = "STREAMS_INSERT"
    case chatStreamList = "CHAT_STREAM_LIST"
    case chatList = "CHAT_LIST"
    case chatInsert = "CHAT_INSERT"
    case chatDelete = "CHAT_DELETE"
    case chatBanInsert = "CHAT_BAN_INSERT"
    case chatBanDelete = "CHAT_BAN_DELETE"

    public var units: Int {
        switch self {
        case .channelsList, .videosList, .broadcastsList, .broadcastsInsert, .broadcastsUpdate, .broadcastsBind,
             .broadcastsTransition, .streamsList, .streamsInsert: 1
        case .chatStreamList, .chatList: 5
        case .chatInsert, .chatDelete: 20
        case .chatBanInsert, .chatBanDelete: 200
        }
    }
}

/// 1日の割り当ての帳簿。コメントの取得と、配信枠の操作の**両方**がここに記録する。
///
/// - 上限は既定 10,000 単位。日付は太平洋時間の午前0時で変わる（夏時間を考えに入れる）
/// - 失敗した要求も1回として数える（YouTube がそう数えるため）
/// - アプリを開き直しても続きから数えられるように、日付と使った量を端末に残す
/// - 割り当ては本来アプリの全利用者で分け合うので、ここで分かるのは**この端末が使った分だけ**。
///   サーバーが「使い切った」と返したら `markExhausted()` で残りを 0 にする
public protocol QuotaLedger: Sendable {
    var dailyLimit: Int { get }

    /// 要求を送る直前に呼ぶ。
    func record(_ method: ApiMethod)

    func remaining() -> Int

    /// 次に残りが戻る時刻（壁時計のミリ秒）。
    func resetsAtEpochMs() -> Int64

    func markExhausted()
}
