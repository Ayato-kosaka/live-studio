import LiveCore
import LiveMediaCore
import LiveStream

/// 配信の進み具合。
public enum Stage: Sendable {
    /// 配信していない。
    case preparing
    /// 「配信を始める」から、映像が届き始めるまで。
    case starting
    /// 配信中。つなぎ直しているあいだも、利用者が終えるまでここ。
    case live
    case ending
}

/// 始められなかった理由。画面はこれを利用者の次の一手に直す。
public enum StartFailure: Sendable, CaseIterable {
    case noStreamKey
    case permission
    case camera
    case microphone
    case encoder
    /// 配信キーが違う、または同じキーで別の端末が配信している。
    case rejected
    case signIn
    case liveNotEnabled
    case quota
    case network
    /// 続きから始めようとした配信が、もう終わっている。
    case broadcastEnded
    /// アプリが前に出ていない。開いて始め直せば通る。
    case background
    case other
}

/// 枠の設定の、別々に失敗しうるもの。
public enum SetupPart: Sendable, CaseIterable {
    case playback
    case details
    case thumbnail

    public var label: String {
        switch self {
        case .playback: "遅延と巻き戻し"
        case .details: "カテゴリ"
        case .thumbnail: "サムネイル"
        }
    }
}

/// 何を始めるか。
public enum StartRequest: Equatable, Sendable {
    /// 保存した配信キーで配信する。
    case streamKey
    /// 新しい配信枠を作って配信する。
    case new(title: String, privacy: Privacy, madeForKids: Bool)
    /// 進行中の配信枠に、この端末から続ける（F-03）。予約した枠を始めるとき（F-31）もこれ。
    case resume(broadcastId: String)

    /// 利用者がこのアプリで入れた題。
    var titleInput: String? {
        if case .new(let title, _, _) = self { title } else { nil }
    }
}

/// 画面が見る、配信の全部。時刻は単調時計。
public struct LiveStatus: Equatable, Sendable {
    public var stage = Stage.preparing
    public var engine = EngineState.idle
    public var problems: Set<EngineFailure> = []
    public var publish = PublishState.idle
    public var quality: QualityState?
    /// 熱のために落としているもののうち、使っているもの。文にするのは `heatText`。
    public var heat: Set<HeatCut> = []
    /// 配信を始めた時刻。つなぎ直しても変わらない。
    public var startedAtMs: Int64?
    public var broadcast: Broadcast?
    /// ログインせずに読んでいる、公開の配信（F-35）。
    public var publicLive: PublicLive?
    public var viewers: Int64?
    /// 高評価の数。非公開なら nil。
    public var likes: Int64?
    /// この枠で受け取った投げ銭の合計。落ちたあとに続けても、枠の最初からの分。
    public var support = SupportTotals()
    /// 端末の空きが無いなどで、配信の記録を書けなかった。
    public var notRecorded = false
    public var sentKbps = 0
    public var camera = CameraControls()
    /// 利用者が消音にしている。通話で切れているときは `mutedByCall`。
    public var micMuted = false
    public var mutedByCall = false
    public var micPeak: Float = 0
    /// 選んだ曲を読めない（消された・守られているなど）。
    public var bgmFailed = false
    public var recording = RecordingState.off
    public var captions = CaptionState.off
    /// オープニング（F-22）を終えて本編に移る時刻。流していなければ nil。
    public var openingEndsAtMs: Int64?
    /// 選んだ画質では始められず、下げて始めた（F-27）。
    public var startedLowered = false
    public var startFailure: StartFailure?
    /// 終えた直後の配信。まとめを開いたら `LiveController.recapShown()` で消す。
    public var finishedRecapId: String?
    /// 枠の設定のうち、YouTube に反映できなかったもの（F-31）。配信はそのまま始まる。
    public var setupProblems: [SetupPart] = []
    /// 広告（F-32）。使えない配信では nil。
    public var ads: AdStatus?
    /// 送る側で遅らせている長さ（F-30）。
    public var delayMs: Int64 = 0
    /// 題の変更・終了などで、YouTube に届かなかった操作がある。
    public var apiProblem = false
    /// コメントを読めないまま、しばらくやり直しが続いている。
    public var chatStalled = false

    public init() {}

    public var isOnAir: Bool { stage != .preparing }

    public var opening: Bool { openingEndsAtMs != nil }

    public var isRecording: Bool { if case .on = recording { true } else { false } }
}

extension EngineState {
    var isFailed: Bool { if case .failed = self { true } else { false } }

    var asStartFailure: StartFailure {
        guard case .failed(let cause) = self else { return .other }
        return switch cause {
        case .permission: .permission
        case .cameraBusy, .camera: .camera
        case .microphone: .microphone
        case .encoder, .gpu: .encoder
        case .background: .background
        case .feed: .other
        }
    }
}

extension PublishState {
    var isFailed: Bool { if case .failed = self { true } else { false } }
}

extension PublishFailure {
    var asStartFailure: StartFailure {
        switch self {
        case .rejected: .rejected
        case .network, .tls, .gaveUp: .network
        }
    }
}

extension LiveApiError {
    var asStartFailure: StartFailure {
        switch kind {
        case .transient: .network
        case .unauthorized: .signIn
        case .liveNotEnabled: .liveNotEnabled
        case .quotaExceeded, .rateLimited: .quota
        case .invalidTransition, .notFound: .broadcastEnded
        case .forbidden, .invalidRequest: .other
        }
    }
}
