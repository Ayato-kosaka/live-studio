package app.livecaster.fakeyt.load

import app.livecaster.core.chat.ChatConnection
import app.livecaster.core.chat.ChatEvent
import app.livecaster.core.chat.ChatHubConfig
import app.livecaster.core.chat.ChatSource
import app.livecaster.core.chat.DefaultChatHub
import app.livecaster.core.chat.YouTubeChatSource
import app.livecaster.core.testdata.TestData
import app.livecaster.core.youtube.ApiCredential
import app.livecaster.core.youtube.DailyQuotaLedger
import app.livecaster.core.youtube.OkHttpTransport
import app.livecaster.core.youtube.Secret
import app.livecaster.fakeyt.ChatLoad
import app.livecaster.fakeyt.MemoryQuotaStore
import app.livecaster.fakeyt.SystemClock
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.Serializable
import java.io.File
import java.lang.management.ManagementFactory
import java.util.BitSet
import java.util.concurrent.TimeUnit

/** ある時点の、測る側のプロセスの姿。[liveHeapMb] は、ごみ集めをした直後に残っている量。 */
@Serializable
data class LoadSample(
    val atSec: Int,
    val eventsPerSecond: Int,
    val received: Long,
    val liveHeapMb: Double,
    val rssMb: Int,
    /** 直前の測定からの、1コアに対する割合。 */
    val cpuPercent: Double,
)

@Serializable
data class LoadPhase(val eventsPerSecond: Int, val seconds: Int, val events: Int, val p50Ms: Int, val p95Ms: Int, val p99Ms: Int, val maxMs: Int)

@Serializable
data class LoadResult(
    val name: String,
    val sent: Long,
    val delivered: Long,
    val missing: Long,
    val deliveredTwice: Long,
    val supportSent: Long,
    val supportDelivered: Long,
    /** 再び届いて、窓口が除いた件数。 */
    val duplicatesRemoved: Long,
    val p50Ms: Int,
    val p95Ms: Int,
    val p99Ms: Int,
    val maxMs: Int,
    val phases: List<LoadPhase>,
    val seconds: Int,
    val cpuSeconds: Double,
    val cpuMicrosPerEvent: Double,
    val allocatedKbPerEvent: Double,
    val gcCount: Long,
    val gcMs: Long,
    val displayUpdatesPerSecond: Double,
    val displayedMax: Int,
    val skippedTexts: Long,
    val slowSubscriberMissedTexts: Long,
    val slowSubscriberSupport: Long,
    val quotaUnits: Int,
    val samples: List<LoadSample>,
) {
    /** 仕様6章の合格の条件に合わないところ。空なら合格。 */
    fun failures(): List<String> = buildList {
        if (missing != 0L) add("取りこぼし $missing 件")
        if (deliveredTwice != 0L) add("重複 $deliveredTwice 件")
        if (supportDelivered != supportSent) add("投げ銭 $supportDelivered / $supportSent 件")
        if (slowSubscriberSupport != supportSent) add("遅い受け手の投げ銭 $slowSubscriberSupport / $supportSent 件")
        if (p95Ms > 1_000) add("遅れの95パーセンタイル $p95Ms ms")
        if (displayUpdatesPerSecond > 4.05) add("画面の更新 毎秒 $displayUpdatesPerSecond 回")
        heapGrowthMbPerMinute()?.let { if (it > 0.5) add("メモリが毎分 $it MB 増え続けた") }
    }

    /**
     * いちばん多い区間の後半の、残っているメモリの傾き（最小二乗）。前半は、重複の記憶（5万件）が埋まるまで増えるので見ない。
     * 5万件が埋まりきる前に終わる短い回では、増え続けているのと見分けられないので null。
     */
    fun heapGrowthMbPerMinute(): Double? {
        val peak = samples.maxOf { it.eventsPerSecond }
        if (phases.none { it.eventsPerSecond == peak && it.events >= 4 * DEDUPE_WINDOW }) return null
        val steady = samples.filter { it.eventsPerSecond == peak }.let { it.drop(it.size / 2) }
        if (steady.size < 3) return null
        val x = steady.map { it.atSec / 60.0 }
        val y = steady.map { it.liveHeapMb }
        return x.indices.sumOf { (x[it] - x.average()) * (y[it] - y.average()) } / x.sumOf { (it - x.average()) * (it - x.average()) }
    }
}

private val DEDUPE_WINDOW = ChatHubConfig().dedupeWindow

/** 1回の負荷試験。擬似 YouTube（別プロセス）→ HTTP → 窓口 → 受け手3つと画面。部品も設定も、アプリで使うものと同じ。 */
class LoadRun(
    private val shape: File,
    private val sampleEverySeconds: Int,
    /** 受け手のうち1つを、わざとこの間隔でしか読まない遅いものにする。 */
    private val slowReaderMs: Long = 60_000,
) {
    private val load = TestData.strictJson.decodeFromString(ChatLoad.serializer(), shape.readText())
    private val total = load.totalEvents.toInt()
    private val delays = IntArray(total)
    private val seen = BitSet(total)

    @Volatile private var delivered = 0L

    @Volatile private var twice = 0L

    fun run(): LoadResult {
        val server = ProcessBuilder(
            File(System.getProperty("java.home"), "bin/java").path, "-Xmx512m",
            "-Dlivecaster.testdata=${System.getProperty("livecaster.testdata")}",
            "-cp", System.getProperty("java.class.path"), LoadServer::class.java.name, shape.path,
        ).redirectError(ProcessBuilder.Redirect.DISCARD).start()
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
        try {
            val out = server.inputStream.bufferedReader()
            val (url, chat, key) = checkNotNull(out.readLine()) { "擬似 YouTube が起きない" }.split(' ')
            return runBlocking { measure(scope, server, url, chat, key) }
        } finally {
            scope.cancel()
            server.outputStream.close()
            if (!server.waitFor(5, TimeUnit.SECONDS)) server.destroyForcibly()
        }
    }

    private suspend fun measure(scope: CoroutineScope, server: Process, url: String, chat: String, key: String): LoadResult {
        val quota = DailyQuotaLedger(SystemClock, MemoryQuotaStore())
        val transport = OkHttpTransport()
        val credential = ApiCredential.Key(Secret(key))
        fun source(kind: ChatSource.Kind) = YouTubeChatSource(kind, transport, credential, SystemClock, url)
        val hub = DefaultChatHub(scope, SystemClock, quota, source(ChatSource.Kind.STREAM), source(ChatSource.Kind.POLL))

        scope.launch { hub.batches("recorder").collect { batch -> record(batch.events) } }
        var support = 0L
        scope.launch { hub.batches("alert").collect { batch -> support += batch.events.count { it is ChatEvent.Support } } }
        var slowMissed = 0L
        var slowSupport = 0L
        scope.launch {
            // 渡し待ちの上限（1万件）を超えて、普通のコメントだけが捨てられるはず。
            hub.batches("slow").collect { batch ->
                slowMissed += batch.missedTexts
                slowSupport += batch.events.count { it is ChatEvent.Support }
                delay(slowReaderMs)
            }
        }
        var updates = 0
        var displayedMax = 0
        scope.launch {
            hub.display.collect {
                updates++
                displayedMax = maxOf(displayedMax, it.events.size)
            }
        }
        hub.start(chat)
        while (hub.state.value.connection != ChatConnection.LIVE) delay(10)

        val startMs = System.currentTimeMillis() + 1_000
        server.outputStream.write("$startMs\n".toByteArray())
        server.outputStream.flush()
        delay(startMs - System.currentTimeMillis())

        val meter = ProcessMeter()
        val first = meter.read()
        val samples = ArrayList<LoadSample>()
        var last = first
        val rates = load.phases.flatMap { phase -> List(phase.seconds) { phase.eventsPerSecond } }
        for (sec in sampleEverySeconds..load.totalSeconds step sampleEverySeconds) {
            delay(startMs + sec * 1_000L - System.currentTimeMillis())
            val now = meter.read()
            samples += LoadSample(
                sec, rates[sec - 1], delivered, meter.liveHeapMb(), meter.rssMb(),
                round((now.cpuNs - last.cpuNs) * 100.0 / (now.atNs - last.atNs)),
            )
            last = now
        }
        val end = meter.read()
        val updatesInRun = updates
        val quotaUsed = quota.dailyLimit - quota.remaining()

        val giveUp = System.currentTimeMillis() + maxOf(DRAIN_MS, 2 * slowReaderMs)
        while ((delivered < total || slowSupport < load.totalSupport) && System.currentTimeMillis() < giveUp) delay(50)
        // 余分に届くものが無いかを見るために、もう1回開き直すまで待つ。
        delay((load.reopenEverySeconds + 1) * 1_000L)

        val state = hub.state.value
        return LoadResult(
            name = load.name,
            sent = total.toLong(),
            delivered = delivered,
            missing = total - seen.cardinality().toLong(),
            deliveredTwice = twice,
            supportSent = load.totalSupport,
            supportDelivered = support,
            duplicatesRemoved = state.duplicates,
            p50Ms = percentile(delays, 50), p95Ms = percentile(delays, 95), p99Ms = percentile(delays, 99), maxMs = delays.max(),
            phases = phases(),
            seconds = load.totalSeconds,
            cpuSeconds = round((end.cpuNs - first.cpuNs) / 1e9),
            cpuMicrosPerEvent = round((end.cpuNs - first.cpuNs) / 1e3 / total),
            allocatedKbPerEvent = round((end.allocated - first.allocated) / 1024.0 / total),
            gcCount = end.gcCount - first.gcCount,
            gcMs = end.gcMs - first.gcMs,
            displayUpdatesPerSecond = round(updatesInRun.toDouble() / load.totalSeconds),
            displayedMax = displayedMax,
            skippedTexts = hub.display.value.skippedTexts,
            slowSubscriberMissedTexts = slowMissed,
            slowSubscriberSupport = slowSupport,
            quotaUnits = quotaUsed,
            samples = samples,
        )
    }

    private fun record(events: List<ChatEvent>) {
        val now = System.currentTimeMillis()
        for (event in events) {
            val n = LoadServer.number(event.id)
            if (seen.get(n)) {
                twice++
                continue
            }
            seen.set(n)
            delays[n] = (now - event.publishedAtMs).toInt()
            delivered++
        }
    }

    private fun phases(): List<LoadPhase> {
        var from = 0
        return load.phases.map { phase ->
            val count = phase.seconds * phase.eventsPerSecond
            val part = delays.copyOfRange(from, from + count)
            from += count
            LoadPhase(phase.eventsPerSecond, phase.seconds, count, percentile(part, 50), percentile(part, 95), percentile(part, 99), part.max())
        }
    }

    private companion object {
        const val DRAIN_MS = 30_000L

        fun percentile(values: IntArray, p: Int): Int {
            val sorted = values.sortedArray()
            return sorted[((sorted.size * p + 99) / 100 - 1).coerceIn(sorted.indices)]
        }

        fun round(value: Double): Double = Math.round(value * 100) / 100.0
    }
}

private class ProcessMeter {
    class Reading(val atNs: Long, val cpuNs: Long, val allocated: Long, val gcCount: Long, val gcMs: Long)

    private val os = ManagementFactory.getOperatingSystemMXBean() as com.sun.management.OperatingSystemMXBean
    private val threads = ManagementFactory.getThreadMXBean() as com.sun.management.ThreadMXBean
    private val gcs = ManagementFactory.getGarbageCollectorMXBeans()

    fun read() = Reading(
        System.nanoTime(), os.processCpuTime, threads.totalThreadAllocatedBytes,
        gcs.sumOf { it.collectionCount }, gcs.sumOf { it.collectionTime },
    )

    fun liveHeapMb(): Double {
        System.gc()
        return Math.round(ManagementFactory.getMemoryMXBean().heapMemoryUsage.used / 1e4) / 100.0
    }

    fun rssMb(): Int = File("/proc/self/status").takeIf { it.exists() }?.readLines()
        ?.firstOrNull { it.startsWith("VmRSS") }?.filter(Char::isDigit)?.toInt()?.div(1_024) ?: 0
}
