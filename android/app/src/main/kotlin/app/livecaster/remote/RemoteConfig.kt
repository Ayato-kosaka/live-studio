package app.livecaster.remote

import app.livecaster.BuildConfig
import app.livecaster.core.LiveCasterJson
import app.livecaster.core.remote.Feature
import app.livecaster.core.remote.RemoteConfigReader
import app.livecaster.core.remote.RemoteContext
import app.livecaster.core.remote.RemoteDecision
import app.livecaster.core.scene.EffectSettings
import app.livecaster.media.EffectPresets
import app.livecaster.store.JsonFile
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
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
import kotlinx.serialization.Transient
import kotlinx.serialization.json.JsonObject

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

/**
 * 遠隔設定（F-16）。設定と素材だけで、プログラムは配らない。
 *
 * 1つの JSON に、機能を止める・数を変える項目（[decision]。読み方は両 OS で同じ `core.remote`）と、画面に出すものが並ぶ。
 */
@Serializable
data class RemoteConfig(
    @Transient
    val decision: RemoteDecision = RemoteDecision(),
    val notices: List<Notice> = emptyList(),
    val presets: List<EffectPreset> = BUILT_IN_PRESETS,
    val materials: List<Material> = emptyList(),
    /** これより古い版に、更新を案内する。 */
    val recommendedVersionCode: Int = 0,
) {
    fun isOn(feature: Feature): Boolean = decision.allows(feature)

    val hasUpdate: Boolean get() = recommendedVersionCode > BuildConfig.VERSION_CODE

    companion object {
        /** 設定として読めなければ null（前の設定で続ける）。画面に出すものの書き間違いで、機能を止める指示まで失わない。 */
        fun parse(json: String, context: RemoteContext): RemoteConfig? {
            val decision = RemoteConfigReader.read(json, context)
            if ("version" in decision.ignored) return null
            val content = try {
                LiveCasterJson.decodeFromString(serializer(), json)
            } catch (_: IllegalArgumentException) {
                try {
                    if (LiveCasterJson.parseToJsonElement(json) !is JsonObject) return null
                } catch (_: IllegalArgumentException) {
                    return null
                }
                RemoteConfig()
            }
            // 同じ印のお知らせが2つあると、一覧の画面を開いただけでアプリが落ちる。
            return content.copy(notices = content.notices.distinctBy { it.id }, decision = decision)
        }

        val BUILT_IN_PRESETS = EffectPresets.all.map { EffectPreset(it.label, it.settings.copy(preset = it.label)) }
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

/** 届いたままの文字で残す。アプリを更新したあと、新しい版の条件で読み直すため。 */
@Serializable
private data class SavedConfig(val etag: String? = null, val json: String)

/**
 * 遠隔設定の持ち主。取れなければ前に取れたもの、それも無ければ内蔵の既定値で動く。
 * [url] が空の版は通信しない。
 */
class RemoteConfigRepository(
    private val url: String,
    directory: File,
    private val context: RemoteContext,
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
            val config = RemoteConfig.parse(it.json, context) ?: return@let
            etag = it.etag
            current.value = config
        }
    }

    /** 取りに行く。失敗しても今の設定のまま続ける。 */
    suspend fun refresh() = mutex.withLock {
        if (url.isEmpty()) return@withLock
        try {
            when (val fetched = downloader.get(url, etag, MAX_CONFIG_BYTES)) {
                Fetched.NotModified -> Unit
                is Fetched.Fresh -> {
                    val json = fetched.body.decodeToString()
                    val config = RemoteConfig.parse(json, context) ?: return@withLock
                    etag = fetched.etag
                    current.value = config
                    file.write(SavedConfig(fetched.etag, json))
                }
            }
        } catch (_: IOException) {
            // 圏外など。前の設定で続ける。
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
