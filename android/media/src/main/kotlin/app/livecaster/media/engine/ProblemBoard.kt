package app.livecaster.media.engine

import app.livecaster.media.EngineFailure
import app.livecaster.media.EngineProblems
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/**
 * 止めずに続けている不具合の一覧。同じ種類が別の場所で起きうる（音と映像の符号化器など）ので、場所ごとに覚え、
 * 片方が直っただけでは消さない。
 */
internal class ProblemBoard {
    private val byPlace = HashMap<String, EngineFailure>()
    private val flow = MutableStateFlow(EngineProblems())
    val problems: StateFlow<EngineProblems> = flow.asStateFlow()

    /** [failure] が null なら、その場所は直った。 */
    @Synchronized
    fun set(place: String, failure: EngineFailure?) {
        if (failure == null) byPlace.remove(place) else byPlace[place] = failure
        flow.value = EngineProblems(byPlace.values.toSet())
    }

    @Synchronized
    fun clear() {
        byPlace.clear()
        flow.value = EngineProblems()
    }
}
