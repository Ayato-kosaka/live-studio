package app.livecaster.core.testdata

import app.livecaster.core.profile.Personalizer
import app.livecaster.core.profile.StartContext
import app.livecaster.core.profile.StartSuggestion
import app.livecaster.core.profile.StreamProfile
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonObject

/** `testdata/profile/` の1ファイル。 */
@Serializable
data class ProfileCase(
    val name: String,
    val profile: StreamProfile,
    val context: StartContext,
    val expect: JsonObject,
) {
    /** 合わないところ。空なら合格。 */
    fun run(personalizer: Personalizer): List<String> {
        val actual = TestData.strictJson.encodeToJsonElement(
            StartSuggestion.serializer(),
            personalizer.suggest(profile, context),
        )
        return Expect.mismatches(expect, actual, name)
    }

    companion object {
        fun all(): List<ProfileCase> = TestData.files("profile").map {
            TestData.strictJson.decodeFromString(serializer(), it.readText())
        }
    }
}
