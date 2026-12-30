package app.livecaster.core.youtube

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull

/** Google の API が返した失敗。サーバーの文は使わず、理由の名前だけを持つ（文に何が入るかは、こちらで決められないため）。 */
internal data class ApiFailure(val status: Int, val reason: String?, val retryAfterMs: Long? = null)

private val REASON = Regex("[A-Za-z0-9_.-]{1,64}")

internal fun JsonElement?.asObject(): JsonObject? = this as? JsonObject

internal fun JsonElement?.asArray(): JsonArray = this as? JsonArray ?: JsonArray(emptyList())

internal fun JsonElement?.asString(): String? = (this as? JsonPrimitive)?.contentOrNull

/**
 * 失敗の応答を読む。形は `{"error":{"code":403,"errors":[{"reason":"quotaExceeded"}]}}`。
 * streamList は全体を配列に包んで返すことがあるので、`[{"error":…}]` も読む。読めなければ状態の番号だけにする。
 */
internal fun parseFailure(status: Int, body: String, retryAfter: String? = null): ApiFailure {
    val root = runCatching { Json.parseToJsonElement(body) }.getOrNull()
    return failureOf((root as? JsonArray)?.firstOrNull() ?: root, status, retryAfter)
}

internal fun failureOf(root: JsonElement?, status: Int, retryAfter: String? = null): ApiFailure {
    val error = root.asObject()?.get("error")
    val detail = error.asObject()?.get("details").asArray().firstNotNullOfOrNull { it.asObject()?.get("reason").asString() }
    val listed = error.asObject()?.get("errors").asArray().firstNotNullOfOrNull { it.asObject()?.get("reason").asString() }
    // 鍵が違うときは errors が "badRequest" としか言わず、details に本当の理由が入る。認可の口だけは error が文字。
    val reason = if (detail == "API_KEY_INVALID") detail else listed ?: detail ?: error.asString()
    return ApiFailure(
        status = error.asObject()?.get("code").asString()?.toIntOrNull() ?: status,
        reason = reason?.takeIf(REASON::matches),
        retryAfterMs = retryAfter?.trim()?.toLongOrNull()?.takeIf { it >= 0 }?.times(1_000),
    )
}

/** 理由の名前は https://developers.google.com/youtube/v3/live/docs/errors （2026-12-30 確認）。 */
internal fun ApiFailure.toLiveApiError(): LiveApiError = when (reason) {
    "quotaExceeded", "dailyLimitExceeded" -> LiveApiError.QUOTA_EXCEEDED
    "rateLimitExceeded", "userRateLimitExceeded", "userRequestsExceedRateLimit" -> LiveApiError.RATE_LIMITED
    "liveStreamingNotEnabled", "livePermissionBlocked" -> LiveApiError.LIVE_NOT_ENABLED
    "API_KEY_INVALID" -> LiveApiError.UNAUTHORIZED
    "errorStreamInactive", "invalidTransition", "redundantTransition", "modificationNotAllowed",
    "liveBroadcastBindingNotAllowed", "MODIFICATION_NOT_ALLOWED", "broadcastNotStreaming", "liveBroadcastDeletionNotAllowed",
    // 理由の分類は「回数の上限」だが、待っても変わらない。ほかの配信を終えないと始められない。
    "concurrentBroadcastsExceedLimit", "sharedIngestionBroadcastsExceedLimit",
    -> LiveApiError.INVALID_TRANSITION
    else -> when (status) {
        401 -> LiveApiError.UNAUTHORIZED
        403 -> LiveApiError.FORBIDDEN
        404, 410 -> LiveApiError.NOT_FOUND
        429 -> LiveApiError.RATE_LIMITED
        408 -> LiveApiError.TRANSIENT
        501 -> LiveApiError.INVALID_REQUEST
        // 3xx は API が返さない。公衆 Wi-Fi のログイン画面へ送られているときで、つながり直せば直る。
        in 300..399, in 500..599 -> LiveApiError.TRANSIENT
        else -> LiveApiError.INVALID_REQUEST
    }
}

internal fun ApiFailure.toException(): LiveApiException = LiveApiException(toLiveApiError(), reason ?: "http$status")

internal fun parseJsonObject(text: String): JsonObject? =
    runCatching { Json.parseToJsonElement(text) }.getOrNull() as? JsonObject
