package app.livecaster.core.net

import org.junit.Test
import java.net.InetAddress
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

class LocalNetworkTest {
    private fun ip(text: String) = InetAddress.getByName(text)

    private val wifi = LocalAddress(ip("192.168.1.23"), 24)
    private val hotspot = LocalAddress(ip("10.42.7.1"), 20)
    private val v6 = LocalAddress(ip("fd12:3456:789a:1::5"), 64)

    @Test
    fun 同じ回線の機器だけを相手にする() {
        val locals = listOf(wifi, hotspot, v6)
        for (near in listOf("192.168.1.200", "10.42.15.254", "fd12:3456:789a:1::ff", "127.0.0.1")) {
            assertTrue(LocalNetwork.reaches(ip(near), locals), near)
        }
        // 家庭用の番号でも、別の回線なら通さない。
        for (far in listOf("192.168.2.200", "10.42.16.1", "8.8.8.8", "fd12:3456:789a:2::1", "2001:db8::1")) {
            assertFalse(LocalNetwork.reaches(ip(far), locals), far)
        }
        assertFalse(LocalNetwork.reaches(ip("192.168.1.200"), emptyList()))
        assertFalse(LocalNetwork.reaches(ip("8.8.8.8"), listOf(wifi.copy(prefixLength = 0))))
    }

    @Test
    fun 画面に出すのは_相手に打てるアドレス() {
        assertEquals("192.168.1.23", LocalNetwork.advertised(listOf(v6, LocalAddress(ip("169.254.3.4"), 16), wifi, hotspot)))
        assertNull(LocalNetwork.advertised(listOf(v6)))
    }
}
