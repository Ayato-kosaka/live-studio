package app.livecaster.media.gl

import android.opengl.GLES30

/**
 * GPU が1コマにかけた時間。終わるのを待たず、数コマ後に出来ている結果だけを拾うので、測ることで遅くならない。
 * 使えない機種では [measure] が何も返さない。GL のスレッドだけから使う。
 */
internal class GpuTimer : AutoCloseable {
    val isSupported =
        GLES30.glGetString(GLES30.GL_EXTENSIONS)?.contains("GL_EXT_disjoint_timer_query") == true
    private val free = ArrayDeque<Int>()
    private val waiting = ArrayDeque<Int>()

    init {
        if (isSupported) {
            val ids = IntArray(QUERIES)
            GLES30.glGenQueries(QUERIES, ids, 0)
            free.addAll(ids.toList())
        }
    }

    fun measure(onResultMs: (Float) -> Unit, draw: () -> Unit) {
        collect(onResultMs)
        val query = free.removeFirstOrNull()
        if (query != null) GLES30.glBeginQuery(TIME_ELAPSED, query)
        try {
            draw()
        } finally {
            if (query != null) {
                GLES30.glEndQuery(TIME_ELAPSED)
                waiting.addLast(query)
            }
        }
    }

    private fun collect(onResultMs: (Float) -> Unit) {
        if (waiting.isEmpty()) return
        val value = IntArray(1)
        GLES30.glGetIntegerv(GPU_DISJOINT, value, 0)
        // 途中で GPU の速さが変わった測定は、数字として使えない。
        val broken = value[0] != 0
        while (true) {
            val query = waiting.firstOrNull() ?: return
            GLES30.glGetQueryObjectuiv(query, GLES30.GL_QUERY_RESULT_AVAILABLE, value, 0)
            if (value[0] == 0) return
            GLES30.glGetQueryObjectuiv(query, GLES30.GL_QUERY_RESULT, value, 0)
            waiting.removeFirst()
            free.addLast(query)
            if (!broken) onResultMs(value[0].toUInt().toLong() / 1_000_000f)
        }
    }

    override fun close() {
        val ids = (free + waiting).toIntArray()
        if (ids.isNotEmpty()) GLES30.glDeleteQueries(ids.size, ids, 0)
        free.clear()
        waiting.clear()
    }

    private companion object {
        const val QUERIES = 6
        const val TIME_ELAPSED = 0x88BF
        const val GPU_DISJOINT = 0x8FBB
    }
}
