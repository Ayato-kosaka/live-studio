import ActivityKit
import Foundation

/// ロック画面に出す、配信中の印の中身。アプリと、ロック画面の拡張の両方に入れる。
/// 題と視聴者数は入れない（ロック画面は、ほかの人にも見える）。
struct LiveAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var startedAt: Date
        var reconnecting: Bool
        var micMuted: Bool
    }
}
