package app.livecaster.core.testdata

import app.livecaster.core.control.ControlInput
import app.livecaster.core.control.NetworkInput
import app.livecaster.core.control.QualityConfig
import app.livecaster.core.control.QualityController
import app.livecaster.core.control.QualityState
import app.livecaster.core.control.ThermalInput
import app.livecaster.core.control.TickInput
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonObject

/** `testdata/control/` の1ファイル。 */
@Serializable
data class ControlCase(
    val name: String,
    val config: QualityConfig = QualityConfig(),
    val steps: List<Step>,
) {
    /** [input] を渡し、[repeat] があれば時刻だけ進めてくり返し、最後の状態を [expect] と比べる。 */
    @Serializable
    data class Step(val input: ControlInput, val repeat: Repeat? = null, val expect: JsonObject) {
        fun inputs(): List<ControlInput> = List(repeat?.times ?: 1) { i ->
            val at = input.atMs + i * (repeat?.everyMs ?: 0)
            when (input) {
                is ThermalInput -> input.copy(atMs = at)
                is NetworkInput -> input.copy(atMs = at)
                is TickInput -> input.copy(atMs = at)
            }
        }
    }

    @Serializable
    data class Repeat(val times: Int, val everyMs: Long) {
        init {
            require(times >= 1 && everyMs >= 1)
        }
    }

    /** [controller] は [config] で作ったばかりのもの。見本を全部流し、合わないところを返す。空なら合格。 */
    fun run(controller: QualityController): List<String> = steps.flatMapIndexed { i, step ->
        val state = step.inputs().map(controller::accept).last()
        val actual = TestData.strictJson.encodeToJsonElement(QualityState.serializer(), state)
        Expect.mismatches(step.expect, actual, "$name steps[$i]")
    }

    companion object {
        fun all(): List<ControlCase> = TestData.files("control").map {
            TestData.strictJson.decodeFromString(serializer(), it.readText())
        }
    }
}
