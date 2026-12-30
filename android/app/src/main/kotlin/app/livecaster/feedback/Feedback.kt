package app.livecaster.feedback

import android.content.Context
import android.content.Intent
import android.os.Build
import app.livecaster.BuildConfig
import app.livecaster.core.LiveCasterJson
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL

@Serializable
enum class FeedbackKind { REQUEST, PROBLEM, OTHER }

/** 送る中身の全部。画面に出したもの以外は付けない（ウィジェットの URL・配信キー・コメントを入れない）。 */
@Serializable
data class Feedback(
    val kind: FeedbackKind,
    val text: String,
    val appVersion: String = BuildConfig.VERSION_NAME,
    /** 付けないと選んだら null。 */
    val device: String? = null,
) {
    fun asText(): String = buildString {
        appendLine(
            when (kind) {
                FeedbackKind.REQUEST -> "【要望】"
                FeedbackKind.PROBLEM -> "【不具合】"
                FeedbackKind.OTHER -> "【そのほか】"
            },
        )
        appendLine(text)
        appendLine()
        append("版 $appVersion")
        device?.let { append(" / $it") }
    }

    companion object {
        const val MAX_LENGTH = 2_000

        fun deviceDescription(): String = "${Build.MANUFACTURER} ${Build.MODEL} / Android ${Build.VERSION.RELEASE}"
    }
}

/** 要望の送り先（F-15）。[url] が空の版では、共有シートで利用者の選んだアプリに渡す。 */
class FeedbackSender(private val url: String) {
    val sendsDirectly: Boolean get() = url.isNotEmpty()

    /** 送れたら true。 */
    suspend fun send(feedback: Feedback): Boolean = withContext(Dispatchers.IO) {
        if (!url.startsWith("https://")) return@withContext false
        try {
            val connection = URL(url).openConnection() as HttpURLConnection
            try {
                connection.requestMethod = "POST"
                connection.connectTimeout = 10_000
                connection.readTimeout = 15_000
                connection.doOutput = true
                connection.setRequestProperty("Content-Type", "application/json; charset=utf-8")
                connection.outputStream.use {
                    it.write(LiveCasterJson.encodeToString(Feedback.serializer(), feedback).encodeToByteArray())
                }
                connection.responseCode in 200..299
            } finally {
                connection.disconnect()
            }
        } catch (_: IOException) {
            false
        }
    }

    fun share(context: Context, feedback: Feedback) {
        val send = Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, feedback.asText())
        context.startActivity(Intent.createChooser(send, "送り先を選ぶ"))
    }
}
