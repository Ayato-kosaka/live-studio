package app.livecaster.input

import app.livecaster.core.companion.CompanionClient
import app.livecaster.core.companion.CompanionCommand
import app.livecaster.core.companion.CompanionCredential
import app.livecaster.core.companion.CompanionEnd
import app.livecaster.core.companion.CompanionRefusal
import app.livecaster.core.companion.CompanionStatus
import app.livecaster.core.companion.CompanionTicket
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

/** つながらなかった理由。画面が次の一手に直す。 */
enum class RemoteProblem { NOT_FOUND, CODE, FULL, VERSION, ENDED }

data class CompanionRemoteState(
    val phase: Phase = Phase.OFF,
    /** 最後に届いた様子。つなぎ直しているあいだも残す。 */
    val status: CompanionStatus? = null,
    val problem: RemoteProblem? = null,
) {
    enum class Phase { OFF, CONNECTING, CONNECTED, RECONNECTING }
}

/** この端末をリモコンにする側（F-19）。電波が切れたら、合言葉を打ち直さずにつなぎ直す。 */
class CompanionRemote(
    private val network: LocalNetworks,
    private val name: String,
    /** このアプリの画面が見えているか。見えていないあいだは、つながない。 */
    private val visible: Flow<Boolean>,
    private val scope: CoroutineScope,
) {
    private val current = MutableStateFlow(CompanionRemoteState())
    val state: StateFlow<CompanionRemoteState> = current.asStateFlow()
    private var job: Job? = null

    @Volatile
    private var client: CompanionClient? = null

    /** @param code [CompanionClient.normalizeCode] でそろえたもの。 */
    fun connect(host: String, port: Int, code: String) {
        disconnect()
        current.value = CompanionRemoteState(CompanionRemoteState.Phase.CONNECTING)
        job = scope.launch { keep(host, port, code) }
    }

    fun send(command: CompanionCommand) {
        client?.send(command)
    }

    fun disconnect() {
        job?.cancel()
        job = null
        current.value = CompanionRemoteState()
    }

    private suspend fun keep(host: String, port: Int, code: String) {
        var received: CompanionTicket? = null
        while (true) {
            visible.first { it }
            val ended = CompletableDeferred<CompanionEnd>()
            val listener = object : CompanionClient.Listener {
                override fun onTicket(ticket: CompanionTicket) {
                    received = ticket
                }

                override fun onStatus(status: CompanionStatus) = current.update {
                    // やめたあとに届いた最後の1通で、画面を戻さない。
                    if (ended.isCompleted || it.phase == CompanionRemoteState.Phase.OFF) it else CompanionRemoteState(CompanionRemoteState.Phase.CONNECTED, status)
                }

                override fun onEnd(end: CompanionEnd) {
                    ended.complete(end)
                }
            }
            val credential = received?.let { CompanionCredential.Ticket(it) } ?: CompanionCredential.Code(code)
            val opened = CompanionClient(host, port, credential, name, listener, { network.newSocket(host) })
            client = opened
            val hidden = scope.launch {
                visible.first { !it }
                ended.complete(CompanionEnd.Lost)
            }
            val end = try {
                ended.await()
            } finally {
                hidden.cancel()
                client = null
                opened.close()
            }
            if (end != CompanionEnd.Lost || received == null) {
                current.value = CompanionRemoteState(problem = end.toProblem())
                return
            }
            current.update { it.copy(phase = CompanionRemoteState.Phase.RECONNECTING) }
            delay(RETRY_MS)
        }
    }

    private fun CompanionEnd.toProblem() = when (this) {
        CompanionEnd.Lost -> RemoteProblem.NOT_FOUND
        CompanionEnd.Impostor -> RemoteProblem.CODE
        is CompanionEnd.Refused -> when (reason) {
            CompanionRefusal.CODE -> RemoteProblem.CODE
            CompanionRefusal.TICKET -> RemoteProblem.ENDED
            CompanionRefusal.FULL -> RemoteProblem.FULL
            CompanionRefusal.VERSION -> RemoteProblem.VERSION
        }
    }

    private companion object {
        const val RETRY_MS = 2_000L
    }
}
