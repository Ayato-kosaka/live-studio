package app.livecaster.media.overlay

import android.graphics.SurfaceTexture
import android.os.Handler
import android.view.Surface
import app.livecaster.core.scene.Layer
import app.livecaster.core.scene.SceneCodec
import app.livecaster.media.engine.RateLimiter
import app.livecaster.media.engine.takeImages
import app.livecaster.media.gl.AndroidGl

/** ウィジェットの絵を受け取る。ページが描き直したときだけ、上限の頻度までテクスチャに取り込む。GL のスレッドだけから使う。 */
internal class WidgetTextures(
    private val gl: AndroidGl,
    private val glHandler: Handler,
    private val open: (WidgetPage, Surface) -> WebWidget,
) : AutoCloseable {
    inner class Entry(page: WidgetPage) {
        val texture = gl.createTexture(external = true)
        private val stream = SurfaceTexture(texture)
        private val surface = Surface(stream)
        private val widget: WebWidget
        private val limiter = RateLimiter()
        private var pending = 0
        val matrix = FloatArray(16)

        /** 最初の絵が届くまで描かない。 */
        var hasImage = false
            private set

        /** 取り込んだ回数。上限を守っていることを試験で確かめる。 */
        var updateCount = 0
            private set

        init {
            stream.setDefaultBufferSize(page.width, page.height)
            stream.setOnFrameAvailableListener({ pending++ }, glHandler)
            widget = open(page, surface)
        }

        fun update(nowNs: Long, maxFps: Int) {
            widget.setMaxFps(maxFps)
            if (pending == 0 || !limiter.tryAcquire(nowNs, maxFps)) return
            stream.takeImages(pending)
            pending = 0
            stream.getTransformMatrix(matrix)
            hasImage = true
            updateCount++
        }

        fun close() {
            widget.close()
            stream.setOnFrameAvailableListener(null)
            surface.release()
            stream.release()
            gl.deleteTexture(texture)
        }
    }

    private val entries = LinkedHashMap<WidgetPage, Entry>()

    /** 見えているウィジェットを、上限の枚数まで開く。要らなくなったものは閉じる。 */
    fun sync(layers: List<Layer.Widget>) {
        val wanted = layers.map(::WidgetPage).distinct().take(SceneCodec.MAX_WIDGETS)
        val iterator = entries.iterator()
        while (iterator.hasNext()) {
            val (page, entry) = iterator.next()
            if (page !in wanted) {
                entry.close()
                iterator.remove()
            }
        }
        for (page in wanted) if (page !in entries) entries[page] = Entry(page)
    }

    operator fun get(layer: Layer.Widget): Entry? = entries[WidgetPage(layer)]

    override fun close() {
        entries.values.forEach { it.close() }
        entries.clear()
    }
}
