package app.livecaster.store

import androidx.datastore.core.CorruptionException
import androidx.datastore.core.DataStore
import androidx.datastore.core.Serializer
import app.livecaster.core.LiveCasterJson
import app.livecaster.core.control.QualityTarget
import app.livecaster.core.control.Resolution
import app.livecaster.core.scene.EffectSettings
import app.livecaster.core.scene.FeedSource
import app.livecaster.core.scene.Orientation
import app.livecaster.core.youtube.BroadcastSetup
import app.livecaster.core.youtube.Privacy
import app.livecaster.media.AudioControls
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import kotlinx.serialization.Serializable
import kotlinx.serialization.SerializationException
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonObject

/** 端末内の曲。[title] は選んだときのファイル名。 */
@Serializable
data class BgmTrack(val uri: String, val title: String)

/** 流す曲の並び。空なら流さない。 */
@Serializable
data class BgmChoice(
    val tracks: List<BgmTrack> = emptyList(),
    val volume: Float = 0.3f,
    val loop: Boolean = true,
    val duckWhileSpeaking: Boolean = true,
)

/** 音量は 1 で元のまま（F-29）。 */
@Serializable
data class SoundSettings(
    val mic: Float = 1f,
    val alert: Float = 1f,
    val playlist: Float = 1f,
    val feeds: Map<FeedSource, Float> = emptyMap(),
    /** 選んだマイク。抜けているあいだは、端末のマイクで続く。null なら端末のマイク。 */
    val microphone: String? = null,
    val noiseReduction: Boolean = false,
) {
    fun applyTo(controls: AudioControls): AudioControls = controls.copy(
        micGain = mic.coerceIn(0f, MAX_VOLUME),
        alertVolume = alert.coerceIn(0f, MAX_VOLUME),
        playlistVolume = playlist.coerceIn(0f, MAX_VOLUME),
        feedVolume = feeds.mapValues { it.value.coerceIn(0f, MAX_VOLUME) },
        microphone = microphone,
        noiseReduction = noiseReduction,
    )

    fun feed(source: FeedSource): Float = feeds[source] ?: 1f

    fun withFeed(source: FeedSource, volume: Float): SoundSettings = copy(feeds = feeds + (source to volume))

    companion object {
        const val MAX_VOLUME = 2f
    }
}

/** 利用者が選んだこと。秘密はここに入れない（[StreamKeyStore]・[SecretStore]）。 */
@Serializable
data class AppSettings(
    /** 同意した、プライバシーポリシーと利用規約の版。0 なら、まだ。 */
    val consentVersion: Int = 0,
    /** 選ぶまでは null。 */
    val destination: Destination? = null,
    val title: String = "",
    val privacy: Privacy = Privacy.UNLISTED,
    /** 子ども向けかどうか。YouTube が必ず答えさせるので、選ぶまでは null。 */
    val madeForKids: Boolean? = null,
    /** 説明・分類・遅延など。変えるまで、次の配信にも使う（F-31）。 */
    val setup: BroadcastSetup = BroadcastSetup(),
    /** サムネイル。[ThumbnailStore] の中の名前。 */
    val thumbnail: String? = null,
    val orientation: Orientation = Orientation.PORTRAIT,
    val quality: QualityTarget = QualityTarget(),
    /** 使える端末でだけ効く。始められなければ H.264 で始める（F-27）。 */
    val hevc: Boolean = false,
    val keyFrameIntervalSec: Int = 2,
    /** 配信に出るのを遅らせる長さ（F-30）。0 なら遅らせない。 */
    val delaySec: Int = 0,
    val effects: EffectSettings = EffectSettings(),
    val stabilization: Boolean = true,
    /** 通話中は、話し声が配信に入らないようにマイクを切る。 */
    val muteDuringCalls: Boolean = true,
    val bgm: BgmChoice = BgmChoice(),
    val sound: SoundSettings = SoundSettings(),
    /** カメラを隠しているあいだに出す画像（F-28）。null なら決まった文字。 */
    val standbyImageId: String? = null,
    /** 映りを画面いっぱいに広げて見る。端が切れて見えるだけで、配信には全部出る。 */
    val fillPreview: Boolean = false,
    val autoRecord: Boolean = false,
    val recordSplitMinutes: Int = 15,
    val showComments: Boolean = true,
    val commentScale: Float = 1f,
    /** 操作が無いまま、この分数が過ぎたら省電力表示にする。0 なら自動では切り替えない。 */
    val dimAfterMinutes: Int = 0,
    val readNotices: Set<String> = emptySet(),
    val externalCamera: Boolean = false,
    /** 前の版が、外部カメラの合言葉を置いていた所。いまは [SecretStore] に置き、開いたときに移して空にする。 */
    val externalCameraKey: String = "",
    /** 画面の配信に、端末の音も入れる。 */
    val screenAudio: Boolean = true,
    /** 画面を配信しているあいだ、操作ボタンの下に新しいコメントも浮かべる。配信にも映るので、選んだときだけ。 */
    val floatingComments: Boolean = false,
) {
    companion object {
        /** YouTube のおすすめの範囲に合わせた、解像度・コマ数ごとの既定。 */
        fun defaultBitrateKbps(resolution: Resolution, fps: Int): Int = when (resolution) {
            Resolution.P1440 -> if (fps > 30) 18_000 else 12_000
            Resolution.P1080 -> if (fps > 30) 9_000 else 6_000
            Resolution.P720 -> if (fps > 30) 6_000 else 4_000
            Resolution.P480 -> 2_000
        }

        /** 画面で選べる解像度。端末ができないものは、画面の側で外す。 */
        val RESOLUTIONS = listOf(Resolution.P1440, Resolution.P1080, Resolution.P720, Resolution.P480)
        val BITRATES_KBPS = listOf(2_000, 3_000, 4_000, 6_000, 9_000, 12_000, 18_000, 24_000)
        val KEY_FRAME_INTERVALS_SEC = listOf(1, 2, 3)
        val DELAYS_SEC = listOf(0, 30, 60)
        val SPLIT_MINUTES = listOf(5, 15, 30, 60)
        val DIM_MINUTES = listOf(0, 1, 3, 10)
        val COMMENT_SCALES = listOf(0.85f, 1f, 1.25f, 1.5f)
    }
}

/** 設定を変えて残す。端末の空きが無いなどで書けなければ、変えずに false（録画で空きが無くなっても、配信を落とさない）。 */
suspend fun DataStore<AppSettings>.save(transform: (AppSettings) -> AppSettings): Boolean = try {
    updateData(transform)
    true
} catch (_: IOException) {
    false
}

object AppSettingsSerializer : Serializer<AppSettings> {
    override val defaultValue: AppSettings = AppSettings()

    override suspend fun readFrom(input: InputStream): AppSettings = try {
        val saved = LiveCasterJson.parseToJsonElement(input.readBytes().decodeToString()).jsonObject
        LiveCasterJson.decodeFromJsonElement(AppSettings.serializer(), saved.withTracks())
    } catch (e: SerializationException) {
        throw CorruptionException("設定が読めない", e)
    } catch (e: IllegalArgumentException) {
        // 値の範囲の検査（QualityTarget など）で落ちたとき。
        throw CorruptionException("設定の値が正しくない", e)
    }

    override suspend fun writeTo(t: AppSettings, output: OutputStream) {
        output.write(LiveCasterJson.encodeToString(AppSettings.serializer(), t).encodeToByteArray())
    }

    /** 0.1.0 は、曲を1つだけ、並びにせずに置いていた。 */
    private fun JsonObject.withTracks(): JsonObject {
        val bgm = this["bgm"] as? JsonObject ?: return this
        if ("tracks" in bgm || "uri" !in bgm) return this
        val track = JsonObject(bgm.filterKeys { it == "uri" || it == "title" })
        return JsonObject(this + ("bgm" to JsonObject(bgm + ("tracks" to JsonArray(listOf(track))))))
    }
}
