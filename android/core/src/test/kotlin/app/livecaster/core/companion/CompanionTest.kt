package app.livecaster.core.companion

import app.livecaster.core.LiveCasterJson
import app.livecaster.core.testdata.Expect
import app.livecaster.core.testdata.TestData
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.json.jsonObject
import org.junit.Test
import kotlin.test.assertEquals

class CompanionTest {
    @Test
    fun 頼みは全部の種類が_両OSで同じ形で行き来する() {
        val text = TestData.text("companion/commands.json")
        val all = ListSerializer(CompanionCommand.serializer())
        val commands = LiveCasterJson.decodeFromString(all, text)
        assertEquals(LiveCasterJson.parseToJsonElement(text), LiveCasterJson.encodeToJsonElement(all, commands))
        val kinds = CompanionCommand::class.java.declaredClasses.filter { CompanionCommand::class.java.isAssignableFrom(it) }
        assertEquals(kinds.toSet<Class<*>>(), commands.map { it::class.java }.toSet<Class<*>>())
    }

    @Test
    fun 様子は_両OSで同じ形で行き来する() {
        val text = TestData.text("companion/status.json")
        val status = LiveCasterJson.decodeFromString(CompanionStatus.serializer(), text)
        val written = LiveCasterJson.encodeToJsonElement(CompanionStatus.serializer(), status).jsonObject
        assertEquals(emptyList(), Expect.mismatches(LiveCasterJson.parseToJsonElement(text), written))
        assertEquals(LiveCasterJson.parseToJsonElement(text).jsonObject.keys, written.keys)
    }
}
