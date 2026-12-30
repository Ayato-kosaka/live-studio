package app.livecaster.input

import app.livecaster.core.Clock
import app.livecaster.core.companion.CompanionCode
import app.livecaster.core.companion.CompanionCommand
import app.livecaster.core.companion.CompanionHost
import app.livecaster.core.companion.CompanionStatus
import app.livecaster.core.net.LocalNetwork
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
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
import kotlinx.coroutines.withContext
import java.io.IOException

data class CompanionDeskState(
    /** 利用者が入れているか。アプリを開き直すと切れている。 */
    val on: Boolean = false,
    /** リモコンの側で打ち込むアドレス。同じ回線につながっていなければ null。 */
    val address: String? = null,
    /** 使い終わる・期限が来ると null。 */
    val code: CompanionCode? = null,
    /** 間違いが続いて、合言葉を無効にした。 */
    val blocked: Boolean = false,
    val remotes: List<String> = emptyList(),
)

/**
 * リモコン（F-19）で操作される側。入れてあって、配信か準備をしているあいだだけ待ち受ける。
 * つながりが切れても・待ち受けられなくても、配信は変わらない。
 */
class CompanionDesk(
    private val network: LocalNetworks,
    private val clock: Clock,
    /** 使ってよいか（遠隔の設定・準備か配信のあいだ）。false のあいだは待ち受けない。 */
    available: Flow<Boolean>,
    /** いまの様子。つながっているあいだだけ集める。 */
    private val status: Flow<CompanionStatus>,
    private val apply: (CompanionCommand) -> Unit,
    private val scope: CoroutineScope,
    private val ports: List<Int> = CompanionHost.DEFAULT_PORTS,
) {
    private val current = MutableStateFlow(CompanionDeskState())
    val state: StateFlow<CompanionDeskState> = current.asStateFlow()

    @Volatile
    private var host: CompanionHost? = null
    private val asked = MutableStateFlow(0)

    init {
        scope.launch {
            combine(current.map { it.on }.distinctUntilChanged(), available, asked) { on, available, _ -> on && available && network.allowed() }
                .distinctUntilChanged()
                .collectLatest { if (it) serve() }
        }
        scope.launch {
            current.map { it.remotes.isNotEmpty() }.distinctUntilChanged().collectLatest { connected ->
                if (connected) status.collect { host?.publish(it) }
            }
        }
    }

    fun turn(on: Boolean) = current.update { it.copy(on = on) }

    /** 許可の画面から戻った。 */
    fun onPermissionChanged() = asked.update { it + 1 }

    /** もう1台つなぐ・期限が切れたときに、合言葉を出し直す。 */
    fun renewCode() {
        scope.launch { host?.let { renew(it) } }
    }

    fun disconnectAll() {
        scope.launch { host?.disconnectAll() }
    }

    private suspend fun renew(host: CompanionHost) {
        val code = withContext(Dispatchers.Default) { host.newCode() }
        // 計算のあいだに、待ち受けをやめた。
        if (this.host === host) current.update { it.copy(code = code, blocked = false) }
    }

    private suspend fun serve() {
        while (true) {
            val opened = try {
                CompanionHost({ LocalNetwork.reaches(it, network.addresses()) }, clock, Heard(), ports)
            } catch (_: IOException) {
                delay(RETRY_MS)
                continue
            }
            host = opened
            try {
                renew(opened)
                while (true) {
                    val address = LocalNetwork.advertised(network.addresses())
                    val shown = if (opened.port == CompanionHost.DEFAULT_PORTS.first()) address else address?.let { "$it:${opened.port}" }
                    val now = clock.monotonicMs()
                    current.update { it.copy(address = shown, code = it.code?.takeIf { code -> code.expiresAtMs > now }) }
                    delay(TICK_MS)
                }
            } finally {
                host = null
                opened.close()
                current.update { CompanionDeskState(on = it.on) }
            }
        }
    }

    /** つながりごとのスレッドから呼ばれる。 */
    private inner class Heard : CompanionHost.Listener {
        override fun onCommand(command: CompanionCommand) {
            scope.launch { apply(command) }
        }

        override fun onRemotes(names: List<String>) = current.update { if (host == null) it else it.copy(remotes = names) }

        override fun onCodeGone(used: Boolean) = current.update { it.copy(code = null, blocked = !used) }
    }

    private companion object {
        const val TICK_MS = 1_000L
        const val RETRY_MS = 5_000L
    }
}
