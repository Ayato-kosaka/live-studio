package app.livecaster.media.camera

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Rect
import android.graphics.SurfaceTexture
import android.hardware.camera2.CameraAccessException
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.hardware.camera2.CameraMetadata
import android.hardware.camera2.CaptureRequest
import android.hardware.camera2.CaptureResult
import android.hardware.camera2.TotalCaptureResult
import android.hardware.camera2.params.MeteringRectangle
import android.hardware.camera2.params.OutputConfiguration
import android.hardware.camera2.params.SessionConfiguration
import android.os.Build
import android.os.Handler
import android.util.Log
import android.util.Range
import android.view.Surface
import app.livecaster.core.scene.CameraFacing
import app.livecaster.media.EngineFailure
import app.livecaster.media.engine.Backoff
import app.livecaster.media.gl.SourceShape
import app.livecaster.media.input.FrameRequest
import app.livecaster.media.input.FrameSource
import java.util.concurrent.Executor
import kotlin.math.roundToInt

/**
 * Camera2 のカメラ1台。1倍より広い絵が別のカメラに分かれている機種では、倍率に合わせて [wide] と替える（同時には開かない）。
 *
 * 全部のカメラで [handler] のスレッドを共有する。開く・閉じるをそのスレッドで順に行うので、
 * 前後を切り替えたときに、前のカメラを放し終えてから次を開く（同時に開けない端末で必ず要る）。
 * ほかのアプリや電話に取り上げられたら、空いたと知らせが来るか、間隔を延ばしながら、開き直す。
 */
internal class CameraFrameSource(
    context: Context,
    private val normal: CameraSpec,
    private val wide: WideCamera?,
    private val handler: Handler,
    private val group: CameraGroup,
) : FrameSource {
    private val manager = context.getSystemService(CameraManager::class.java)
    private val executor = Executor { if (!handler.post(it)) Log.w(TAG, "閉じたあとの知らせ") }
    private val backoff = Backoff(firstMs = 500, maxMs = 5_000)

    override val usesBootTime get() = normal.usesBootTime

    // ここから下は handler のスレッドだけで触る。
    private var spec = normal
    private var texture: SurfaceTexture? = null
    private var surface: Surface? = null
    private var listener: FrameSource.Listener? = null
    private lateinit var request: FrameRequest
    private var device: CameraDevice? = null
    private var session: CameraCaptureSession? = null
    private var size: PixelSize? = null

    /** いまのカメラで合わせ終えた点。 */
    private var focusedAt: Pair<Float, Float>? = null

    /** 自動で選ばれている ISO とシャッター。手動に替えたときの、決めていない方の値に使う。 */
    private var autoExposure: Exposure? = null
    private var opening = false
    private var closed = false
    private var wasBusy = false

    /** 開き直し・組み直しの世代。前の回の知らせが後から届いても、捨てられるように。 */
    private var deviceGeneration = 0
    private var sessionGeneration = 0

    private val availability = object : CameraManager.AvailabilityCallback() {
        override fun onCameraAvailable(cameraId: String) {
            // 開いてすぐ失敗するカメラでは、放すたびに「空いた」と届く。使われていたときだけ、早めに試す。
            if (cameraId == spec.id && device == null && !opening && wasBusy) {
                handler.removeCallbacks(retry)
                handler.postDelayed(retry, AVAILABLE_WAIT_MS)
            }
        }
    }
    private val retry = Runnable { openDevice() }
    private val stopWaiting = Runnable { startSessionIfWaiting() }

    override fun open(output: SurfaceTexture, request: FrameRequest, listener: FrameSource.Listener) {
        handler.post {
            if (closed) return@post
            this.request = request
            this.listener = listener
            spec = lensFor(request)
            texture = output
            surface = Surface(output)
            manager.registerAvailabilityCallback(availability, handler)
            openDevice()
        }
    }

    override fun update(request: FrameRequest) {
        handler.post {
            if (closed || !::request.isInitialized || this.request == request) return@post
            val joining = request.concurrent && !this.request.concurrent
            this.request = request
            val lens = lensFor(request)
            when {
                lens !== spec -> {
                    closeDevice()
                    spec = lens
                    backoff.reset()
                    handler.removeCallbacks(retry)
                    openDevice()
                }
                // 2台とも開いてから組み立てる決まりなので、開き直す。
                joining && (device != null || opening) -> {
                    closeDevice()
                    openDevice()
                }
                device == null || session == null -> Unit
                chooseSize() != size -> startSession()
                else -> applyRequest()
            }
        }
    }

    override fun restart() {
        handler.post {
            // 開く途中・空くのを待っている途中は、そちらに任せる。
            if (!closed && device != null && session != null) onOpenFailed(EngineFailure.CAMERA, null)
        }
    }

    override fun close(onClosed: () -> Unit) {
        handler.post {
            if (closed) return@post
            closed = true
            handler.removeCallbacks(retry)
            manager.unregisterAvailabilityCallback(availability)
            // 閉じ終えるまでここで待つ。次に開くカメラは、この後ろに並ぶ。
            closeDevice()
            surface?.release()
            surface = null
            texture = null
            listener = null
            onClosed()
        }
    }

    private fun lensFor(request: FrameRequest) = wide?.spec?.takeIf { request.controls.zoom < 1f } ?: normal

    // 許可は LiveEngine が開く前に確かめる。途中で取り上げられたときは SecurityException を下で受ける。
    @SuppressLint("MissingPermission")
    private fun openDevice() {
        if (closed || opening || device != null) return
        opening = true
        try {
            manager.openCamera(spec.id, executor, DeviceCallback(++deviceGeneration))
        } catch (e: CameraAccessException) {
            onOpenFailed(if (e.reason in BUSY_REASONS) EngineFailure.CAMERA_BUSY else EngineFailure.CAMERA, e)
        } catch (e: SecurityException) {
            onOpenFailed(EngineFailure.PERMISSION, e)
        } catch (e: IllegalArgumentException) {
            // 外れた・消えたカメラ。
            onOpenFailed(EngineFailure.CAMERA, e)
        }
    }

    private fun onOpenFailed(failure: EngineFailure, cause: Exception?) {
        Log.w(TAG, "カメラを開けない: $failure", cause)
        opening = false
        wasBusy = failure == EngineFailure.CAMERA_BUSY
        closeDevice()
        listener?.onProblem(failure)
        handler.removeCallbacks(retry)
        if (!closed) handler.postDelayed(retry, backoff.next())
    }

    private inner class DeviceCallback(private val owner: Int) : CameraDevice.StateCallback() {
        private val stale get() = closed || owner != deviceGeneration

        override fun onOpened(camera: CameraDevice) {
            if (stale) {
                camera.close()
                return
            }
            opening = false
            device = camera
            if (!request.concurrent) {
                startSession()
            } else {
                group.arrive(this@CameraFrameSource).forEach { it.startSessionIfWaiting() }
                // 相方が開けなくても、こちらの絵は出す。
                if (session == null && size == null) handler.postDelayed(stopWaiting, PARTNER_WAIT_MS)
            }
        }

        override fun onDisconnected(camera: CameraDevice) {
            if (stale) camera.close() else lost(camera, EngineFailure.CAMERA_BUSY)
        }

        override fun onError(camera: CameraDevice, error: Int) {
            if (stale) {
                camera.close()
                return
            }
            val busy = error == ERROR_CAMERA_IN_USE || error == ERROR_MAX_CAMERAS_IN_USE || error == ERROR_CAMERA_DISABLED
            lost(camera, if (busy) EngineFailure.CAMERA_BUSY else EngineFailure.CAMERA)
        }

        private fun lost(camera: CameraDevice, failure: EngineFailure) {
            device = camera
            onOpenFailed(failure, null)
        }
    }

    private fun closeDevice() {
        // 開く途中のものは、開いた知らせが来たときに閉じる。
        deviceGeneration++
        sessionGeneration++
        opening = false
        handler.removeCallbacks(stopWaiting)
        group.leave(this)
        session = null
        size = null
        device?.close()
        device = null
    }

    private fun chooseSize(): PixelSize? = CameraChoices.size(
        // 前後同時のときに OS が必ず通すと約束しているのは、1台あたり 1920x1440 まで。
        if (request.concurrent) spec.sizes.filter { it.width <= 1920 && it.height <= 1440 } else spec.sizes,
        request.shortSide,
    )

    internal fun startSessionIfWaiting() {
        handler.removeCallbacks(stopWaiting)
        if (!closed && device != null && size == null) startSession()
    }

    private fun startSession() {
        val camera = device ?: return
        val output = surface ?: return
        val chosen = chooseSize() ?: return onOpenFailed(EngineFailure.CAMERA, null)
        val owner = ++sessionGeneration
        focusedAt = null
        size = chosen
        session = null
        texture?.setDefaultBufferSize(chosen.width, chosen.height)
        listener?.onShape(shapeOf(chosen))
        val callback = object : CameraCaptureSession.StateCallback() {
            override fun onConfigured(session: CameraCaptureSession) {
                if (closed || owner != sessionGeneration) return
                this@CameraFrameSource.session = session
                if (applyRequest()) {
                    backoff.reset()
                    listener?.onProblem(null)
                }
            }

            override fun onConfigureFailed(session: CameraCaptureSession) {
                if (!closed && owner == sessionGeneration) onOpenFailed(EngineFailure.CAMERA, null)
            }
        }
        try {
            val config = SessionConfiguration(
                SessionConfiguration.SESSION_REGULAR,
                listOf(OutputConfiguration(output)),
                executor,
                callback,
            )
            // 手ぶれ補正とコマ数は途中で変えると組み直しになる機種があるので、組み立てる前に伝える。
            config.sessionParameters = buildRequest(camera, output)
            camera.createCaptureSession(config)
        } catch (e: CameraAccessException) {
            onOpenFailed(EngineFailure.CAMERA, e)
        } catch (e: IllegalStateException) {
            onOpenFailed(EngineFailure.CAMERA, e)
        } catch (e: IllegalArgumentException) {
            onOpenFailed(EngineFailure.CAMERA, e)
        }
    }

    /** センサーの向きは、OS が絵に付ける行列（SurfaceTexture）で直る。ここでは立てたあとの形だけを知らせる。 */
    private fun shapeOf(size: PixelSize): SourceShape {
        val turned = spec.sensorOrientation % 180 != 0
        return SourceShape(
            width = if (turned) size.height else size.width,
            height = if (turned) size.width else size.height,
            mirrored = spec.capabilities.facing == CameraFacing.FRONT,
            followsDevice = true,
        )
    }

    private fun applyRequest(): Boolean {
        val camera = device ?: return false
        val output = surface ?: return false
        val current = session ?: return false
        try {
            current.setSingleRepeatingRequest(buildRequest(camera, output), executor, captured)
            val focus = focusTarget()
            if (focus != focusedAt) {
                // 合わせるきっかけは1コマだけに付ける。くり返しに付けると、合わせ直し続ける。
                val trigger = if (focus != null) CameraMetadata.CONTROL_AF_TRIGGER_START else CameraMetadata.CONTROL_AF_TRIGGER_CANCEL
                current.captureSingleRequest(buildRequest(camera, output, trigger), executor, CAPTURE_IGNORED)
                focusedAt = focus
            }
            return true
        } catch (e: CameraAccessException) {
            onOpenFailed(EngineFailure.CAMERA, e)
        } catch (e: IllegalStateException) {
            // 直前に閉じられた。DeviceCallback が続きを受け持つ。
            Log.w(TAG, "カメラへの指示が届かない", e)
        } catch (e: IllegalArgumentException) {
            onOpenFailed(EngineFailure.CAMERA, e)
        }
        return false
    }

    private fun focusTarget() = request.focusAt?.takeIf { spec.capabilities.hasFocusPoint }

    /** [point] に合わせる範囲。倍率を指定できる端末では、座標も倍率のあとの画で数える決まり。 */
    private fun meteringRegion(point: Pair<Float, Float>, zoom: Float): Array<MeteringRectangle>? {
        val stream = size
        if (stream == null || spec.sensorArea.isEmpty) return null
        val sensorW = spec.sensorArea.width()
        val sensorH = spec.sensorArea.height()
        val shown = if (spec.hasZoomRatio) intArrayOf(0, 0, sensorW, sensorH) else CameraChoices.cropForZoom(sensorW, sensorH, zoom)
        val (left, top, right, bottom) = CameraChoices.meteringArea(
            shown,
            stream.width.toFloat() / stream.height,
            spec.sensorOrientation,
            mirrored = spec.capabilities.facing == CameraFacing.FRONT,
            point.first,
            point.second,
        )
        return arrayOf(MeteringRectangle(Rect(left, top, right, bottom), MeteringRectangle.METERING_WEIGHT_MAX))
    }

    private fun buildRequest(camera: CameraDevice, output: Surface, focusTrigger: Int? = null): CaptureRequest {
        val caps = spec.capabilities
        val controls = request.controls
        return camera.createCaptureRequest(CameraDevice.TEMPLATE_RECORD).apply {
            addTarget(output)
            CameraChoices.fps(spec.fpsRanges, request.fps)?.let {
                set(CaptureRequest.CONTROL_AE_TARGET_FPS_RANGE, Range(it.min, it.max))
            }
            // 広いカメラの中の倍率に直す。
            val asked = if (wide != null && spec === wide.spec) controls.zoom / wide.zoom else controls.zoom
            val zoom = asked.coerceIn(caps.minZoom, caps.maxZoom)
            val exposure = Exposure.manual(controls, caps.manualExposure, autoExposure, request.fps)
            if (exposure == null) {
                set(CaptureRequest.CONTROL_AE_MODE, CameraMetadata.CONTROL_AE_MODE_ON)
            } else {
                set(CaptureRequest.CONTROL_AE_MODE, CameraMetadata.CONTROL_AE_MODE_OFF)
                set(CaptureRequest.SENSOR_SENSITIVITY, exposure.iso)
                set(CaptureRequest.SENSOR_EXPOSURE_TIME, exposure.shutterNs)
                set(CaptureRequest.SENSOR_FRAME_DURATION, 1_000_000_000L / request.fps)
            }
            val point = focusTarget()
            if (point != null) {
                // きっかけを受けて1回だけ合わせ、次のきっかけまで動かさない。
                set(CaptureRequest.CONTROL_AF_MODE, CameraMetadata.CONTROL_AF_MODE_AUTO)
                meteringRegion(point, zoom)?.let {
                    set(CaptureRequest.CONTROL_AF_REGIONS, it)
                    if (spec.hasExposureRegion) set(CaptureRequest.CONTROL_AE_REGIONS, it)
                }
            } else if (spec.hasContinuousFocus) {
                set(CaptureRequest.CONTROL_AF_MODE, CameraMetadata.CONTROL_AF_MODE_CONTINUOUS_VIDEO)
            }
            focusTrigger?.let { set(CaptureRequest.CONTROL_AF_TRIGGER, it) }
            if (spec.awbModes.isNotEmpty()) {
                set(CaptureRequest.CONTROL_AWB_MODE, spec.awbModes[controls.whiteBalance] ?: CameraMetadata.CONTROL_AWB_MODE_AUTO)
            }
            if (spec.exposureStep > 0f) {
                val ev = controls.exposureEv.coerceIn(caps.minExposureEv, caps.maxExposureEv)
                set(CaptureRequest.CONTROL_AE_EXPOSURE_COMPENSATION, (ev / spec.exposureStep).roundToInt())
            }
            if (spec.hasZoomRatio && Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                set(CaptureRequest.CONTROL_ZOOM_RATIO, zoom)
            } else if (!spec.sensorArea.isEmpty) {
                val (left, top, right, bottom) =
                    CameraChoices.cropForZoom(spec.sensorArea.width(), spec.sensorArea.height(), zoom)
                set(CaptureRequest.SCALER_CROP_REGION, Rect(left, top, right, bottom))
            }
            setStabilization(controls.stabilization)
            if (caps.hasTorch) {
                val mode = if (controls.torch) CameraMetadata.FLASH_MODE_TORCH else CameraMetadata.FLASH_MODE_OFF
                set(CaptureRequest.FLASH_MODE, mode)
            }
        }.build()
    }

    private val captured = object : CameraCaptureSession.CaptureCallback() {
        override fun onCaptureCompleted(session: CameraCaptureSession, request: CaptureRequest, result: TotalCaptureResult) {
            if (request.get(CaptureRequest.CONTROL_AE_MODE) != CameraMetadata.CONTROL_AE_MODE_ON) return
            val iso = result.get(CaptureResult.SENSOR_SENSITIVITY) ?: return
            val shutterNs = result.get(CaptureResult.SENSOR_EXPOSURE_TIME) ?: return
            if (autoExposure?.let { it.iso == iso && it.shutterNs == shutterNs } != true) autoExposure = Exposure(iso, shutterNs)
        }
    }

    private fun CaptureRequest.Builder.setStabilization(on: Boolean) {
        val video = spec.stabilizationMode
        if (video != null) {
            set(
                CaptureRequest.CONTROL_VIDEO_STABILIZATION_MODE,
                if (on) video else CameraMetadata.CONTROL_VIDEO_STABILIZATION_MODE_OFF,
            )
        }
        if (spec.hasOpticalStabilization && (video == null || !on)) {
            // 電子式を使うときは、レンズ側をどうするかを端末に任せる（両方を無理に入れると、かえって揺れる機種がある）。
            set(
                CaptureRequest.LENS_OPTICAL_STABILIZATION_MODE,
                if (on) CameraMetadata.LENS_OPTICAL_STABILIZATION_MODE_ON else CameraMetadata.LENS_OPTICAL_STABILIZATION_MODE_OFF,
            )
        }
    }

    private companion object {
        const val TAG = "CameraFrameSource"
        const val PARTNER_WAIT_MS = 3_000L
        const val AVAILABLE_WAIT_MS = 300L
        val BUSY_REASONS = setOf(
            CameraAccessException.CAMERA_IN_USE,
            CameraAccessException.MAX_CAMERAS_IN_USE,
            CameraAccessException.CAMERA_DISABLED,
            CameraAccessException.CAMERA_DISCONNECTED,
        )
        val CAPTURE_IGNORED = object : CameraCaptureSession.CaptureCallback() {}
    }
}

/** 前後同時の2台がそろうのを待つ。カメラのスレッドだけで触る。 */
internal class CameraGroup {
    private val arrived = LinkedHashSet<CameraFrameSource>()

    /** 2台そろったら、その2台を返す。 */
    fun arrive(source: CameraFrameSource): List<CameraFrameSource> {
        arrived += source
        return if (arrived.size >= 2) arrived.toList() else emptyList()
    }

    fun leave(source: CameraFrameSource) {
        arrived -= source
    }
}
