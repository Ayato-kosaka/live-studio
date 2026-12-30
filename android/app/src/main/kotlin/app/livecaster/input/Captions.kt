package app.livecaster.input

import android.os.ParcelFileDescriptor
import android.util.Log
import app.livecaster.core.Clock
import app.livecaster.core.control.OptionalLoad
import app.livecaster.core.control.ThermalLevel
import app.livecaster.core.control.allows
import app.livecaster.core.scene.Frame
import app.livecaster.core.scene.Layer
import app.livecaster.core.scene.Orientation
import app.livecaster.core.scene.Scene
import app.livecaster.core.scene.addLayer
import app.livecaster.core.scene.setLayerVisible
import app.livecaster.media.LiveEngine
import app.livecaster.media.MicTap
import app.livecaster.scene.newId
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import java.io.FileOutputStream
import java.io.IOException
import java.util.concurrent.ArrayBlockingQueue
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.sin

/** 端末の中での日本語の認識を、使えるか。 */
enum class SpeechSupport {
    /** まだ調べていない。 */
    UNKNOWN,

    /** この端末では使えない。画面に項目を出さない。 */
    NONE,

    /** 日本語のデータを入れれば使える。 */
    DOWNLOADABLE,
    DOWNLOADING,
    READY,
}

/** 端末内の音声認識。音声を外へ送るものは、ここにつながない（F-21）。 */
interface SpeechRecognition {
    suspend fun support(): SpeechSupport

    /** 日本語のデータを入れ始める。 */
    fun download()

    interface Listener {
        /** 話している途中の、いまのところの文字。 */
        fun onPartial(text: String)

        /** 1つの区切りの、確かになった文字。 */
        fun onFinal(text: String)

        /** 終わった・続けられなくなった。もう何も届かない。 */
        fun onEnd()
    }

    /** [audio] から 16kHz・モノラル・16ビットの音を読み、閉じられるまで続ける。[audio] は呼んだ側が閉じる。 */
    fun start(audio: ParcelFileDescriptor, listener: Listener): AutoCloseable
}

data class CaptionsState(
    val support: SpeechSupport = SpeechSupport.UNKNOWN,
    val running: Boolean = false,
    /** 本体が熱いので休んでいる。冷めたら自分で戻る。 */
    val cooling: Boolean = false,
    /** 何度やり直しても始まらないので、やめた。 */
    val failed: Boolean = false,
)

/**
 * 話した言葉の字幕（F-21）。いまの場面に [Layer.Captions] が出ているあいだだけ認識する。
 *
 * マイクは配信と同じ1本を分けて使い、渡すのは待たない。認識が遅れても・落ちても、配信の音は変わらない。
 */
class Captions(
    private val engine: LiveEngine,
    private val speech: SpeechRecognition,
    private val clock: Clock,
    /** 配信に出している場面。使っていないあいだは null。 */
    scene: Flow<Scene?>,
    thermal: Flow<ThermalLevel>,
    /** マイクを取られた。認識の側が、渡した音ではなくマイクを開いたときにも起きる。 */
    micLost: Flow<Boolean>,
    private val show: (String?) -> Unit,
    private val scope: CoroutineScope,
) {
    private data class Wanted(val perLine: Int, val attempt: Int)

    private val current = MutableStateFlow(CaptionsState())
    val state: StateFlow<CaptionsState> = current.asStateFlow()
    private val attempt = MutableStateFlow(0)

    init {
        val layer = scene.map { it?.captions?.takeIf { layer -> layer.visible && layer.opacity > 0f }?.perLine(it.orientation) }.distinctUntilChanged()
        scope.launch {
            layer.collect { if (it != null) check() }
        }
        scope.launch {
            combine(layer, thermal, current.map { it.support }.distinctUntilChanged(), attempt) { perLine, level, support, attempt ->
                val cool = level.allows(OptionalLoad.CAPTIONS)
                current.update { it.copy(cooling = perLine != null && !cool) }
                if (perLine != null && cool && support == SpeechSupport.READY) Wanted(perLine, attempt) else null
            }.distinctUntilChanged().collectLatest { if (it != null) run(it.perLine) }
        }
        scope.launch {
            micLost.distinctUntilChanged().collect { if (it && current.value.running) giveUp() }
        }
    }

    /** 使えるかを調べる。準備ができていれば、そのまま始まる。 */
    suspend fun check() {
        if (current.value.support == SpeechSupport.READY || current.value.support == SpeechSupport.NONE) return
        val found = speech.support()
        current.update { it.copy(support = found) }
    }

    fun download() {
        speech.download()
        current.update { it.copy(support = SpeechSupport.DOWNLOADING) }
    }

    /** やめたあとに、もう一度始める。 */
    fun retry() {
        current.update { it.copy(failed = false) }
        attempt.update { it + 1 }
    }

    private fun giveUp() {
        current.update { it.copy(failed = true) }
        // いまの回を止める。[retry] まで始めない。
        attempt.update { it + 1 }
    }

    private suspend fun run(perLine: Int) {
        if (current.value.failed) return
        val text = CaptionText(perLine)
        current.update { it.copy(running = true) }
        try {
            coroutineScope {
                launch {
                    while (true) {
                        show(text.at(clock.monotonicMs()))
                        delay(REFRESH_MS)
                    }
                }
                var failures = 0
                while (failures < MAX_FAILURES) {
                    val startedAtMs = clock.monotonicMs()
                    val heard = listen(text)
                    // 黙っていて終わっただけなら、壊れているとは数えない。
                    failures = if (heard || clock.monotonicMs() - startedAtMs >= SILENCE_MS) 0 else failures + 1
                    delay(RETRY_MS shl failures)
                }
                giveUp()
            }
        } finally {
            show(null)
            current.update { it.copy(running = false) }
        }
    }

    /** 終わるまで認識を1回続ける。@return 1度でも言葉が届いたか。 */
    private suspend fun listen(shown: CaptionText): Boolean {
        val ended = CompletableDeferred<Unit>()
        var heard = false
        val audio = try {
            SpeechAudio()
        } catch (e: IOException) {
            Log.w(TAG, "音を渡す口を作れない", e)
            return false
        }
        val listener = object : SpeechRecognition.Listener {
            override fun onPartial(text: String) = accept(text)

            override fun onFinal(text: String) = accept(text)

            private fun accept(words: String) {
                if (words.isBlank()) return
                heard = true
                shown.accept(words, clock.monotonicMs())
            }

            override fun onEnd() {
                ended.complete(Unit)
            }
        }
        val session = speech.start(audio.readable, listener)
        engine.setMicTap(audio)
        try {
            ended.await()
        } finally {
            engine.setMicTap(null)
            session.close()
            audio.close()
        }
        return heard
    }

    private companion object {
        const val TAG = "Captions"
        const val REFRESH_MS = 200L
        const val RETRY_MS = 500L
        const val MAX_FAILURES = 5

        /** これだけ聞き続けたなら、認識は動いている。 */
        const val SILENCE_MS = 10_000L
    }
}

/** いま出す字幕。2行に収め、話し終えてしばらくしたら消す。どのスレッドから呼んでもよい。 */
internal class CaptionText(private val perLine: Int) {
    private var words = ""
    private var heardAtMs = 0L

    @Synchronized
    fun accept(text: String, nowMs: Long) {
        words = text.trim()
        heardAtMs = nowMs
    }

    @Synchronized
    fun at(nowMs: Long): String? {
        if (words.isEmpty() || nowMs - heardAtMs > KEEP_MS) return null
        // 先頭から決まった長さで折る。話しているあいだに、もう出した行が動かないように。
        return words.chunked(perLine).takeLast(LINES).joinToString("\n")
    }

    private companion object {
        const val KEEP_MS = 4_000L
        const val LINES = 2
    }
}

/** マイクの音を 16kHz にして、認識へ流す。受け手が遅れたら新しい分を捨てる（[onMic] は待たない）。 */
internal class SpeechAudio : MicTap, AutoCloseable {
    private val pipe = ParcelFileDescriptor.createPipe()
    val readable: ParcelFileDescriptor = pipe[0]
    private val free = ArrayBlockingQueue<ShortArray>(BLOCKS)
    private val full = ArrayBlockingQueue<ShortArray>(BLOCKS)
    private val thread = Thread(::pump, "speech-audio").apply { isDaemon = true }

    init {
        repeat(BLOCKS) { free.add(ShortArray(0)) }
        thread.start()
    }

    override fun onMic(pcm: ShortArray) {
        val spare = free.poll() ?: return
        val block = if (spare.size == pcm.size) spare else ShortArray(pcm.size)
        pcm.copyInto(block)
        full.offer(block)
    }

    private fun pump() {
        val decimator = Decimator()
        try {
            FileOutputStream(pipe[1].fileDescriptor).use { out ->
                while (true) {
                    val block = full.take()
                    out.write(decimator.process(block))
                    free.offer(block)
                }
            }
        } catch (_: InterruptedException) {
            // [close]
        } catch (_: IOException) {
            // 認識の側が先に閉じた。
        }
    }

    override fun close() {
        thread.interrupt()
        // 書き込みの途中で待っていても、読む側が閉じれば抜ける。
        readable.close()
        pipe[1].close()
    }

    private companion object {
        /** 約0.7秒ぶん。 */
        const val BLOCKS = 32
    }
}

/** 48kHz を 16kHz に落とす。折り返しの雑音が声に混ざらないように、7kHz から上を先に削る。 */
internal class Decimator {
    private val history = FloatArray(TAPS)
    private var at = 0
    private var phase = 0

    /** @return 16ビット・小さい桁から。 */
    fun process(samples: ShortArray): ByteArray {
        val out = ByteArray(((samples.size + phase) / RATIO) * 2)
        var written = 0
        for (sample in samples) {
            history[at] = sample.toFloat()
            at = (at + 1) % TAPS
            if (++phase < RATIO) continue
            phase = 0
            var sum = 0f
            for (i in 0 until TAPS) sum += COEFFICIENTS[i] * history[(at + i) % TAPS]
            val value = Math.round(sum).coerceIn(-32_768, 32_767)
            out[written++] = value.toByte()
            out[written++] = (value shr 8).toByte()
        }
        return out
    }

    private companion object {
        const val RATIO = 3
        const val TAPS = 33
        const val CUTOFF = 7_000.0 / 48_000

        val COEFFICIENTS: FloatArray = DoubleArray(TAPS) { i ->
            val x = i - (TAPS - 1) / 2.0
            val sinc = if (x == 0.0) 2 * CUTOFF else sin(2 * PI * CUTOFF * x) / (PI * x)
            sinc * (0.54 - 0.46 * cos(2 * PI * i / (TAPS - 1)))
        }.let { raw -> FloatArray(TAPS) { (raw[it] / raw.sum()).toFloat() } }
    }
}

val Scene.captions: Layer.Captions? get() = layers.firstNotNullOfOrNull { it as? Layer.Captions }

/** 字幕を出す・しまう。置き場所と見た目は残す。 */
fun Scene.withCaptions(on: Boolean): Scene {
    val now = captions
    return when {
        now != null -> setLayerVisible(now.id, on)
        on -> addLayer(newCaptions(orientation))
        else -> this
    }
}

fun newCaptions(orientation: Orientation) = Layer.Captions(
    id = newId(),
    frame = if (orientation == Orientation.PORTRAIT) Frame(0.04f, 0.72f, 0.92f, 0.12f) else Frame(0.2f, 0.78f, 0.6f, 0.17f),
)

/** 枠に収まる、1行の字の数。 */
internal fun Layer.Captions.perLine(orientation: Orientation): Int {
    val widthInShortSides = frame.width * if (orientation == Orientation.PORTRAIT) 1f else 16f / 9f
    return (widthInShortSides / style.size * 0.94f).toInt().coerceIn(6, 40)
}
