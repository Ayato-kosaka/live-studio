package app.livecaster.media

import android.graphics.Bitmap
import android.os.Bundle
import androidx.test.platform.app.InstrumentationRegistry
import app.livecaster.media.input.StallLimits
import java.io.File

private val arguments: Bundle get() = InstrumentationRegistry.getArguments()

/**
 * 待つ長さと、実時間で決めた線を、何倍まで許すか。KVM の無い機械のエミュレーターは、端末の数十分の1の速さしか出ない。
 * `-Pandroid.testInstrumentationRunnerArguments.pace=10` で渡す。実機では渡さず、そのままの線で見る。
 */
internal val pace: Int = arguments.getString("pace")?.toInt() ?: 1

/** 遅さを「止まった」と取り違えて、カメラや符号化器を開き直し続けないように。 */
internal val pacedStallLimits: StallLimits = StallLimits().let { StallLimits(it.cameraMs * pace, it.encoderMs * pace) }

/** 失敗したときの絵を残す。Gradle から走らせると `build/outputs/connected_android_test_additional_output/` に写る。 */
internal fun savePicture(picture: Bitmap, name: String): File {
    val directory = arguments.getString("additionalTestOutputDir")?.let(::File)
        ?: InstrumentationRegistry.getInstrumentation().targetContext.cacheDir.resolve("failed")
    directory.mkdirs()
    return directory.resolve("$name.png").also { file ->
        file.outputStream().use { picture.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
}
