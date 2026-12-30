package app.livecaster.core.testdata

import app.livecaster.core.chat.ChatEvent
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonObject

/** `testdata/chat/api/` の1ファイル。YouTube の応答と、それを読んだ結果。 */
@Serializable
data class ChatApiCase(
    val name: String,
    /** `liveChatMessages.streamList`・`list` の応答そのまま。人と内容は作り物。 */
    val response: JsonObject,
    val expect: Expected,
) {
    @Serializable
    data class Expected(
        val events: List<ChatEvent>,
        val nextPageToken: String? = null,
        val pollingIntervalMs: Long? = null,
        val offlineAtMs: Long? = null,
    )

    companion object {
        fun all(): List<ChatApiCase> = TestData.files("chat/api").map {
            TestData.strictJson.decodeFromString(serializer(), it.readText())
        }
    }
}

/** `testdata/chat/hub/` の1ファイル。取得口が順に返す束と、窓口の結果。 */
@Serializable
data class ChatHubCase(
    val name: String,
    /** 取得口を開くたびに1つ使う。 */
    val opens: List<List<ChatEvent>>,
    val pinAfterOpen: PinStep? = null,
    val expect: Expected,
) {
    /** [open] 番目（0から）を受け取り終えたら [eventId] を固定する。 */
    @Serializable
    data class PinStep(val open: Int, val eventId: String)

    @Serializable
    data class Expected(
        val received: Long,
        val receivedSupport: Long,
        val duplicates: Long,
        /** 受け手に渡った出来事の `dedupeKey` を、届いた順に。 */
        val delivered: List<String>,
        /** 最後に固定が残っているコメントの ID。無ければ書かない。 */
        val pinnedId: String? = null,
        /** 画面に残ってはいけないコメントの ID。 */
        val notDisplayed: List<String> = emptyList(),
    )

    companion object {
        fun all(): List<ChatHubCase> = TestData.files("chat/hub").map {
            TestData.strictJson.decodeFromString(serializer(), it.readText())
        }
    }
}
