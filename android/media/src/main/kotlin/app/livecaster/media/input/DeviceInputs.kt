package app.livecaster.media.input

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import app.livecaster.core.scene.CameraFacing
import app.livecaster.media.audio.AudioRecordMic
import app.livecaster.media.audio.MicDevices
import app.livecaster.media.camera.CameraCatalog
import app.livecaster.media.camera.CameraFrameSource
import app.livecaster.media.camera.CameraGroup
import app.livecaster.media.camera.FilePairStore
import app.livecaster.media.camera.PairStore
import java.io.File

/** 端末のカメラとマイク。 */
class DeviceInputs(context: Context, override val stallLimits: StallLimits = StallLimits()) : MediaInputs {
    private val context = context.applicationContext
    private var known: CameraCatalog? = null

    /** 端末の起動の直後などで読めなかったときは覚えない。次に開くときに、もう一度読む。 */
    private val catalog: CameraCatalog
        @Synchronized get() = known ?: CameraCatalog.read(context).also { if (it.cameras.isNotEmpty()) known = it }
    private val group = CameraGroup()
    private val mics by lazy { MicDevices(this.context) }

    // カメラの開け閉めは順番を守るため、1本のスレッドで全部行う。アプリと同じ長さで持つ。
    private val handler by lazy { Handler(HandlerThread("camera").apply { start() }.looper) }

    // 端末ごとの結果なので、機種変更で引き継がれない場所に置く。
    override val pairs: PairStore by lazy { FilePairStore(File(this.context.noBackupFilesDir, "camera-pair.json"), Build.FINGERPRINT) }

    override val capabilities get() = catalog.capabilities

    override val microphones get() = mics.all

    override val followsDeviceRotation get() = true

    override fun hasPermission(): Boolean = listOf(Manifest.permission.CAMERA, Manifest.permission.RECORD_AUDIO)
        .all { context.checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED }

    override fun createVideo(facing: CameraFacing): FrameSource =
        CameraFrameSource(
            context,
            catalog.cameras.getValue(facing),
            catalog.wideBack.takeIf { facing == CameraFacing.BACK },
            handler,
            group,
        )

    override fun createMic(): MicSource = AudioRecordMic(context, mics)
}
