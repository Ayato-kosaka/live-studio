package app.livecaster.fakeyt.load

import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/** 負荷試験の短い版（約45秒）。CI で毎回走らせる。仕様の10分の版は `./gradlew :fakeyt:chatLoad`。 */
class ShortLoadTest {
    @get:Rule
    val folder = TemporaryFolder()

    @Test
    fun 毎秒500件でも_取りこぼさず_重ねず_遅れない() {
        val shape = folder.newFile("short.json")
        shape.writeText(
            // 8秒より短く閉じると、割り当てを守るための間隔が入り、遅れの試験にならない（本物は約10秒）。
            """{"name":"短い版","phases":[{"seconds":2,"eventsPerSecond":50},{"seconds":20,"eventsPerSecond":500}],
               "supportEvery":100,"reopenEverySeconds":8,"redeliverOnReopen":75}""",
        )
        val result = LoadRun(shape, sampleEverySeconds = 2, slowReaderMs = 5_000).run()
        assertEquals(emptyList(), result.failures())
        assertEquals(10_100, result.delivered)
        assertTrue(result.duplicatesRemoved > 0, "重複を起こせていなければ、除けたことの証拠にならない")
    }
}
