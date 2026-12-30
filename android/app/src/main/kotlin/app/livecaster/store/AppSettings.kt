package app.livecaster.store

import androidx.datastore.core.CorruptionException
import androidx.datastore.core.DataStore
import androidx.datastore.core.Serializer
import app.livecaster.core.LiveCasterJson
import app.livecaster.core.control.QualityTarget
import app.livecaster.core.control.Resolution
import app.livecaster.core.scene.EffectSettings
import app.livecaster.core.scene.Orientation
import app.livecaster.core.youtube.Privacy
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import kotlinx.serialization.Serializable
import kotlinx.serialization.SerializationException

@Serializable
enum class Destination { ACCOUNT, STREAM_KEY }

/** 端末内の曲。[title] は選んだときのファイル名。 */
@Serializable
data class BgmChoice(
    val uri: String,
    val title: String,
    val volume: Float = 0.3f,
    val loop: Boolean = true,
    val duckWhileSpeaking: Boolean = true,
)

/** 利用者が選んだこと。配信キーはここに入れない（[StreamKeyStore]）。 */
@Serializable
data class AppSettings(
    /** 選ぶまでは null。 */
    val destination: Destination? = null,
    val title: String = "",
    val privacy: Privacy = Privacy.UNLISTED,
    /** 子ども向けかどうか。YouTube が必ず答えさせるので、選ぶまでは null。 */
    val madeForKids: Boolean? = null,
    val orientation: Orientation = Orientation.PORTRAIT,
    val quality: QualityTarget = QualityTarget(),
    val effects: EffectSettings = EffectSettings(),
    val stabilization: Boolean = true,
    /** 通話中は、話し声が配信に入らないようにマイクを切る。 */
    val muteDuringCalls: Boolean = true,
    val bgm: BgmChoice? = null,
    val autoRecord: Boolean = false,
    val recordSplitMinutes: Int = 15,
    val showComments: Boolean = true,
    val commentScale: Float = 1f,
    /** 操作が無いまま、この分数が過ぎたら省電力表示にする。0 なら自動では切り替えない。 */
    val dimAfterMinutes: Int = 0,
    val readNotices: Set<String> = emptySet(),
    val externalCamera: Boolean = false,
    /** 外部カメラの機器に打ち込む合言葉。はじめて入れたときに作る。 */
    val externalCameraKey: String = "",
    val externalCameraVolume: Float = 1f,
    /** 画面の配信に、端末の音も入れる。 */
    val screenAudio: Boolean = true,
    val screenVolume: Float = 1f,
) {
    companion object {
        /** YouTube のおすすめの範囲に合わせた、解像度・コマ数ごとの既定。 */
        fun defaultBitrateKbps(resolution: Resolution, fps: Int): Int = when (resolution) {
            Resolution.P1440 -> if (fps > 30) 18_000 else 12_000
            Resolution.P1080 -> if (fps > 30) 9_000 else 6_000
            Resolution.P720 -> if (fps > 30) 6_000 else 4_000
            Resolution.P480 -> 2_000
        }

        /** 画面で選べる解像度。 */
        val RESOLUTIONS = listOf(Resolution.P1080, Resolution.P720, Resolution.P480)
        val BITRATES_KBPS = listOf(2_000, 3_000, 4_000, 6_000, 9_000, 12_000)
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
        LiveCasterJson.decodeFromString(AppSettings.serializer(), input.readBytes().decodeToString())
    } catch (e: SerializationException) {
        throw CorruptionException("設定が読めない", e)
    } catch (e: IllegalArgumentException) {
        // 値の範囲の検査（QualityTarget など）で落ちたとき。
        throw CorruptionException("設定の値が正しくない", e)
    }

    override suspend fun writeTo(t: AppSettings, output: OutputStream) {
        output.write(LiveCasterJson.encodeToString(AppSettings.serializer(), t).encodeToByteArray())
    }
}
