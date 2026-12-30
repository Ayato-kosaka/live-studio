package app.livecaster.media.audio

import android.content.Context
import android.os.Process
import android.os.SystemClock
import android.util.Log
import app.livecaster.core.encoded.AudioFormat
import app.livecaster.core.encoded.EncodedFrame
import app.livecaster.core.scene.FeedSource
import app.livecaster.media.AudioControls
import app.livecaster.media.BgmSettings
import app.livecaster.media.EngineFailure
import app.livecaster.media.MicTap
import app.livecaster.media.engine.Backoff
import app.livecaster.media.engine.PtsGate
import app.livecaster.media.input.FeedAudio
import app.livecaster.media.input.MicSource
import java.io.File
import java.io.IOException

/**
 * 音の全部。マイク → BGM・通知の音を混ぜる → AAC。専用のスレッド1本で回す。
 *
 * マイクが使えないあいだも止めず、無音（と BGM）を実際の速さで流し続ける。音の途切れた配信を、YouTube は異常とみなすため。
 */
internal class AudioEngine(
    private val context: Context,
    private val mic: MicSource,
    private val listener: Listener,
) : AutoCloseable {
    interface Listener {
        fun onAudioFormat(format: AudioFormat)

        fun onAudioFrame(frame: EncodedFrame)

        fun onAudioProblem(failure: EngineFailure, active: Boolean)

        fun onBgmAvailable(available: Boolean)
    }

    /** 符号化しているあいだだけある。[startNs] は配信の時刻 0（端末の起動からの経過）。 */
    private class Session(val startNs: Long, val bitrateKbps: Int)

    @Volatile
    private var running = true

    @Volatile
    private var session: Session? = null

    @Volatile
    var controls = AudioControls()

    @Volatile
    var feeds = emptyMap<FeedSource, FeedAudio>()

    /** 動画と曲の貼り付けの音。流していなければ null。 */
    @Volatile
    var playlist: FeedAudio? = null

    /** 熱で雑音の抑制を止めてよいか。 */
    @Volatile
    var allowsNoiseReduction = true

    @Volatile
    var micTap: MicTap? = null

    @Volatile
    var micPeak = 0f
        private set

    private val alerts = AlertSoundPlayer()

    fun startEncoding(startNs: Long, bitrateKbps: Int) {
        session = Session(startNs, bitrateKbps)
    }

    fun stopEncoding() {
        session = null
    }

    fun playAlert(file: File, volume: Float) = alerts.play(file, volume)

    // ここから下は音のスレッドだけで触る。
    private val block = AudioMixer.Block()
    private val mixer = AudioMixer()
    private val feedMixer = FeedMixer()
    private val noise = NoiseSwitch()
    private val pcm = ShortArray(AudioSpec.BLOCK)
    private val silence = ShortArray(AudioSpec.BLOCK * 2)
    private val clock = AudioPtsClock()
    private var bgm: BgmPlayer? = null
    private var micOpen = false
    private var micRetryAtNs = 0L
    private val micBackoff = Backoff(firstMs = 500, maxMs = 5_000)
    private var pacedNs = 0L
    private var encoding: Session? = null
    private var encoder: AacEncoder? = null
    private var encoderRetryAtNs = 0L
    private var gate: PtsGate? = null

    // 上の全部の用意が済んでから動かす。
    private val thread = Thread(::run, "audio").apply { start() }

    private fun run() {
        Process.setThreadPriority(Process.THREAD_PRIORITY_URGENT_AUDIO)
        try {
            while (running) {
                try {
                    step()
                } catch (e: RuntimeException) {
                    // 機種ごとの OS の側が、約束に無い例外を投げることがある。ここで落ちるとアプリごと終わるので、全部を開き直す。
                    Log.e(TAG, "音の失敗", e)
                    startOver()
                }
            }
        } finally {
            micOpen = false
            mic.close()
            encoder?.close()
            bgm?.close()
            alerts.stop()
        }
    }

    private fun startOver() {
        micOpen = false
        mic.close()
        micFailed(null)
        closeEncoder()
        encoderRetryAtNs = micRetryAtNs
        // 同じ失敗がすぐ続いても、空回りさせない。
        Thread.sleep(RETRY_MS)
    }

    private fun step() {
        val now = controls
        mic.select(now.microphone)
        val startedAtNs = readMic()
        syncSession()
        syncBgm(now.bgm)
        val slot = clock.place(startedAtNs)
        if (slot.drop) return

        if (micOpen && !now.micMuted) micTap?.onMic(pcm)
        for (i in pcm.indices) block.mic[i] = pcm[i] / 32_768f
        // 使えないマイクと消音中の無音を計算しない。
        noise.process(block.mic, on = now.noiseReduction && allowsNoiseReduction && micOpen && !now.micMuted)
        val live = encoding != null
        // 配信の前に曲を進めない。頭から聞こえるように。
        val player = bgm
        if (live && player != null) player.read(block.bgm) else block.bgm.fill(0f)
        if (live) alerts.read(block.alert) else block.alert.fill(0f)
        feedMixer.read(feeds, now.feedVolume, block.feed)
        playlist?.read(block.playlist) ?: block.playlist.fill(0f)
        mixer.mix(
            block,
            micTarget = if (now.micMuted) 0f else now.micGain,
            bgmTarget = now.bgm?.volume ?: 0f,
            duck = now.bgm?.duckWhileSpeaking == true,
            alertTarget = now.alertVolume,
            playlistTarget = now.playlistVolume,
        )
        micPeak = mixer.micPeak

        if (!live) return
        for (i in 0 until slot.silenceBlocks) encode(silence, slot.ptsNs + i * AudioSpec.BLOCK_NS)
        encode(block.out, slot.ptsNs + slot.silenceBlocks * AudioSpec.BLOCK_NS)
    }

    /** [pcm] に1ブロック入れ、その先頭を拾った時刻を返す。マイクが使えなければ、同じ長さだけ待って無音を入れる。 */
    private fun readMic(): Long {
        val now = SystemClock.elapsedRealtimeNanos()
        if (!micOpen && now >= micRetryAtNs) {
            try {
                mic.open()
                micOpen = true
            } catch (e: IOException) {
                micFailed(e)
            }
        }
        if (micOpen) {
            if (mic.read(pcm)) {
                micBackoff.reset()
                pacedNs = 0
                listener.onAudioProblem(EngineFailure.MICROPHONE, active = false)
                return mic.lastBlockStartNs()
            }
            micOpen = false
            mic.close()
            micFailed(null)
        }
        pcm.fill(0)
        if (pacedNs == 0L) pacedNs = SystemClock.elapsedRealtimeNanos()
        val start = pacedNs
        pacedNs += AudioSpec.BLOCK_NS
        val waitMs = (pacedNs - SystemClock.elapsedRealtimeNanos()) / 1_000_000
        if (waitMs > 0) Thread.sleep(waitMs)
        return start
    }

    private fun micFailed(cause: IOException?) {
        Log.w(TAG, "マイクが使えない", cause)
        micRetryAtNs = SystemClock.elapsedRealtimeNanos() + micBackoff.next() * 1_000_000
        listener.onAudioProblem(EngineFailure.MICROPHONE, active = true)
    }

    private fun syncSession() {
        val wanted = session
        if (wanted !== encoding) {
            closeEncoder()
            encoding = wanted
            gate = wanted?.let { PtsGate(it.startNs) }
            encoderRetryAtNs = 0
        }
        if (wanted != null && encoder == null && SystemClock.elapsedRealtimeNanos() >= encoderRetryAtNs) {
            try {
                encoder = AacEncoder(wanted.bitrateKbps, listener::onAudioFormat, listener::onAudioFrame)
                listener.onAudioProblem(EngineFailure.ENCODER, active = false)
            } catch (e: IOException) {
                encoderFailed(e)
            }
        }
    }

    private fun syncBgm(settings: BgmSettings?) {
        val current = bgm
        if (current?.tracks == settings?.tracks) {
            if (settings != null) current?.loop = settings.loop
            return
        }
        current?.close()
        listener.onBgmAvailable(true)
        bgm = settings?.let { s -> BgmPlayer(context, s.tracks, s.loop) { listener.onBgmAvailable(false) } }
    }

    private fun encode(samples: ShortArray, atNs: Long) {
        val encoder = encoder ?: return
        val ptsUs = gate?.next(atNs) ?: return
        try {
            encoder.encode(samples, ptsUs)
        } catch (e: IOException) {
            closeEncoder()
            encoderFailed(e)
        }
    }

    private fun encoderFailed(e: IOException) {
        Log.e(TAG, "音を符号化できない", e)
        encoderRetryAtNs = SystemClock.elapsedRealtimeNanos() + 1_000_000_000
        listener.onAudioProblem(EngineFailure.ENCODER, active = true)
    }

    private fun closeEncoder() {
        encoder?.close()
        encoder = null
    }

    override fun close() {
        running = false
        thread.join(2_000)
    }

    private companion object {
        const val TAG = "AudioEngine"
        const val RETRY_MS = 200L
    }
}
