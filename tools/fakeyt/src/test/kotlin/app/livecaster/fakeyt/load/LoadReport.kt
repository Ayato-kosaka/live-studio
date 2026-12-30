package app.livecaster.fakeyt.load

import kotlinx.serialization.json.Json

/** 結果を、`docs/results/chat-load.md` に貼れる表にする。 */
object LoadReport {
    val json = Json { prettyPrint = true }

    fun markdown(r: LoadResult): String = buildString {
        appendLine("### ${r.name}")
        appendLine()
        appendLine("| 項目 | 値 |")
        appendLine("|---|---|")
        row("送った件数 / 届いた件数", "${n(r.sent)} / ${n(r.delivered)}")
        row("取りこぼし", "${r.missing}")
        row("受け手に二度渡った件数", "${r.deliveredTwice}（再び届いて除いた分 ${n(r.duplicatesRemoved)}）")
        row("投げ銭 送った / 届いた", "${n(r.supportSent)} / ${n(r.supportDelivered)}")
        row("遅れ p50 / p95 / p99 / 最大", "${r.p50Ms} / ${r.p95Ms} / ${r.p99Ms} / ${r.maxMs} ms")
        row("CPU 時間", "${r.cpuSeconds} 秒 / ${r.seconds} 秒（1コアの ${percent(r.cpuSeconds / r.seconds)}・1件 ${r.cpuMicrosPerEvent} マイクロ秒）")
        row("メモリの割り当て", "1件 ${r.allocatedKbPerEvent} KB")
        row("ごみ集め", "${r.gcCount} 回・合計 ${r.gcMs} ms（測定のための強制の分を含む）")
        row("残るメモリの傾き（最多の区間の後半）", r.heapGrowthMbPerMinute()?.let { "毎分 %.2f MB".format(it) } ?: "短い回なので測らない")
        row("画面の更新", "毎秒 ${r.displayUpdatesPerSecond} 回（一覧は最大 ${n(r.displayedMax.toLong())} 件・間引いた普通のコメント ${n(r.skippedTexts)} 件）")
        row("60秒に1回しか読まない受け手", "投げ銭 ${n(r.slowSubscriberSupport)} 件すべて。捨てた普通のコメント ${n(r.slowSubscriberMissedTexts)} 件")
        row("使った割り当て", "${n(r.quotaUnits.toLong())} 単位")
        appendLine()
        appendLine("| 毎秒の件数 | 秒 | 件数 | p50 | p95 | p99 | 最大（ms） |")
        appendLine("|---:|---:|---:|---:|---:|---:|---:|")
        r.phases.forEach { appendLine("| ${n(it.eventsPerSecond.toLong())} | ${it.seconds} | ${n(it.events.toLong())} | ${it.p50Ms} | ${it.p95Ms} | ${it.p99Ms} | ${it.maxMs} |") }
        appendLine()
        appendLine("| 経過（秒） | 毎秒の件数 | 届いた累計 | 残るメモリ（MB） | RSS（MB） | CPU（1コア比） |")
        appendLine("|---:|---:|---:|---:|---:|---:|")
        r.samples.forEach { appendLine("| ${it.atSec} | ${n(it.eventsPerSecond.toLong())} | ${n(it.received)} | ${it.liveHeapMb} | ${it.rssMb} | ${it.cpuPercent}% |") }
    }

    private fun StringBuilder.row(name: String, value: String) = appendLine("| $name | $value |")

    private fun n(value: Long) = "%,d".format(value)

    private fun percent(ratio: Double) = "%.1f%%".format(ratio * 100)
}
