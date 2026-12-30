package app.livecaster.remote

import app.livecaster.core.LiveCasterJson
import app.livecaster.core.scene.EffectSettings
import app.livecaster.store.JsonFile
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest

/** 不具合のときに、離れたところから切れる機能。切ると画面からも消える。 */
enum class Feature { WIDGET, BEAUTY, BGM, RECORDING, DUAL_CAMERA, CHAT, PERSONALIZE }

/** お知らせ1件（F-15）。[date] は `2027-01-15` の形。 */
@Serializable
data class Notice(
    val id: String,
    val date: String,
    val title: String,
    val body: String = "",
    val url: String? = null,
)

@Serializable
data class EffectPreset(val name: String, val effects: EffectSettings)

/** 貼り付けに使える画像。中身は [sha256] が合うものだけを使う。 */
@Serializable
data class Material(val id: String, val name: String, val url: String, val sha256: String)

/** 遠隔設定（F-16）。設定と素材だけで、プログラムは配らない。 */
@Serializable
data class RemoteConfig(
    val version: Int = VERSION,
    /** [Feature] の名前。この版が知らない名前は無視する。 */
    val disabled: Set<String> = emptySet(),
    val notices: List<Notice> = emptyList(),
    val presets: List<EffectPreset> = BUILT_IN_PRESETS,
    val materials: List<Material> = emptyList(),
    /** これより古い版に、更新を案内する。 */
    val recommendedVersionCode: Int = 0,
) {
    fun isOn(feature: Feature): Boolean = feature.name !in disabled

    companion object {
        const val VERSION = 1

        val BUILT_IN_PRESETS = listOf(
            EffectPreset("ナチュラル", EffectSettings(smoothing = 0.3f, brightness = 0.05f, preset = "ナチュラル")),
            EffectPreset("明るめ", EffectSettings(smoothing = 0.35f, brightness = 0.18f, saturation = 0.05f, preset = "明るめ")),
            EffectPreset("あたたかい", EffectSettings(smoothing = 0.2f, brightness = 0.05f, warmth = 0.25f, preset = "あたたかい")),
            EffectPreset("すっきり", EffectSettings(contrast = 0.12f, saturation = -0.05f, warmth = -0.15f, preset = "すっきり")),
            EffectPreset("風景", EffectSettings(contrast = 0.15f, saturation = 0.25f, preset = "風景")),
        )
    }
}

/** 取りに行った結果。 */
sealed interface Fetched {
    data class Fresh(val body: ByteArray, val etag: String?) : Fetched {
        override fun equals(other: Any?): Boolean =
            other is Fresh && body.contentEquals(other.body) && etag == other.etag

        override fun hashCode(): Int = body.contentHashCode()
    }

    data object NotModified : Fetched
}

fun interface Downloader {
    /** 失敗は [IOException]。[maxBytes] を超えたら読むのをやめて失敗にする。 */
    suspend fun get(url: String, etag: String?, maxBytes: Int): Fetched
}

object HttpsDownloader : Downloader {
    override suspend fun get(url: String, etag: String?, maxBytes: Int): Fetched = withContext(Dispatchers.IO) {
        if (!url.startsWith("https://")) throw IOException("https だけ")
        val connection = URL(url).openConnection() as HttpURLConnection
        try {
            connection.connectTimeout = 10_000
            connection.readTimeout = 15_000
            etag?.let { connection.setRequestProperty("If-None-Match", it) }
            when (val code = connection.responseCode) {
                HttpURLConnection.HTTP_OK ->
                    Fetched.Fresh(connection.inputStream.use { it.readAtMost(maxBytes) }, connection.getHeaderField("ETag"))
                HttpURLConnection.HTTP_NOT_MODIFIED -> Fetched.NotModified
                else -> throw IOException("HTTP $code")
            }
        } finally {
            connection.disconnect()
        }
    }

    private fun InputStream.readAtMost(limit: Int): ByteArray {
        val out = java.io.ByteArrayOutputStream()
        val buffer = ByteArray(16 * 1024)
        while (true) {
            val count = read(buffer)
            if (count < 0) return out.toByteArray()
            if (out.size() + count > limit) throw IOException("大きすぎる")
            out.write(buffer, 0, count)
        }
    }
}

@Serializable
private data class SavedConfig(val etag: String? = null, val config: RemoteConfig)

/**
 * 遠隔設定の持ち主。取れなければ前に取れたもの、それも無ければ内蔵の既定値で動く。
 * [url] が空の版は通信しない。
 */
class RemoteConfigRepository(
    private val url: String,
    directory: File,
    private val downloader: Downloader = HttpsDownloader,
    private val io: CoroutineDispatcher = Dispatchers.IO,
) {
    private val file = JsonFile(File(directory, "remote-config.json"), SavedConfig.serializer(), io)
    private val materialDirectory = File(directory, "materials")
    private val mutex = Mutex()
    private var etag: String? = null
    private val current = MutableStateFlow(RemoteConfig())

    val config: StateFlow<RemoteConfig> = current.asStateFlow()

    suspend fun loadSaved() = mutex.withLock {
        if (url.isEmpty()) return@withLock
        file.read()?.let {
            etag = it.etag
            current.value = it.config
        }
    }

    /** 取りに行く。失敗しても今の設定のまま続ける。 */
    suspend fun refresh() = mutex.withLock {
        if (url.isEmpty()) return@withLock
        try {
            when (val fetched = downloader.get(url, etag, MAX_CONFIG_BYTES)) {
                Fetched.NotModified -> Unit
                is Fetched.Fresh -> {
                    val config = LiveCasterJson.decodeFromString(RemoteConfig.serializer(), fetched.body.decodeToString())
                    // 形を変えた新しい版は、この版のアプリでは正しく読めない。
                    if (config.version == RemoteConfig.VERSION) {
                        etag = fetched.etag
                        current.value = config
                        file.write(SavedConfig(fetched.etag, config))
                    }
                }
            }
        } catch (_: IOException) {
            // 圏外など。前の設定で続ける。
        } catch (_: IllegalArgumentException) {
            // 読めない中身。前の設定で続ける。
        }
    }

    /** 素材を取ってくる。既にあればそれを返す。取れない・中身が違うときは null。 */
    suspend fun material(material: Material): File? = mutex.withLock {
        withContext(io) {
            if (!SHA256.matches(material.sha256)) return@withContext null
            val target = File(materialDirectory, material.sha256)
            if (target.exists()) return@withContext target
            try {
                val body = (downloader.get(material.url, null, MAX_MATERIAL_BYTES) as? Fetched.Fresh)?.body
                    ?: return@withContext null
                val digest = MessageDigest.getInstance("SHA-256").digest(body).joinToString("") { "%02x".format(it) }
                if (digest != material.sha256) return@withContext null
                materialDirectory.mkdirs()
                val temporary = File(target.path + ".tmp")
                temporary.writeBytes(body)
                if (temporary.renameTo(target)) target else null
            } catch (e: CancellationException) {
                throw e
            } catch (_: IOException) {
                null
            }
        }
    }

    private companion object {
        const val MAX_CONFIG_BYTES = 256 * 1024
        const val MAX_MATERIAL_BYTES = 8 * 1024 * 1024
        val SHA256 = Regex("[0-9a-f]{64}")
    }
}
