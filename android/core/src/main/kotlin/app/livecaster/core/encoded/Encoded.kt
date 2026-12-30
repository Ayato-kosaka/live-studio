package app.livecaster.core.encoded

/** 映像の符号化方式。既定は H.264。HEVC は端末と送り先の両方が対応しているときだけ使う。 */
enum class VideoCodec { H264, HEVC }

/** 映像の符号化の形。解像度を変えたら作り直す（[EncodedFrameSink.onVideoFormat] がもう一度呼ばれる）。 */
class VideoFormat(
    val width: Int,
    val height: Int,
    val fps: Int,
    val bitrateKbps: Int,
    /** SPS。開始符号（00 00 00 01）を含まない。 */
    val sps: ByteArray,
    /** PPS。開始符号を含まない。 */
    val pps: ByteArray,
    val codec: VideoCodec = VideoCodec.H264,
    /** HEVC の VPS。開始符号を含まない。H.264 には無い。 */
    val vps: ByteArray? = null,
) {
    init {
        require(width > 0 && height > 0 && fps > 0 && bitrateKbps > 0)
        require(sps.size >= 4) { "SPS が短すぎる" }
        require(pps.isNotEmpty()) { "PPS が空" }
        require((codec == VideoCodec.HEVC) == (vps != null)) { "VPS は HEVC のときだけ要る" }
    }

    override fun toString(): String = "$codec ${width}x$height@$fps ${bitrateKbps}kbps"
}

/** 音の符号化の形。AAC-LC だけ。 */
class AudioFormat(
    val sampleRate: Int = 48_000,
    val channels: Int = 2,
    val bitrateKbps: Int = 128,
    /** AudioSpecificConfig。 */
    val asc: ByteArray,
) {
    init {
        require(sampleRate > 0 && channels in 1..2 && bitrateKbps > 0)
        require(asc.size >= 2) { "AudioSpecificConfig が短すぎる" }
    }

    override fun toString(): String = "AAC-LC ${sampleRate}Hz ${channels}ch ${bitrateKbps}kbps"
}

/**
 * 符号化済みのひとかたまり。送信と録画で同じものを使い回す（仕様2章）。
 *
 * - [data] は作った後に書き換えない。受け手も書き換えない（複製せずに渡すため）
 * - 映像は H.264・HEVC の **Annex B**（開始符号 00 00 00 01 区切り）で1画面ぶん。SPS・PPS（・VPS）は [VideoFormat] で渡し、ここには入れない
 * - 音は AAC の1フレーム。ADTS の頭は付けない
 * - 時刻は配信の開始を 0 とするマイクロ秒。映像と音で同じ時計を使う。B フレームを使わないので、表示と復号の順は同じ
 */
class EncodedFrame(
    val kind: Kind,
    val data: ByteArray,
    val ptsUs: Long,
    /** ここから復号を始められるか。音は常に true。 */
    val isKeyFrame: Boolean,
    /** 復号する時刻。このアプリが作るものは [ptsUs] と同じ。外から届く映像では、B フレームのために早くなることがある。 */
    val dtsUs: Long = ptsUs,
) {
    enum class Kind { VIDEO, AUDIO }

    init {
        require(data.isNotEmpty()) { "空のフレーム" }
        require(ptsUs >= 0) { "時刻が負" }
        require(kind == Kind.VIDEO || isKeyFrame) { "音は常に単独で復号できる" }
    }

    override fun toString(): String = "$kind pts=${ptsUs}us ${data.size}B${if (isKeyFrame) " key" else ""}"
}

/**
 * 符号化済みデータの受け手。送信と録画が別々に実装し、LiveEngine が両方へ配る。
 *
 * - 呼ばれる順は [onVideoFormat]・[onAudioFormat] → [onFrame] のくり返し。形が変わるときは、新しい形の最初のキーフレームの前にもう一度呼ばれる
 * - 符号化のスレッドから呼ばれる。**待たない・例外を投げない**（遅い処理は自分の待ち行列に入れる）。
 *   録画の遅れや失敗が送信を止めてはならない（OW-015）
 */
interface EncodedFrameSink {
    fun onVideoFormat(format: VideoFormat)

    fun onAudioFormat(format: AudioFormat)

    fun onFrame(frame: EncodedFrame)
}
