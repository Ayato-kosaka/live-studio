package app.livecaster.stand

import android.app.Application
import android.content.Context
import androidx.datastore.core.DataStoreFactory
import androidx.datastore.core.Serializer
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.runner.AndroidJUnitRunner
import app.livecaster.AppGraph
import app.livecaster.FakeSignIn
import app.livecaster.LiveCasterApp
import app.livecaster.REMOTE_CONTEXT
import app.livecaster.core.control.QualityTarget
import app.livecaster.core.control.Resolution
import app.livecaster.data.LocalData
import app.livecaster.device.AndroidDeviceMonitor
import app.livecaster.feedback.FeedbackSender
import app.livecaster.live.DefaultLiveParts
import app.livecaster.live.ServiceForegroundHost
import app.livecaster.media.input.StallLimits
import app.livecaster.media.input.SyntheticInputs
import app.livecaster.remote.RemoteConfigRepository
import app.livecaster.store.AndroidKeystoreKey
import app.livecaster.store.AppSettings
import app.livecaster.store.AppSettingsSerializer
import app.livecaster.store.AssetStore
import app.livecaster.store.StreamKeyStore
import java.io.File
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob

/** 試験のときだけ、アプリの組み立てを [StandApp] に替える。 */
class StandRunner : AndroidJUnitRunner() {
    override fun newApplication(loader: ClassLoader, className: String, context: Context): Application =
        super.newApplication(loader, StandApp::class.java.name, context)
}

/** E2E の相手の URL。`-Pandroid.testInstrumentationRunnerArguments.stand=http://10.0.2.2:18081` で渡す。無ければ null。 */
fun standUrl(): String? = InstrumentationRegistry.getArguments().getString("stand")

/** 押す前に見せておく長さ（ミリ秒）。`tools/e2e.sh` が画面を録画するときに渡す。 */
fun lingerMs(): Long = InstrumentationRegistry.getArguments().getString("lingerMs")?.toLong() ?: 0

/**
 * 待つ長さと、止まったとみなす長さを何倍にするか。KVM の無い機械のエミュレーターは、端末の数十分の1の速さしか出ない。
 * `-Pandroid.testInstrumentationRunnerArguments.pace=10` で渡す。実機では渡さない。
 */
val pace: Int get() = InstrumentationRegistry.getArguments().getString("pace")?.toInt() ?: 1

private fun stallLimits() = StallLimits().let { StallLimits(it.cameraMs * pace, it.encoderMs * pace) }

/**
 * E2E の相手があるときだけ、つなぐ先とログインとカメラ・マイクを差し替える。
 * GL・符号化・送信・API・コメント・前面サービス・画面は、出荷するものと同じ。相手が無い試験では、何も替えない。
 */
class StandApp : LiveCasterApp() {
    override fun createGraph(): AppGraph {
        val target = StandClient(standUrl() ?: return super.createGraph()).state()
        val directory = File(noBackupFilesDir, "stand").apply { deleteRecursively() }
        directory.mkdirs()
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default.limitedParallelism(1))
        val auth = FakeSignIn(token = target.accessToken)
        val data = LocalData(this, directory, File(directory, "recordings"), AndroidKeystoreKey("stand-secrets"))
        val assets = AssetStore(this, File(directory, "assets"), data.studio)
        return AppGraph(
            context = this,
            parts = DefaultLiveParts(this, auth, assets, data.studio, directory, target.youtube, SyntheticInputs(this, stallLimits = stallLimits())),
            device = AndroidDeviceMonitor(this),
            auth = auth,
            settings = DataStoreFactory.create(LightSettings, scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)) { File(directory, "settings.json") },
            keys = StreamKeyStore(File(directory, "stream-key"), AndroidKeystoreKey("stand-stream-key")),
            assets = assets,
            data = data,
            remote = RemoteConfigRepository(url = "", directory = directory, context = REMOTE_CONTEXT),
            feedback = FeedbackSender(""),
            foreground = ServiceForegroundHost(this),
            scope = scope,
            directory = directory,
            recordingDirectory = File(directory, "recordings"),
        )
    }

    /** エミュレーターの描画と符号化は CPU なので、いちばん軽い画質から始める。 */
    private object LightSettings : Serializer<AppSettings> by AppSettingsSerializer {
        override val defaultValue = AppSettings(consentVersion = Int.MAX_VALUE, quality = QualityTarget(Resolution.P480, 30, 1_500))
    }
}
