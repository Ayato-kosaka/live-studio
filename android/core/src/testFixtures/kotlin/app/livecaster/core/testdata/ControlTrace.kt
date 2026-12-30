package app.livecaster.core.testdata

import app.livecaster.core.control.ControlInput
import app.livecaster.core.control.QualityConfig
import app.livecaster.core.control.QualityController
import app.livecaster.core.control.QualityState
import kotlinx.serialization.Serializable

/**
 * `testdata/control-trace/` の1ファイル。長い入力を流し、状態が変わった時点と中身が**1つ残らず**同じことを見る
 * （`control/` は幅で比べるので、両 OS の細かい食い違いはこちらで見つける）。
 */
@Serializable
data class ControlTrace(
    val name: String,
    val config: QualityConfig = QualityConfig(),
    val inputs: List<ControlInput>,
    val changes: List<Change>,
) {
    /** [index] 番目（0から）の入力で [state] に変わった。 */
    @Serializable
    data class Change(val index: Int, val state: QualityState)

    /** [controller] は [config] で作ったばかりのもの。 */
    fun changesOf(controller: QualityController): List<Change> {
        var before = controller.state
        return inputs.mapIndexedNotNull { i, input ->
            val after = controller.accept(input)
            Change(i, after).takeIf { after != before }.also { before = after }
        }
    }

    companion object {
        fun all(): List<ControlTrace> = TestData.files("control-trace").map {
            TestData.strictJson.decodeFromString(serializer(), it.readText())
        }
    }
}
