package app.livecaster.live

import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import android.os.SystemClock
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import app.livecaster.LiveCasterApp
import app.livecaster.MainActivity
import app.livecaster.R
import app.livecaster.core.chat.ChatEvent
import app.livecaster.core.remote.Feature
import app.livecaster.input.FloatingControls
import app.livecaster.stream.PublishState
import app.livecaster.ui.body
import app.livecaster.ui.headline
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.flatMapLatest
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** 配信中、画面が消えてもカメラとマイクを使い続けるための前面サービス。配信の中身は [LiveController] が持つ。 */
class LiveService : Service() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val controller by lazy { (application as LiveCasterApp).graph.controller }
    private val notifications by lazy { getSystemService(NotificationManager::class.java) }
    private var wakeLock: PowerManager.WakeLock? = null
    private var sharesScreen = false
    private val floating by lazy {
        FloatingControls(this, onMute = controller::toggleMute, onHide = { screen.hide(!screen.state.value.hidden) })
    }
    private val screen by lazy { (application as LiveCasterApp).graph.screenShare }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_START -> begin()
            ACTION_TOGGLE_MUTE -> controller.toggleMute()
            // 途中で落ちたあと、OS がサービスだけを起こし直した。裏からはカメラを開けないので、開いてもらう。
            null -> {
                notifications.notify(INTERRUPTED_ID, interrupted())
                stopSelf()
            }
        }
        return START_STICKY
    }

    /** 30 より前の OS では、カメラとマイクの種類は [ServiceCompat] が外してから渡す。 */
    @SuppressLint("InlinedApi")
    private fun begin() {
        createChannels(this)
        notifications.cancel(INTERRUPTED_ID)
        try {
            enterForeground()
        } catch (e: RuntimeException) {
            // 許可を外された・画面が裏に回った直後（SecurityException・ForegroundServiceStartNotAllowedException）。
            Log.w(TAG, "前面サービスを始められない: ${e.javaClass.simpleName}")
            controller.onForegroundRefused()
            stopSelf()
            return
        }
        inForeground = true
        running = this
        if (leaveRequested) {
            stopSelf()
            return
        }
        if (wakeLock == null) {
            wakeLock = getSystemService(PowerManager::class.java)
                .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "livecaster:live")
                .apply { setReferenceCounted(false) }
            scope.launch {
                while (true) {
                    // 期限つきで取り、延ばし続ける。サービスが異常に終わっても、電池を使い続けない。
                    wakeLock?.acquire(WAKE_LOCK_MS)
                    delay(WAKE_LOCK_MS / 2)
                }
            }
            scope.launch {
                controller.status.map { it.toNotice() }.distinctUntilChanged().collect {
                    notifications.notify(LIVE_ID, live(it))
                }
            }
            scope.launch {
                val graph = (application as LiveCasterApp).graph
                combine(screen.state, controller.status, graph.visible, floatingComments()) { sharing, status, visible, comments ->
                    FloatingControls.Shown(status.audio.micMuted, sharing.hidden, comments).takeIf { sharing.running && !visible }
                }.distinctUntilChanged().collect(floating::show)
            }
        }
    }

    /** 操作ボタンの下に浮かべるコメント。選んでいない・コメントを読んでいないあいだは空。 */
    @OptIn(ExperimentalCoroutinesApi::class)
    private fun floatingComments(): Flow<List<FloatingControls.Comment>> {
        val graph = (application as LiveCasterApp).graph
        val chat = graph.parts.chat ?: return flowOf(emptyList())
        return combine(graph.settings.data, controller.status, controller.remote) { settings, status, config ->
            settings.floatingComments && status.chatId != null && config.isOn(Feature.CHAT)
        }.distinctUntilChanged().flatMapLatest { on ->
            if (on) chat.display.map { it.events.floating() } else flowOf(emptyList())
        }
    }

    private fun enterForeground() {
        // Android 10 には、カメラとマイクの種類がまだ無い。
        var types = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            ServiceInfo.FOREGROUND_SERVICE_TYPE_CAMERA or ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
        } else {
            0
        }
        if (sharesScreen) types = types or ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION
        ServiceCompat.startForeground(this, LIVE_ID, live(controller.status.value.toNotice()), types)
    }

    /**
     * 画面を写す種類を足す。写し終えても、配信が終わるまで外さない。裏に回っているときに種類を変え直すと、
     * カメラとマイクの分まで OS に断られて、配信ごと止まりかねないため。
     */
    private fun allowScreen(): Boolean {
        if (sharesScreen) return true
        sharesScreen = true
        return try {
            enterForeground()
            true
        } catch (e: RuntimeException) {
            Log.w(TAG, "画面を写す種類を足せない: ${e.javaClass.simpleName}")
            sharesScreen = false
            false
        }
    }

    override fun onDestroy() {
        inForeground = false
        running = null
        scope.cancel()
        floating.show(null)
        wakeLock?.takeIf { it.isHeld }?.release()
        wakeLock = null
        super.onDestroy()
    }

    /** 通知に出すことだけ。毎秒変わるものを入れない（通知の更新は回数に上限がある）。 */
    private data class Notice(val text: String, val sinceMs: Long?, val muted: Boolean)

    private fun LiveStatus.toNotice() = Notice(
        text = when {
            stage == Stage.STARTING -> "接続しています"
            stage == Stage.ENDING -> "終了しています"
            publish is PublishState.Live -> if (audio.micMuted) "配信中・マイクは切れています" else "配信中"
            else -> "回線が切れました。つなぎ直しています"
        },
        sinceMs = startedAtMs,
        muted = micMuted,
    )

    private fun live(notice: Notice): Notification {
        val builder = NotificationCompat.Builder(this, LIVE_CHANNEL)
            .setSmallIcon(R.drawable.ic_live)
            .setContentTitle(notice.text)
            .setContentIntent(openApp(this))
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
        val since = notice.sinceMs
        if (since != null) {
            builder.setUsesChronometer(true)
                .setShowWhen(true)
                .setWhen(System.currentTimeMillis() - (SystemClock.elapsedRealtime() - since))
                .addAction(0, if (notice.muted) "マイクを入れる" else "マイクを切る", toggleMute())
        }
        return builder.build()
    }

    private fun interrupted(): Notification {
        createChannels(this)
        return NotificationCompat.Builder(this, ALERT_CHANNEL)
            .setSmallIcon(R.drawable.ic_live)
            .setContentTitle("配信が止まりました")
            .setContentText("タップすると続きから配信できます")
            .setContentIntent(openApp(this))
            .setAutoCancel(true)
            .setCategory(NotificationCompat.CATEGORY_ERROR)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .build()
    }

    private fun toggleMute(): PendingIntent = PendingIntent.getService(
        this,
        1,
        Intent(this, LiveService::class.java).setAction(ACTION_TOGGLE_MUTE),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
    )

    companion object {
        private const val TAG = "LiveService"
        private const val ACTION_START = "app.livecaster.action.START"
        private const val ACTION_TOGGLE_MUTE = "app.livecaster.action.TOGGLE_MUTE"
        private const val LIVE_CHANNEL = "live"
        private const val ALERT_CHANNEL = "alert"
        private const val LIVE_ID = 1
        private const val INTERRUPTED_ID = 2
        private const val WAKE_LOCK_MS = 10 * 60_000L

        private fun openApp(context: Context): PendingIntent = PendingIntent.getActivity(
            context,
            0,
            Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE,
        )

        private fun createChannels(context: Context) {
            context.getSystemService(NotificationManager::class.java).createNotificationChannels(
                listOf(
                    // 音と振動は配信に入ってしまうので鳴らさない。
                    NotificationChannel(LIVE_CHANNEL, "配信中の表示", NotificationManager.IMPORTANCE_LOW),
                    NotificationChannel(ALERT_CHANNEL, "配信が止まったとき", NotificationManager.IMPORTANCE_HIGH),
                ),
            )
        }

        // どちらも主スレッドだけで読み書きする。
        private var inForeground = false
        private var leaveRequested = false

        @SuppressLint("StaticFieldLeak") // [onDestroy] で外す。
        private var running: LiveService? = null

        internal fun allowScreen(): Boolean = running?.allowScreen() == true

        internal fun start(context: Context) {
            leaveRequested = false
            context.startForegroundService(Intent(context, LiveService::class.java).setAction(ACTION_START))
        }

        /** 起動を頼んだ直後に止めると、OS は「前面に出なかった」とみなしてアプリを落とす。前面に出るのを待って止める。 */
        internal fun stop(context: Context) {
            leaveRequested = true
            if (inForeground) context.stopService(Intent(context, LiveService::class.java))
        }
    }
}

/** 名前と本文のある、新しいものから数件。古い順。 */
internal fun List<ChatEvent>.floating(): List<FloatingControls.Comment> = asReversed().asSequence()
    .mapNotNull { event ->
        val author = event.authorOrNull ?: return@mapNotNull null
        val text = listOfNotNull(event.headline(), event.body()).filter(String::isNotBlank).joinToString(" ")
        FloatingControls.Comment(author.displayName, text, support = event is ChatEvent.Support)
    }
    .take(FloatingControls.MAX_COMMENTS).toList().asReversed()

class ServiceForegroundHost(private val context: Context) : ForegroundHost {
    override suspend fun enter(): Boolean = withContext(Dispatchers.Main.immediate) {
        try {
            LiveService.start(context)
            true
        } catch (_: IllegalStateException) {
            // ForegroundServiceStartNotAllowedException（Android 12 から）もこの仲間。
            false
        } catch (_: SecurityException) {
            false
        }
    }

    override suspend fun leave() = withContext(Dispatchers.Main.immediate) { LiveService.stop(context) }

    override suspend fun allowScreen() = withContext(Dispatchers.Main.immediate) { LiveService.allowScreen() }
}
