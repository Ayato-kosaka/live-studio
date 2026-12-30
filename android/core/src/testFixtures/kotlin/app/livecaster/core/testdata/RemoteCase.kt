package app.livecaster.core.testdata

import app.livecaster.core.remote.RemoteContext
import app.livecaster.core.remote.RemoteDecision
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject

/** `testdata/remote/` の1ファイル。[remote] が届いた設定そのもの。書いていなければ、届かなかったとする。 */
@Serializable
data class RemoteCase(
    val name: String,
    val remote: JsonElement? = null,
    val context: RemoteContext,
    val expect: JsonObject,
) {
    /** 合わないところ。空なら合格。 */
    fun run(read: (json: String?, context: RemoteContext) -> RemoteDecision): List<String> {
        val decision = read(remote?.toString(), context)
        return Expect.mismatches(expect, TestData.strictJson.encodeToJsonElement(RemoteDecision.serializer(), decision), name)
    }

    companion object {
        fun all(): List<RemoteCase> = TestData.files("remote").map {
            TestData.strictJson.decodeFromString(serializer(), it.readText())
        }
    }
}
