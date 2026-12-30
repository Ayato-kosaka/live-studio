package app.livecaster.input

import app.livecaster.core.Clock
import app.livecaster.core.encoded.EncodedFrameSink
import app.livecaster.core.net.LocalNetwork
import app.livecaster.core.scene.FeedSource
import app.livecaster.core.scene.Layer
import app.livecaster.core.scene.Scene
import app.livecaster.media.LiveEngine
import app.livecaster.media.input.feed.EncodedFeed
import app.livecaster.stream.receive.ReceiveProblem
import app.livecaster.stream.receive.RtmpReceiver
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import java.io.IOException
import java.security.SecureRandom

data class ExternalCameraState(
    /** 待ち受けているか。入れてあるのに false なら、許可が無いか、番号が空いていない。 */
    val listening: Boolean = false,
    /** 相手の機器に打ち込むアドレス。同じ回線につながっていなければ null。 */
    val address: String? = null,
    val connected: Boolean = false,
    /** 直前につながった機器の映像を使えなかった理由。 */
    val problem: ReceiveProblem? = null,
)

/**
 * 外部カメラ（F-17）。入れてあって、配信か準備をしているあいだだけ待ち受ける。
 *
 * 場面に出していないあいだは、届いた映像も音も復号しない。切れても・待ち受けられなくても、カメラの配信は変わらない。
 *
 * @param key 使うあいだだけ、相手の機器に打ち込む合言葉。使わないあいだは null。
 * @param scene 配信に出している場面。
 */
class ExternalCamera(
    private val engine: LiveEngine,
    private val network: LocalNetworks,
    private val clock: Clock,
    key: Flow<String?>,
    scene: Flow<Scene>,
    scope: CoroutineScope,
    private val ports: List<Int> = RtmpReceiver.DEFAULT_PORTS,
) {
    private val current = MutableStateFlow(ExternalCameraState())
    val state: StateFlow<ExternalCameraState> = current.asStateFlow()
    private val feed = EncodedFeed()
    private val asked = MutableStateFlow(0)

    init {
        scope.launch {
            combine(key, asked) { wanted, _ -> wanted?.takeIf { network.allowed() } }.distinctUntilChanged().collectLatest { listen(it) }
        }
        scope.launch {
            combine(current.map { it.listening }, scene.map { it.showsFeed(FeedSource.EXTERNAL_CAMERA) }) { listening, shown -> listening && shown }
                .distinctUntilChanged()
                .collect { engine.setFeed(FeedSource.EXTERNAL_CAMERA, if (it) feed else null) }
        }
    }

    /** 許可の画面から戻った。 */
    fun onPermissionChanged() = asked.update { it + 1 }

    private suspend fun listen(key: String?) {
        if (key == null) return
        while (true) {
            val receiver = try {
                RtmpReceiver(key, { LocalNetwork.reaches(it, network.addresses()) }, clock, Received(), ports)
            } catch (_: IOException) {
                delay(RETRY_MS)
                continue
            }
            try {
                while (true) {
                    val host = LocalNetwork.advertised(network.addresses())
                    current.update { it.copy(listening = true, address = host?.let { "rtmp://$host:${receiver.port}/${RtmpReceiver.APP}" }) }
                    delay(ADDRESS_EVERY_MS)
                }
            } finally {
                receiver.close()
                current.value = ExternalCameraState()
            }
        }
    }

    /** 受信のスレッドから呼ばれる。 */
    private inner class Received : RtmpReceiver.Listener, EncodedFrameSink by feed {
        override fun onConnected() = current.update { it.copy(connected = true, problem = null) }

        override fun onDisconnected(problem: ReceiveProblem?) {
            feed.onEnded()
            current.update { it.copy(connected = false, problem = problem) }
        }
    }

    companion object {
        private const val ADDRESS_EVERY_MS = 3_000L
        private const val RETRY_MS = 5_000L

        /** 打ち間違えやすい 0・O・1・I・L は使わない。31種 × 8文字。 */
        private const val LETTERS = "ABCDEFGHJKMNPQRSTUVWXYZ23456789"

        fun newKey(length: Int = 8): String = SecureRandom().let { random -> String(CharArray(length) { LETTERS[random.nextInt(LETTERS.length)] }) }
    }
}

/** 場面に出しているか。 */
fun Scene.showsFeed(source: FeedSource): Boolean = layers.any { it is Layer.Feed && it.source == source && it.visible && it.opacity > 0f }
