package app.livecaster.stream

import app.livecaster.core.youtube.Secret
import org.junit.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse

class PublishContractsTest {
    @Test
    fun 既定の送り先は暗号化された口で_鍵は文字に出ない() {
        val target = PublishTarget(streamKey = Secret("do-not-leak"))
        assertEquals("rtmps://a.rtmps.youtube.com:443/live2", target.url)
        assertFalse("do-not-leak" in target.toString())
    }

    @Test
    fun 送り先の形が違えば始める前に断る() {
        for (url in listOf("https://a.example.invalid/live2", "a.example.invalid", "", "rtmps://a b")) {
            assertFailsWith<IllegalArgumentException>(url) { PublishTarget(url, Secret("k")) }
        }
        assertFailsWith<IllegalArgumentException> { PublishTarget(streamKey = Secret(" ")) }
    }

    @Test
    fun 十分より早くあきらめる設定は作れない() {
        assertFailsWith<IllegalArgumentException> { ReconnectPolicy(giveUpAfterMs = 599_999) }
        ReconnectPolicy(giveUpAfterMs = 600_000)
    }
}
