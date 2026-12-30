import Foundation
import LiveCore

/// 送り先。`streamKey` は秘密なので、文字にしても出ない。
public struct PublishTarget: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public static let youtubeRTMPS = "rtmps://a.rtmps.youtube.com:443/live2"

    public let url: URL
    public let streamKey: Secret

    /// 既定は YouTube の RTMPS。試験では `rtmp://127.0.0.1:…` を使う。
    public init(url: String = PublishTarget.youtubeRTMPS, streamKey: Secret) throws {
        // 失敗の文に、渡された URL を入れない（配信キーを後ろにつないで貼る人がいる）。
        guard let parsed = URL(string: url), let scheme = parsed.scheme?.lowercased(), ["rtmps", "rtmp"].contains(scheme) else {
            throw ContractError("送り先は rtmps か rtmp")
        }
        guard !streamKey.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ContractError("配信キーが空") }
        self.url = parsed
        self.streamKey = streamKey
    }

    public var description: String { "PublishTarget(\(url.host ?? "?"), \(streamKey))" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["host": url.host ?? "?"]) }
}

/// 再接続の間隔。`initialDelayMs` から倍々に延ばし、`maxDelayMs` で頭打ち。
public struct ReconnectPolicy: Equatable, Sendable {
    public let initialDelayMs: Int64
    public let multiplier: Double
    public let maxDelayMs: Int64
    /// 0〜1。全端末が同時につなぎ直さないように、間隔をこの割合まで縮める。
    public let jitter: Double
    /// これだけ続けてつながらなければあきらめる。nil なら、利用者が終了するまで続ける。
    public let giveUpAfterMs: Int64?

    /// 1秒から倍々で30秒まで。終了するまで続ける。
    public init() {
        initialDelayMs = 1_000
        multiplier = 2
        maxDelayMs = 30_000
        jitter = 0.2
        giveUpAfterMs = nil
    }

    public init(
        initialDelayMs: Int64 = 1_000,
        multiplier: Double = 2,
        maxDelayMs: Int64 = 30_000,
        jitter: Double = 0.2,
        giveUpAfterMs: Int64? = nil
    ) throws {
        guard initialDelayMs >= 1, initialDelayMs <= maxDelayMs, multiplier >= 1, (0...1).contains(jitter) else {
            throw ContractError("再接続の間隔が正しくない")
        }
        guard giveUpAfterMs.map({ $0 >= 600_000 }) ?? true else { throw ContractError("再接続は10分以上続ける（F-01）") }
        self.initialDelayMs = initialDelayMs
        self.multiplier = multiplier
        self.maxDelayMs = maxDelayMs
        self.jitter = jitter
        self.giveUpAfterMs = giveUpAfterMs
    }
}

public enum PublishFailure: String, Error, Sendable {
    /// 名前が引けない・届かない・切れた・時間切れ。再接続する。
    case network = "NETWORK"
    /// 証明書の確認に失敗した。フリー Wi-Fi のログイン画面などで起きるので、再接続は続ける。
    case tls = "TLS"
    /// 相手が手順の途中で断った。鍵の間違い・使われている鍵。最初の接続なら `PublishState.failed`、配信中なら再接続する。
    case rejected = "REJECTED"
    /// `ReconnectPolicy.giveUpAfterMs` を過ぎた。
    case gaveUp = "GAVE_UP"
}

/// 送信の状態。画面はこれだけを見て表示を決める。時刻は `LiveClock.monotonicMs()`。
public enum PublishState: Equatable, Sendable {
    case idle
    /// 最初の接続の途中。
    case connecting
    /// 鍵と回線を確かめ終え、最初の絵を出す時刻まで溜めている（F-30）。遅らせるときだけ、最初に1回通る。
    case delayed
    /// 送れている。`reconnects` は、この配信でつなぎ直した回数。
    case live(sinceMs: Int64, reconnects: Int)
    /// 切れて（または最初の接続に失敗して）、つなぎ直している。`nextAttemptAtMs` が nil なら、いま試している。
    case reconnecting(lostAtMs: Int64, attempt: Int, nextAttemptAtMs: Int64?, cause: PublishFailure)
    /// 送信をやめた。もう一度 `StreamPublisher.start` を呼ぶまで動かない。
    case failed(PublishFailure)

    public var isLive: Bool { if case .live = self { true } else { false } }
}

/// 送信の数。`bytesSent`・`droppedVideoFrames` は `start` からの累計で、再接続しても続きから数える。
public struct PublishStats: Equatable, Sendable {
    public var network: NetworkInput
    public var bytesSent: Int64
    public var droppedVideoFrames: Int64
    /// 音は捨てない決まりなので、0 以外は不具合。長い切断のあいだに古い音を手放した分は数えない。
    public var droppedAudioFrames: Int64

    public init(network: NetworkInput, bytesSent: Int64 = 0, droppedVideoFrames: Int64 = 0, droppedAudioFrames: Int64 = 0) {
        self.network = network
        self.bytesSent = bytesSent
        self.droppedVideoFrames = droppedVideoFrames
        self.droppedAudioFrames = droppedAudioFrames
    }
}

/// 符号化済みのデータを YouTube へ送る（F-01）。`EncodedFrameSink` として `LiveEngine.addSink` につなぐ。
///
/// 実装が守ること（Android の `StreamPublisher` と同じ）:
/// - 形とフレームの受け取りは**待たない**。送信待ちに入れてすぐ返る。`start` の前・`stop` の後に届いたフレームは捨てる
///   （形だけは覚えておく。符号化が先に動き出していても送れるように）
/// - 送信待ちが長くなったら、古い映像を次のキーフレームの手前まで捨てる（途中だけ抜くと絵が崩れるため）。音は捨てない
/// - 切れているあいだは送信待ちを溜め続けない（復帰したら、古い映像ではなく今の映像から送る）
/// - つながるたびに、形 → キーフレームの順に送り直す。キーフレームが要るときは `keyFrameRequests` に流す
/// - 切れたら `ReconnectPolicy` に従って、同じ送り先・同じ鍵へつなぎ直す。配信枠を終える操作はしない
/// - 時刻は再接続をまたいで戻らない
/// - 証明書の確認を省かない。配信キーを例外の文にもログにも出さない
public protocol StreamPublisher: EncodedFrameSink {
    var state: StateValue<PublishState> { get }

    /// 1秒ごとに更新する。`PublishStats.network` はそのまま自動制御に渡せる。
    var stats: StateValue<PublishStats> { get }

    /// 受け取ったら `LiveEngine.requestKeyFrame()` を呼ぶ。読み手は1つ。
    var keyFrameRequests: AsyncStream<Void> { get }

    /// 送信を始める。すぐ返り、結果は `state` に出る。既に始まっていれば投げる。
    func start(_ target: PublishTarget, policy: ReconnectPolicy) throws

    /// 回線が変わった（Wi-Fi ⇔ モバイル）・戻ったと OS が知らせたときに呼ぶ。待ち時間を飛ばしてすぐ試す。
    func onNetworkChanged()

    /// 送信待ちを短い時間だけ送り切り、相手に終わりを告げて閉じる。`.idle` に戻る。何度呼んでもよい。
    func stop() async

    /// `stop` を待たずに、すべてを手放す。以後は使えない。
    func close()

    /// 送る側で遅らせる長さ（F-30）。0〜60,000。次の `start` から効く。
    /// 遅らせるときは、始めに1回だけつないで閉じ、鍵と回線を確かめてから `.delayed` になる。断られたら `.failed`。
    /// 送るための接続は、最初の絵を出す時刻の少し前に張る。
    func setDelay(ms: Int64)

    /// 溜めた分を送り切るまで待つ。`LiveEngine.stop()` の後、`stop()` の前に呼ぶ。すぐ終えるなら呼ばない。
    /// 待つのをやめるには、呼んだ Task を取り消すか `stop()` を呼ぶ。
    func drainDelay() async
}

extension StreamPublisher {
    public func start(_ target: PublishTarget) throws { try start(target, policy: ReconnectPolicy()) }
}
