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
import androidx.test.core.app.ApplicationProvider
import app.livecaster.core.scene.CameraFacing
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

    private fun add(id: String, facing: Int, colorCamera: Boolean = true, torch: Boolean = false) {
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
}
