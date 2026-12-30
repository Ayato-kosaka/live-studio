package app.livecaster.core.chat

import java.text.Normalizer

enum class SpamReason {
    /** 同じ人が同じ文をくり返した。 */
    REPEATED,

    /** 同じ人が短い間に大量に投稿した。 */
    FLOOD,

    /** 違う人が、リンクの付いた同じ文を続けて投稿した。 */
    COPIED_LINK,
}

data class SpamSuspect(val event: ChatEvent.Text, val reason: SpamReason)

data class SpamRules(
    val windowMs: Long = 60_000,
    val repeatedCount: Int = 4,
    val floodCount: Int = 10,
    val floodWindowMs: Long = 10_000,
    val copiedLinkAuthors: Int = 3,
    /** 見比べるために覚えておく件数。 */
    val remembered: Int = 5_000,
) {
    init {
        require(repeatedCount > 1 && floodCount > 1 && copiedLinkAuthors > 1)
        require(floodWindowMs in 1..windowMs && remembered > 0)
    }
}

/**
 * 迷惑かもしれないコメントを選び出す（F-10「スパムの整理」）。**選ぶだけで、消さない・追放しない。** 決めるのは配信者。
 * 端末の中だけで、直近の文と回数しか見ない。配信者とモデレーターは対象にしない。
 *
 * 1つのスレッドから、[ChatHub.batches] で受け取った順に渡す。
 */
class SpamDetector(private val rules: SpamRules = SpamRules()) {
    private class Seen(val atMs: Long, val authorId: String, val text: String, val hasLink: Boolean)

    private val recent = ArrayDeque<Seen>()
    private val byAuthor = HashMap<String, ArrayDeque<Seen>>()
    private val linkAuthors = HashMap<String, HashMap<String, Int>>()

    /** 疑いがあれば理由を返す。 */
    fun check(event: ChatEvent.Text): SpamSuspect? {
        if (event.author.isOwner || event.author.isModerator) return null
        val seen = Seen(event.publishedAtMs, event.author.channelId, normalize(event.text), LINK.containsMatchIn(event.text))
        remember(seen)
        val mine = byAuthor.getValue(seen.authorId)
        val reason = when {
            seen.hasLink && linkAuthors.getValue(seen.text).size >= rules.copiedLinkAuthors -> SpamReason.COPIED_LINK
            mine.count { it.text == seen.text } >= rules.repeatedCount -> SpamReason.REPEATED
            mine.count { it.atMs > seen.atMs - rules.floodWindowMs } >= rules.floodCount -> SpamReason.FLOOD
            else -> return null
        }
        return SpamSuspect(event, reason)
    }

    private fun remember(seen: Seen) {
        recent.addLast(seen)
        byAuthor.getOrPut(seen.authorId) { ArrayDeque() }.addLast(seen)
        if (seen.hasLink) linkAuthors.getOrPut(seen.text) { HashMap() }.merge(seen.authorId, 1, Int::plus)
        while (recent.size > rules.remembered || recent.first().atMs <= seen.atMs - rules.windowMs) forget(recent.removeFirst())
    }

    private fun forget(old: Seen) {
        byAuthor[old.authorId]?.let { mine ->
            mine.removeFirst()
            if (mine.isEmpty()) byAuthor.remove(old.authorId)
        }
        if (!old.hasLink) return
        linkAuthors[old.text]?.let { authors ->
            authors.computeIfPresent(old.authorId) { _, n -> if (n == 1) null else n - 1 }
            if (authors.isEmpty()) linkAuthors.remove(old.text)
        }
    }

    /** 全角・大文字・空白だけを変えたものを、同じ文とみなす。 */
    private fun normalize(text: String): String =
        Normalizer.normalize(text, Normalizer.Form.NFKC).lowercase().filterNot(Char::isWhitespace)

    private companion object {
        val LINK = Regex("""https?://|www\.|\b[a-z0-9-]+\.(com|net|org|jp|me|ly|gg|io|link|shop|xyz|site|top)\b""", RegexOption.IGNORE_CASE)
    }
}
