import LiveCore
import LiveStream

/// ロック画面に出す、配信中の印。変わったときだけ出し直す。
public struct LockScreenState: Codable, Hashable, Sendable {
    public var startedAtEpochMs: Int64
    public var reconnecting: Bool
    public var micMuted: Bool

    public init(startedAtEpochMs: Int64, reconnecting: Bool = false, micMuted: Bool = false) {
        self.startedAtEpochMs = startedAtEpochMs
        self.reconnecting = reconnecting
        self.micMuted = micMuted
    }

    /// 配信していなければ nil。題と視聴者数は入れない（ロック画面は、ほかの人にも見える）。
    public init?(_ status: LiveStatus, startedAtEpochMs: Int64) {
        guard status.stage == .live else { return nil }
        self.init(startedAtEpochMs: startedAtEpochMs, reconnecting: status.publish.isReconnecting, micMuted: status.micMuted)
    }
}
