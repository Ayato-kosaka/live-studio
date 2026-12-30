package app.livecaster.fakeyt

import app.livecaster.core.chat.ChatAmount
import app.livecaster.core.chat.ChatAuthor
import app.livecaster.core.chat.ChatEvent
import kotlinx.serialization.Serializable

private const val VIEWERS = 10_000

/** コメントの負荷の形（`testdata/load/`）。 */
@Serializable
data class ChatLoad(
    val name: String,
    val phases: List<Phase>,
    /** 何件に1件を投げ銭にするか。 */
    val supportEvery: Int,
    val reopenEverySeconds: Int,
    /** 開き直したときに再び届く件数。 */
    val redeliverOnReopen: Int,
) {
    @Serializable
    data class Phase(val seconds: Int, val eventsPerSecond: Int) {
        init {
            require(seconds > 0 && eventsPerSecond >= 0)
        }
    }

    init {
        require(phases.isNotEmpty())
        require(supportEvery > 0 && reopenEverySeconds > 0 && redeliverOnReopen >= 0)
    }

    val totalSeconds: Int get() = phases.sumOf { it.seconds }
    val totalEvents: Long get() = phases.sumOf { it.seconds.toLong() * it.eventsPerSecond }
    val totalSupport: Long get() = totalEvents / supportEvery

    /**
     * 1秒ごとの束を順に返す。[startMs] は最初の投稿時刻（壁時計のミリ秒）。
     * 乱数を使わないので、何度回しても、どちらの OS でも、同じ番号に同じ種類が当たる。
     * 必要になった秒の分だけを作るので、全部をメモリに持たない。
     */
    fun seconds(startMs: Long): Sequence<List<ChatEvent>> = sequence {
        var n = 0L
        var second = 0L
        for (phase in phases) {
            repeat(phase.seconds) {
                yield(
                    List(phase.eventsPerSecond) { i ->
                        event(n + i, startMs + second * 1_000 + i * 1_000L / phase.eventsPerSecond)
                    },
                )
                n += phase.eventsPerSecond
                second++
            }
        }
    }

    private fun event(n: Long, atMs: Long): ChatEvent {
        val viewer = n % VIEWERS
        val author = ChatAuthor(channelId = "UC-load-$viewer", displayName = "視聴者$viewer")
        return if ((n + 1) % supportEvery == 0L) {
            ChatEvent.SuperChat(
                id = "load-$n",
                publishedAtMs = atMs,
                author = author,
                amount = ChatAmount(micros = 500_000_000, currency = "JPY", display = "¥500"),
                tier = 3,
                text = "投げ銭 $n",
            )
        } else {
            ChatEvent.Text(id = "load-$n", publishedAtMs = atMs, author = author, text = "コメント $n")
        }
    }
}
