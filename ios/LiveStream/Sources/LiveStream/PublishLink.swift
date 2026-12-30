import Foundation
import LiveCore

/// 相手との1本の接続。切れたら捨てて、新しく作る。失敗は `PublishError` で投げる。
///
/// 送る関数は1つのタスクから順に、`readUntilClosed` は別のタスクから呼ぶ。
protocol PublishLink: AnyObject, Sendable {
    /// 配信を受け付けると相手が答えるまで進める。
    func open(_ target: PublishTarget, codec: VideoCodec) async throws

    /// いまの形を知らせ、そのうち新しくなったもの（`newVideo`・`newAudio`）の復号の設定を送る。
    func sendFormats(
        video: VideoFormat?, audio: AudioFormat?, newVideo: VideoFormat?, newAudio: AudioFormat?, timestampMs: Int64
    ) async throws

    func sendFrame(_ frame: EncodedFrame, codec: VideoCodec, timestampMs: Int64) async throws

    /// 相手からの知らせに答え続ける。切れたら投げる。`finish` の後に閉じられたときだけ、普通に返る。
    func readUntilClosed() async throws

    /// 配信の終わりを告げ、これ以上送らないことを知らせる。
    func finish() async throws

    /// いま書き込みが詰まっている長さ。進んでいれば 0 に戻る。
    func blockedMs() -> Int64

    /// 使っていた回線が無くなったか。
    var isGone: Bool { get }

    /// すぐ手放す。待っている関数は失敗して戻る。どのスレッドから何度呼んでもよい。
    func abort()
}

/// `onBytesSent` は、接続の書き込み口に渡し終えた量。
typealias PublishLinkFactory = @Sendable (_ onBytesSent: @escaping @Sendable (Int) -> Void) -> any PublishLink
