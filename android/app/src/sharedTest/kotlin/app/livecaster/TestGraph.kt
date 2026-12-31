package app.livecaster

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.os.ParcelFileDescriptor
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.test.junit4.ComposeContentTestRule
import androidx.compose.ui.unit.Density
import androidx.datastore.core.DataStoreFactory
import androidx.test.core.app.ApplicationProvider
import app.livecaster.auth.SignInSession
import app.livecaster.auth.SignInStep
import app.livecaster.core.Clock
import app.livecaster.core.net.LocalAddress
import app.livecaster.core.profile.NetworkKind
import app.livecaster.core.remote.Platform
import app.livecaster.core.remote.RemoteContext
import app.livecaster.core.youtube.AuthState
import app.livecaster.core.youtube.LiveApiError
import app.livecaster.core.youtube.LiveApiException
import app.livecaster.core.youtube.Secret
import app.livecaster.data.LocalData
import app.livecaster.device.DeviceMonitor
import app.livecaster.device.DeviceState
import app.livecaster.device.ProcessLoad
import app.livecaster.fake.FakeClock
import app.livecaster.fake.FakeLiveApi
import app.livecaster.fake.FakeLiveParts
import app.livecaster.fake.FakePublicChat
import app.livecaster.feedback.FeedbackSender
import app.livecaster.input.LocalNetworks
import app.livecaster.input.ScreenCapture
import app.livecaster.input.SpeechRecognition
import app.livecaster.input.SpeechSupport
import app.livecaster.live.ForegroundHost
import app.livecaster.remote.Downloader
import app.livecaster.remote.Fetched
import app.livecaster.remote.RemoteConfigRepository
import app.livecaster.store.AppSettings
import app.livecaster.store.AppSettingsSerializer
import app.livecaster.store.AssetStore
import app.livecaster.store.SecretKeySource
import app.livecaster.store.StreamKeyStore
import app.livecaster.ui.AppRoot
import app.livecaster.ui.AppViewModel
import app.livecaster.ui.LiveCasterTheme
import app.livecaster.ui.LocalPreview
import java.io.File
import java.io.IOException
import java.net.InetAddress
import java.nio.file.Files
import javax.crypto.KeyGenerator
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow

class FakeDevice : DeviceMonitor {
    override val state = MutableStateFlow(
        DeviceState(online = true, network = NetworkKind.WIFI, batteryC = 34f, batteryPercent = 82, charging = false),
    )
    override val networkChanges = MutableSharedFlow<Unit>(extraBufferCapacity = 1)
    var allowed = true

    override fun hasCameraAndMicrophone() = allowed

    override fun headroom(): Float? = null

    /** OS に断られ続ける端末。 */
    var brokenLoad = false

    override fun processLoad(): ProcessLoad {
        if (brokenLoad) throw SecurityException("断られた")
        return ProcessLoad(40f, 180)
    }
}

class FakeForeground : ForegroundHost {
    var allowed = true
    var running = false

    override suspend fun enter(): Boolean {
        running = allowed
        return allowed
    }

    override suspend fun leave() {
        running = false
    }

    override suspend fun allowScreen() = running && screenAllowed

    var screenAllowed = true
}

class FakeSpeech : SpeechRecognition {
    var support = SpeechSupport.NONE
    var downloads = 0
    val sessions = mutableListOf<Session>()

    inner class Session(val audio: ParcelFileDescriptor, val listener: SpeechRecognition.Listener) : AutoCloseable {
        var closed = false

        override fun close() {
            closed = true
        }
    }

    override suspend fun support() = support

    override fun download() {
        downloads++
    }

    override fun start(audio: ParcelFileDescriptor, listener: SpeechRecognition.Listener) = Session(audio, listener).also { sessions += it }
}

class FakeScreen : ScreenCapture {
    inner class Session(val withAudio: Boolean, val onStopped: () -> Unit) : ScreenCapture.Session {
        override fun createVideo() = error("仮のエンジンは開かない")

        override val audio = null
        var closed = false

        override fun close() {
            closed = true
        }
    }

    var opened: Session? = null

    override fun open(resultCode: Int, data: Intent?, withAudio: Boolean, onStopped: () -> Unit) =
        if (resultCode == Activity.RESULT_OK) Session(withAudio, onStopped).also { opened = it } else null
}

class FakeNetwork : LocalNetworks {
    var allowed = true
    var addresses = listOf(LocalAddress(InetAddress.getByName("192.168.1.20"), 24))

    override fun allowed() = allowed

    override fun addresses() = addresses
}

class FakeSignIn(initial: AuthState = AuthState.SIGNED_IN, private val token: String = "fake") : SignInSession {
    override val state = MutableStateFlow(initial)

    override suspend fun beginSignIn(): SignInStep {
        state.value = AuthState.SIGNED_IN
        return SignInStep.Done
    }

    /** 切り替えた回数。 */
    var switches = 0
        private set

    override suspend fun beginSwitch(): SignInStep {
        switches++
        return SignInStep.Done
    }

    override suspend fun finishSignIn(resultCode: Int, data: Intent?) = true

    override suspend fun accessToken(): Secret =
        if (state.value == AuthState.SIGNED_IN) Secret(token) else throw LiveApiException(LiveApiError.UNAUTHORIZED)

    override fun invalidate(token: Secret) = Unit

    override suspend fun signOut() {
        state.value = AuthState.SIGNED_OUT
    }
}

val REMOTE_CONTEXT = RemoteContext(Platform.ANDROID, "1.4.0", "TEST-1", 36)

/** 仮の部品で組んだアプリ。通信・カメラ・Keystore を使わない。 */
class TestApp(
    scope: CoroutineScope,
    io: CoroutineDispatcher,
    signIn: Boolean = false,
    remoteJson: String? = null,
    val clock: Clock = FakeClock(),
    val directory: File = Files.createTempDirectory("app").toFile(),
    publicChat: Boolean = false,
    /** 同意の画面そのものの試験だけ false にする。 */
    consented: Boolean = true,
    keys: SecretKeySource = KEY,
) {
    private val settingsFile = File(directory, "settings.json").also {
        if (consented && !it.exists()) it.writeText("""{"consentVersion": ${Int.MAX_VALUE}}""")
    }
    val context: Context = ApplicationProvider.getApplicationContext()
    val api = if (signIn) FakeLiveApi() else null
    val parts = FakeLiveParts(clock, scope, api, publicChat = if (publicChat) FakePublicChat() else null)

    /** ギフトの絵として返すもの。null なら取れない。 */
    var picture: ByteArray? = null
    val device = FakeDevice()
    val foreground = FakeForeground()
    val auth = if (signIn) FakeSignIn() else null
    val network = FakeNetwork()
    val screen = FakeScreen()
    val speech = FakeSpeech()
    val data = LocalData(context, directory, File(directory, "recordings"), keys, io, clock::epochMs)

    /** 「この端末のデータを消す」を呼ばれた回数。 */
    var erased = 0
    val graph = AppGraph(
        context = context,
        parts = parts,
        device = device,
        auth = auth,
        settings = DataStoreFactory.create(AppSettingsSerializer, scope = scope) { settingsFile },
        keys = StreamKeyStore(File(directory, "stream-key"), keys, io),
        assets = AssetStore(context, File(directory, "assets"), data.studio, io),
        data = data,
        remote = RemoteConfigRepository(
            url = if (remoteJson == null) "" else "https://example.invalid/config.json",
            directory = directory,
            context = REMOTE_CONTEXT,
            downloader = Downloader { _, _, _ -> Fetched.Fresh(remoteJson?.encodeToByteArray() ?: throw IOException(), null) },
            io = io,
        ),
        feedback = FeedbackSender(""),
        foreground = foreground,
        scope = scope,
        directory = directory,
        recordingDirectory = File(directory, "recordings"),
        io = io,
        network = network,
        screenCapture = screen,
        speech = speech,
        companionPorts = listOf(0),
        images = Downloader { _, _, _ -> Fetched.Fresh(picture ?: throw IOException(), null) },
        eraseApp = { true.also { erased++ } },
    )

    /** 終える処理を通らずにプロセスが消えたときの、端末に残っているもの。 */
    fun leftBehind(): File = Files.createTempDirectory("again").toFile().also { directory.copyRecursively(it, overwrite = true) }

    suspend fun change(transform: (AppSettings) -> AppSettings) {
        graph.settings.updateData(transform)
    }

    companion object {
        private val secret = KeyGenerator.getInstance("AES").apply { init(256) }.generateKey()
        val KEY = app.livecaster.store.SecretKeySource { secret }
    }
}

/** カメラの代わりの、屋外の景色に見立てた絵。 */
fun ComposeContentTestRule.showApp(model: AppViewModel, fontScale: Float = 1f) = setContent {
    LiveCasterTheme {
        CompositionLocalProvider(
            LocalDensity provides Density(LocalDensity.current.density, fontScale),
            LocalPreview provides { _, modifier ->
                Box(modifier.background(Brush.verticalGradient(0f to Color(0xFF8FC3E8), 0.45f to Color(0xFFE9DFC8), 0.5f to Color(0xFF7C8B62), 1f to Color(0xFF3F4A35))))
            },
        ) { AppRoot(model) }
    }
}
