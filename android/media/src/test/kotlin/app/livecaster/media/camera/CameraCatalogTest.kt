package app.livecaster.media.camera

import android.content.Context
import android.content.pm.PackageManager
import android.graphics.Rect
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraManager
import android.hardware.camera2.CameraMetadata
import android.util.Range
import android.util.Rational
import android.util.Size
import android.util.SizeF
import androidx.test.core.app.ApplicationProvider
import app.livecaster.core.scene.CameraFacing
import app.livecaster.media.ManualExposureRange
import app.livecaster.media.WhiteBalance
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.shadow.api.Shadow
import org.robolectric.shadows.ShadowCameraCharacteristics
import org.robolectric.shadows.StreamConfigurationMapBuilder
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

@RunWith(RobolectricTestRunner::class)
class CameraCatalogTest {
    private val context = ApplicationProvider.getApplicationContext<Context>()
    private val manager = shadowOf(context.getSystemService(CameraManager::class.java))

    @Before
    fun hasCamera() {
        shadowOf(context.packageManager).setSystemFeature(PackageManager.FEATURE_CAMERA_ANY, true)
    }

    private fun add(id: String, facing: Int, colorCamera: Boolean = true, torch: Boolean = false, more: ShadowCameraCharacteristics.() -> Unit = {}) {
        val c = ShadowCameraCharacteristics.newCameraCharacteristics()
        val s = Shadow.extract<ShadowCameraCharacteristics>(c)
        s.set(CameraCharacteristics.LENS_FACING, facing)
        s.set(
            CameraCharacteristics.REQUEST_AVAILABLE_CAPABILITIES,
            if (colorCamera) intArrayOf(CameraMetadata.REQUEST_AVAILABLE_CAPABILITIES_BACKWARD_COMPATIBLE) else intArrayOf(),
        )
        s.set(
            CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP,
            StreamConfigurationMapBuilder.newBuilder().addOutputSize(Size(1920, 1080)).build(),
        )
        s.set(CameraCharacteristics.CONTROL_ZOOM_RATIO_RANGE, Range(0.6f, 10f))
        s.set(CameraCharacteristics.CONTROL_AE_COMPENSATION_STEP, Rational(1, 10))
        s.set(CameraCharacteristics.CONTROL_AE_COMPENSATION_RANGE, Range(-20, 20))
        s.set(CameraCharacteristics.FLASH_INFO_AVAILABLE, torch)
        s.set(CameraCharacteristics.SENSOR_INFO_ACTIVE_ARRAY_SIZE, Rect(0, 0, 4000, 3000))
        s.more()
        manager.addCamera(id, c)
    }

    @Test
    fun 前と後ろの主のカメラを選び範囲を読む() {
        add("0", CameraMetadata.LENS_FACING_BACK, torch = true)
        add("1", CameraMetadata.LENS_FACING_FRONT)
        add("2", CameraMetadata.LENS_FACING_BACK)
        val catalog = CameraCatalog.read(context)
        assertEquals("0", catalog.cameras.getValue(CameraFacing.BACK).id)
        val back = catalog.capabilities.cameras.first { it.facing == CameraFacing.BACK }
        assertEquals(0.6f to 10f, back.minZoom to back.maxZoom)
        assertEquals(-2f to 2f, back.minExposureEv to back.maxExposureEv)
        assertTrue(back.hasTorch)
        assertFalse(back.hasStabilization)
        // 組の一覧が空なら、前後同時は使えない。
        assertFalse(catalog.capabilities.frontAndBackTogether)
    }

    @Test
    fun 普通の絵を出せないカメラを主に選ばない() {
        add("0", CameraMetadata.LENS_FACING_BACK, colorCamera = false)
        add("3", CameraMetadata.LENS_FACING_BACK)
        assertEquals("3", CameraCatalog.read(context).cameras.getValue(CameraFacing.BACK).id)
    }

    @Test
    fun 前後同時の組は主のカメラを含むものを選ぶ() {
        val cameras = listOf(
            "0" to CameraFacing.BACK, "1" to CameraFacing.FRONT, "2" to CameraFacing.BACK, "3" to CameraFacing.FRONT,
        )
        val picked = CameraCatalog.pickTogether(cameras, linkedSetOf(setOf("2", "3"), setOf("2", "1"), setOf("1", "0"), setOf("0", "2")))
        assertEquals(mapOf(CameraFacing.BACK to "0", CameraFacing.FRONT to "1"), picked)
    }

    private fun ShadowCameraCharacteristics.lens(focal: Float, sensor: SizeF) {
        set(CameraCharacteristics.CONTROL_ZOOM_RATIO_RANGE, Range(1f, 8f))
        set(CameraCharacteristics.LENS_INFO_AVAILABLE_FOCAL_LENGTHS, floatArrayOf(focal))
        set(CameraCharacteristics.SENSOR_INFO_PHYSICAL_SIZE, sensor)
    }

    @Test
    fun 広い絵が別のカメラに分かれている機種ではそのカメラの広さまで引ける() {
        // Galaxy A56 と同じ並び。後ろの主は 24mm 相当、広い方は 13mm 相当。
        add("0", CameraMetadata.LENS_FACING_BACK) { lens(5.54f, SizeF(8f, 6f)) }
        add("1", CameraMetadata.LENS_FACING_FRONT) { lens(3.18f, SizeF(4.4f, 3.3f)) }
        add("2", CameraMetadata.LENS_FACING_BACK) { lens(1.74f, SizeF(4.6f, 3.45f)) }
        val catalog = CameraCatalog.read(context)
        val back = catalog.capabilities.cameras.first { it.facing == CameraFacing.BACK }
        assertEquals("2", catalog.wideBack?.spec?.id)
        assertEquals(0.55f, back.minZoom, 0.02f)
        assertTrue(back.wideIsSeparate)
        assertFalse(catalog.capabilities.cameras.first { it.facing == CameraFacing.FRONT }.wideIsSeparate)
        assertTrue(catalog.capabilities.hasFrontAndBack)
    }

    @Test
    fun 主のカメラが自分で広く写せるなら別のカメラを使わない() {
        add("0", CameraMetadata.LENS_FACING_BACK)
        add("2", CameraMetadata.LENS_FACING_BACK) { lens(1.74f, SizeF(4.6f, 3.45f)) }
        val catalog = CameraCatalog.read(context)
        assertEquals(null, catalog.wideBack)
        assertEquals(0.6f, catalog.capabilities.cameras.single().minZoom)
    }

    @Test
    fun 前と後ろがそろわない組は使わない() {
        val cameras = listOf("0" to CameraFacing.BACK, "1" to CameraFacing.FRONT, "2" to CameraFacing.BACK)
        assertEquals(null, CameraCatalog.pickTogether(cameras, setOf(setOf("0", "2"), setOf("1"), setOf("9", "1"))))
        assertEquals(null, CameraCatalog.pickTogether(cameras, emptySet()))
    }

    @Test
    fun カメラの無い端末でも落ちない() {
        shadowOf(context.packageManager).setSystemFeature(PackageManager.FEATURE_CAMERA_ANY, false)
        assertEquals(emptyList(), CameraCatalog.read(context).capabilities.cameras)
    }

    @Test
    fun 手で決められるものは申告した機種でだけ出す() {
        add("0", CameraMetadata.LENS_FACING_BACK) {
            set(
                CameraCharacteristics.REQUEST_AVAILABLE_CAPABILITIES,
                intArrayOf(
                    CameraMetadata.REQUEST_AVAILABLE_CAPABILITIES_BACKWARD_COMPATIBLE,
                    CameraMetadata.REQUEST_AVAILABLE_CAPABILITIES_MANUAL_SENSOR,
                ),
            )
            set(CameraCharacteristics.SENSOR_INFO_SENSITIVITY_RANGE, Range(50, 3_200))
            set(CameraCharacteristics.SENSOR_INFO_EXPOSURE_TIME_RANGE, Range(10_000L, 500_000_000L))
            set(CameraCharacteristics.CONTROL_MAX_REGIONS_AF, 1)
            set(CameraCharacteristics.CONTROL_AF_AVAILABLE_MODES, intArrayOf(CameraMetadata.CONTROL_AF_MODE_AUTO))
            set(
                CameraCharacteristics.CONTROL_AWB_AVAILABLE_MODES,
                intArrayOf(CameraMetadata.CONTROL_AWB_MODE_AUTO, CameraMetadata.CONTROL_AWB_MODE_DAYLIGHT),
            )
        }
        add("1", CameraMetadata.LENS_FACING_FRONT)
        val cameras = CameraCatalog.read(context).capabilities.cameras.associateBy { it.facing }
        val back = cameras.getValue(CameraFacing.BACK)
        assertEquals(ManualExposureRange(50..3_200, 10_000L..500_000_000L), back.manualExposure)
        assertTrue(back.hasFocusPoint)
        assertEquals(setOf(WhiteBalance.DAYLIGHT), back.whiteBalances)
        val front = cameras.getValue(CameraFacing.FRONT)
        assertEquals(null, front.manualExposure)
        assertFalse(front.hasFocusPoint)
        assertTrue(front.whiteBalances.isEmpty())
        assertEquals(30, front.maxFps)
    }
}
