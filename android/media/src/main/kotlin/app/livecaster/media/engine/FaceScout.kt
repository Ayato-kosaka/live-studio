package app.livecaster.media.engine

import android.os.Handler
import android.os.HandlerThread
import android.os.Process
import android.util.Log
import app.livecaster.media.face.FaceNets
import app.livecaster.media.face.FaceReader
import app.livecaster.media.face.FaceReport
import app.livecaster.media.face.FaceSheet
import app.livecaster.media.face.FaceTracker
import app.livecaster.media.face.FaceView
import app.livecaster.media.face.Roi
import app.livecaster.media.gl.DrawItem
import app.livecaster.media.gl.FacePainter
import app.livecaster.media.gl.Geometry
import app.livecaster.media.gl.GlApi
import app.livecaster.media.gl.PendingRead
import app.livecaster.media.gl.RenderTarget
import app.livecaster.media.gl.ViewSpace
import java.nio.ByteBuffer
import java.util.concurrent.atomic.AtomicReference

/**
 * カメラの絵から顔を探し続ける。
 *
 * 毎秒15回ほど、顔のまわりだけを 256 画素の正方形に縮めて GPU から読み、別のスレッドでモデルにかける。読むのも待たない
 * （終わっていなければ次のコマで見る）。届いた結果は [FaceTracker] が毎コマの位置に直す。
 * 小さい絵はこの中で使い回す1枚だけに置き、保存も送信もしない。
 *
 * [close] 以外は GL のスレッドから。
 */
internal class FaceScout(
    private val gl: GlApi,
    private val openNets: () -> FaceNets,
    /** 試験では、その場で動かす。 */
    private val work: Work = Background(),
) : AutoCloseable {
    interface Work {
        fun run(block: () -> Unit)

        fun close()

        fun failed(message: String, cause: Throwable) {
            Log.e("FaceScout", message, cause)
        }
    }

    private class Background : Work {
        private val thread = HandlerThread("face", Process.THREAD_PRIORITY_DISPLAY).apply { start() }
        private val handler = Handler(thread.looper)

        override fun run(block: () -> Unit) {
            handler.post(block)
        }

        override fun close() {
            thread.quitSafely()
        }
    }

    val tracker = FaceTracker()
    private val reports = AtomicReference<FaceReport>()
    private var sheet: RenderTarget? = null
    private var reading: Pair<FaceSheet, PendingRead>? = null
    private var pixels: ByteBuffer? = null

    @Volatile
    private var busy = false

    /** 開き直してもモデルを動かせなかった。顔の補正だけをあきらめて、配信は続ける。 */
    @Volatile
    var broken = false
        private set

    /** モデルが失敗したコマの時刻。[REOPEN_NS] たったら、1回だけ開き直す。 */
    @Volatile
    private var failedAtNs: Long? = null
    private var lastNs = Long.MIN_VALUE
    private var lastSearchNs = Long.MIN_VALUE

    /** 次に探す区切り（[Roi.sections]）。 */
    private var section = 0
    private var lastKey: Any? = null

    // 検出のスレッドだけで触る。
    private var nets: FaceNets? = null
    private var reader: FaceReader? = null

    /** [item] の、[atNs] のコマにいる顔。 */
    fun look(item: DrawItem.Camera, painter: FacePainter, atNs: Long, perSec: Int): List<FaceView> {
        val space = ViewSpace(item.source, item.deviceRotation, item.surfaceMatrix)
        // カメラを切り替えたら、前のカメラの顔の位置は使えない。
        val key = listOf(item.texture, space.width, space.height, item.source.mirrored, item.deviceRotation)
        if (key != lastKey) {
            lastKey = key
            tracker.clear()
            reports.set(null)
            reading?.let { gl.cancelRead(it.second) }
            reading = null
            lastSearchNs = Long.MIN_VALUE
            section = 0
        }
        collect()
        reports.getAndSet(null)?.let { if (it.source == key) tracker.accept(it) }
        // 速く動いているあいだだけ、倍の回数で追う。
        val rate = if (tracker.hurried) perSec * 2 else perSec
        val due = lastNs == Long.MIN_VALUE || atNs - lastNs >= 1_000_000_000L / rate - SLACK_NS
        val resting = failedAtNs?.let { atNs - it in 0 until REOPEN_NS } == true
        if (due && !broken && !resting && reading == null) shoot(item, painter, space, atNs, key)
        return tracker.frame(atNs)
    }

    private fun shoot(item: DrawItem.Camera, painter: FacePainter, space: ViewSpace, atNs: Long, key: Any) {
        val faces = tracker.requests(FaceReader.MAX_FACES)
        val every = if (tracker.count == 0) 0L else SEARCH_NS
        val search = tracker.count < FaceReader.MAX_FACES && (lastSearchNs == Long.MIN_VALUE || atNs - lastSearchNs >= every)
        if (faces.isEmpty() && !search) return
        lastNs = atNs
        if (search) lastSearchNs = atNs
        val sections = Roi.sections(space.width, space.height)
        val job = FaceSheet(atNs, faces, if (search) sections[section++ % sections.size] else null, key)
        val target = sheet ?: gl.createTarget(FaceNets.MESH_SIZE, SHEET_ROWS).also { sheet = it }
        gl.bindTarget(target, target.width, target.height)
        gl.clear()
        gl.setBlending(false)
        for ((i, face) in faces.withIndex()) {
            painter.copy(item.texture, space, face.second, FaceNets.MESH_SIZE, cell(i * FaceNets.MESH_SIZE, FaceNets.MESH_SIZE))
        }
        job.searched?.let {
            painter.copy(item.texture, space, it, FaceNets.DETECT_SIZE, cell(faces.size * FaceNets.MESH_SIZE, FaceNets.DETECT_SIZE))
        }
        reading = job to gl.startRead(target, job.rows)
    }

    /** 読み取りは下の行から並ぶので、下の行に絵の上が来るように置く。 */
    private fun cell(row: Int, size: Int): FloatArray = Geometry.affine(
        2f * size / FaceNets.MESH_SIZE, 0f, -1f,
        0f, 2f * size / SHEET_ROWS, 2f * row / SHEET_ROWS - 1f,
    )

    private fun collect() {
        // 前のぶんを調べているあいだは、読み終わった絵をそのまま待たせる（入れ物が1つなので）。
        if (busy) return
        val (job, read) = reading ?: return
        val into = pixels ?: ByteBuffer.allocateDirect(FaceNets.MESH_SIZE * SHEET_ROWS * 4).also { pixels = it }
        if (!gl.finishRead(read, into)) return
        reading = null
        busy = true
        work.run {
            try {
                val ready = reader ?: FaceReader(openNets().also { nets = it }).also { reader = it }
                reports.set(ready.read(job, into))
            } catch (e: RuntimeException) {
                failed("顔を探せない", e, job.atNs)
            } catch (e: LinkageError) {
                failed("顔を探す部品を読めない", e, job.atNs)
            } finally {
                busy = false
            }
        }
    }

    private fun failed(message: String, cause: Throwable, atNs: Long) {
        work.failed(message, cause)
        // 2度目であきらめる。開き直しをくり返すと、配信の重荷になる。
        broken = failedAtNs != null
        failedAtNs = atNs
        reader = null
        val old = nets
        nets = null
        try {
            old?.close()
        } catch (e: RuntimeException) {
            work.failed("顔を探す部品を閉じられない", e)
        }
    }

    override fun close() {
        reading?.let { gl.cancelRead(it.second) }
        reading = null
        sheet?.let(gl::deleteTarget)
        sheet = null
        work.run {
            nets?.close()
            nets = null
            reader = null
        }
        work.close()
    }

    private companion object {
        const val SHEET_ROWS = FaceReader.MAX_FACES * FaceNets.MESH_SIZE + FaceNets.DETECT_SIZE

        /** 顔が映っているあいだ、ほかの顔を探す間隔。 */
        const val SEARCH_NS = 700_000_000L

        /** 失敗してから開き直すまで。 */
        const val REOPEN_NS = 3_000_000_000L

        /** コマの間隔の揺れで1コマ見送らないように。 */
        const val SLACK_NS = 8_000_000L
    }
}
