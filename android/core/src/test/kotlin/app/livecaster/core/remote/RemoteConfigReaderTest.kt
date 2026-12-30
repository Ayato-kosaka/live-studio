package app.livecaster.core.remote

import app.livecaster.core.testdata.RemoteCase
import org.junit.Test
import kotlin.random.Random
import kotlin.test.assertEquals
import kotlin.test.assertTrue

class RemoteConfigReaderTest {
    private val context = RemoteContext(Platform.ANDROID, "1.4.0", "SM-A566B", 36)

    @Test
    fun 共有の見本どおりに読む() {
        val wrong = RemoteCase.all().flatMap { it.run(RemoteConfigReader::read) }
        assertEquals(emptyList(), wrong, wrong.joinToString("\n"))
    }

    @Test
    fun JSONでないものが届いても_既定のまま() {
        for (text in listOf(null, "", "<html>ログイン</html>", "{", "null", "3")) {
            assertEquals(RemoteDecision(), RemoteConfigReader.read(text, context), "$text")
        }
    }

    /** 届いた設定のせいで配信を始められない、を起こさない。 */
    @Test
    fun 途中で壊れた設定でも_決して投げない() {
        val whole = """{"version":1,"revision":"r","disable":[{"feature":"BGM","maxAppVersion":"1.4"}],""" +
            """"thermal":{"warmBatteryC":38.5,"hotBatteryC":41,"hysteresisHeadroom":0.1},"widgetFps":10,"quotaPerDevice":20000}"""
        repeat(5_000) { seed ->
            val r = Random(seed)
            val chars = whole.toCharArray()
            repeat(r.nextInt(1, 6)) { chars[r.nextInt(chars.size)] = "{}[]\",:09.-eE nul".random(r) }
            val decision = RemoteConfigReader.read(String(chars), context)
            assertTrue(decision.widgetFps in 1..15)
            assertTrue(decision.quotaPerDevice in 5_000..100_000)
            assertTrue(decision.thermal.warmBatteryC >= 33f)
        }
    }

    @Test
    fun 版の比べ方() {
        assertEquals(0, RemoteConfigReader.compareVersions("1.4", "1.4.0"))
        assertTrue(RemoteConfigReader.compareVersions("1.10", "1.9.9")!! > 0)
        assertTrue(RemoteConfigReader.compareVersions("0.9+build7", "1")!! < 0)
        for (bad in listOf("", "1.", "a", "1.2.3.4.5", "9999999")) {
            assertEquals(null, RemoteConfigReader.compareVersions(bad, "1.0"), bad)
        }
    }
}
