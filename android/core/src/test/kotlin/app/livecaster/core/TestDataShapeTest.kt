package app.livecaster.core

import app.livecaster.core.chat.ChatEvent
import app.livecaster.core.control.QualityState
import app.livecaster.core.control.ThermalLevel
import app.livecaster.core.metrics.SessionInsights
import app.livecaster.core.metrics.SessionSummary
import app.livecaster.core.profile.StartSuggestion
import app.livecaster.core.remote.RemoteDecision
import app.livecaster.core.testdata.ChatApiCase
import app.livecaster.core.testdata.ChatHubCase
import app.livecaster.core.testdata.ControlCase
import app.livecaster.core.testdata.ControlTrace
import app.livecaster.core.testdata.Expect
import app.livecaster.core.testdata.InsightsCase
import app.livecaster.core.testdata.MetricsCase
import app.livecaster.core.testdata.ProfileCase
import app.livecaster.core.testdata.RemoteCase
import kotlinx.serialization.descriptors.SerialDescriptor
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import org.junit.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/** 共有の試験データが、型と決まりに合っていること。判断の中身は、それぞれの実装の試験が同じデータで確かめる。 */
class TestDataShapeTest {
    @Test
    fun 自動制御の見本は時刻が戻らず_期待の欄が型にある() {
        for (case in ControlCase.all()) {
            val times = case.steps.flatMap { it.inputs() }.map { it.atMs }
            assertEquals(times.sorted(), times, case.name)
            case.steps.forEach { assertFieldsExist(QualityState.serializer().descriptor, it.expect, case.name) }
        }
    }

    @Test
    fun 調整の見本は期待の欄が型にある() {
        for (case in ProfileCase.all()) {
            assertFieldsExist(StartSuggestion.serializer().descriptor, case.expect, case.name)
        }
    }

    @Test
    fun まとめと遠隔の設定の見本は期待の欄が型にある() {
        MetricsCase.all().forEach { assertFieldsExist(SessionSummary.serializer().descriptor, it.expect, it.name) }
        InsightsCase.all().forEach { assertFieldsExist(SessionInsights.serializer().descriptor, it.expect, it.name) }
        RemoteCase.all().forEach { assertFieldsExist(RemoteDecision.serializer().descriptor, it.expect, it.name) }
    }

    @Test
    fun 長い流れの見本は時刻が戻らず_十分に状態が変わる() {
        for (trace in ControlTrace.all()) {
            assertEquals(trace.inputs.map { it.atMs }.sorted(), trace.inputs.map { it.atMs }, trace.name)
            assertTrue(trace.changes.size >= 20, trace.name)
        }
    }

    @Test
    fun コメントの応答の見本は_全部の項目に期待が1つずつある() {
        for (case in ChatApiCase.all()) {
            val items = case.response.getValue("items").jsonArray.map { it.jsonObject }
            assertEquals(items.map { it.getValue("id").jsonPrimitive.content }, case.expect.events.map { it.id }, case.name)
            assertEquals(case.response["nextPageToken"]?.jsonPrimitive?.content, case.expect.nextPageToken, case.name)
        }
    }

    @Test
    fun コメントの応答の見本には_全部の種類が入っている() {
        val nested = ChatEvent::class.java.declaredClasses
            .filter { ChatEvent::class.java.isAssignableFrom(it) && !it.isInterface }
        assertEquals(nested.toSet(), ChatApiCase.all().flatMap { it.expect.events }.map { it::class.java }.toSet())
    }

    @Test
    fun コメントの窓口の見本は_数と渡す順がdedupeKeyの決まりと合う() {
        for (case in ChatHubCase.all()) {
            val all = case.opens.flatten()
            val unique = all.distinctBy { it.dedupeKey }
            assertEquals(unique.map { it.dedupeKey }, case.expect.delivered, case.name)
            assertEquals(unique.size.toLong(), case.expect.received, case.name)
            assertEquals(unique.count { it is ChatEvent.Support }.toLong(), case.expect.receivedSupport, case.name)
            assertEquals((all.size - unique.size).toLong(), case.expect.duplicates, case.name)
        }
    }

    @Test
    fun 比べ方の決まり() {
        val actual = buildJsonObject {
            put("fps", 24)
            put("thermalLevel", ThermalLevel.HOT.name)
        }

        fun mismatches(expect: String) = Expect.mismatches(LiveCasterJson.parseToJsonElement(expect), actual).size

        assertEquals(0, mismatches("""{"fps":24.0}"""))
        assertEquals(0, mismatches("""{"fps":{"gte":15,"lt":30},"thermalLevel":{"in":["WARM","HOT"]}}"""))
        assertEquals(1, mismatches("""{"fps":"24"}"""))
        assertEquals(1, mismatches("""{"fps":{"gt":24}}"""))
        assertEquals(1, mismatches("""{"thermalLevel":{"in":["WARM"]}}"""))
        assertEquals(1, mismatches("""{"notThere":1}"""))
        assertEquals(1, mismatches("""{"notThere":{"lt":1}}"""))
    }

    /** `expect` は自由な JSON なので、欄の名前の書き間違いをここで見つける。 */
    private fun assertFieldsExist(type: SerialDescriptor, expect: JsonObject, name: String) {
        val names = (0 until type.elementsCount).map(type::getElementName)
        for ((key, value) in expect) {
            val index = names.indexOf(key)
            assertTrue(index >= 0, "$name: $key は ${type.serialName} に無い")
            if (value is JsonObject && !Expect.isOperator(value)) {
                assertFieldsExist(type.getElementDescriptor(index), value, name)
            }
        }
    }
}
