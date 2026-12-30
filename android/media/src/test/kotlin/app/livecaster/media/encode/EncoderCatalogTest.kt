package app.livecaster.media.encode

import app.livecaster.core.control.Resolution
import app.livecaster.core.encoded.VideoCodec
import app.livecaster.media.EngineCapabilities
import app.livecaster.media.VideoMode
import org.junit.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

class EncoderCatalogTest {
    @Test
    fun 何も申告しない機種でもふつうの画質は選べる() =
        assertEquals(EngineCapabilities.BASIC_VIDEO_MODES, EncoderCatalog.modes { _, _, _ -> false })

    @Test
    fun できる組み合わせだけを足す() {
        val modes = EncoderCatalog.modes { codec, resolution, fps -> codec == VideoCodec.HEVC && resolution <= Resolution.P1080 || fps == 30 }
        assertTrue(VideoMode(VideoCodec.HEVC, Resolution.P1080, 60) in modes)
        assertTrue(VideoMode(VideoCodec.H264, Resolution.P1440, 30) in modes)
        assertTrue(VideoMode(VideoCodec.H264, Resolution.P1080, 60) !in modes)
        assertTrue(VideoMode(VideoCodec.HEVC, Resolution.P1440, 60) !in modes)
    }
}
