package app.livecaster.media.playlist

import android.graphics.SurfaceTexture
import android.util.Log
import android.view.Surface
import app.livecaster.media.AssetResolver
import app.livecaster.media.audio.AudioSpec
import app.livecaster.media.audio.PcmRing
import app.livecaster.media.audio.SmoothGain
import app.livecaster.media.gl.SourceShape
import app.livecaster.media.input.FeedAudio
import app.livecaster.media.input.FrameRequest
import app.livecaster.media.input.FrameSource
import java.io.File
import java.io.IOException
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock

/** 素材1つの種類。 */
enum class MediaKind { VIDEO, SOUND, STILL }

/** 素材を実際に流すところ。試験で差し替える。 */
internal interface ItemPlayer {
    /** 読めなければ null。 */
    fun kindOf(file: File): MediaKind?

    /**
     * [fromMs] から終わりまで、元の速さで流す。[stop] が true を返したら途中でやめる。
     *
     * @return やめたときの位置（ミリ秒）。最後まで流したら null。
     * @throws IOException 読めない。
     */
    fun play(file: File, kind: MediaKind, fromMs: Long, surface: Surface?, ring: PcmRing, events: Events, stop: () -> Boolean): Long?

    interface Events {
        fun onShape(shape: SourceShape)

        /** これから最初の絵を出す。 */
        fun onShown()
    }
}

/**
 * 動画・画像・曲を順に流す（F-22）。場面の [app.livecaster.core.scene.Layer.Playlist] が見えているあいだだけある。
 *
 * - 復号は専用のスレッド1本（動画の音だけ、もう1本）。流しているものは、いつも1つだけ
 * - 読めないものは飛ばす。1周して何も流れなければ、空回りしないようにやめる
 * - [paused] のあいだは復号器ごと放し、最後の1枚のまま止める。戻したら続きから流す
 *
 * 動画は [open] で渡された受け皿に流し込む。画像はここでは描かず、[now] で知らせる（文字や画像と同じ道で1度だけ絵にするため）。
 */
internal class PlaylistPlayer(
    private val assets: AssetResolver,
    val assetIds: List<String>,
    val stillMs: Long,
    @Volatile var loop: Boolean,
    @Volatile var volume: Float,
    private val items: ItemPlayer = CodecItemPlayer,
) : FrameSource, FeedAudio {
    /** いま画面に出すもの。 */
    sealed interface Now {
        /** 始まる前・曲のあいだ・流し終えたあと。 */
        data object Nothing : Now

        data object Video : Now

        data class Still(val assetId: String) : Now
    }

    @Volatile
    var now: Now = Now.Nothing
        private set

    private val lock = ReentrantLock()
    private val changed = lock.newCondition()
    private var pausedNow = false
    private var closed = false
    private var onClosed: (() -> Unit)? = null
    private val ring = PcmRing(AudioSpec.SAMPLE_RATE / 4)

    override val usesBootTime get() = false

    /** 熱で止める・戻す。どのスレッドから呼んでもよい。 */
    var paused: Boolean
        get() = lock.withLock { pausedNow }
        set(value) = lock.withLock {
            pausedNow = value
            changed.signalAll()
        }

    override fun open(output: SurfaceTexture, request: FrameRequest, listener: FrameSource.Listener) =
        // 復号器は、受け皿の大きさを自分で動画に合わせる。
        start(Surface(output), listener::onShape)

    internal fun start(surface: Surface?, onShape: (SourceShape) -> Unit) {
        Thread({ run(surface, onShape) }, "playlist").start()
    }

    /** 動画は元の大きさとコマ数のまま流す。合成の側で間引く。 */
    override fun update(request: FrameRequest) = Unit

    /** 出だしが急に大きくならないよう、0 から上げる。 */
    private val gain = SmoothGain(0f)

    override fun read(out: FloatArray) {
        if (ring.read(out) == 0) return
        val target = volume
        for (i in 0 until out.size / 2) {
            val g = gain.next(target)
            out[i * 2] *= g
            out[i * 2 + 1] *= g
        }
    }

    private fun isStopping() = lock.withLock { closed || pausedNow }

    private fun isClosed() = lock.withLock { closed }

    private fun run(surface: Surface?, onShape: (SourceShape) -> Unit) {
        try {
            var failures = 0
            var index = 0
            while (!isClosed() && failures < assetIds.size) {
                if (playItem(assetIds[index], surface, onShape)) failures = 0 else failures++
                index++
                if (index == assetIds.size) {
                    if (!loop) break
                    index = 0
                }
            }
        } finally {
            now = Now.Nothing
            surface?.release()
            val finished = lock.withLock {
                closed = true
                onClosed
            }
            finished?.invoke()
        }
    }

    /** @return 流せたか。 */
    private fun playItem(assetId: String, surface: Surface?, onShape: (SourceShape) -> Unit): Boolean {
        val file = assets.resolve(assetId)
        val kind = file?.let(items::kindOf)
        if (file == null || kind == null) {
            Log.w(TAG, "読めない素材を飛ばす")
            return false
        }
        if (kind == MediaKind.STILL) {
            now = Now.Still(assetId)
            waitFor(stillMs)
            return true
        }
        // 動画は、最初の絵が出るまで前の絵を残す。先に切り替えると、一瞬だけ黒くなる。
        if (kind == MediaKind.SOUND) now = Now.Nothing
        val events = object : ItemPlayer.Events {
            override fun onShape(shape: SourceShape) = onShape(shape)

            override fun onShown() {
                now = Now.Video
            }
        }
        var position: Long? = 0
        try {
            while (position != null) {
                if (!waitWhilePaused()) return true
                position = items.play(file, kind, position, surface, ring, events, ::isStopping)
            }
        } catch (e: IOException) {
            Log.w(TAG, "素材を流せない", e)
            return false
        }
        return true
    }

    /** 止まっているあいだの長さは数えない。 */
    private fun waitFor(ms: Long) = lock.withLock {
        var left = ms * 1_000_000
        while (left > 0 && !closed) {
            if (pausedNow) {
                changed.await()
                continue
            }
            left = changed.awaitNanos(left)
        }
    }

    /** @return 続けてよければ true。閉じられていれば false。 */
    private fun waitWhilePaused(): Boolean = lock.withLock {
        while (pausedNow && !closed) changed.await()
        !closed
    }

    override fun close(onClosed: () -> Unit) {
        val alreadyDone = lock.withLock {
            val done = closed
            closed = true
            this.onClosed = onClosed
            changed.signalAll()
            done
        }
        ring.close()
        // もう流し終えて、スレッドが無い。
        if (alreadyDone) onClosed()
    }

    private companion object {
        const val TAG = "PlaylistPlayer"
    }
}
