package app.livecaster.media

import app.livecaster.core.control.BeautyCap
import app.livecaster.core.control.PreviewMode
import app.livecaster.core.control.QualityState
import app.livecaster.core.control.Resolution
import app.livecaster.core.control.ThermalLevel
import app.livecaster.core.scene.Orientation
import org.junit.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith

class EngineConfigTest {
    private val quality =
        QualityState(ThermalLevel.NORMAL, Resolution.P1080, 30, 6_000, 15, BeautyCap.FULL, PreviewMode.FULL)

    @Test
    fun キーフレームは既定2秒で_YouTubeの上限4秒を超えられない() {
        assertEquals(2, EngineConfig(Orientation.PORTRAIT, quality).keyFrameIntervalSec)
        assertFailsWith<IllegalArgumentException> { EngineConfig(Orientation.PORTRAIT, quality, keyFrameIntervalSec = 5) }
    }
}
