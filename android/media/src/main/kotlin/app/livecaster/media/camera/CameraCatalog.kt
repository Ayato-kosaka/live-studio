package app.livecaster.media.camera

import android.content.Context
import android.content.pm.PackageManager
import android.graphics.Rect
import android.graphics.SurfaceTexture
import android.hardware.camera2.CameraAccessException
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraManager
import android.hardware.camera2.CameraMetadata
import android.hardware.camera2.params.StreamConfigurationMap
import android.os.Build
import android.util.Log
import android.util.Size
import app.livecaster.core.scene.CameraFacing
import app.livecaster.media.CameraCapabilities
import app.livecaster.media.EngineCapabilities
import app.livecaster.media.ManualExposureRange
import app.livecaster.media.VideoMode
import app.livecaster.media.WhiteBalance
import app.livecaster.media.encode.EncoderCatalog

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
    val awbModes: Map<WhiteBalance, Int> = emptyMap(),
    /** 明るさを合わせる範囲も選べるか。 */
    val hasExposureRegion: Boolean = false,
)

/** 端末のカメラの一覧。前と後ろを1台ずつ選ぶ。 */
internal class CameraCatalog private constructor(
    val cameras: Map<CameraFacing, CameraSpec>,
    val together: Boolean,
    videoModes: Set<VideoMode> = EngineCapabilities.BASIC_VIDEO_MODES,
) {
    val capabilities = EngineCapabilities(
        cameras = CameraFacing.entries.mapNotNull { cameras[it]?.capabilities },
        frontAndBackTogether = together,
        videoModes = videoModes,
    )

    companion object {
        private const val TAG = "CameraCatalog"

        fun read(context: Context): CameraCatalog {
            val manager = context.getSystemService(CameraManager::class.java)
            if (manager == null || !context.packageManager.hasSystemFeature(PackageManager.FEATURE_CAMERA_ANY)) {
                return CameraCatalog(emptyMap(), together = false)
            }
            val all = try {
                manager.cameraIdList.mapNotNull { readOrNull(manager, it) }
            } catch (e: CameraAccessException) {
                Log.w(TAG, "カメラの一覧を読めない", e)
                emptyList()
            }
            // 一覧の先頭が、その向きの主のカメラ。
            val single = CameraFacing.entries.mapNotNull { facing ->
                all.firstOrNull { it.capabilities.facing == facing }?.let { facing to it }
            }.toMap()
            val pair = pickTogether(all.map { it.id to it.capabilities.facing }, concurrentIds(manager))
                ?.mapValues { (_, id) -> all.first { it.id == id } }
            return CameraCatalog(pair ?: single, together = pair != null, EncoderCatalog.read())
        }

        /**
         * 前後同時に使える組から1つ選ぶ。[cameras] は端末の一覧の順で、向きごとの先頭が主のカメラ。
         *
         * 選んだ組は1台だけの配信でも使う。[sets] の順番は決まっていないので、主のカメラを多く含む組を選ぶ
         * （先頭の組を取ると、いつも超広角で写す端末が出る）。
         */
        internal fun pickTogether(cameras: List<Pair<String, CameraFacing>>, sets: Set<Set<String>>): Map<CameraFacing, String>? {
            val main = CameraFacing.entries.mapNotNull { facing -> cameras.firstOrNull { it.second == facing }?.first }
            return sets.mapNotNull { ids ->
                CameraFacing.entries.associateWith { facing ->
                    cameras.firstOrNull { it.first in ids && it.second == facing }?.first ?: return@mapNotNull null
                }
            }.maxByOrNull { pair -> pair.values.count { it in main } }
        }

        /** 1台を読めなくても、ほかのカメラは使う。 */
        private fun readOrNull(manager: CameraManager, id: String): CameraSpec? = try {
            read(manager, id)
        } catch (e: CameraAccessException) {
            Log.w(TAG, "カメラ $id を読めない", e)
            null
        } catch (e: IllegalArgumentException) {
            Log.w(TAG, "カメラ $id を読めない", e)
            null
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
            val streams = c[CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP]
            val sizes = streams?.getOutputSizes(SurfaceTexture::class.java)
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
            val fpsRanges = c[CameraCharacteristics.CONTROL_AE_AVAILABLE_TARGET_FPS_RANGES]
                ?.map { FpsRange(it.lower, it.upper) }
                .orEmpty()
            val awb = awbModes(c)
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
                    maxFps = if (streams != null && canDo60(streams, sizes, fpsRanges)) 60 else 30,
                    hasFocusPoint = (c[CameraCharacteristics.CONTROL_MAX_REGIONS_AF] ?: 0) > 0 && CameraMetadata.CONTROL_AF_MODE_AUTO in
                        (c[CameraCharacteristics.CONTROL_AF_AVAILABLE_MODES] ?: intArrayOf()),
                    manualExposure = manualExposure(c, kinds),
                    whiteBalances = awb.keys,
                ),
                sizes = sizes,
                fpsRanges = fpsRanges,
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
                awbModes = awb,
                hasExposureRegion = (c[CameraCharacteristics.CONTROL_MAX_REGIONS_AE] ?: 0) > 0,
            )
        }

        /** 60コマは、1080p で出せるときだけ。小さい絵でしか出せない機種では、選んでも30コマになる。 */
        private fun canDo60(streams: StreamConfigurationMap, sizes: List<PixelSize>, ranges: List<FpsRange>): Boolean {
            if (ranges.none { it.max >= 60 }) return false
            val size = CameraChoices.size(sizes, shortSide = 1080) ?: return false
            // 60コマちょうどの間隔を、端数で外さない。
            return streams.getOutputMinFrameDuration(SurfaceTexture::class.java, Size(size.width, size.height)) <= 1_000_000_000L / 59
        }

        private fun manualExposure(c: CameraCharacteristics, kinds: IntArray): ManualExposureRange? {
            if (CameraMetadata.REQUEST_AVAILABLE_CAPABILITIES_MANUAL_SENSOR !in kinds) return null
            val iso = c[CameraCharacteristics.SENSOR_INFO_SENSITIVITY_RANGE] ?: return null
            val shutter = c[CameraCharacteristics.SENSOR_INFO_EXPOSURE_TIME_RANGE] ?: return null
            return ManualExposureRange(iso.lower..iso.upper, shutter.lower..shutter.upper)
        }

        private fun awbModes(c: CameraCharacteristics): Map<WhiteBalance, Int> {
            val available = c[CameraCharacteristics.CONTROL_AWB_AVAILABLE_MODES] ?: intArrayOf()
            return mapOf(
                WhiteBalance.INCANDESCENT to CameraMetadata.CONTROL_AWB_MODE_INCANDESCENT,
                WhiteBalance.FLUORESCENT to CameraMetadata.CONTROL_AWB_MODE_FLUORESCENT,
                WhiteBalance.DAYLIGHT to CameraMetadata.CONTROL_AWB_MODE_DAYLIGHT,
                WhiteBalance.CLOUDY to CameraMetadata.CONTROL_AWB_MODE_CLOUDY_DAYLIGHT,
                WhiteBalance.SHADE to CameraMetadata.CONTROL_AWB_MODE_SHADE,
            ).filterValues { it in available }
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
