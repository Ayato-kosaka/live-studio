package app.livecaster.data

import app.livecaster.core.chat.ChatAmount
import app.livecaster.core.chat.ChatAuthor
import app.livecaster.core.chat.ChatEvent
import app.livecaster.core.control.BeautyCap
import app.livecaster.core.control.PreviewMode
import app.livecaster.core.control.QualityState
import app.livecaster.core.control.QualityTarget
import app.livecaster.core.control.Resolution
import app.livecaster.core.control.ThermalLevel
import app.livecaster.core.metrics.MetricSample
import app.livecaster.core.metrics.SessionHeader
import app.livecaster.core.metrics.SessionInsights
import app.livecaster.core.metrics.SessionSummary
import app.livecaster.core.scene.Orientation
import app.livecaster.core.youtube.Broadcast
import app.livecaster.core.youtube.BroadcastStatus
import app.livecaster.core.youtube.Privacy
import app.livecaster.store.Destination
import app.livecaster.store.Recap
import app.livecaster.store.SecretKeySource
import java.io.File
import javax.crypto.KeyGenerator

internal const val T0 = 1_800_000_000_000L
internal const val DAY = 24 * 60 * 60_000L

internal class JvmKey : SecretKeySource {
    private var key = make()

    fun lose() {
        key = make()
    }

    override fun key() = key

    private fun make() = KeyGenerator.getInstance("AES").apply { init(256) }.generateKey()
}

internal fun header(id: String = "s1", at: Long = T0) = SessionHeader(sessionId = id, startedAtEpochMs = at, deviceModel = "SM-A566B", osVersion = "36", appVersion = "1")

internal fun broadcast(id: String = "broadcast01", title: String = "朝の散歩") = Broadcast(id, title, Privacy.PUBLIC, BroadcastStatus.LIVE, liveChatId = "chat")

internal fun start(id: String = "s1", at: Long = T0, broadcast: Broadcast? = broadcast(), title: String? = null) =
    SessionStart(header(id, at), if (broadcast == null) Destination.STREAM_KEY else Destination.ACCOUNT, Orientation.PORTRAIT, QualityTarget(), title, broadcast)

internal fun summary(id: String = "s1", at: Long = T0, durationMs: Long = 600_000) =
    SessionSummary(header(id, at), durationMs, 600, 5_800, 29.5f, 1, 4_000, 3, 7, 41.5f, 12, 0)

internal fun recap(id: String = "s1", at: Long = T0, leftOpen: String? = null) = Recap(summary(id, at), leftOpenBroadcastId = leftOpen)

internal fun author(n: Int) = ChatAuthor("channel-$n", "送った人$n")

internal fun superChat(n: Int, at: Long = T0 + n * 1_000, yen: Long = 500) =
    ChatEvent.SuperChat("sc-$n", at, author(n), ChatAmount(yen * 1_000_000, "JPY", "¥$yen"), 2, "ひとこと$n")

internal fun text(n: Int, at: Long = T0 + n * 1_000) = ChatEvent.Text("t-$n", at, author(n), "普通のコメント$n")

internal fun sample(second: Int, dropped: Long = 0) =
    MetricSample(second * 1_000L, QualityState(ThermalLevel.NORMAL, Resolution.P1080, 30, 6_000, 15, BeautyCap.FULL, PreviewMode.FULL), 30f, 6_000, 20, 0, dropped, true, batteryC = 38f, batteryPercent = 80)

/** [words] のどれかが、[directory] のどれかのファイルにそのまま残っていれば、その名前。 */
internal fun leftIn(directory: File, vararg words: String): List<String> = directory.walkTopDown().filter(File::isFile).flatMap { file ->
    val content = file.readBytes().toString(Charsets.ISO_8859_1)
    words.filter { it.encodeToByteArray().toString(Charsets.ISO_8859_1) in content }.map { "${file.name}: $it" }
}.toList()

internal fun SessionInsights?.yen() = this?.money?.singleOrNull { it.currency == "JPY" }?.let { it.micros / 1_000_000 to it.count }
