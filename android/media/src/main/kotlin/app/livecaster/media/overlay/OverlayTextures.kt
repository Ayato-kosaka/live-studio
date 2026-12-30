package app.livecaster.media.overlay

import android.graphics.Bitmap
import android.util.Log
import app.livecaster.media.gl.AndroidGl
import app.livecaster.media.gl.ContentRect
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException

/**
 * 貼り付けごとのテクスチャ。中身（[Artwork]）が変わったときだけ、裏で絵を作ってから差し替える。
 * 出来るまでは前の絵を出し続ける。GL のスレッドだけから使う。
 */
internal class OverlayTextures(
    private val gl: AndroidGl,
    private val painter: ArtworkPainter,
    private val postToGl: (() -> Unit) -> Unit,
) : AutoCloseable {
    class Ready(val texture: Int, val width: Int, val height: Int, val content: ContentRect?)

    private class Slot {
        var wanted: Artwork? = null
        var painting: Artwork? = null
        var shown: Artwork? = null
        var ready: Ready? = null
    }

    private val slots = HashMap<String, Slot>()
    private val worker: ExecutorService = Executors.newSingleThreadExecutor { Thread(it, "overlay-paint") }
    private var closed = false

    /** 絵を作った回数。毎コマ作り直していないことを試験で確かめる。 */
    var paintCount = 0
        private set

    /**
     * この貼り付けを、この中身で描きたい。まだ無ければ作り始め、いま出せるものを返す。
     * [allowStale] が false なら、前の中身のままのものは返さない（別の人のコメントや通知を一瞬でも出さないため）。
     */
    fun request(layerId: String, artwork: Artwork, allowStale: Boolean): Ready? {
        val slot = slots.getOrPut(layerId) { Slot() }
        slot.wanted = artwork
        startPainting(layerId, slot)
        return slot.ready?.takeIf { allowStale || slot.shown == artwork }
    }

    /** いま描いていない貼り付けを片づける。 */
    fun retain(layerIds: Set<String>) {
        val iterator = slots.iterator()
        while (iterator.hasNext()) {
            val (id, slot) = iterator.next()
            if (id in layerIds) continue
            slot.ready?.let { gl.deleteTexture(it.texture) }
            iterator.remove()
        }
    }

    private fun startPainting(layerId: String, slot: Slot) {
        val wanted = slot.wanted ?: return
        // 指で広げている間は次々に変わる。描いている1枚が終わってから、そのときの最新だけを描く。
        if (closed || slot.painting != null || slot.shown == wanted) return
        slot.painting = wanted
        paintCount++
        try {
            worker.execute {
                val painted = try {
                    painter.paint(wanted)
                } catch (e: RuntimeException) {
                    // 読めない画像など。この1枚を出さないだけで、配信は続ける。
                    Log.w(TAG, "貼り付けを描けない", e)
                    null
                }
                postToGl { finish(layerId, slot, wanted, painted) }
            }
        } catch (_: RejectedExecutionException) {
            slot.painting = null
        }
    }

    private fun finish(layerId: String, slot: Slot, artwork: Artwork, painted: PaintedArtwork?) {
        slot.painting = null
        val bitmap: Bitmap? = painted?.bitmap
        if (closed || slots[layerId] !== slot) {
            bitmap?.recycle()
            return
        }
        slot.shown = artwork
        val old = slot.ready
        slot.ready = if (painted == null) {
            old?.let { gl.deleteTexture(it.texture) }
            null
        } else {
            val texture = old?.texture ?: gl.createTexture(external = false)
            gl.upload(texture, painted.bitmap)
            Ready(texture, painted.bitmap.width, painted.bitmap.height, painted.content)
        }
        bitmap?.recycle()
        startPainting(layerId, slot)
    }

    override fun close() {
        closed = true
        worker.shutdownNow()
        retain(emptySet())
    }

    private companion object {
        const val TAG = "OverlayTextures"
    }
}
