package app.livecaster.stand

import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder
import java.util.concurrent.Callable
import java.util.concurrent.ExecutionException
import java.util.concurrent.Executors
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive

/** 端末の外の E2E の相手（`tools/stand`）を動かす口。JVM からも、端末の中からも使う。 */
class StandClient(private val url: String) {
    /** 端末では、主スレッドからの通信を OS が断る。 */
    private val thread = Executors.newSingleThreadExecutor { Thread(it, "stand-client").apply { isDaemon = true } }

    class State(json: JsonObject) {
        val youtube: String = json.getValue("youtube").jsonPrimitive.content
        val accessToken: String = json.getValue("accessToken").jsonPrimitive.content
        val receiving: Boolean = json.getValue("receiving").jsonPrimitive.boolean

        /** 配信枠の状態。作った順。 */
        val broadcasts: List<String> = json.getValue("broadcasts").jsonArray.map { it.jsonObject.getValue("status").jsonPrimitive.content }
    }

    fun state() = State(call("GET", "/state"))

    fun comment(author: String, text: String) = call("POST", "/comment?author=${encoded(author)}&text=${encoded(text)}")

    fun support(author: String, text: String) = call("POST", "/support?author=${encoded(author)}&text=${encoded(text)}")

    /** 映像の回線を切って、つなげなくする。 */
    fun down() = call("POST", "/down")

    fun up() = call("POST", "/up")

    fun report(): JsonObject = call("GET", "/report")

    private fun encoded(text: String) = URLEncoder.encode(text, "UTF-8")

    private fun call(method: String, path: String): JsonObject = try {
        thread.submit(
            Callable {
                val connection = URL(url + path).openConnection() as HttpURLConnection
                try {
                    connection.requestMethod = method
                    connection.connectTimeout = 10_000
                    // 映像を調べるのに時間がかかる。
                    connection.readTimeout = 120_000
                    if (connection.responseCode != 200) {
                        val reason = connection.errorStream?.use { it.readBytes() }?.decodeToString().orEmpty()
                        throw IOException("$method $path: ${connection.responseCode} $reason")
                    }
                    Json.parseToJsonElement(connection.inputStream.use { it.readBytes() }.decodeToString()).jsonObject
                } finally {
                    connection.disconnect()
                }
            },
        ).get()
    } catch (e: ExecutionException) {
        throw AssertionError("E2E の相手（$url）から返事が無い", e.cause)
    }
}
