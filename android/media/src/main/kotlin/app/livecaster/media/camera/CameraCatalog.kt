package app.livecaster.media.camera

import android.content.Context
import android.content.pm.PackageManager
import android.graphics.Rect
import android.graphics.SurfaceTexture
import android.hardware.camera2.CameraAccessException
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraManager
import android.hardware.camera2.CameraMetadata
import android.os.Build
import android.util.Log
import app.livecaster.core.scene.CameraFacing
import app.livecaster.media.CameraCapabilities
import app.livecaster.media.EngineCapabilities

/** 開くカメラ1台の性質。 */
internal class CameraSpec(
    val id: String,
    val capabilities: CameraCapabilities,
    val sizes: List<PixelSize>,
    val fpsRanges: List<FpsRange>,
    val sensorOrientation: Int,
    val sensorArea: Rect,
    /** 露出補正の1目盛り（EV）。 */
    val exposureStep: Float,
    val stabilizationMode: Int?,
    val hasOpticalStabilization: Boolean,
    val hasContinuousFocus: Boolean,
    val hasZoomRatio: Boolean,
    val usesBootTime: Boolean,
)

/** 端末のカメラの一覧。前と後ろを1台ずつ選ぶ。 */
internal class CameraCatalog private constructor(
    val cameras: Map<CameraFacing, CameraSpec>,
    val together: Boolean,
) {
    val capabilities = EngineCapabilities(
        cameras = CameraFacing.entries.mapNotNull { cameras[it]?.capabilities },
        frontAndBackTogether = together,
    )

    companion object {
        private const val TAG = "CameraCatalog"

        fun read(context: Context): CameraCatalog {
            val manager = context.getSystemService(CameraManager::class.java)
            if (manager == null || !context.packageManager.hasSystemFeature(PackageManager.FEATURE_CAMERA_ANY)) {
                return CameraCatalog(emptyMap(), together = false)
            }
            val all = try {
                manager.cameraIdList.mapNotNull { read(manager, it) }
            } catch (e: CameraAccessException) {
                Log.w(TAG, "カメラの一覧を読めない", e)
                emptyList()
            }
            val pairs = concurrentIds(manager)
            // 一覧の先頭が、その向きの主のカメラ。前後同時に使える組があれば、その組を選ぶ。
            val pair = pairs.firstNotNullOfOrNull { ids ->
                val back = all.firstOrNull { it.id in ids && it.capabilities.facing == CameraFacing.BACK }
                val front = all.firstOrNull { it.id in ids && it.capabilities.facing == CameraFacing.FRONT }
                if (back != null && front != null) mapOf(CameraFacing.BACK to back, CameraFacing.FRONT to front) else null
            }
            val single = CameraFacing.entries.mapNotNull { facing ->
                all.firstOrNull { it.capabilities.facing == facing }?.let { facing to it }
            }.toMap()
            return CameraCatalog(pair ?: single, together = pair != null)
        }

        private fun concurrentIds(manager: CameraManager): Set<Set<String>> {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return emptySet()
            return try {
                manager.concurrentCameraIds
            } catch (e: CameraAccessException) {
                Log.w(TAG, "前後同時の組を読めない", e)
                emptySet()
            }
        }

        private fun read(manager: CameraManager, id: String): CameraSpec? {
            val c = manager.getCameraCharacteristics(id)
            val facing = when (c[CameraCharacteristics.LENS_FACING]) {
                CameraMetadata.LENS_FACING_BACK -> CameraFacing.BACK
                CameraMetadata.LENS_FACING_FRONT -> CameraFacing.FRONT
                else -> return null
            }
            val kinds = c[CameraCharacteristics.REQUEST_AVAILABLE_CAPABILITIES] ?: intArrayOf()
            // 深度だけのカメラなど、普通の絵を出せないものを除く。
            if (CameraMetadata.REQUEST_AVAILABLE_CAPABILITIES_BACKWARD_COMPATIBLE !in kinds) return null
            val sizes = c[CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP]
                ?.getOutputSizes(SurfaceTexture::class.java)
                ?.map { PixelSize(it.width, it.height) }
                .orEmpty()
            if (sizes.isEmpty()) return null

            val ratio = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                c[CameraCharacteristics.CONTROL_ZOOM_RATIO_RANGE]
            } else {
                null
            }
            val step = c[CameraCharacteristics.CONTROL_AE_COMPENSATION_STEP]?.toFloat() ?: 0f
            val exposure = c[CameraCharacteristics.CONTROL_AE_COMPENSATION_RANGE]
            val stabilization = stabilizationMode(c)
            val optical = CameraMetadata.LENS_OPTICAL_STABILIZATION_MODE_ON in
                (c[CameraCharacteristics.LENS_INFO_AVAILABLE_OPTICAL_STABILIZATION] ?: intArrayOf())
            return CameraSpec(
                id = id,
                capabilities = CameraCapabilities(
                    facing = facing,
                    minZoom = ratio?.lower ?: 1f,
                    maxZoom = ratio?.upper ?: c[CameraCharacteristics.SCALER_AVAILABLE_MAX_DIGITAL_ZOOM] ?: 1f,
                    minExposureEv = (exposure?.lower ?: 0) * step,
                    maxExposureEv = (exposure?.upper ?: 0) * step,
                    hasTorch = c[CameraCharacteristics.FLASH_INFO_AVAILABLE] == true,
                    hasStabilization = stabilization != null || optical,
                ),
                sizes = sizes,
                fpsRanges = c[CameraCharacteristics.CONTROL_AE_AVAILABLE_TARGET_FPS_RANGES]
                    ?.map { FpsRange(it.lower, it.upper) }
                    .orEmpty(),
                sensorOrientation = c[CameraCharacteristics.SENSOR_ORIENTATION] ?: 0,
                sensorArea = c[CameraCharacteristics.SENSOR_INFO_ACTIVE_ARRAY_SIZE] ?: Rect(),
                exposureStep = step,
                stabilizationMode = stabilization,
                hasOpticalStabilization = optical,
                hasContinuousFocus = CameraMetadata.CONTROL_AF_MODE_CONTINUOUS_VIDEO in
                    (c[CameraCharacteristics.CONTROL_AF_AVAILABLE_MODES] ?: intArrayOf()),
                hasZoomRatio = ratio != null,
                usesBootTime = c[CameraCharacteristics.SENSOR_INFO_TIMESTAMP_SOURCE] ==
                    CameraMetadata.SENSOR_INFO_TIMESTAMP_SOURCE_REALTIME,
            )
        }

        /** 使えるなら、プレビューと配信で同じ絵になる新しい方式（Android 13〜）。 */
        private fun stabilizationMode(c: CameraCharacteristics): Int? {
            val modes = c[CameraCharacteristics.CONTROL_AVAILABLE_VIDEO_STABILIZATION_MODES] ?: intArrayOf()
            return when {
                Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                    CameraMetadata.CONTROL_VIDEO_STABILIZATION_MODE_PREVIEW_STABILIZATION in modes ->
                    CameraMetadata.CONTROL_VIDEO_STABILIZATION_MODE_PREVIEW_STABILIZATION
                CameraMetadata.CONTROL_VIDEO_STABILIZATION_MODE_ON in modes ->
                    CameraMetadata.CONTROL_VIDEO_STABILIZATION_MODE_ON
                else -> null
            }
        }
    }
}
