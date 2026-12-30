package app.livecaster.media.overlay

import app.livecaster.core.chat.ChatEvent

/**
 * 重ねて流すコメント（F-26）の、いま出す分。
 *
 * 毎秒何百件届いても、絵を作り直すのは毎秒 [MAX_CHANGES_PER_SEC] 回まで。あいだに届いたものは、次に替えるときにまとめて出す。
 */
internal class CommentFlow {
    private val seenAtMs = HashMap<String, Long>()
    private var shown = emptyList<ChatEvent>()
    private var changedAtMs = Long.MIN_VALUE / 2

    /** [events] は古い順。[hideAfterMs] は、届いてから消すまで。 */
    fun visible(events: List<ChatEvent>, maxCount: Int, hideAfterMs: Long?, nowMs: Long): List<ChatEvent> {
        if (events.isEmpty() && shown.isEmpty()) {
            seenAtMs.clear()
            return shown
        }
        val keys = events.mapTo(HashSet()) { it.dedupeKey }
        seenAtMs.keys.retainAll(keys)
        for (key in keys) if (key !in seenAtMs) seenAtMs[key] = nowMs
        if (nowMs - changedAtMs < 1_000 / MAX_CHANGES_PER_SEC) return shown
        val next = events
            .filter { hideAfterMs == null || nowMs - seenAtMs.getValue(it.dedupeKey) < hideAfterMs }
            .takeLast(maxCount)
        if (next != shown) {
            shown = next
            changedAtMs = nowMs
        }
        return shown
    }

    companion object {
        const val MAX_CHANGES_PER_SEC = 4
    }
}

/** 固定したコメントを、決めた長さで消す（F-26）。 */
internal class PinTimeline {
    private var key: String? = null
    private var startedAtMs = 0L

    fun update(event: ChatEvent?, nowMs: Long) {
        val next = event?.dedupeKey
        if (next == key) return
        key = next
        startedAtMs = nowMs
    }

    fun isShown(hideAfterMs: Long?, nowMs: Long): Boolean = hideAfterMs == null || nowMs - startedAtMs < hideAfterMs
}
