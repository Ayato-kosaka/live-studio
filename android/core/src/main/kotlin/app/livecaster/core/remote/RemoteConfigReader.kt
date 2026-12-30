package app.livecaster.core.remote

import app.livecaster.core.LiveCasterJson
import app.livecaster.core.control.QualityConfig
import app.livecaster.core.control.ThermalThresholds
import app.livecaster.core.youtube.DailyQuotaLedger
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.intOrNull

/**
 * 遠隔の設定（JSON）から [RemoteDecision] を作る。純粋な計算（両 OS で `testdata/remote/` の同じ JSON を通す）。
 *
 * ```json
 * {
 *   "version": 1,
 *   "revision": "2027-01-05-a",
 *   "disable": [
 *     {"feature": "DUAL_CAMERA", "platforms": ["ANDROID"], "deviceModels": ["SM-A566B"], "maxAppVersion": "1.4.2"}
 *   ],
 *   "thermal": {"warmBatteryC": 38, "hotBatteryC": 41, "criticalBatteryC": 44},
 *   "widgetFps": 10,
 *   "quotaPerDevice": 20000
 * }
 * ```
 *
 * - **できるのは、止めることと、決めた範囲の数を変えることだけ。** 隠してある機能を開ける口は無い（審査の決まり）
 * - 届かない・壊れている・新しすぎる版なら、アプリの既定のまま。設定のせいで配信できなくならないように、決して投げない
 * - 1つの項目が間違っていても、その項目だけを捨て、残りは使う。機能を止める条件が読めないときは**止めない**
 *   （広く止めすぎる間違いを防ぐ）
 */
object RemoteConfigReader {
    const val VERSION = 1

    /** 電池の境目として受け付ける範囲。これより上は端末が先に止まり、下はふだんの温度で落ちてしまう。 */
    private val BATTERY_C = 33.0..48.0
    private val HEADROOM = 0.5..1.2
    private val HYSTERESIS_C = 0.5..5.0
    private val HYSTERESIS_HEADROOM = 0.02..0.3

    /** 下は、2時間の配信1本に足りる量。小さすぎる数の書き間違いで、全員のコメントを止めない。 */
    private val QUOTA_PER_DEVICE = 5_000..100_000
    private val VERSION_FORMAT = Regex("""\d{1,6}(\.\d{1,6}){0,3}""")

    fun read(json: String?, context: RemoteContext): RemoteDecision {
        val root = parse(json) ?: return RemoteDecision()
        val version = root["version"].int()
        if (version == null || version !in 1..VERSION) return RemoteDecision(ignored = listOf("version"))
        val ignored = mutableListOf<String>()
        return RemoteDecision(
            revision = root["revision"].text()?.take(MAX_REVISION_CHARS),
            disabled = disabled(root["disable"], context, ignored),
            thermal = thermal(root["thermal"], ignored),
            widgetFps = widgetFps(root["widgetFps"], ignored),
            quotaPerDevice = quotaPerDevice(root["quotaPerDevice"], ignored),
            ignored = ignored,
        )
    }

    private fun parse(json: String?): JsonObject? = try {
        json?.let { LiveCasterJson.parseToJsonElement(it) as? JsonObject }
    } catch (_: IllegalArgumentException) {
        null
    }

    private fun disabled(rules: JsonElement?, context: RemoteContext, ignored: MutableList<String>): Set<Feature> {
        if (rules == null) return emptySet()
        if (rules !is JsonArray) {
            ignored += "disable"
            return emptySet()
        }
        val result = linkedSetOf<Feature>()
        rules.forEachIndexed { i, rule ->
            val feature = (rule as? JsonObject)?.get("feature").text()?.let { name -> Feature.entries.find { it.name == name } }
            // 知らない名前は、新しい版だけにある機能のこともある。この版には関係が無い。
            val applies = if (feature == null) null else matches(rule as JsonObject, context)
            when {
                applies == null -> ignored += "disable[$i]"
                applies && feature != null -> result += feature
            }
        }
        return result.sorted().toSet()
    }

    /** 条件を全部満たすか。読めない条件・知らない条件があれば null。 */
    private fun matches(rule: JsonObject, context: RemoteContext): Boolean? {
        var all = true
        for ((key, value) in rule) {
            val ok = when (key) {
                "feature", "note" -> true
                "platforms" -> value.texts()?.let { context.platform.name in it }
                "deviceModels" -> value.texts()?.let { context.deviceModel in it }
                "minOsMajor" -> value.int()?.let { context.osMajor >= it }
                "maxOsMajor" -> value.int()?.let { context.osMajor <= it }
                "minAppVersion" -> value.text()?.let { compareVersions(context.appVersion, it) }?.let { it >= 0 }
                "maxAppVersion" -> value.text()?.let { compareVersions(context.appVersion, it) }?.let { it <= 0 }
                else -> null
            } ?: return null
            all = all && ok
        }
        return all
    }

    private fun thermal(value: JsonElement?, ignored: MutableList<String>): ThermalThresholds {
        val base = ThermalThresholds()
        if (value == null) return base
        if (value !is JsonObject) {
            ignored += "thermal"
            return base
        }

        fun number(key: String, range: ClosedFloatingPointRange<Double>, default: Float): Float {
            val element = value[key] ?: return default
            val number = element.number()
            if (number == null || number !in range) {
                ignored += "thermal.$key"
                return default
            }
            return number.toFloat()
        }

        // 3つの境目は組で意味を持つので、並びが崩れたら組ごと捨てる。
        val warmC = number("warmBatteryC", BATTERY_C, base.warmBatteryC)
        val hotC = number("hotBatteryC", BATTERY_C, base.hotBatteryC)
        val criticalC = number("criticalBatteryC", BATTERY_C, base.criticalBatteryC)
        val batteryOk = warmC < hotC && hotC < criticalC
        if (!batteryOk) ignored += "thermal.batteryC"
        val warmH = number("warmHeadroom", HEADROOM, base.warmHeadroom)
        val hotH = number("hotHeadroom", HEADROOM, base.hotHeadroom)
        val criticalH = number("criticalHeadroom", HEADROOM, base.criticalHeadroom)
        val headroomOk = warmH < hotH && hotH < criticalH
        if (!headroomOk) ignored += "thermal.headroom"
        return ThermalThresholds(
            warmBatteryC = if (batteryOk) warmC else base.warmBatteryC,
            hotBatteryC = if (batteryOk) hotC else base.hotBatteryC,
            criticalBatteryC = if (batteryOk) criticalC else base.criticalBatteryC,
            hysteresisC = number("hysteresisC", HYSTERESIS_C, base.hysteresisC),
            warmHeadroom = if (headroomOk) warmH else base.warmHeadroom,
            hotHeadroom = if (headroomOk) hotH else base.hotHeadroom,
            criticalHeadroom = if (headroomOk) criticalH else base.criticalHeadroom,
            hysteresisHeadroom = number("hysteresisHeadroom", HYSTERESIS_HEADROOM, base.hysteresisHeadroom),
        )
    }

    private fun widgetFps(value: JsonElement?, ignored: MutableList<String>): Int {
        val default = QualityConfig.MAX_WIDGET_FPS
        if (value == null) return default
        return value.int()?.takeIf { it in 1..default } ?: default.also { ignored += "widgetFps" }
    }

    private fun quotaPerDevice(value: JsonElement?, ignored: MutableList<String>): Int {
        val default = DailyQuotaLedger.DEFAULT_DAILY_LIMIT
        if (value == null) return default
        return value.int()?.takeIf { it in QUOTA_PER_DEVICE } ?: default.also { ignored += "quotaPerDevice" }
    }

    /** 数として1つずつ比べる（`1.10` は `1.9` より新しい）。足りない桁は 0。`-beta` などの付け足しは見ない。形が違えば null。 */
    internal fun compareVersions(a: String, b: String): Int? {
        val left = parts(a) ?: return null
        val right = parts(b) ?: return null
        for (i in 0 until maxOf(left.size, right.size)) {
            val order = (left.getOrNull(i) ?: 0).compareTo(right.getOrNull(i) ?: 0)
            if (order != 0) return order
        }
        return 0
    }

    private fun parts(version: String): List<Int>? =
        version.substringBefore('-').substringBefore('+').takeIf(VERSION_FORMAT::matches)?.split('.')?.map(String::toInt)

    private fun JsonElement?.text(): String? = (this as? JsonPrimitive)?.takeIf { it.isString }?.content

    private fun JsonElement?.int(): Int? = (this as? JsonPrimitive)?.takeUnless { it.isString }?.intOrNull

    private fun JsonElement?.number(): Double? =
        (this as? JsonPrimitive)?.takeUnless { it.isString }?.doubleOrNull?.takeIf { it.isFinite() }

    private fun JsonElement.texts(): List<String>? {
        val items = (this as? JsonArray)?.map { it.text() ?: return null }
        return items?.takeIf { it.isNotEmpty() }
    }

    private const val MAX_REVISION_CHARS = 64
}
