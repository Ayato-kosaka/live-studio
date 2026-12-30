package app.livecaster.media.gl

import org.junit.Assume
import org.lwjgl.egl.EGL
import org.lwjgl.egl.EGL10
import org.lwjgl.egl.EGL12
import org.lwjgl.egl.EGL13
import org.lwjgl.egl.EGL14
import org.lwjgl.egl.EGL15
import org.lwjgl.opengles.GLES
import org.lwjgl.opengles.GLES30
import org.lwjgl.system.Configuration
import org.lwjgl.system.JNI
import org.lwjgl.system.MemoryStack
import org.lwjgl.system.MemoryUtil
import java.awt.image.BufferedImage
import java.io.File
import java.nio.ByteBuffer
import javax.imageio.ImageIO

/** 上の行から並べた RGBA。 */
internal class Picture(val width: Int, val height: Int, val data: ByteBuffer) {
    /** 左上を (0, 0) とする位置の色。0〜255。 */
    fun at(x: Int, y: Int): IntArray = IntArray(4) { data.get((y * width + x) * 4 + it).toInt() and 0xff }

    fun save(name: String) {
        val image = BufferedImage(width, height, BufferedImage.TYPE_INT_RGB)
        for (y in 0 until height) for (x in 0 until width) {
            val (r, g, b) = at(x, y)
            image.setRGB(x, y, (r shl 16) or (g shl 8) or b)
        }
        ImageIO.write(image, "png", File("build/gl-test").apply { mkdirs() }.resolve("$name.png"))
    }
}

/**
 * PC のソフトウェア描画（Mesa）につないだ [GlApi]。シェーダー・行列・重ねる順は、アプリと同じものが動く。
 * 違うのは、カメラの絵が外部テクスチャでなくふつうのテクスチャなことだけ。
 */
internal class JvmGl : GlApi, AutoCloseable {
    private val display: Long
    private val context: Long
    override val external get() = false

    init {
        MemoryStack.stackPush().use { stack ->
            // LWJGL の包みは「既定の画面（0）」を渡させてくれないので、関数を直に呼ぶ。
            display = JNI.callPPP(PLATFORM_SURFACELESS, EGL14.EGL_DEFAULT_DISPLAY, 0L, EGL.getCapabilities().eglGetPlatformDisplay)
            check(EGL10.eglInitialize(display, IntArray(1), IntArray(1))) { "eglInitialize" }
            check(EGL12.eglBindAPI(EGL12.EGL_OPENGL_ES_API))
            val configs = stack.mallocPointer(1)
            val count = stack.mallocInt(1)
            val wanted = intArrayOf(EGL10.EGL_SURFACE_TYPE, EGL10.EGL_PBUFFER_BIT, EGL12.EGL_RENDERABLE_TYPE, EGL15.EGL_OPENGL_ES3_BIT, EGL10.EGL_NONE)
            check(EGL10.eglChooseConfig(display, stack.ints(*wanted), configs, count) && count[0] > 0) { "eglChooseConfig" }
            context = EGL10.eglCreateContext(display, configs[0], EGL10.EGL_NO_CONTEXT, intArrayOf(EGL13.EGL_CONTEXT_CLIENT_VERSION, 3, EGL10.EGL_NONE))
            check(context != EGL10.EGL_NO_CONTEXT) { "eglCreateContext" }
            check(EGL10.eglMakeCurrent(display, EGL10.EGL_NO_SURFACE, EGL10.EGL_NO_SURFACE, context)) { "eglMakeCurrent" }
        }
        GLES.createCapabilities()
    }

    override fun createProgram(vertex: String, fragment: String): Int {
        val program = GLES30.glCreateProgram()
        for ((type, source) in listOf(GLES30.GL_VERTEX_SHADER to vertex, GLES30.GL_FRAGMENT_SHADER to fragment)) {
            val shader = GLES30.glCreateShader(type)
            GLES30.glShaderSource(shader, source)
            GLES30.glCompileShader(shader)
            check(GLES30.glGetShaderi(shader, GLES30.GL_COMPILE_STATUS) != 0) { GLES30.glGetShaderInfoLog(shader) }
            GLES30.glAttachShader(program, shader)
        }
        GLES30.glLinkProgram(program)
        check(GLES30.glGetProgrami(program, GLES30.GL_LINK_STATUS) != 0) { GLES30.glGetProgramInfoLog(program) }
        return program
    }

    override fun deleteProgram(id: Int) = GLES30.glDeleteProgram(id)

    override fun useProgram(id: Int) = GLES30.glUseProgram(id)

    override fun uniformLocation(program: Int, name: String) = GLES30.glGetUniformLocation(program, name)

    override fun uniform(location: Int, value: Int) = GLES30.glUniform1i(location, value)

    override fun uniform(location: Int, x: Float) = GLES30.glUniform1f(location, x)

    override fun uniform(location: Int, x: Float, y: Float) = GLES30.glUniform2f(location, x, y)

    override fun uniform(location: Int, x: Float, y: Float, z: Float, w: Float) = GLES30.glUniform4f(location, x, y, z, w)

    override fun uniformMatrix(location: Int, columnMajor: FloatArray) =
        GLES30.glUniformMatrix4fv(location, false, columnMajor)

    override fun createTexture(external: Boolean): Int {
        val id = GLES30.glGenTextures()
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, id)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MIN_FILTER, GLES30.GL_LINEAR)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MAG_FILTER, GLES30.GL_LINEAR)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_WRAP_S, GLES30.GL_CLAMP_TO_EDGE)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_WRAP_T, GLES30.GL_CLAMP_TO_EDGE)
        return id
    }

    /** 上の行から順に並べて送る（Bitmap と同じ）。[pixel] は左上が原点で、0xAARRGGBB（透明度を掛け終えた色）。 */
    fun textureOf(width: Int, height: Int, pixel: (x: Int, y: Int) -> Long): Int {
        val data = MemoryUtil.memAlloc(width * height * 4)
        for (y in 0 until height) for (x in 0 until width) {
            val c = pixel(x, y)
            data.put((c shr 16).toByte()).put((c shr 8).toByte()).put(c.toByte()).put((c shr 24).toByte())
        }
        data.flip()
        val id = createTexture(false)
        GLES30.glTexImage2D(GLES30.GL_TEXTURE_2D, 0, GLES30.GL_RGBA8, width, height, 0, GLES30.GL_RGBA, GLES30.GL_UNSIGNED_BYTE, data)
        MemoryUtil.memFree(data)
        return id
    }

    override fun deleteTexture(id: Int) = GLES30.glDeleteTextures(id)

    override fun bindTexture(unit: Int, id: Int, external: Boolean) {
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0 + unit)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, id)
    }

    var targets = 0
        private set

    override fun upload(texture: Int, width: Int, height: Int, rgba: ByteBuffer, mipmap: Boolean) {
        bindTexture(0, texture, external = false)
        GLES30.glTexImage2D(GLES30.GL_TEXTURE_2D, 0, GLES30.GL_RGBA8, width, height, 0, GLES30.GL_RGBA, GLES30.GL_UNSIGNED_BYTE, rgba)
        if (mipmap) {
            GLES30.glGenerateMipmap(GLES30.GL_TEXTURE_2D)
            GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MIN_FILTER, GLES30.GL_LINEAR_MIPMAP_LINEAR)
        }
    }

    override fun createCube(size: Int, rgba: ByteBuffer): Int {
        val id = GLES30.glGenTextures()
        GLES30.glBindTexture(GLES30.GL_TEXTURE_3D, id)
        for (name in listOf(GLES30.GL_TEXTURE_MIN_FILTER, GLES30.GL_TEXTURE_MAG_FILTER)) {
            GLES30.glTexParameteri(GLES30.GL_TEXTURE_3D, name, GLES30.GL_LINEAR)
        }
        for (name in listOf(GLES30.GL_TEXTURE_WRAP_S, GLES30.GL_TEXTURE_WRAP_T, GLES30.GL_TEXTURE_WRAP_R)) {
            GLES30.glTexParameteri(GLES30.GL_TEXTURE_3D, name, GLES30.GL_CLAMP_TO_EDGE)
        }
        GLES30.glTexImage3D(GLES30.GL_TEXTURE_3D, 0, GLES30.GL_RGBA8, size, size, size, 0, GLES30.GL_RGBA, GLES30.GL_UNSIGNED_BYTE, rgba)
        return id
    }

    override fun bindCube(unit: Int, id: Int) {
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0 + unit)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_3D, id)
    }

    override fun createTarget(width: Int, height: Int, colors: Int): RenderTarget {
        targets++
        val textures = IntArray(colors) {
            createTexture(false).also { GLES30.glTexStorage2D(GLES30.GL_TEXTURE_2D, 1, GLES30.GL_RGBA8, width, height) }
        }
        val fb = GLES30.glGenFramebuffers()
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, fb)
        val places = IntArray(colors) { GLES30.GL_COLOR_ATTACHMENT0 + it }
        for (i in 0 until colors) GLES30.glFramebufferTexture2D(GLES30.GL_FRAMEBUFFER, places[i], GLES30.GL_TEXTURE_2D, textures[i], 0)
        GLES30.glDrawBuffers(places)
        check(GLES30.glCheckFramebufferStatus(GLES30.GL_FRAMEBUFFER) == GLES30.GL_FRAMEBUFFER_COMPLETE)
        return RenderTarget(fb, textures, width, height)
    }

    override fun deleteTarget(target: RenderTarget) {
        targets--
        GLES30.glDeleteFramebuffers(target.framebuffer)
        target.textures.forEach(::deleteTexture)
    }

    /** 画面の代わり。null への描画はここへ向ける。 */
    var screen: RenderTarget? = null

    override fun bindTarget(target: RenderTarget?, width: Int, height: Int) {
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, (target ?: screen)?.framebuffer ?: 0)
        GLES30.glViewport(0, 0, width, height)
    }

    override fun clear() {
        GLES30.glClearColor(0f, 0f, 0f, 1f)
        GLES30.glClear(GLES30.GL_COLOR_BUFFER_BIT)
    }

    override fun setBlending(enabled: Boolean) {
        if (enabled) GLES30.glEnable(GLES30.GL_BLEND) else GLES30.glDisable(GLES30.GL_BLEND)
        GLES30.glBlendFunc(GLES30.GL_ONE, GLES30.GL_ONE_MINUS_SRC_ALPHA)
    }

    override fun drawQuad() = GLES30.glDrawArrays(GLES30.GL_TRIANGLE_STRIP, 0, 4)

    override fun createMesh(movingSize: Int, fixedSize: Int, fixed: FloatArray, indices: ShortArray): Mesh {
        val array = GLES30.glGenVertexArrays()
        val buffers = IntArray(3) { GLES30.glGenBuffers() }
        val vertices = fixed.size / fixedSize
        GLES30.glBindVertexArray(array)
        for ((i, size) in listOf(movingSize, fixedSize).withIndex()) {
            GLES30.glBindBuffer(GLES30.GL_ARRAY_BUFFER, buffers[i])
            GLES30.glEnableVertexAttribArray(i)
            GLES30.glVertexAttribPointer(i, size, GLES30.GL_FLOAT, false, 0, 0L)
        }
        GLES30.glBufferData(GLES30.GL_ARRAY_BUFFER, fixed, GLES30.GL_STATIC_DRAW)
        GLES30.glBindBuffer(GLES30.GL_ELEMENT_ARRAY_BUFFER, buffers[2])
        GLES30.glBufferData(GLES30.GL_ELEMENT_ARRAY_BUFFER, indices, GLES30.GL_STATIC_DRAW)
        GLES30.glBindVertexArray(0)
        return Mesh(array, buffers[0], buffers[1], buffers[2], vertices, movingSize, indices.size)
    }

    override fun deleteMesh(mesh: Mesh) {
        GLES30.glDeleteVertexArrays(mesh.array)
        GLES30.glDeleteBuffers(intArrayOf(mesh.movingBuffer, mesh.fixedBuffer, mesh.indexBuffer))
    }

    override fun updateMesh(mesh: Mesh, moving: FloatArray) {
        check(moving.size == mesh.vertices * mesh.movingSize)
        GLES30.glBindBuffer(GLES30.GL_ARRAY_BUFFER, mesh.movingBuffer)
        GLES30.glBufferData(GLES30.GL_ARRAY_BUFFER, moving, GLES30.GL_DYNAMIC_DRAW)
        GLES30.glBindBuffer(GLES30.GL_ARRAY_BUFFER, 0)
    }

    override fun drawMesh(mesh: Mesh, first: Int, count: Int) {
        GLES30.glBindVertexArray(mesh.array)
        GLES30.glDrawElements(GLES30.GL_TRIANGLES, count, GLES30.GL_UNSIGNED_SHORT, first * 2L)
        GLES30.glBindVertexArray(0)
    }

    override fun clearTransparent() {
        GLES30.glClearColor(0f, 0f, 0f, 0f)
        GLES30.glClear(GLES30.GL_COLOR_BUFFER_BIT)
    }

    /** ソフトウェア描画では待たずに読めるので、その場で読んで渡すまで持っておく。 */
    private val reads = HashMap<Int, ByteBuffer>()

    override fun startRead(target: RenderTarget, height: Int): PendingRead {
        val raw = ByteBuffer.allocateDirect(target.width * height * 4)
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, target.framebuffer)
        GLES30.glReadPixels(0, 0, target.width, height, GLES30.GL_RGBA, GLES30.GL_UNSIGNED_BYTE, raw)
        val id = reads.size + 1
        reads[id] = raw
        return PendingRead(id, 0, raw.capacity())
    }

    override fun finishRead(read: PendingRead, into: ByteBuffer): Boolean {
        into.clear()
        into.put(reads.remove(read.buffer)!!).flip()
        return true
    }

    override fun cancelRead(read: PendingRead) {
        reads.remove(read.buffer)
    }

    override fun checkError(where: String) {
        val error = GLES30.glGetError()
        if (error != 0) throw GlException("$where: 0x${error.toString(16)}")
    }

    fun read(target: RenderTarget): Picture {
        val raw = ByteBuffer.allocateDirect(target.width * target.height * 4)
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, target.framebuffer)
        GLES30.glReadPixels(0, 0, target.width, target.height, GLES30.GL_RGBA, GLES30.GL_UNSIGNED_BYTE, raw)
        // GL は下の行から返すので、上からに直す。
        val row = target.width * 4
        val out = ByteBuffer.allocate(raw.capacity())
        for (y in target.height - 1 downTo 0) for (i in 0 until row) out.put(raw.get(y * row + i))
        return Picture(target.width, target.height, out)
    }

    override fun close() {
        EGL10.eglMakeCurrent(display, EGL10.EGL_NO_SURFACE, EGL10.EGL_NO_SURFACE, EGL10.EGL_NO_CONTEXT)
        EGL10.eglDestroyContext(display, context)
        GLES.setCapabilities(null)
    }

    companion object {
        private const val PLATFORM_SURFACELESS = 0x31DD

        /** Mesa の無い PC では飛ばす。CI では `LIVECASTER_REQUIRE_GL=1` を置き、飛ばしたら失敗にする。 */
        fun openOrSkip(): JvmGl {
            Configuration.EGL_LIBRARY_NAME.set("libEGL.so.1")
            Configuration.OPENGLES_LIBRARY_NAME.set("libGLESv2.so.2")
            return try {
                EGL.getFunctionProvider()
                JvmGl()
            } catch (e: Throwable) {
                if (System.getenv("LIVECASTER_REQUIRE_GL") == "1") throw e
                Assume.assumeNoException("Mesa（libegl1・libegl-mesa0・libgles2）が無い", e)
                throw e
            }
        }
    }
}
