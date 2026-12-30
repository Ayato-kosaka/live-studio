package app.livecaster.stream

import app.livecaster.core.encoded.AudioFormat
import app.livecaster.core.encoded.EncodedFrame
import app.livecaster.core.encoded.VideoCodec
import app.livecaster.core.encoded.VideoFormat

/**
 * 相手との1本の接続。切れたら捨てて、新しく作る。
 *
 * `suspend` の関数は、呼んだスレッドを止めて待つことがある。やめさせるには [abort] を呼ぶ。失敗は `PublishException` で投げる。
 * 送る関数は1つのスレッドから順に、[readUntilClosed] は別のスレッドから呼ぶ。
 */
internal interface PublishLink {
    /** 配信を受け付けると相手が答えるまで進める。 */
    suspend fun open(target: PublishTarget, codec: VideoCodec)

    /** いまの形 [video]・[audio] を知らせ、そのうち新しくなったもの（[newVideo]・[newAudio]）の復号の設定を送る。 */
    suspend fun sendFormats(
        video: VideoFormat?,
        audio: AudioFormat?,
        newVideo: VideoFormat?,
        newAudio: AudioFormat?,
        timestampMs: Long,
    )

    suspend fun sendFrame(frame: EncodedFrame, codec: VideoCodec, timestampMs: Long)

    /** 相手からの知らせに答え続ける。切れたら投げる。[finish] の後に閉じられたときだけ、普通に返る。 */
    suspend fun readUntilClosed()

    /** 配信の終わりを告げ、これ以上送らないことを知らせる。 */
    suspend fun finish()

    /** いま書き込みが詰まっている長さ。進んでいれば 0 に戻る。 */
    fun blockedMs(): Long

    /** 使っていた回線（端末側のアドレス）が無くなったか。 */
    fun isGone(): Boolean

    /** すぐ手放す。待っている関数は失敗して戻る。どのスレッドから何度呼んでもよい。 */
    fun abort()
}

/** [onBytesSent] は、接続の書き込み口に渡し終えた量。 */
internal fun interface PublishLinkFactory {
    fun create(onBytesSent: (Int) -> Unit): PublishLink
}
