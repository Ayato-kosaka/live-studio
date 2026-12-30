package app.livecaster.media.camera

import app.livecaster.core.scene.CameraFacing
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertFalse
import kotlin.test.assertTrue

@RunWith(RobolectricTestRunner::class)
class PairProfileTest {
    @get:Rule
    val folder = TemporaryFolder()

    private val file get() = folder.root.resolve("pair.json")

    private fun store(key: String = "os-1") = FilePairStore(file, key) { it.run() }

    @Test
    fun 確かめた結果は次に開いても残る() {
        val profile = PairProfile(
            together = true,
            joins = false,
            rates = mapOf(CameraFacing.BACK to PairRate(30, 15), CameraFacing.FRONT to PairRate(20, 20)),
            shotMs = 1_380,
            failures = 1,
        )
        store().profile = profile
        assertEquals(profile, store().profile)
        val alternates = PairProfile(together = false)
        store().profile = alternates
        assertEquals(alternates, store().profile)
    }

    @Test
    fun 端末の版が変わったら使わない() {
        store("os-1").profile = PairProfile(together = true)
        assertNull(store("os-2").profile)
    }

    @Test
    fun 壊れたファイルは無かったことにする() {
        file.writeText("{\"key\":\"os-1\"")
        assertNull(store().profile)
        file.writeText("{\"key\":\"os-1\",\"rule\":1}")
        assertNull(store().profile)
    }

    // --- 間隔 ---

    private fun measure(target: Int, vararg gapsMs: Int, skipped: Int = 0): Cadence? {
        val meter = CadenceMeter()
        var at = 0L
        meter.add(at)
        repeat(60) {
            at += gapsMs[it % gapsMs.size] * 1_000_000L
            meter.add(at, skipped)
        }
        return meter.result(target)
    }

    @Test
    fun そろった間隔だけを合格にする() {
        assertTrue(assertNotNull(measure(30, 33, 34, 33)).keeps(30))
        // カメラの時刻は数ミリ秒ゆれる。
        assertTrue(assertNotNull(measure(30, 28, 38, 34)).keeps(30))
        // 平均は毎秒22コマでも、33ミリ秒と67ミリ秒が混じると、がたついて見える。
        val uneven = assertNotNull(measure(24, 33, 33, 67))
        assertFalse(uneven.keeps(24))
        assertTrue(uneven.flows)
        // 30 を頼んで 22 では、間隔がそろっていても足りない。
        assertFalse(assertNotNull(measure(30, 45)).keeps(30))
        assertFalse(assertNotNull(measure(15, 600)).flows)
    }

    @Test
    fun 描く側が遅れて飛ばしたコマは抜けと数えない() {
        assertTrue(assertNotNull(measure(30, 67, 66, skipped = 1)).keeps(30))
    }

    @Test
    fun 数コマでは決めない() {
        val meter = CadenceMeter()
        repeat(5) { meter.add(it * 33_000_000L) }
        assertNull(meter.result(30))
    }
}
