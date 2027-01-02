package app.livecaster.ui

import android.content.Intent
import android.content.IntentSender
import android.net.Uri
import android.provider.OpenableColumns
import androidx.compose.runtime.mutableStateListOf
import androidx.core.net.toUri
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import app.livecaster.AppGraph
import app.livecaster.auth.SignInSession
import app.livecaster.auth.SignInStep
import app.livecaster.core.chat.ChatAuthor
import app.livecaster.core.chat.ChatEvent
import app.livecaster.core.profile.ProfileStore
import app.livecaster.core.profile.StreamProfile
import app.livecaster.core.remote.Feature
import app.livecaster.core.scene.CameraFacing
import app.livecaster.core.scene.EffectSettings
import app.livecaster.core.scene.Layer
import app.livecaster.core.scene.Orientation
import app.livecaster.core.scene.Scene
import app.livecaster.core.scene.SceneCollection
import app.livecaster.core.youtube.AuthState
import app.livecaster.core.youtube.Broadcast
import app.livecaster.core.youtube.LiveApiError
import app.livecaster.core.youtube.LiveApiException
import app.livecaster.core.youtube.MyChannel
import app.livecaster.feedback.Feedback
import app.livecaster.data.StoreProblem
import app.livecaster.legal.LegalDocument
import app.livecaster.live.Moderation
import app.livecaster.live.Restriction
import app.livecaster.live.Stage
import app.livecaster.live.StartRequest
import app.livecaster.remote.Material
import app.livecaster.remote.RemoteConfig
import app.livecaster.scene.SceneUpdate
import app.livecaster.scene.activeFor
import app.livecaster.scene.newId
import app.livecaster.scene.withScene
import app.livecaster.scene.withoutAsset
import app.livecaster.store.AppSettings
import app.livecaster.store.Asset
import app.livecaster.store.BgmChoice
import app.livecaster.store.BgmTrack
import app.livecaster.store.Destination
import app.livecaster.store.ImportFailure
import app.livecaster.store.ImportResult
import app.livecaster.store.OpenSession
import app.livecaster.store.Recap
import app.livecaster.store.SoundSettings
import app.livecaster.store.StreamKeyStore
import app.livecaster.store.save
import app.livecaster.safetyNet
import java.io.File
import java.io.IOException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

sealed interface Screen {
    data object Home : Screen

    data object Comments : Screen

    data object Restrictions : Screen

    /** 枠の設定（F-31）。 */
    data object BroadcastSetup : Screen

    /** 予約した配信（F-31）。 */
    data object Planned : Screen

    data object Scenes : Screen

    data class SceneEditor(val sceneId: String) : Screen

    /** 取り込んだ素材（F-36）。 */
    data object Library : Screen

    data object Settings : Screen

    data object Notices : Screen

    data object SendFeedback : Screen

    data object Recaps : Screen

    data class RecapDetail(val id: String) : Screen

    data object Licenses : Screen

    data class Legal(val document: LegalDocument) : Screen

    data object Revoke : Screen

    data object ExternalCamera : Screen

    data object ScreenShare : Screen

    data object Companion : Screen

    data object CompanionRemote : Screen
}

/** ログインしているチャンネルと、続きから配信できる枠。 */
data class AccountState(
    val channel: MyChannel? = null,
    val active: List<Broadcast> = emptyList(),
    val loading: Boolean = false,
    val problem: String? = null,
)

class AppViewModel(val graph: AppGraph) :
    // 画面の操作の失敗で、裏で続いている配信まで落とさない。
    ViewModel(CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate + safetyNet("AppViewModel"))) {
    val controller = graph.controller
    val status = controller.status
    val device = graph.device.state
    val chat = graph.parts.chat
    val capabilities get() = graph.parts.engine.capabilities
    val moderation: Moderation? = graph.parts.liveApi?.let { api -> chat?.let { Moderation(api, it, graph.parts.clock) } }

    /** 枠の設定・広告・管理者・履歴・ログインなしのコメント。 */
    val studio = StudioModel(graph, viewModelScope, ::say)

    /** ログインの設定が無い版では、画面にログインを出さない。 */
    val canSignIn = graph.auth != null && graph.parts.liveApi != null

    /** 枠を作る・題を変えるところまで、このアプリでできる。 */
    val canUseAccount get() = canSignIn && isOn(Feature.BROADCAST_API)

    /** 配信キーで配信しているときに、公開の配信のコメントを読める版か（F-35）。 */
    val canReadPublicChat get() = graph.parts.publicChat != null && isOn(Feature.PUBLIC_CHAT) && isOn(Feature.CHAT)

    val settings: StateFlow<AppSettings?> = graph.settings.data.stateIn(viewModelScope, SharingStarted.Eagerly, null)

    /** プライバシーポリシーと利用規約に同意しているか。読めるまでは null。 */
    val consented: StateFlow<Boolean?> = graph.consent.given.stateIn(viewModelScope, SharingStarted.Eagerly, null)

    /** 配信中は変わらない。 */
    val remote = controller.remote
    val scenes = graph.scenes.collection
    val recaps = graph.history.recaps

    private val stack = mutableStateListOf<Screen>(Screen.Home)
    val screen: Screen get() = stack.last()

    private val messageState = MutableStateFlow<String?>(null)

    /** 操作の結果を短く知らせる。 */
    val message: StateFlow<String?> = messageState.asStateFlow()

    private val accountState = MutableStateFlow(AccountState())
    val account: StateFlow<AccountState> = accountState.asStateFlow()
    val authState: StateFlow<AuthState> = graph.auth?.state ?: MutableStateFlow(AuthState.SIGNED_OUT)

    private val interruptedState = MutableStateFlow<OpenSession?>(null)
    val interrupted: StateFlow<OpenSession?> = interruptedState.asStateFlow()

    private val profileState = MutableStateFlow<StreamProfile?>(null)
    val profile: StateFlow<StreamProfile?> = profileState.asStateFlow()

    /** 編集中の場面。画面の向きが変わっても失わないように、ここに持つ。 */
    val editor = SceneDraft()

    init {
        viewModelScope.launch { checkInterrupted() }
        viewModelScope.launch { tellOnce(graph.history.problems, StoreProblem::textForHistory) }
        viewModelScope.launch { tellOnce(graph.data.studio.problems, StoreProblem::textForScenes) }
        viewModelScope.launch {
            // 配信が終わったら、止めた人の一覧を残さない。
            status.map { it.stage }.distinctUntilChanged().collect {
                if (it == Stage.PREPARING) {
                    moderation?.clear()
                    // 隠した人は、配信が終わったら忘れる。
                    chat?.run { hidden.value.forEach { showAuthor(it.channelId) } }
                    studio.broadcastEnded()
                }
            }
        }
        viewModelScope.launch {
            // 同意の前には、チャンネルを読みに行かない。
            graph.consent.await()
            authState.collect { if (it == AuthState.SIGNED_IN) refreshAccount() else forgetAccount() }
        }
    }

    fun consent() {
        viewModelScope.launch {
            graph.consent.give()
            home()
        }
    }

    private suspend fun checkInterrupted() {
        interruptedState.value = controller.interrupted()
    }

    /** 保存できないことを、アプリを開くたびに1回だけ知らせる。配信は続いている。 */
    private suspend fun tellOnce(problems: Flow<Set<StoreProblem>>, text: (StoreProblem) -> String?) {
        val told = mutableSetOf<StoreProblem>()
        problems.collect { all -> all.filter(told::add).firstNotNullOfOrNull(text)?.let(::say) }
    }

    fun isOn(feature: Feature) = remote.value.isOn(feature)

    // ---- 画面の行き来

    fun open(screen: Screen) {
        if (stack.last() != screen) stack.add(screen)
    }

    fun back() {
        if (stack.size > 1) stack.removeAt(stack.lastIndex)
    }

    fun home() {
        while (stack.size > 1) stack.removeAt(stack.lastIndex)
    }

    fun say(text: String) {
        messageState.value = text
    }

    fun messageShown() {
        messageState.value = null
    }

    // ---- 設定

    fun change(transform: (AppSettings) -> AppSettings) {
        viewModelScope.launch { save(transform) }
    }

    private suspend fun save(transform: (AppSettings) -> AppSettings) {
        if (!graph.settings.save(transform)) say(NOT_SAVED)
    }

    /** 端末の空きが無いときも落とさない。残せたら true。 */
    private suspend fun saveProfile(write: suspend (ProfileStore) -> Unit): Boolean {
        val store = graph.parts.profileStore
        val saved = try {
            write(store)
            true
        } catch (_: IOException) {
            say(NOT_SAVED)
            false
        }
        profileState.value = store.load()
        return saved
    }

    fun setOrientation(orientation: Orientation) {
        viewModelScope.launch {
            save { it.copy(orientation = orientation) }
            graph.scenes.update { it.activeFor(orientation) }
            controller.openPreview()
        }
    }

    fun setEffects(effects: EffectSettings) = change { it.copy(effects = effects) }

    /** 使えない形なら false。 */
    suspend fun saveStreamKey(input: String): Boolean {
        val key = StreamKeyStore.normalize(input) ?: return false
        if (!graph.keys.save(key)) {
            say(NOT_SAVED)
            return true
        }
        save { it.copy(destination = Destination.STREAM_KEY) }
        say("配信キーを保存しました")
        return true
    }

    /** 許可の画面から戻ったとき。 */
    fun shareScreen(resultCode: Int, data: Intent?) {
        // 断ったのは本人なので、何も知らせない。
        if (data == null) return
        viewModelScope.launch {
            val started = graph.screenShare.start(resultCode, data, withAudio = settings.value?.screenAudio == true)
            if (started) home() else say("画面を映せませんでした")
        }
    }

    fun useScreenScene() {
        viewModelScope.launch {
            graph.screenShare.useScene()
            home()
        }
    }

    /** 背面か前面のカメラを映す。 */
    fun useCamera(facing: CameraFacing) {
        viewModelScope.launch { graph.screenShare.useCamera(facing) }
    }

    fun screenAsked() {
        graph.screenShare.askedAt = status.value.startedAtMs
    }

    /** こちらから尋ねるのは、1回の配信で1度だけ。断った人や、やめた人に、くり返し尋ねない。 */
    fun mayAskForScreen(): Boolean = status.value.startedAtMs.let { it != null && it != graph.screenShare.askedAt }

    /** 外部カメラの機器に打ち込む合言葉。 */
    val externalCameraKey: StateFlow<String?> = graph.data.secrets.externalCameraKey

    /** 合言葉は、はじめて使うときに作る。 */
    fun setExternalCamera(on: Boolean) {
        viewModelScope.launch {
            if (on && externalCameraKey.value == null && !graph.renewCameraKey()) say(NOT_SAVED) else save { it.copy(externalCamera = on) }
        }
    }

    fun renewCameraKey() {
        viewModelScope.launch { if (!graph.renewCameraKey()) say(NOT_SAVED) }
    }

    fun deleteStreamKey() {
        viewModelScope.launch { graph.keys.clear() }
    }

    fun changeBgm(transform: (BgmChoice) -> BgmChoice) = change { it.copy(bgm = transform(it.bgm)) }

    fun changeSound(transform: (SoundSettings) -> SoundSettings) = change { it.copy(sound = transform(it.sound)) }

    /** 曲を並びの後ろに足す。 */
    fun addBgm(uris: List<Uri>) {
        if (uris.isEmpty()) return
        viewModelScope.launch {
            val resolver = graph.context.contentResolver
            val tracks = withContext(Dispatchers.IO) {
                uris.mapNotNull { uri ->
                    try {
                        // 次に開いたときも読めるように、許可を残してもらう。
                        resolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        val name = resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
                            if (it.moveToFirst()) it.getString(0) else null
                        }
                        BgmTrack(uri.toString(), name?.substringBeforeLast('.') ?: "曲")
                    } catch (_: RuntimeException) {
                        // 許可が無いときのほか、選んだ先のアプリが、中の失敗をそのまま投げてくることがある。
                        null
                    }
                }
            }
            if (tracks.size < uris.size) say(if (tracks.isEmpty()) "この曲は使えません" else "使えない曲がありました")
            if (tracks.isNotEmpty()) {
                save { it.copy(bgm = it.bgm.copy(tracks = (it.bgm.tracks + tracks).distinctBy(BgmTrack::uri).take(MAX_BGM_TRACKS))) }
            }
        }
    }

    fun removeBgm(tracks: List<BgmTrack>) {
        changeBgm { it.copy(tracks = it.tracks - tracks.toSet()) }
        tracks.forEach {
            try {
                graph.context.contentResolver.releasePersistableUriPermission(it.uri.toUri(), Intent.FLAG_GRANT_READ_URI_PERMISSION)
            } catch (_: SecurityException) {
                // もう許可が無い。
            }
        }
    }

    fun loadProfile() {
        viewModelScope.launch { profileState.value = graph.parts.profileStore.load() }
    }

    fun setPersonalize(on: Boolean) {
        viewModelScope.launch {
            saveProfile { it.save(it.load().copy(enabled = on)) }
            controller.openPreview()
        }
    }

    fun resetProfile() {
        viewModelScope.launch {
            val saved = saveProfile { it.reset() }
            controller.openPreview()
            if (saved) say("学んだ内容を消しました")
        }
    }

    // ---- アカウント

    /** 同意の画面が要るときだけ [openConsent] を呼ぶ。 */
    fun signIn(openConsent: (IntentSender) -> Unit) = openSignIn(openConsent) { beginSignIn() }

    /** 使うチャンネルを選び直す。やめたら、いまのチャンネルのまま。 */
    fun switchAccount(openConsent: (IntentSender) -> Unit) {
        // 配信中に替えると、いまの枠を操作できなくなる。
        if (status.value.stage == Stage.PREPARING) openSignIn(openConsent) { beginSwitch() } else say("配信を終えてから切り替えてください")
    }

    private fun openSignIn(openConsent: (IntentSender) -> Unit, begin: suspend SignInSession.() -> SignInStep) {
        val auth = graph.auth ?: return
        viewModelScope.launch {
            when (val step = auth.begin()) {
                SignInStep.Done -> signedIn()
                is SignInStep.NeedsConsent -> openConsent(step.sender)
                SignInStep.Unavailable -> say("ログインできませんでした")
            }
        }
    }

    fun signInFinished(resultCode: Int, data: Intent?) {
        val auth = graph.auth ?: return
        viewModelScope.launch {
            if (auth.finishSignIn(resultCode, data)) signedIn() else if (authState.value != AuthState.SIGNED_IN) say("ログインしていません")
        }
    }

    private suspend fun signedIn() {
        // 別のチャンネルになっていることがある。前のものを出したままにしない。
        forgetAccount()
        studio.accountChanged()
        save { it.copy(destination = Destination.ACCOUNT) }
        graph.history.accountChanged()
        refreshAccount()
    }

    fun signOut() {
        viewModelScope.launch {
            // 先に消す。Google の側の許可を外すのは、通信できないと長くかかる。
            forgetAccount()
            val erased = controller.forgetAccount()
            graph.auth?.signOut()
            studio.accountChanged()
            save { it.copy(destination = Destination.STREAM_KEY) }
            checkInterrupted()
            if (!erased) say(NOT_ERASED)
        }
    }

    private var accountJob: Job? = null

    /** 読みかけの返事を捨てる。ログアウトしたあと・切り替えたあとに、前のチャンネルが戻らないように。 */
    private fun forgetAccount() {
        accountJob?.cancel()
        accountState.value = AccountState()
    }

    fun refreshAccount() {
        val api = graph.parts.liveApi ?: return
        accountJob?.cancel()
        accountJob = viewModelScope.launch {
            accountState.update { it.copy(loading = true, problem = null) }
            accountState.value = try {
                val channel = api.myChannel()
                // 前と違うチャンネルなら、前のチャンネルの配信の題や数を、ここで消す。
                graph.history.channelVerified(channel)
                if (interruptedState.value != null) checkInterrupted()
                AccountState(channel = channel, active = api.activeBroadcasts()).also {
                    graph.scope.launch { graph.broadcasts.sweep() }
                }
            } catch (e: LiveApiException) {
                AccountState(
                    channel = accountState.value.channel,
                    problem = when (e.error) {
                        LiveApiError.QUOTA_EXCEEDED, LiveApiError.RATE_LIMITED -> "今日は YouTube の上限に達しました。配信キーなら配信できます。"
                        LiveApiError.UNAUTHORIZED -> "ログインし直してください。"
                        LiveApiError.LIVE_NOT_ENABLED -> "YouTube でライブ配信を有効にしてください。"
                        else -> "YouTube につながりません。"
                    },
                )
            }
        }
    }

    // ---- 配信

    /** 選ぶまでは、ログインできる版ではログインを先に見せる。ログインの無い版では、いつも配信キー。 */
    fun destination(settings: AppSettings): Destination = when {
        !canUseAccount -> Destination.STREAM_KEY
        else -> settings.destination ?: Destination.ACCOUNT
    }

    /** 足りない設定があれば false。足りていれば始める。 */
    fun start(): Boolean {
        val now = settings.value ?: return false
        val request = when (destination(now)) {
            Destination.STREAM_KEY -> if (graph.keys.hasKey.value) StartRequest.StreamKey else return false
            Destination.ACCOUNT -> {
                val kids = now.madeForKids
                if (authState.value != AuthState.SIGNED_IN || now.title.isBlank() || kids == null) return false
                StartRequest.NewBroadcast(now.title.trim(), now.privacy, kids, now.setup, graph.thumbnails.file(now.thumbnail))
            }
        }
        controller.start(request)
        return true
    }

    fun continueFrom(broadcast: Broadcast) = controller.start(StartRequest.Continue(broadcast.id))

    /** 途中で落ちた配信を、同じ送り先で続ける。 */
    fun continueInterrupted() {
        val session = interruptedState.value ?: return
        interruptedState.value = null
        viewModelScope.launch {
            controller.keepInterrupted(session)
            save { it.copy(orientation = session.orientation) }
            controller.start(session.broadcastId?.let(StartRequest::Continue) ?: StartRequest.StreamKey)
        }
    }

    fun discardInterrupted() {
        val session = interruptedState.value ?: return
        interruptedState.value = null
        viewModelScope.launch { controller.keepInterrupted(session) }
    }

    // ---- コメント

    fun pin(event: ChatEvent) {
        val hub = chat ?: return
        if (!hub.pin(event.id)) {
            say("このコメントは固定できません")
        } else if (scenes.value.active.layers.none { it is Layer.PinnedComment && it.visible }) {
            // 置き場所の無い場面では映像に出ない。その場で足して、固定したのに出ない状態を作らない。
            viewModelScope.launch {
                graph.scenes.update { it.withScene(it.active.withPinnedComment()) }
            }
        }
    }

    /** [onDone] は、送れても送れなくても呼ぶ。送れなかったときは、書いた字を残す。 */
    fun send(text: String, onSent: () -> Unit, onDone: () -> Unit) = moderate("送れませんでした") { chatId ->
        send(chatId, text).also {
            if (it) onSent()
            onDone()
        }
    }

    fun deleteComment(event: ChatEvent) = moderate("非表示にできませんでした") {
        delete(event).also { if (it && event is ChatEvent.Text) controller.notSpam(event) }
    }

    fun restrict(author: ChatAuthor, durationSec: Long?) = moderate("変えられませんでした") { chatId ->
        restrict(chatId, author, durationSec)
    }

    /** この端末と配信の画面にだけ出さない。YouTube には何もしない。 */
    fun hide(author: ChatAuthor) {
        chat?.hideAuthor(author)
        say("隠しました。「コメントの管理」から戻せます")
    }

    fun release(restriction: Restriction) = moderate("解除できませんでした") { release(restriction) }

    private fun moderate(failure: String, action: suspend Moderation.(chatId: String) -> Boolean) {
        val moderation = moderation ?: return
        val chatId = status.value.broadcast?.liveChatId ?: return
        viewModelScope.launch { if (!moderation.action(chatId)) say(failure) }
    }

    // ---- 場面

    fun changeScenes(transform: (SceneCollection) -> SceneCollection) {
        viewModelScope.launch {
            when (graph.scenes.update(transform)) {
                SceneUpdate.DONE -> Unit
                SceneUpdate.REJECTED -> say("これ以上は置けません")
                SceneUpdate.NOT_SAVED -> say("保存できませんでした。空き容量を確かめてください")
            }
        }
    }

    fun selectScene(id: String) = changeScenes { it.copy(activeSceneId = id) }

    fun addScene(name: String, orientation: Orientation) {
        val scene = Scene(id = newId(), name = name, orientation = orientation)
        viewModelScope.launch {
            graph.scenes.update { it.withScene(scene) }
            edit(scene.id)
        }
    }

    fun edit(sceneId: String) {
        val scene = scenes.value.scenes.firstOrNull { it.id == sceneId } ?: return
        editor.open(scene)
        open(Screen.SceneEditor(sceneId))
    }

    fun saveScene() {
        val draft = editor.scene ?: return
        changeScenes { it.withScene(draft) }
        back()
    }

    // ---- 素材

    val assets = graph.assets.assets

    private val importingState = MutableStateFlow(false)

    /** 動画などを写しているあいだ true。 */
    val importing: StateFlow<Boolean> = importingState.asStateFlow()

    fun importImage(uri: Uri, onReady: (String) -> Unit) = import(onReady, "この画像は使えません") { graph.assets.importImage(uri) }

    fun importMaterial(material: Material, onReady: (String) -> Unit) = import(onReady, "素材を取れませんでした") {
        graph.remote.material(material)?.let { graph.assets.importImage(it, material.name) } ?: ImportResult.Failed(ImportFailure.UNREADABLE)
    }

    fun importSound(uri: Uri, onReady: (String) -> Unit) = import(onReady, "この音は使えません") { graph.assets.importSound(uri) }

    /** 順に流すもの（F-22）。選んだ順に、1つずつ写す。 */
    fun importMany(uris: List<Uri>, onReady: (String) -> Unit) {
        viewModelScope.launch {
            importingState.value = true
            uris.forEach { report(graph.assets.importAny(it), onReady, "読めないものがありました") }
            importingState.value = false
        }
    }

    private fun import(onReady: (String) -> Unit, failure: String, body: suspend () -> ImportResult) {
        viewModelScope.launch {
            importingState.value = true
            report(body(), onReady, failure)
            importingState.value = false
        }
    }

    private fun report(result: ImportResult, onReady: (String) -> Unit, failure: String) = when (result) {
        is ImportResult.Done -> {
            if (result.stilled) say("大きい画像なので、動かさずに使います")
            onReady(result.id)
        }
        is ImportResult.Failed -> say(
            when (result.cause) {
                ImportFailure.UNREADABLE -> failure
                ImportFailure.TOO_LARGE -> "大きすぎて使えません"
                ImportFailure.NO_SPACE -> "空き容量が足りません"
            },
        )
    }

    /** 素材を消す。使っている場面からも外す（F-36）。 */
    fun deleteAsset(asset: Asset) {
        viewModelScope.launch {
            val update = graph.scenes.update { it.withoutAsset(asset.id) }
            if (update == SceneUpdate.REJECTED) {
                say("消せませんでした")
                return@launch
            }
            save { if (it.standbyImageId == asset.id) it.copy(standbyImageId = null) else it }
            if (!graph.assets.remove(asset.id)) say("消せませんでした")
        }
    }

    /** 待機の絵を選ぶ（F-28）。null なら決まった文字に戻す。 */
    fun setStandbyImage(assetId: String?) = change { it.copy(standbyImageId = assetId) }

    // ---- まとめ

    /** 計測の記録を [uri] に書き出す。 */
    fun exportRecord(recap: Recap, uri: Uri) {
        viewModelScope.launch {
            val done = withContext(Dispatchers.IO) {
                try {
                    graph.context.contentResolver.openOutputStream(uri, "wt")?.use { graph.parts.sessionLogs.export(recap.id, it) } != null
                } catch (_: IOException) {
                    false
                } catch (_: RuntimeException) {
                    // 許可が無いときのほか、保存先のアプリが、中の失敗をそのまま投げてくることがある。
                    false
                }
            }
            say(if (done) "書き出しました" else "書き出せませんでした")
        }
    }

    fun saveToGallery(files: List<File>) {
        viewModelScope.launch {
            val saved = files.filter { Gallery.save(graph.context, it) }
            graph.history.savedToGallery(saved)
            say(if (saved.size == files.size) "ギャラリーに保存しました" else "保存できない録画がありました")
        }
    }

    fun deleteRecap(recap: Recap) {
        viewModelScope.launch {
            withContext(Dispatchers.IO) { recap.recordings.forEach { File(it).delete() } }
            graph.parts.sessionLogs.delete(recap.id)
            graph.history.remove(recap.id)
        }
        back()
    }

    fun closeLeftOpen(recap: Recap) {
        viewModelScope.launch { say(if (controller.completeLeftOpen(recap)) "YouTube の配信を終えました" else "まだ終えられません") }
    }

    // ---- この端末のデータ（仕様8章）

    /** 過去の配信を開いた。開いたままにしていたアプリでも、期限の過ぎたものを見せない。 */
    fun refreshRecaps() {
        viewModelScope.launch { controller.forgetExpired() }
    }

    /** ログインはそのままで、YouTube から受け取ったものだけを消す。 */
    fun forgetYouTube() = whenIdle {
        say(if (controller.forgetYouTube()) "YouTube のデータを消しました" else NOT_ERASED)
        checkInterrupted()
    }

    /** うまくいけば、アプリが終わる。 */
    fun eraseEverything() = whenIdle { if (!graph.eraseEverything()) say(NOT_ERASED) }

    /** 配信中に消すと、いまの配信のまとめが残せない。 */
    private fun whenIdle(erase: suspend () -> Unit) {
        if (status.value.stage != Stage.PREPARING) return say("配信を終えてから消してください")
        viewModelScope.launch { erase() }
    }

    // ---- お知らせと要望

    /** 読んでいないお知らせか、新しい版がある。 */
    fun hasNews(settings: AppSettings, remote: RemoteConfig): Boolean =
        remote.notices.any { it.id !in settings.readNotices } || remote.hasUpdate

    fun markNoticesRead() = change { all -> all.copy(readNotices = remote.value.notices.mapTo(mutableSetOf()) { it.id }) }

    /** 直接送る版だけ使う。 */
    suspend fun sendFeedback(feedback: Feedback): Boolean = graph.feedback.send(feedback)

    /** 設定が読めるまで待つ。 */
    suspend fun ready() {
        settings.first { it != null }
    }

    companion object {
        const val MAX_BGM_TRACKS = 50
        private const val NOT_SAVED = "保存できませんでした"
        private const val NOT_ERASED = "消せませんでした。端末の設定の「アプリ」から、このアプリのデータを消してください"
    }
}

private fun StoreProblem.textForHistory(): String = when (this) {
    StoreProblem.NOT_SAVING -> "配信の記録を保存できません。空き容量を確かめてください"
    StoreProblem.REPLACED -> "配信の記録が壊れていたので、新しく作り直しました"
    StoreProblem.NEWER -> "新しい版のアプリの記録があるので、このアプリでは保存しません"
}

/** 壊れていた場面は、控えから戻っているので知らせない。 */
private fun StoreProblem.textForScenes(): String? = when (this) {
    StoreProblem.NOT_SAVING -> "場面を保存できません。空き容量を確かめてください"
    StoreProblem.REPLACED -> null
    StoreProblem.NEWER -> "場面が新しい版のアプリで保存されています。変えても残りません"
}
