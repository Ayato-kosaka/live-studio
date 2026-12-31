package app.livecaster.stand

import app.livecaster.core.chat.ChatAmount
import app.livecaster.core.chat.ChatAuthor
import app.livecaster.core.chat.ChatEvent
import app.livecaster.core.encoded.EncodedFrame.Kind
import app.livecaster.core.youtube.IngestStatus
import app.livecaster.fakeyt.Exchange
import app.livecaster.fakeyt.FakeOptions
import app.livecaster.fakeyt.LocalFakeYouTube
import app.livecaster.fakeyt.MiniHttpServer
import app.livecaster.stream.e2e.Ffmpeg
import app.livecaster.stream.e2e.Probe
import java.io.File
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.add
import kotlinx.serialization.json.addJsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonArray

/** [host] は、アプリから見たこの機械の名前。エミュレーターからは `10.0.2.2`。ポートの 0 は、空いているところ。 */
data class StandOptions(
    val directory: File,
    val host: String = "127.0.0.1",
    val controlPort: Int = 0,
    val youtubePort: Int = 0,
    val rtmpPort: Int = 0,
)

/**
 * 端末の外に置く、E2E の相手一式。擬似 YouTube と、本物の RTMP 受信サーバー（ffmpeg）を1つにつなぐ:
 * 映像が届けば配信枠が始まり、切れれば「映像なし」になる。試験からは HTTP で動かす（JVM の試験も、エミュレーターの試験も同じ口）。
 *
 * | 口 | すること |
 * |---|---|
 * | `GET /state` | つなぐ先・認可・配信枠の状態 |
 * | `POST /comment?author=&text=` | いちばん新しい配信枠にコメントを1件 |
 * | `POST /support?author=&text=&yen=` | 同じく投げ銭を1件（額は、書かなければ500円） |
 * | `POST /down`・`POST /up` | 映像の回線を切る・戻す |
 * | `GET /report` | 受けた映像を ffprobe と ffmpeg で調べた結果。終えてから呼ぶ |
 */
class LiveStand(private val options: StandOptions) : AutoCloseable {
    private val rtmp = RtmpStand(options.directory, options.rtmpPort, object : IngestListener {
        override fun onPublish(key: String): Boolean {
            youtube.setIngest(youtube.streamIdOf(key) ?: return false, IngestStatus.ACTIVE)
            return true
        }

        override fun onClosed(key: String) {
            youtube.streamIdOf(key)?.let { youtube.setIngest(it, IngestStatus.INACTIVE) }
        }
    })
    val youtube: LocalFakeYouTube = LocalFakeYouTube(FakeOptions(port = options.youtubePort, ingestUrl = "rtmp://${options.host}:${rtmp.port}/live2"))
    private val control = MiniHttpServer(::handle)
    private val serial = AtomicInteger()

    val controlUrl: String get() = "http://${options.host}:${control.port}"

    fun start() {
        youtube.start()
        control.start(options.controlPort)
    }

    private fun handle(exchange: Exchange) {
        val answer = try {
            answer(exchange)
        } catch (@Suppress("TooGenericExceptionCaught") e: Throwable) {
            // 黙って切ると、試験からは理由が分からない。
            exchange.respond(500, e.stackTraceToString())
            return
        }
        exchange.respond(if (answer == null) 404 else 200, answer?.toString().orEmpty())
    }

    private fun answer(exchange: Exchange): JsonObject? = when ("${exchange.method} ${exchange.path}") {
        "GET /state" -> state()
        "POST /comment" -> post(exchange) { id, author, text -> ChatEvent.Text(id, System.currentTimeMillis(), author, text) }
        "POST /support" -> post(exchange) { id, author, text ->
            val yen = exchange.query["yen"]?.toLong() ?: 500
            ChatEvent.SuperChat(id, System.currentTimeMillis(), author, ChatAmount(yen * 1_000_000, "JPY", "￥%,d".format(yen)), text = text, tier = 2)
        }
        "POST /down" -> OK.also { rtmp.down() }
        "POST /up" -> OK.also { rtmp.up() }
        "GET /report" -> report()
        else -> null
    }

    private fun state() = buildJsonObject {
        put("youtube", "http://${options.host}:${youtube.baseUrl.substringAfterLast(':')}")
        put("accessToken", youtube.validAccessToken)
        put("receiving", rtmp.isReceiving)
        putJsonArray("broadcasts") {
            youtube.lifeCycles().forEach { (id, status) ->
                addJsonObject {
                    put("id", id)
                    put("status", status)
                }
            }
        }
    }

    private fun post(exchange: Exchange, event: (String, ChatAuthor, String) -> ChatEvent): JsonObject? {
        val broadcast = youtube.lifeCycles().keys.lastOrNull() ?: return null
        val author = exchange.query["author"] ?: return null
        val id = "stand-${serial.incrementAndGet()}"
        youtube.post(youtube.chatOf(broadcast), listOf(event(id, ChatAuthor("UC-$author", author), exchange.query["text"].orEmpty())))
        return JsonObject(mapOf("id" to JsonPrimitive(id)))
    }

    private fun report() = buildJsonObject {
        put("unitsUsed", youtube.unitsUsed)
        putJsonArray("parts") {
            rtmp.finishedParts().forEach { file ->
                val probe = Ffmpeg.probe(file)
                addJsonObject {
                    put("file", file.name)
                    putJsonArray("streams") { probe.streams.forEach { add(it) } }
                    put("videoFrames", probe.of(Kind.VIDEO).size)
                    put("keyFrames", probe.of(Kind.VIDEO).count { it.isKey })
                    put("audioFrames", probe.of(Kind.AUDIO).size)
                    put("startsWithKeyFrame", probe.of(Kind.VIDEO).firstOrNull()?.isKey == true)
                    put("timesMoveForward", Kind.entries.all { kind -> probe.moves(kind) })
                    put("firstMs", probe.packets.minOfOrNull { it.dtsMs } ?: 0)
                    put("lastMs", probe.packets.maxOfOrNull { it.dtsMs } ?: 0)
                    put("decodeErrors", Ffmpeg.decodeErrors(file))
                }
            }
        }
    }

    private fun Probe.moves(kind: Kind) = of(kind).zipWithNext().all { (a, b) -> b.dtsMs > a.dtsMs }

    override fun close() {
        control.close()
        rtmp.close()
        youtube.close()
    }

    private companion object {
        val OK = JsonObject(emptyMap())
    }
}
