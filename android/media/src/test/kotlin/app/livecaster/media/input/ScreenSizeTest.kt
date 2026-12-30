package app.livecaster.media.input

import app.livecaster.media.input.screen.captureSize
import org.junit.Test
import kotlin.test.assertEquals

class ScreenSizeTest {
    @Test
    fun 縦横比を保って縮め_広げない() {
        assertEquals(720 to 1560, captureSize(1080, 2340, 720))
        assertEquals(1560 to 720, captureSize(2340, 1080, 720))
        assertEquals(720 to 1280, captureSize(720, 1280, 1080))
    }

    @Test
    fun 奇数や小さすぎる値でも_使える大きさになる() {
        assertEquals(1078 to 2338, captureSize(1079, 2339, 1080))
        assertEquals(2 to 2, captureSize(0, 0, 720))
    }
}
