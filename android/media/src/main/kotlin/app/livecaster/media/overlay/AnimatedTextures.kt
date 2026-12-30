package app.livecaster.media.overlay

import android.graphics.Bitmap
import android.util.Log
import app.livecaster.media.AssetResolver
import app.livecaster.media.gl.AndroidGl
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException

/**
 * 動く画像のテクスチャ（F-25）。次の1コマだけを裏で用意し、出す時刻が来たら差し替える。GL のスレッドだけから使う。
 *
 * [request] を呼ばなければ何も進まない（場面に無い・熱で止めた）。使わないあいだはスレッドも作らない。
 */
internal class AnimatedTextures(
    private val gl: AndroidGl,
    private val assets: AssetResolver,
    private val postToGl: (() -> Unit) -> Unit,
) : AutoCloseable {
    private class Slot(val assetId: String) {
        /** 開いてみて、動かない絵だった。 */
        var isStill = false
        var player: AnimationPlayer? = null

        /** 裏で用意できた、次に出すコマ。 */
        var next: AnimationPlayer.Step? = null
        var dueAtMs = 0L
        var ready: OverlayTextures.Ready? = null
    }

    private val slots = HashMap<String, Slot>()
    private var worker: ExecutorService? = null
    private var closed = false

    /** いま出すコマ。動かない絵なら null（ふつうの画像として描く）。 */
    fun request(layerId: String, assetId: String, nowMs: Long): OverlayTextures.Ready? {
        var slot = slots[layerId]
        if (slot != null && slot.assetId != assetId) {
            drop(slot)
            slots.remove(layerId)
            slot = null
        }
        if (slot == null) {
            if (closed || slots.values.count { !it.isStill } >= MAX_PLAYING) return null
            slot = Slot(assetId).also { slots[layerId] = it }
            open(layerId, slot)
        }
        val step = slot.next
        if (step != null && nowMs >= slot.dueAtMs) {
            val texture = slot.ready?.texture ?: gl.createTexture(external = false)
            gl.upload(texture, step.bitmap)
            slot.ready = OverlayTextures.Ready(texture, step.bitmap.width, step.bitmap.height, content = null)
            // 遅れた分は取り戻さない。早送りに見えるため。
            slot.dueAtMs = maxOf(slot.dueAtMs + step.delayMs, nowMs)
            slot.next = null
            prepare(layerId, slot)
        }
        return slot.ready
    }

    private fun open(layerId: String, slot: Slot) = background {
        val sequence = assets.resolve(slot.assetId)?.let(FrameSequence::open)
        val player = sequence?.let(::AnimationPlayer)
        val first = player?.step()
        postToGl {
            slot.player = player
            slot.isStill = first == null
            slot.next = first
            if (closed || slots[layerId] !== slot) player?.close()
        }
    }

    private fun prepare(layerId: String, slot: Slot) {
        val player = slot.player ?: return
        background {
            val step = player.step()
            postToGl {
                if (closed || slots[layerId] !== slot) player.close() else slot.next = step
            }
        }
    }

    private fun background(work: () -> Unit) {
        val executor = worker ?: Executors.newSingleThreadExecutor { Thread(it, "animation") }.also { worker = it }
        try {
            executor.execute {
                try {
                    work()
                } catch (e: RuntimeException) {
                    // 壊れた絵。この絵が動かないだけにする。
                    Log.w(TAG, "動く画像を読めない", e)
                }
            }
        } catch (_: RejectedExecutionException) {
            Log.i(TAG, "閉じたあとの頼み")
        }
    }

    fun retain(layerIds: Set<String>) {
        if (slots.isEmpty()) return
        val iterator = slots.iterator()
        while (iterator.hasNext()) {
            val (id, slot) = iterator.next()
            if (id in layerIds) continue
            iterator.remove()
            drop(slot)
        }
        if (slots.isEmpty()) {
            worker?.shutdown()
            worker = null
        }
    }

    private fun drop(slot: Slot) {
        slot.ready?.let { gl.deleteTexture(it.texture) }
        // 裏で用意している途中なら、終わった知らせの側で片づける。
        if (slot.next != null) slot.player?.close()
    }

    override fun close() {
        closed = true
        retain(emptySet())
    }

    private companion object {
        const val TAG = "AnimatedTextures"

        /** 1枚ごとに、復号のメモリと、コマごとの転送が要る。 */
        const val MAX_PLAYING = 3
    }
}

/** 1枚ぶんの再生。受け渡しは1コマずつなので、絵は1つを使い回す。 */
internal class AnimationPlayer(private val sequence: FrameSequence) : AutoCloseable {
    class Step(val bitmap: Bitmap, val delayMs: Int)

    private val canvas = IntArray(sequence.width * sequence.height)
    private val bitmap = Bitmap.createBitmap(sequence.width, sequence.height, Bitmap.Config.ARGB_8888)

    /** 次に出す絵。読めなくなったら null。 */
    fun step(): Step? {
        var delay = 0
        try {
            // 毎秒 MAX_FPS 回より細かい動きは、まとめて1回にする。
            while (delay < 1_000 / MAX_FPS) delay += sequence.next(canvas)
        } catch (e: IndexOutOfBoundsException) {
            Log.w("AnimationPlayer", "動く画像が途中で壊れている", e)
            return null
        }
        bitmap.setPixels(canvas, 0, sequence.width, 0, 0, sequence.width, sequence.height)
        return Step(bitmap, delay)
    }

    override fun close() = bitmap.recycle()

    companion object {
        const val MAX_FPS = 15
    }
}
