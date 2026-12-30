package app.livecaster.scene

import app.livecaster.core.scene.Scene
import app.livecaster.core.scene.SceneCodec
import app.livecaster.core.scene.SceneCollection
import app.livecaster.core.scene.SceneFormatException
import app.livecaster.core.scene.SceneStore
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.io.IOException

enum class SceneUpdate { DONE, REJECTED, NOT_SAVED }

/** 場面の持ち主。画面と配信の両方が、ここの同じ値を見る。変えたらその場で保存する。 */
class SceneRepository(private val store: SceneStore) {
    private val mutex = Mutex()
    private val current = MutableStateFlow(
        Scene(id = "default", name = "カメラだけ").let { SceneCollection(activeSceneId = it.id, scenes = listOf(it)) },
    )
    val collection: StateFlow<SceneCollection> = current.asStateFlow()

    private var loaded = false

    suspend fun load() = mutex.withLock { loadLocked() }

    /** 決まりに合わない変更（ウィジェットの枚数など）は捨てる。保存できなくても、配信には効かせる。 */
    suspend fun update(change: (SceneCollection) -> SceneCollection): SceneUpdate = mutex.withLock {
        loadLocked()
        val next = change(current.value)
        if (next == current.value) return@withLock SceneUpdate.DONE
        try {
            SceneCodec.validate(next)
        } catch (_: SceneFormatException) {
            return@withLock SceneUpdate.REJECTED
        }
        current.value = next
        try {
            store.save(next)
            SceneUpdate.DONE
        } catch (_: IOException) {
            SceneUpdate.NOT_SAVED
        }
    }

    private suspend fun loadLocked() {
        if (loaded) return
        current.value = store.load()
        loaded = true
    }
}
