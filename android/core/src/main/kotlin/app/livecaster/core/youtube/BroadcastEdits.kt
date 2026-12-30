package app.livecaster.core.youtube

import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonObjectBuilder
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonObject

/** [toBroadcast] に要る部分。 */
internal const val BROADCAST_PARTS = "id,snippet,status,contentDetails"

/** 枠を1つ読む。無ければ [LiveApiError.NOT_FOUND]。 */
internal suspend fun YouTubeHttp.broadcast(id: String, parts: String = BROADCAST_PARTS): JsonObject =
    get(ApiMethod.BROADCASTS_LIST, "liveBroadcasts", "part" to parts, "id" to id)
        .items().firstOrNull() ?: throw LiveApiException(LiveApiError.NOT_FOUND, "liveBroadcastNotFound")

/**
 * [changes] の部分だけを書き換える。書かなかった欄が消えることがあるので、各部分は [snippetWith]・[detailsWith] で組み立てる。
 * 応答には送った部分しか入らないので、残りは直前に読んだ値で補って返す。
 */
internal suspend fun YouTubeHttp.updateBroadcast(current: JsonObject, changes: Map<String, JsonObject>): JsonObject {
    val reply = write(
        ApiMethod.BROADCASTS_UPDATE,
        HttpMethod.PUT,
        "liveBroadcasts",
        JsonObject(mapOf("id" to current.getValue("id")) + changes),
        "part" to (listOf("id") + changes.keys).joinToString(","),
    )
    return JsonObject(current + reply)
}

/** いまの `snippet` に、[change] で書いた欄だけを上書きしたもの。 */
internal fun JsonObject.snippetWith(change: JsonObjectBuilder.() -> Unit): JsonObject {
    val snippet = child("snippet")
    return buildJsonObject {
        copy(snippet, "title", "description", "categoryId", "scheduledStartTime", "scheduledEndTime")
        change()
    }
}

/** いまの `contentDetails` のうち必ず書かないといけない欄に、[change] を足したもの。 */
internal fun JsonObject.detailsWith(change: JsonObjectBuilder.() -> Unit): JsonObject {
    val details = child("contentDetails")
    val monitor = details.child("monitorStream")
    return buildJsonObject {
        putJsonObject("monitorStream") {
            put("enableMonitorStream", monitor.flag("enableMonitorStream"))
            if (monitor.flag("enableMonitorStream")) {
                put("broadcastStreamDelayMs", monitor.text("broadcastStreamDelayMs")?.toLongOrNull() ?: 0L)
            }
        }
        // 書かないと、字幕を使っている枠では断られ、360度の枠では設定が外れる。
        if ("closedCaptionsType" in details) copy(details, "closedCaptionsType") else copy(details, "enableClosedCaptions")
        if (details.text("projection") == "360") copy(details, "projection")
        change()
    }
}

/** 続きのページも読む。取り消し忘れの予約が大量にあっても割り当てを食いつぶさないように、[maxPages] で止める。 */
internal suspend fun YouTubeHttp.pages(
    method: ApiMethod,
    path: String,
    vararg query: Pair<String, String?>,
    maxPages: Int = 5,
): List<JsonObject> {
    val all = ArrayList<JsonObject>()
    var token: String? = null
    repeat(maxPages) {
        val page = get(method, path, *query, "maxResults" to "50", "pageToken" to token)
        all += page.items()
        token = page.text("nextPageToken") ?: return all
    }
    return all
}

private fun JsonObjectBuilder.copy(from: JsonObject, vararg names: String) {
    for (name in names) from[name]?.let { put(name, it) }
}
