package app.livecaster.stream

import app.livecaster.core.encoded.AudioFormat
import app.livecaster.core.encoded.EncodedFrame
import app.livecaster.core.encoded.EncodedFrame.Kind
import app.livecaster.core.encoded.VideoCodec
import app.livecaster.core.encoded.VideoFormat
import app.livecaster.stream.rtmp.Nal
import kotlinx.coroutines.channels.Channel

/** 送信待ちの長さの上限。自動制御は1秒ごとに見て画質を下げるので、それが効く前に捨て始めない長さにする。 */
internal data class QueueLimits(
    /** 映像がこれを超えたら、次のキーフレームの手前まで捨てる。キーフレームがまだ無ければ頼む。 */
    val videoSoftMs: Long = 3_000,
    /** 頼んだキーフレームが来ないままここまで来たら、待っている映像を全部捨てる。 */
    val videoHardMs: Long = 6_000,
    val videoHardBytes: Long = 16_000_000,
    /** 音は捨てないので、ここまで遅れたら接続そのものを作り直す。音だけも通らない回線で、送信待ちが増え続けるのを止める。 */
    val audioMs: Long = 20_000,
)

/**
 * 送信待ち。符号化のスレッドが入れ、送信のスレッドが出す。入れる側は決して待たない。
 *
 * 映像は前の絵を元に作られているので、途中だけ抜くと次のキーフレームまで絵が崩れる。
 * 捨てるときは必ず「いま待っている先頭から、次のキーフレームの手前まで」にする。
 */
internal class SendQueue(private val limits: QueueLimits = QueueLimits()) {
    /** 送る1つ。形は、この順番で送るときに要るものを添える（列の途中で形が変わっても取り違えないため）。 */
    class Item(val frame: EncodedFrame, val video: VideoFormat?, val audio: AudioFormat?)

    data class Size(val ms: Long, val bytes: Long)

    private val items = ArrayDeque<Item>()
    private val arrived = Channel<Unit>(Channel.CONFLATED)

    private var videoFormat: VideoFormat? = null
    private var audioFormat: AudioFormat? = null

    /** つながっているあいだだけ true。 */
    private var accepting = false

    /** 終わりの合図の後。残りを出し切ったら [take] が null を返す。 */
    private var closing = false

    /** つないでから最初のキーフレームが来たか。それまでは音も入れない（形 → キーフレームの順に始めるため）。 */
    private var primed = false

    /** 次のキーフレームまで映像を捨てているか。 */
    private var skipping = false

    /** 長くなりすぎてキーフレームを頼み、まだ来ていないか。1コマごとに頼み続けないために覚える。 */
    private var asked = false

    /** この配信で一度でも送り始めたか。始まる前に手放したものは、失ったと数えない。 */
    private var everPrimed = false
    private var sending: Item? = null
    private var bytes = 0L

    var droppedVideo = 0L
        @Synchronized get
        private set
    var droppedAudio = 0L
        @Synchronized get
        private set

    val codec: VideoCodec
        @Synchronized get() = videoFormat?.codec ?: VideoCodec.H264

    val needsKeyFrame: Boolean
        @Synchronized get() = accepting && (skipping || asked || !primed)

    val isAudioTooLate: Boolean
        @Synchronized get() = span(Kind.AUDIO) > limits.audioMs

    @Synchronized
    fun setVideoFormat(format: VideoFormat) {
        videoFormat = format
        // 新しい形は、そのキーフレームからしか復号できない。
        skipping = true
    }

    @Synchronized
    fun setAudioFormat(format: AudioFormat) {
        audioFormat = format
    }

    /** 新しい配信を始める。形だけは残す（符号化が先に動き出していることがある）。 */
    @Synchronized
    fun reset() {
        pause()
        closing = false
        everPrimed = false
        droppedVideo = 0
        droppedAudio = 0
    }

    /** つながった。ここから先に届くものを入れる。 */
    @Synchronized
    fun resume() {
        accepting = true
        primed = false
        asked = false
    }

    /** 切れた。待っていた分は、つなぎ直すころには古いので手放す。 */
    @Synchronized
    fun pause() {
        if (everPrimed) droppedVideo += items.count { it.frame.kind == Kind.VIDEO }
        items.clear()
        bytes = 0
        sending = null
        accepting = false
    }

    @Synchronized
    fun close() {
        closing = true
        arrived.trySend(Unit)
    }

    /** 入れる。キーフレームを頼む必要が出たら true。 */
    @Synchronized
    fun offer(frame: EncodedFrame): Boolean {
        if (closing) return false
        val needed = if (frame.kind == Kind.VIDEO) offerVideo(frame) else offerAudio(frame)
        arrived.trySend(Unit)
        return needed
    }

    private fun offerAudio(frame: EncodedFrame): Boolean {
        if (!accepting || !primed) return false
        if (audioFormat == null) droppedAudio++ else add(frame)
        return false
    }

    private fun offerVideo(frame: EncodedFrame): Boolean {
        if (!accepting) {
            if (everPrimed) droppedVideo++
            return false
        }
        val waiting = skipping || !primed
        if (videoFormat == null || !Nal.isAnnexB(frame.data) || (waiting && !frame.isKeyFrame)) {
            // 1つ抜けたら、後ろの絵も次のキーフレームまで復号できない。
            if (everPrimed) droppedVideo++
            skipping = true
            return !waiting
        }
        if (frame.isKeyFrame) {
            skipping = false
            asked = false
            primed = true
            everPrimed = true
        }
        add(frame)
        return trim()
    }

    /** 映像が長くなりすぎていれば捨てる。 */
    private fun trim(): Boolean {
        val askedBefore = asked
        while (span(Kind.VIDEO) > limits.videoSoftMs || bytes > limits.videoHardBytes) {
            val head = items.indexOfFirst { it.frame.kind == Kind.VIDEO }
            if (head < 0) break
            val nextKey = (head + 1..items.lastIndex)
                .firstOrNull { items[it].frame.kind == Kind.VIDEO && items[it].frame.isKeyFrame }
            if (nextKey != null) {
                dropVideo(until = nextKey)
                continue
            }
            asked = true
            if (span(Kind.VIDEO) > limits.videoHardMs || bytes > limits.videoHardBytes) {
                dropVideo(until = items.size)
                skipping = true
            }
            break
        }
        return asked && !askedBefore
    }

    private fun dropVideo(until: Int) {
        for (index in until - 1 downTo 0) {
            if (items[index].frame.kind != Kind.VIDEO) continue
            bytes -= items.removeAt(index).frame.data.size
            droppedVideo++
        }
    }

    private fun add(frame: EncodedFrame) {
        items.addLast(Item(frame, videoFormat, audioFormat))
        bytes += frame.data.size
    }

    /** 次に送るもの。無ければ来るまで待つ。終わりまで出し切ったら null。 */
    suspend fun take(): Item? {
        while (true) {
            synchronized(this) {
                sending = items.removeFirstOrNull()
                sending?.let { return it }
                if (closing) return null
            }
            arrived.receive()
        }
    }

    /** [take] で受け取ったものを送り終えた。それまでは送信待ちに数える。 */
    @Synchronized
    fun sent() {
        bytes -= sending?.frame?.data?.size ?: 0
        sending = null
    }

    @Synchronized
    fun size(): Size {
        val oldest = sending ?: items.firstOrNull() ?: return Size(0, 0)
        var newest = oldest.frame.ptsUs
        for (item in items) newest = maxOf(newest, item.frame.ptsUs)
        return Size((newest - oldest.frame.ptsUs) / 1_000, bytes)
    }

    private fun span(kind: Kind): Long {
        val first = items.firstOrNull { it.frame.kind == kind } ?: return 0
        val last = items.last { it.frame.kind == kind }
        return (last.frame.ptsUs - first.frame.ptsUs) / 1_000
    }
}
