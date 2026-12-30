package app.livecaster.core.chat

import app.livecaster.core.Clock
import app.livecaster.core.youtube.ApiMethod
import app.livecaster.core.youtube.QuotaLedger
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlin.random.Random

/**
 * 取得口を開き続ける。間隔・割り当て・失敗の扱い・取得口の切り替えを、ここで決める。届いた中身は見ない。
 * 1つの liveChatId に1つ作る。続きの位置を持つので、止めてから [run] を呼び直すと続きから読む。
 */
internal class ChatFetcher(
    private val liveChatId: String,
    private val stream: ChatSource,
    private val poll: ChatSource,
    private val quota: QuotaLedger,
    private val clock: Clock,
    private val pacer: QuotaPacer,
    private val random: Random,
    private val listener: Listener,
) {
    interface Listener {
        fun onStatus(connection: ChatConnection, kind: ChatSource.Kind, intervalMs: Long)

        fun onPage(page: ChatPage)
    }

    private var pageToken: String? = null
    private var source = stream
    private var connection = ChatConnection.CONNECTING

    /** [run] のたびに始めからやり直す状態。 */
    private inner class Attempts {
        /** 1件も読めないまま続いた失敗。 */
        var inRow = 0

        /** いまの取得口に替えてからの失敗。 */
        var onSource = 0
        var renewedAuth = false
        var triedOtherAfterForbidden = false
        val unsupported = HashSet<ChatSource.Kind>()
        var rateLimitGapMs = 0L

        /** 失敗が続いて poll に替えた時刻。しばらくしたら stream に戻してみる。 */
        var leftStreamAtMs: Long? = null

        /** 1件も届かなかった接続が続いた数。 */
        var quietOpens = 0
        var tokenRejectedAtMs: Long? = null
    }

    /** 取り消されるか、続けても変わらないと分かるまで戻らない。返り値は止まった理由。 */
    suspend fun run(): ChatConnection {
        val attempts = Attempts()
        status(ChatConnection.CONNECTING)
        while (true) {
            awaitQuota()
            val openedAt = clock.monotonicMs()
            quota.record(source.method())
            var last: ChatPage? = null
            var got = 0
            val failure = try {
                source.open(liveChatId, pageToken).collect { page ->
                    last = page
                    got += page.events.size
                    pageToken = page.nextPageToken
                    listener.onPage(page)
                    if (connection != ChatConnection.LIVE) status(ChatConnection.LIVE)
                }
                null
            } catch (e: ChatSourceException) {
                e
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                // 取得口の約束に無い失敗でも、配信中のアプリを巻き込んで落とさない。
                ChatSourceException(ChatSourceError.TRANSIENT, cause = e)
            }

            if (failure == null || last != null) {
                attempts.inRow = 0
                attempts.onSource = 0
                attempts.renewedAuth = false
            }
            val gapMs = if (failure == null) {
                if (connection != ChatConnection.LIVE) status(ChatConnection.LIVE)
                attempts.rateLimitGapMs /= 2
                attempts.quietOpens = if (got == 0) attempts.quietOpens + 1 else 0
                maybeReturnToStream(attempts)
                maxOf(gapAfter(openedAt, last, attempts.quietOpens), attempts.rateLimitGapMs)
            } else {
                when (failure.error) {
                    ChatSourceError.CHAT_ENDED -> return ChatConnection.ENDED
                    ChatSourceError.QUOTA_EXCEEDED -> {
                        quota.markExhausted()
                        0
                    }
                    ChatSourceError.UNAUTHORIZED -> {
                        if (attempts.renewedAuth) return ChatConnection.AUTH_REQUIRED
                        attempts.renewedAuth = true
                        0
                    }
                    ChatSourceError.FORBIDDEN -> {
                        // streamList は、環境が連続の応答に対応しないときも forbidden を返す（公式の失敗の一覧）。list でも断られて初めて権限の問題と決める。
                        if (source !== stream || attempts.triedOtherAfterForbidden) return ChatConnection.AUTH_REQUIRED
                        attempts.triedOtherAfterForbidden = true
                        attempts.unsupported += ChatSource.Kind.STREAM
                        switchTo(poll, attempts)
                        0
                    }
                    ChatSourceError.PAGE_TOKEN_INVALID -> {
                        // 位置を渡していないのに断られたら、間違っているのは liveChatId の方。
                        if (pageToken == null) return ChatConnection.AUTH_REQUIRED
                        pageToken = null
                        val previous = attempts.tokenRejectedAtMs
                        attempts.tokenRejectedAtMs = openedAt
                        // 開くたびに断られるなら、割り当てを一気に使い切らないように間を空ける。
                        if (previous == null || openedAt - previous > TOKEN_REJECT_WINDOW_MS) 0 else gapAfter(openedAt, last, 0)
                    }
                    ChatSourceError.UNSUPPORTED -> {
                        attempts.unsupported += source.kind
                        val other = if (source === stream) poll else stream
                        if (other.kind in attempts.unsupported) {
                            attempts.unsupported.clear()
                            retryGap(attempts, failure)
                        } else {
                            switchTo(other, attempts)
                            0
                        }
                    }
                    ChatSourceError.RATE_LIMITED -> {
                        attempts.rateLimitGapMs = (attempts.rateLimitGapMs * 2).coerceIn(RATE_LIMIT_MIN_MS, RATE_LIMIT_MAX_MS)
                        maxOf(attempts.rateLimitGapMs, failure.retryAfterMs ?: 0)
                    }
                    ChatSourceError.TRANSIENT -> retryGap(attempts, failure)
                }
            }
            status(connection, gapMs)
            if (gapMs > 0) delay(gapMs)
        }
    }

    private fun gapAfter(openedAt: Long, last: ChatPage?, quietOpens: Int): Long {
        val elapsed = clock.monotonicMs() - openedAt
        val paced = pacer.periodMs(quota.remaining(), quota.resetsAtEpochMs() - clock.epochMs(), source.method().units) - elapsed
        if (source.kind == ChatSource.Kind.STREAM) return if (paced <= 0) 0 else paced + pacer.quietExtraMs(quietOpens)
        val shortest = last?.pollingIntervalMs ?: DEFAULT_POLL_MS
        // 1回で読み切れない量が来ているときは、節約より取りこぼさないことを優先する。
        return if (last != null && last.events.size >= NEARLY_FULL_PAGE) shortest else maxOf(shortest, paced)
    }

    /** 1秒から倍に延ばして20秒まで。多くの端末が同時に押し寄せないように、少しずらす。あきらめない（回線が戻れば続きから読める）。 */
    private fun retryGap(attempts: Attempts, failure: ChatSourceException): Long {
        attempts.inRow++
        attempts.onSource++
        status(ChatConnection.RETRYING)
        if (attempts.onSource >= SWITCH_AFTER_FAILURES) {
            val other = if (source === stream) poll else stream
            if (other.kind !in attempts.unsupported) switchTo(other, attempts)
        }
        val base = (RETRY_FIRST_MS shl (attempts.inRow - 1).coerceAtMost(10)).coerceAtMost(RETRY_MAX_MS)
        return maxOf(base * 3 / 4 + random.nextLong(base / 2 + 1), failure.retryAfterMs ?: 0)
    }

    private fun switchTo(next: ChatSource, attempts: Attempts) {
        source = next
        attempts.onSource = 0
        attempts.leftStreamAtMs = if (next === poll) clock.monotonicMs() else null
    }

    private fun maybeReturnToStream(attempts: Attempts) {
        val leftAt = attempts.leftStreamAtMs ?: return
        if (source === poll && stream.kind !in attempts.unsupported && clock.monotonicMs() - leftAt >= RETURN_TO_STREAM_MS) {
            switchTo(stream, attempts)
        }
    }

    /** 割り当てが無ければ、戻る時刻まで待つ。時計合わせで時刻が飛んでも気づけるように、短く区切って見直す。 */
    private suspend fun awaitQuota() {
        if (pacer.canOpen(quota.remaining(), source.method().units)) return
        while (!pacer.canOpen(quota.remaining(), source.method().units)) {
            status(ChatConnection.QUOTA_EXHAUSTED)
            delay((quota.resetsAtEpochMs() - clock.epochMs()).coerceIn(1_000, QUOTA_CHECK_MS))
        }
        status(ChatConnection.CONNECTING)
    }

    private fun status(next: ChatConnection, gapMs: Long = 0) {
        connection = next
        listener.onStatus(next, source.kind, gapMs)
    }

    private fun ChatSource.method() = when (kind) {
        ChatSource.Kind.STREAM -> ApiMethod.CHAT_STREAM_LIST
        ChatSource.Kind.POLL -> ApiMethod.CHAT_LIST
    }

    private companion object {
        const val RETRY_FIRST_MS = 1_000L
        const val RETRY_MAX_MS = 20_000L
        const val SWITCH_AFTER_FAILURES = 3
        const val RETURN_TO_STREAM_MS = 5 * 60_000L
        const val RATE_LIMIT_MIN_MS = 5_000L
        const val RATE_LIMIT_MAX_MS = 60_000L
        const val DEFAULT_POLL_MS = 5_000L
        const val NEARLY_FULL_PAGE = YouTubeChatSource.PAGE_SIZE * 3 / 4
        const val TOKEN_REJECT_WINDOW_MS = 60_000L
        const val QUOTA_CHECK_MS = 60_000L
    }
}
