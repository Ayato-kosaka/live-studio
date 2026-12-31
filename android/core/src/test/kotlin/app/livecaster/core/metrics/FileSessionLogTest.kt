package app.livecaster.core.metrics

import app.livecaster.core.LiveCasterJson
import app.livecaster.core.control.BeautyCap
import app.livecaster.core.control.PreviewMode
import app.livecaster.core.control.QualityState
import app.livecaster.core.control.Resolution
import app.livecaster.core.control.ThermalLevel
import app.livecaster.core.testdata.MetricsCase
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.io.OutputStream
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class FileSessionLogTest {
    @get:Rule
    val folder = TemporaryFolder()

    private val scope = CoroutineScope(Dispatchers.IO)
    private val header = SessionHeader(1, "s-1", 1_798_452_000_000, "test", "0", "1.0.0")
    private val quality =
        QualityState(ThermalLevel.NORMAL, Resolution.P1080, 30, 6_000, 15, BeautyCap.FULL, PreviewMode.FULL)

    private fun sample(second: Int, kbps: Int = 6_000) =
        MetricSample(second * 1_000L, quality, 30f, kbps, 50, 0, 0, connected = true)

    private fun directory() = SessionLogDirectory(folder.root)

    private suspend fun SessionLog.exported() = ByteArrayOutputStream().also { export(it) }.toString(Charsets.UTF_8)

    @Test
    fun 共有の見本どおりにまとめる() {
        val wrong = MetricsCase.all().flatMap {
            it.run { header, records -> SummaryAccumulator(header).apply { records.forEach(::add) }.summary() }
        }
        assertEquals(emptyList(), wrong, wrong.joinToString("\n"))
    }

    @Test
    fun 書いた行が読め_書き出しは1つのJSONになる() = runBlocking {
        val log = directory().create(header, scope)
        log.mark(SessionMark(0, MarkKind.STREAM_STARTED))
        repeat(100) { log.append(sample(it + 1)) }
        val summary = log.finish()
        assertEquals(100, summary.sampleCount)
        assertEquals(summary, directory().summary("s-1"))
        val json = LiveCasterJson.parseToJsonElement(log.exported()).jsonObject
        assertEquals(setOf("header", "summary", "records"), json.keys)
        assertEquals(101, json.getValue("records").jsonArray.size)
        val again = ByteArrayOutputStream().also { directory().export("s-1", it) }.toString(Charsets.UTF_8)
        assertEquals(log.exported(), again)
        assertTrue(log.isHealthy)
    }

    @Test
    fun 配信中でも_そこまでの分を書き出せる() = runBlocking {
        val log = directory().create(header, scope)
        repeat(50) { log.append(sample(it + 1)) }
        val json = LiveCasterJson.parseToJsonElement(log.exported()).jsonObject
        assertEquals(50, json.getValue("records").jsonArray.size)
        log.append(sample(51))
        assertEquals(51, log.finish().sampleCount)
    }

    @Test
    fun 閉じたあとの行は無視し_何度閉じてもよい() = runBlocking {
        val log = directory().create(header, scope)
        log.append(sample(1))
        val first = log.finish()
        log.append(sample(2))
        log.mark(SessionMark(3_000, MarkKind.ERROR))
        assertEquals(first, log.finish())
        assertTrue(log.isHealthy)
    }

    @Test
    fun 途中で切れた最後の行だけを捨てる() = runBlocking {
        val log = directory().create(header, scope)
        repeat(10) { log.append(sample(it + 1)) }
        log.finish()
        val file = File(folder.root, "s-1.jsonl")
        file.writeText(file.readText().dropLast(40))
        assertEquals(9, directory().summary("s-1").sampleCount)
        val out = ByteArrayOutputStream()
        directory().export("s-1", out)
        assertEquals(9, LiveCasterJson.parseToJsonElement(out.toString(Charsets.UTF_8)).jsonObject.getValue("records").jsonArray.size)
    }

    @Test
    fun 書けなくても投げず_まとめの数は最後まで正しい() = runBlocking {
        val blocked = folder.newFile("not-a-directory")
        val log = SessionLogDirectory(blocked).create(header, scope)
        repeat(20) { log.append(sample(it + 1)) }
        assertEquals(20, log.finish().sampleCount)
        assertFalse(log.isHealthy)
        val json = LiveCasterJson.parseToJsonElement(log.exported()).jsonObject
        assertEquals(0, json.getValue("records").jsonArray.size)
    }

    @Test
    fun 同じ番号の前の記録を_上書きしない() = runBlocking {
        directory().create(header, scope).apply { append(sample(1)) }.finish()
        val second = directory().create(header, scope).apply { append(sample(1)) }
        second.finish()
        assertFalse(second.isHealthy)
        assertEquals(1, directory().summary("s-1").sampleCount)
    }

    @Test
    fun 数でない値と_URLを残さない() = runBlocking {
        val log = directory().create(header, scope)
        log.append(sample(1).copy(headroom = Float.NaN, encodedFps = Float.NaN, cpuPercent = Float.POSITIVE_INFINITY))
        log.mark(SessionMark(1_000, MarkKind.ERROR, "失敗 https://x.invalid/?key=do-not-leak " + "長".repeat(500)))
        log.finish()
        val text = File(folder.root, "s-1.jsonl").readText()
        assertTrue(log.isHealthy)
        assertFalse("do-not-leak" in text || "headroom" in text || "NaN" in text)
        assertTrue(text.length < 1_500)
    }

    @Test
    fun 書き出し先が壊れていたら_呼んだ側に知らせる() {
        runBlocking {
            val log = directory().create(header, scope)
            log.append(sample(1))
            log.finish()
            assertFailsWith<IOException> {
                log.export(object : OutputStream() {
                    override fun write(b: Int): Unit = throw IOException("満杯")
                })
            }
        }
    }

    @Test
    fun 記録は新しい順に並び_古いものから片づく() = runBlocking {
        for (n in 1..5) {
            directory().create(header.copy(sessionId = "s-$n", startedAtEpochMs = n.toLong()), scope).finish()
        }
        folder.newFile("broken.jsonl").writeText("x")
        assertEquals(listOf("s-5", "s-4", "s-3", "s-2", "s-1"), directory().list().map { it.sessionId })
        directory().prune(maxSessions = 3)
        assertEquals(listOf("s-5", "s-4", "s-3"), directory().list().map { it.sessionId })
        directory().prune(maxBytes = 1)
        assertEquals(listOf("s-5"), directory().list().map { it.sessionId })
        directory().delete("s-5")
        assertEquals(emptyList(), directory().list())
    }

    @Test
    fun 古い回からYouTubeの数だけを消し_熱と回線の計測は残す() = runBlocking {
        for ((id, startedAt) in listOf("old" to 1L, "new" to 100L)) {
            directory().create(header.copy(sessionId = id, startedAtEpochMs = startedAt), scope).run {
                append(sample(1).copy(viewers = 120, chatReceived = 7, batteryC = 38f))
                mark(SessionMark(1_500, MarkKind.FEATURE_ON, "WIDGET"))
                finish()
            }
        }
        directory().forgetYouTube(startedBeforeEpochMs = 100)
        val old = directory().summary("old")
        assertEquals(listOf(null, 0L, 38f, 1L), listOf(old.peakViewers, old.chatReceived, old.maxBatteryC, old.sampleCount))
        val text = ByteArrayOutputStream().also { directory().export("old", it) }.toString(Charsets.UTF_8)
        assertFalse("viewers" in text, text)
        assertTrue("WIDGET" in text)
        assertEquals(120L, directory().summary("new").peakViewers)

        // 2回目は、消し終えた回を書き直さない。
        val file = folder.root.resolve("old.jsonl")
        file.setLastModified(1_000)
        directory().forgetYouTube(Long.MAX_VALUE)
        assertEquals(1_000, file.lastModified())
        assertEquals(null, directory().summary("new").peakViewers)
        assertEquals(listOf("new.jsonl", "old.jsonl"), folder.root.list().orEmpty().sorted())
    }

    private suspend fun left(id: String, startedAt: Long) {
        directory().create(header.copy(sessionId = id, startedAtEpochMs = startedAt), scope).run {
            for (n in 1..200) append(sample(n).copy(viewers = 120, chatReceived = 7))
            finish()
        }
    }

    @Test
    fun 時計が進んでいた回と_書き直す途中で落ちた残りと_頭の壊れた回も消す() = runBlocking {
        left("ahead", 9_000)
        left("now", 500)
        val rest = folder.newFile("now.jsonl.tmp").apply { writeText("viewers") }
        val broken = folder.newFile("broken.jsonl").apply { writeText("viewers") }
        directory().forgetYouTube(startedBeforeEpochMs = 100, startedAfterEpochMs = 1_000)
        assertEquals(null, directory().summary("ahead").peakViewers)
        assertEquals(120L, directory().summary("now").peakViewers)
        assertFalse(rest.exists())
        assertTrue(broken.exists(), "期限の前かもしれない")
        broken.setLastModified(10)
        directory().forgetYouTube(startedBeforeEpochMs = 100)
        assertFalse(broken.exists())
    }

    @Test
    fun 回を選んで消せる() = runBlocking {
        left("a", 1)
        left("b", 2)
        directory().forgetYouTube("a")
        directory().forgetYouTube("missing")
        assertEquals(listOf(null, 120L), listOf("a", "b").map { directory().summary(it).peakViewers })
    }

    /** 期限の片づけとログアウトは重なる。片方が書き直しているものを、もう片方が消してはいけない。 */
    @Test
    fun 同時に消しても_計測の記録は失われない() = runBlocking {
        val shared = directory()
        repeat(20) { round ->
            for (n in 1..5) left("s-$round-$n", n.toLong())
            coroutineScope { repeat(4) { launch(Dispatchers.IO) { shared.forgetYouTube(Long.MAX_VALUE) } } }
            for (n in 1..5) assertEquals(200L, shared.summary("s-$round-$n").sampleCount)
        }
    }

    @Test
    fun 置き場の外を指す番号は断る() {
        for (id in listOf("../x", "a/b", "", ".")) {
            assertFailsWith<IllegalArgumentException>(id) { directory().create(header.copy(sessionId = id), scope) }
        }
    }

    /** 24時間・毎秒1行。 */
    @Test
    fun 丸1日ぶんの記録でも_全部残りまとめられる() = runBlocking {
        val seconds = 86_400
        // 実際は1秒に1行。ここでは一気に入れるので、列だけ長くする。
        val log = FileSessionLog(File(folder.root, "s-1.jsonl"), header, scope, capacity = seconds + 1)
        for (n in 1..seconds) log.append(sample(n, kbps = 5_000 + n % 1_000))
        val summary = log.finish()
        assertTrue(log.isHealthy)
        assertEquals(86_400_000, summary.durationMs)
        assertEquals(86_400, summary.sampleCount)
        assertEquals(summary, directory().summary("s-1"))
    }

    @Test
    fun 列があふれたら_待たずに行をあきらめ_まとめは数え続ける() = runBlocking {
        val gate = CountDownLatch(1)
        val stuck = Executors.newSingleThreadExecutor()
        stuck.execute { gate.await() }
        val log = FileSessionLog(
            File(folder.root, "s-1.jsonl"), header, scope, stuck.asCoroutineDispatcher(), capacity = 10,
        )
        repeat(50) { log.append(sample(it + 1)) }
        assertFalse(log.isHealthy)
        gate.countDown()
        assertEquals(50, log.finish().sampleCount)
        assertEquals(9, directory().summary("s-1").sampleCount)
        stuck.shutdown()
    }
}
